// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"
#include <algorithm>
#include <cstdint>

using namespace llvm;

namespace {

constexpr uint64_t HandlerReferencesObject = 8;

bool isMicrosoftCxx(const Function &F) {
  if (!F.hasPersonalityFn())
    return false;
  const auto *Personality =
      dyn_cast<Function>(F.getPersonalityFn()->stripPointerCasts());
  return Personality && (Personality->getName() == "__CxxFrameHandler3" ||
                         Personality->getName() == "__CxxFrameHandler4");
}

bool isSoftwareSEH(const Function &F) {
  if (!F.hasPersonalityFn())
    return false;
  const auto *Personality =
      dyn_cast<Function>(F.getPersonalityFn()->stripPointerCasts());
  return Personality && Personality->getName() == "__C_specific_handler";
}

bool isRaiseException(StringRef Name) {
  return Name == "RaiseException" || Name == "\001_RaiseException@16";
}

class WindowsExceptions {
  Module &M;
  IRBuilder<> B;
  PointerType *Ptr;
  StructType *PadType;
  GlobalVariable *Pending;
  DenseMap<Constant *, Constant *> Types;
  DenseMap<Constant *, Constant *> Throws;
  SmallPtrSet<GlobalVariable *, 32> OriginalMetadata;
  DenseMap<CleanupPadInst *, LandingPadInst *> Cleanups;
  DenseMap<BasicBlock *, Value *> UnwindParents;

  Error malformed(StringRef What) {
    return createStringError("invalid Microsoft C++ exception " + What);
  }

  Constant *decodeReference(Constant *Value) {
    if (!Value)
      return nullptr;
    if (Value->isNullValue())
      return ConstantPointerNull::get(Ptr);
    if (Value->getType()->isPointerTy())
      return Value;
    auto *Expr = dyn_cast<ConstantExpr>(Value);
    if (Expr && Expr->getOpcode() == Instruction::Trunc)
      Expr = dyn_cast<ConstantExpr>(Expr->getOperand(0));
    if (!Expr || Expr->getOpcode() != Instruction::Sub)
      return nullptr;
    auto *Address = dyn_cast<ConstantExpr>(Expr->getOperand(0));
    auto *Base = dyn_cast<ConstantExpr>(Expr->getOperand(1));
    if (!Address || !Base || Address->getOpcode() != Instruction::PtrToInt ||
        Base->getOpcode() != Instruction::PtrToInt ||
        Base->getOperand(0) != M.getNamedGlobal("__ImageBase"))
      return nullptr;
    return Address->getOperand(0);
  }

  static GlobalVariable *global(Constant *Ref) {
    return Ref ? dyn_cast<GlobalVariable>(Ref->stripPointerCasts()) : nullptr;
  }

  static Constant *field(GlobalVariable *G, unsigned Index) {
    return G && G->hasInitializer()
               ? G->getInitializer()->getAggregateElement(Index)
               : nullptr;
  }

  Constant *data(Constant *Value, StringRef Name) {
    return new GlobalVariable(M, Value->getType(), true,
                              GlobalValue::PrivateLinkage, Value, Name);
  }

  Constant *typeKey(Constant *Ref) {
    if (Ref->isNullValue())
      return Ref;
    Ref = cast<Constant>(Ref->stripPointerCasts());
    if (auto *Original = dyn_cast<GlobalVariable>(Ref))
      OriginalMetadata.insert(Original);
    Constant *&Key = Types[Ref];
    if (!Key)
      Key = data(B.getInt8(0), ".ms.eh.type");
    return Key;
  }

  Constant *callback(Constant *Ref, unsigned PointerArgs, bool VirtualBase) {
    if (!Ref || Ref->isNullValue())
      return Ref;
    auto *F = dyn_cast<Function>(Ref->stripPointerCasts());
    if (!F || F->arg_size() != PointerArgs + unsigned(VirtualBase) ||
        !(F->getReturnType()->isVoidTy() ||
          (PointerArgs == 2 && F->getReturnType()->isPointerTy())))
      return nullptr;
    SmallVector<Type *> Args(PointerArgs, Ptr);
    if (VirtualBase)
      Args.push_back(B.getInt32Ty());
    auto *Signature = FunctionType::get(B.getVoidTy(), Args, false);
    if (!std::equal(Args.begin(), Args.end(),
                    F->getFunctionType()->param_begin()))
      return nullptr;
    if (F->getFunctionType() == Signature &&
        F->getCallingConv() == CallingConv::C)
      return F;
    auto *Thunk = Function::Create(Signature, GlobalValue::PrivateLinkage,
                                   ".ms.eh.callback", M);
    IRBuilder<> Body(BasicBlock::Create(M.getContext(), "entry", Thunk));
    SmallVector<Value *> Arguments;
    for (Argument &Arg : Thunk->args())
      Arguments.push_back(&Arg);
    auto *Call = Body.CreateCall(F, Arguments);
    Call->setCallingConv(F->getCallingConv());
    Body.CreateRetVoid();
    return Thunk;
  }

  Expected<Constant *> normalizeThrow(Constant *Ref) {
    if (Ref->isNullValue())
      return Ref;
    if (Constant *Known = Throws.lookup(Ref))
      return Known;
    auto *Info = global(Ref);
    auto *Attributes = dyn_cast_or_null<ConstantInt>(field(Info, 0));
    Constant *Destructor = callback(decodeReference(field(Info, 1)), 1, false);
    auto *Table = global(decodeReference(field(Info, 3)));
    auto *Count = dyn_cast_or_null<ConstantInt>(field(Table, 0));
    Constant *Entries = field(Table, 1);
    if (!Attributes || !Destructor || !Count || !Entries ||
        !isa<ArrayType>(Entries->getType()) || Count->isZero() ||
        Count->getZExtValue() != Entries->getType()->getArrayNumElements())
      return malformed("throw metadata");
    OriginalMetadata.insert(Info);
    OriginalMetadata.insert(Table);
    SmallVector<Constant *> Rows;
    for (unsigned I = 0; I < Entries->getType()->getArrayNumElements(); ++I) {
      auto *Entry = global(decodeReference(Entries->getAggregateElement(I)));
      auto *Flags = dyn_cast_or_null<ConstantInt>(field(Entry, 0));
      Constant *Type = decodeReference(field(Entry, 1));
      if (!Flags || !Type || Type->isNullValue())
        return malformed("catchable type");
      OriginalMetadata.insert(Entry);
      SmallVector<Constant *> Fields{Flags, typeKey(Type)};
      for (unsigned J = 2; J != 6; ++J) {
        auto *Field = dyn_cast_or_null<ConstantInt>(field(Entry, J));
        if (!Field)
          return malformed("catchable type adjustment");
        Fields.push_back(Field);
      }
      Constant *Copy = callback(decodeReference(field(Entry, 6)), 2,
                                (Flags->getZExtValue() & 4) != 0);
      if (!Copy)
        return malformed("copy constructor");
      Fields.push_back(Copy);
      Rows.push_back(ConstantStruct::getAnon(Fields));
    }
    auto *Array = ArrayType::get(Rows.front()->getType(), Rows.size());
    auto *RowData = data(ConstantArray::get(Array, Rows), ".ms.eh.catches");
    auto *Descriptor =
        data(ConstantStruct::getAnon({Attributes, Destructor, Count, RowData}),
             ".ms.eh.throw");
    Throws[Ref] = Descriptor;
    return Descriptor;
  }

  static Value *parent(Value *Scope) {
    if (auto *Catch = dyn_cast<CatchPadInst>(Scope))
      return Catch->getCatchSwitch()->getParentPad();
    if (auto *Cleanup = dyn_cast<CleanupPadInst>(Scope))
      return Cleanup->getParentPad();
    if (auto *Switch = dyn_cast<CatchSwitchInst>(Scope))
      return Switch->getParentPad();
    return nullptr;
  }

  struct ScopeExit {
    unsigned Catches = 0;
    bool DuringCleanup = false;
  };

  static ScopeExit exitedScopes(Value *From, Value *To) {
    ScopeExit Exited;
    while (From) {
      for (Value *Candidate = To; Candidate; Candidate = parent(Candidate))
        if (From == Candidate)
          return Exited;
      if (auto *Catch = dyn_cast<CatchPadInst>(From))
        Exited.Catches += isMicrosoftCxx(*Catch->getFunction());
      Exited.DuringCleanup |= isa<CleanupPadInst>(From);
      From = parent(From);
    }
    return Exited;
  }

  FunctionCallee helper(StringRef Name, Type *Result,
                        ArrayRef<Type *> Parameters = {}) {
    return M.getOrInsertFunction(Name,
                                 FunctionType::get(Result, Parameters, false));
  }

  LandingPadInst *landingPad() {
    auto *Pad = B.CreateLandingPad(PadType, 0);
    Pad->setCleanup(true);
    return Pad;
  }

  void leave(unsigned Count, Value *Propagating) {
    for (unsigned I = 0; I != Count; ++I)
      B.CreateCall(helper("__adapx_win_end", B.getVoidTy(), {Ptr}),
                   {Propagating});
  }

  void forward(Value *Payload, BasicBlock *Dest, ScopeExit Exited) {
    if (Exited.DuringCleanup) {
      B.CreateCall(Intrinsic::getOrInsertDeclaration(&M, Intrinsic::trap));
      B.CreateUnreachable();
      return;
    }
    leave(Exited.Catches, Payload);
    if (Dest) {
      B.CreateStore(Payload, Pending);
      B.CreateBr(Dest);
    } else {
      Value *Pair = B.CreateInsertValue(PoisonValue::get(PadType), Payload, 0);
      B.CreateResume(B.CreateInsertValue(Pair, B.getInt32(0), 1));
    }
  }

  // Construct the exception directly in surviving storage when all of the
  // construction happens in the throw block without an intervening unwind.
  bool adoptThrowObject(CallBase &Throw) {
    auto *Object = dyn_cast<AllocaInst>(Throw.getArgOperand(0));
    if (!Object || Object->getAlign() > Align(16))
      return false;
    auto Size = Object->getAllocationSize(M.getDataLayout());
    if (!Size || Size->isScalable() || Size->getFixedValue() > UINT32_MAX)
      return false;
    Instruction *First = &Throw;
    for (User *Use : Object->users()) {
      auto *Access = dyn_cast<Instruction>(Use);
      if (!Access || Access->getParent() != Throw.getParent())
        return false;
      if (Access->comesBefore(First))
        First = Access;
    }
    if (First == &Throw)
      return false;
    for (auto I = First->getIterator(); &*I != &Throw; ++I) {
      if (auto *Call = dyn_cast<CallBase>(&*I); Call && !Call->doesNotThrow())
        return false;
    }
    B.SetInsertPoint(First);
    auto *Payload = B.CreateCall(
        helper("__adapx_win_allocate", Ptr, {B.getInt32Ty()}),
        {B.getInt32(static_cast<uint32_t>(Size->getFixedValue()))});
    Object->replaceAllUsesWith(Payload);
    Object->eraseFromParent();
    return true;
  }

  Error lowerCall(CallBase &Call) {
    Function *Target = Call.getCalledFunction();
    if (Target && Target->isDeclaration() &&
        isRaiseException(Target->getName())) {
      if (Call.arg_size() != 4 || !Call.getType()->isVoidTy() ||
          !Call.getArgOperand(0)->getType()->isIntegerTy(32) ||
          !Call.getArgOperand(1)->getType()->isIntegerTy(32) ||
          !Call.getArgOperand(2)->getType()->isIntegerTy(32) ||
          !Call.getArgOperand(3)->getType()->isPointerTy())
        return createStringError("unsupported RaiseException declaration");
      Call.setCalledFunction(
          helper("__adapx_seh_raise", B.getVoidTy(),
                 {B.getInt32Ty(), B.getInt32Ty(), B.getInt32Ty(), Ptr}));
      Call.setCallingConv(CallingConv::C);
      Call.removeFnAttr(Attribute::NoReturn);
      Call.removeFnAttr(Attribute::NoUnwind);
    }
    bool Raised = Target && Target->getName() == "_CxxThrowException";
    if (Raised) {
      auto *Original = Call.arg_size() == 2
                           ? dyn_cast<Constant>(Call.getArgOperand(1))
                           : nullptr;
      if (!Original)
        return malformed("throw call");
      auto Info = normalizeThrow(Original);
      if (!Info)
        return Info.takeError();
      bool Owned = !Original->isNullValue() && adoptThrowObject(Call);
      Call.setArgOperand(1, *Info);
      Call.setCalledFunction(
          helper(Owned ? "__adapx_win_throw_owned" : "__adapx_win_throw",
                 B.getVoidTy(), {Ptr, Ptr}));
      Call.setCallingConv(CallingConv::C);
      Call.removeFnAttr(Attribute::NoReturn);
      Call.removeFnAttr(Attribute::NoUnwind);
    }
    bool Terminate = Target && Target->getName() == "__std_terminate";
    if (Terminate)
      Call.setCalledFunction(
          Intrinsic::getOrInsertDeclaration(&M, Intrinsic::trap));
    auto Bundle = Call.getOperandBundle(LLVMContext::OB_funclet);
    if (!Bundle)
      return Error::success();
    auto *Invoke = dyn_cast<InvokeInst>(&Call);
    BasicBlock *Dest = Invoke ? Invoke->getUnwindDest() : nullptr;
    ScopeExit Exited =
        exitedScopes(Bundle->Inputs[0].get(), UnwindParents.lookup(Dest));
    const bool IsInvoke = Invoke != nullptr;
    CallBase *New = CallBase::removeOperandBundle(
        &Call, LLVMContext::OB_funclet, Call.getIterator());
    Call.replaceAllUsesWith(New);
    Call.eraseFromParent();
    if ((!Exited.Catches && !Exited.DuringCleanup) ||
        (!IsInvoke && New->doesNotThrow()))
      return Error::success();

    auto *From = New->getParent();
    auto *Shim = BasicBlock::Create(M.getContext(), "ms.eh.leave.catch",
                                    From->getParent(), Dest);
    B.SetInsertPoint(Shim);
    auto *Pad = landingPad();
    forward(B.CreateExtractValue(Pad, 0), Dest, Exited);
    if (auto *NewInvoke = dyn_cast<InvokeInst>(New)) {
      NewInvoke->setUnwindDest(Shim);
      replaceUnwindPredecessor(Dest, From, Shim, Exited);
    } else {
      auto *Next = From->splitBasicBlock(New->getNextNode(), "ms.eh.continue");
      From->getTerminator()->eraseFromParent();
      B.SetInsertPoint(New);
      SmallVector<Value *> Args(New->args());
      auto *AsInvoke = B.CreateInvoke(
          New->getFunctionType(), New->getCalledOperand(), Next, Shim, Args);
      AsInvoke->setCallingConv(New->getCallingConv());
      AsInvoke->setAttributes(New->getAttributes());
      New->replaceAllUsesWith(AsInvoke);
      New->eraseFromParent();
    }
    return Error::success();
  }

  static void replaceUnwindPredecessor(BasicBlock *Dest, BasicBlock *From,
                                       BasicBlock *Replacement,
                                       ScopeExit Exited) {
    if (!Dest)
      return;
    for (PHINode &Phi : Dest->phis()) {
      if (Exited.DuringCleanup)
        Phi.removeIncomingValue(From, false);
      else if (From != Replacement)
        Phi.replaceIncomingBlockWith(From, Replacement);
    }
  }

  // A code test can run after cleanup because it observes only the record.
  // Filters with external effects need a first-pass frame search.
  Expected<Value *> sehFilter(Value *Filter, Value *Code) {
    if (isa<ConstantPointerNull>(Filter))
      return B.getTrue();
    auto *F = dyn_cast<Function>(Filter->stripPointerCasts());
    if (!F || F->size() != 1 || F->arg_size() != 2)
      return createStringError("unsupported Windows SEH filter");
    auto *Ret = dyn_cast<ReturnInst>(F->front().getTerminator());
    Value *Result = Ret ? Ret->getReturnValue() : nullptr;
    if (auto *Disposition = dyn_cast_or_null<ConstantInt>(Result);
        Disposition && F->front().size() == 1) {
      if (Disposition->isNegative())
        return createStringError("Windows SEH continuation is unsupported");
      return B.getInt1(!Disposition->isZero());
    }
    if (auto *Extend = dyn_cast_or_null<ZExtInst>(Result))
      Result = Extend->getOperand(0);
    auto *Compare = dyn_cast_or_null<ICmpInst>(Result);
    if (!Compare || F->front().size() != 5)
      return createStringError(
          "Windows SEH filters must test only the exception code");
    auto *Load = dyn_cast<LoadInst>(Compare->getOperand(0));
    auto *Constant = dyn_cast<ConstantInt>(Compare->getOperand(1));
    auto *Record =
        Load ? dyn_cast<LoadInst>(Load->getPointerOperand()) : nullptr;
    if (!Record || Record->getPointerOperand() != F->getArg(0) ||
        !Load->isSimple() || !Record->isSimple() || !Constant ||
        !Compare->isEquality() || Constant->getType() != Code->getType())
      return createStringError(
          "Windows SEH filters must test only the exception code");
    return B.CreateICmp(Compare->getPredicate(), Code, Constant);
  }

  Error lowerSehHandler(CatchPadInst &Catch, Value *Payload,
                        BasicBlock *Handler, BasicBlock *Miss) {
    if (Catch.arg_size() != 1)
      return createStringError("unsupported Windows SEH catchpad");
    auto *Record =
        B.CreateCall(helper("__adapx_seh_record", Ptr, {Ptr}), {Payload});
    auto *Test = BasicBlock::Create(M.getContext(), "seh.filter",
                                    Catch.getFunction(), Handler);
    BasicBlock *Predecessor = B.GetInsertBlock();
    B.CreateCondBr(B.CreateIsNotNull(Record), Test, Miss);
    B.SetInsertPoint(Test);
    Value *Code = B.CreateLoad(B.getInt32Ty(), Record);
    auto Match = sehFilter(Catch.getArgOperand(0), Code);
    if (!Match)
      return Match.takeError();
    B.CreateCondBr(*Match, Handler, Miss);
    for (PHINode &Phi : Handler->phis())
      Phi.replaceIncomingBlockWith(Predecessor, Test);
    SmallVector<CallInst *> Codes;
    for (User *U : Catch.users())
      if (auto *Call = dyn_cast<CallInst>(U);
          Call && Call->getIntrinsicID() == Intrinsic::eh_exceptioncode)
        Codes.push_back(Call);
    for (CallInst *Call : Codes) {
      Call->replaceAllUsesWith(Code);
      Call->eraseFromParent();
    }
    B.SetInsertPoint(Catch.getNextNode());
    B.CreateCall(helper("free", B.getVoidTy(), {Ptr}), {Payload});
    return Error::success();
  }

  Error lowerSwitch(CatchSwitchInst &Switch) {
    Function *F = Switch.getFunction();
    BasicBlock *Next = Switch.getParent();
    SmallVector<BasicBlock *> Handlers(Switch.handlers());
    B.SetInsertPoint(&Switch);
    Value *Payload = B.CreateExtractValue(landingPad(), 0);
    for (BasicBlock *Handler : Handlers) {
      auto *Catch = dyn_cast<CatchPadInst>(&*Handler->getFirstNonPHIIt());
      if (Catch && isSoftwareSEH(*F)) {
        auto *Miss = BasicBlock::Create(M.getContext(), "seh.next", F, Handler);
        if (Error E = lowerSehHandler(*Catch, Payload, Handler, Miss))
          return E;
        Next = Miss;
        B.SetInsertPoint(Miss);
        continue;
      }
      if (!Catch || Catch->arg_size() != 3)
        return malformed("catchpad");
      auto *Type = dyn_cast<Constant>(Catch->getArgOperand(0));
      auto *Flags = dyn_cast<ConstantInt>(Catch->getArgOperand(1));
      if (!Type || !Flags)
        return malformed("catch operands");
      Value *Entry = B.CreateCall(
          helper("__adapx_win_match", Ptr, {Ptr, Ptr, B.getInt32Ty()}),
          {Payload, typeKey(Type), Flags});
      auto *Miss = BasicBlock::Create(M.getContext(), "ms.eh.next", F, Handler);
      B.CreateCondBr(B.CreateIsNotNull(Entry), Handler, Miss);
      for (PHINode &Phi : Handler->phis())
        Phi.replaceIncomingBlockWith(Switch.getParent(), Next);
      B.SetInsertPoint(Catch->getNextNode());
      Value *Temporary = ConstantPointerNull::get(Ptr);
      if ((Flags->getZExtValue() & HandlerReferencesObject) != 0) {
        IRBuilder<> EntryBuilder(&*F->getEntryBlock().getFirstInsertionPt());
        Temporary = EntryBuilder.CreateAlloca(Ptr, nullptr, "ms.eh.adjusted");
      }
      B.CreateCall(helper("__adapx_win_begin", B.getVoidTy(),
                          {Ptr, Ptr, B.getInt32Ty(), Ptr, Ptr}),
                   {Payload, Entry, Flags, Catch->getArgOperand(2), Temporary});
      Next = Miss;
      B.SetInsertPoint(Miss);
    }
    auto *Dest = Switch.getUnwindDest();
    ScopeExit Exited =
        exitedScopes(Switch.getParentPad(), UnwindParents.lookup(Dest));
    replaceUnwindPredecessor(Dest, Switch.getParent(), Next, Exited);
    forward(Payload, Dest, Exited);
    return Error::success();
  }

public:
  explicit WindowsExceptions(Module &Mod)
      : M(Mod), B(M.getContext()), Ptr(B.getPtrTy()),
        PadType(StructType::get(Ptr, B.getInt32Ty())),
        Pending(cast<GlobalVariable>(
            M.getOrInsertGlobal("__adapx_pending_exception", Ptr))) {}

  Error run() {
    SmallVector<CallBase *> Calls;
    SmallVector<CatchSwitchInst *> Switches;
    SmallVector<CleanupPadInst *> CleanupPads;
    SmallVector<CatchPadInst *> CatchPads;
    SmallVector<CleanupReturnInst *> CleanupReturns;
    SmallVector<CatchReturnInst *> CatchReturns;
    for (Function &F : M) {
      bool IsCxx = isMicrosoftCxx(F);
      bool IsSEH = isSoftwareSEH(F);
      for (Instruction &I : instructions(F)) {
        if (!IsCxx && !IsSEH && isa<FuncletPadInst, CatchSwitchInst>(I))
          return createStringError("unsupported Windows exception personality");
        if (auto *Call = dyn_cast<CallBase>(&I)) {
          auto ID = Call->getIntrinsicID();
          if (IsSEH && ID == Intrinsic::localescape)
            return createStringError(
                "Windows SEH access to enclosing locals is unsupported");
          if (IsSEH && Call->getCalledFunction() &&
              Call->getCalledFunction()->getName().starts_with("llvm.seh."))
            return createStringError(
                "Windows asynchronous and hardware SEH are unsupported");
          if (ID != Intrinsic::eh_exceptioncode)
            Calls.push_back(Call);
        } else if (auto *Switch = dyn_cast<CatchSwitchInst>(&I)) {
          Switches.push_back(Switch);
          UnwindParents[Switch->getParent()] = Switch->getParentPad();
        } else if (auto *Cleanup = dyn_cast<CleanupPadInst>(&I)) {
          CleanupPads.push_back(Cleanup);
          UnwindParents[Cleanup->getParent()] = Cleanup->getParentPad();
        } else if (auto *Catch = dyn_cast<CatchPadInst>(&I))
          CatchPads.push_back(Catch);
        else if (auto *CleanupRet = dyn_cast<CleanupReturnInst>(&I))
          CleanupReturns.push_back(CleanupRet);
        else if (auto *CatchRet = dyn_cast<CatchReturnInst>(&I))
          CatchReturns.push_back(CatchRet);
      }
    }
    for (CallBase *Call : Calls)
      if (Error E = lowerCall(*Call))
        return E;
    for (CleanupPadInst *Pad : CleanupPads) {
      B.SetInsertPoint(Pad);
      Cleanups[Pad] = landingPad();
    }
    for (CleanupReturnInst *Ret : CleanupReturns) {
      B.SetInsertPoint(Ret);
      auto *Dest = Ret->getUnwindDest();
      ScopeExit Exited = exitedScopes(parent(Ret->getCleanupPad()),
                                      UnwindParents.lookup(Dest));
      replaceUnwindPredecessor(Dest, Ret->getParent(), Ret->getParent(),
                               Exited);
      forward(B.CreateExtractValue(Cleanups.lookup(Ret->getCleanupPad()), 0),
              Dest, Exited);
      Ret->eraseFromParent();
    }
    for (CatchReturnInst *Ret : CatchReturns) {
      B.SetInsertPoint(Ret);
      if (isMicrosoftCxx(*Ret->getFunction()))
        leave(1, ConstantPointerNull::get(Ptr));
      B.CreateBr(Ret->getSuccessor());
      Ret->eraseFromParent();
    }
    for (CatchSwitchInst *Switch : Switches)
      if (Error E = lowerSwitch(*Switch))
        return E;
    if (Function *Code = M.getFunction("llvm.eh.exceptioncode");
        Code && !Code->use_empty())
      return createStringError("unsupported Windows exception code context");
    for (CatchPadInst *Pad : CatchPads)
      Pad->dropAllReferences();
    for (CleanupPadInst *Pad : CleanupPads)
      Pad->dropAllReferences();
    for (CatchSwitchInst *Switch : Switches)
      Switch->dropAllReferences();
    for (CatchPadInst *Pad : CatchPads)
      Pad->eraseFromParent();
    for (CleanupPadInst *Pad : llvm::reverse(CleanupPads))
      Pad->eraseFromParent();
    for (CatchSwitchInst *Switch : llvm::reverse(Switches))
      Switch->eraseFromParent();
    bool Changed;
    do {
      Changed = false;
      const SmallVector<GlobalVariable *> Metadata(OriginalMetadata.begin(),
                                                   OriginalMetadata.end());
      for (GlobalVariable *G : Metadata) {
        G->removeDeadConstantUsers();
        if (G->use_empty()) {
          OriginalMetadata.erase(G);
          G->eraseFromParent();
          Changed = true;
        }
      }
    } while (Changed);
    return Error::success();
  }
};

} // namespace

Error adapx::lowerWindowsExceptions(Module &M) {
  if (M.getFunction("_CxxThrowException") ||
      M.getFunction("__CxxFrameHandler3") ||
      M.getFunction("__CxxFrameHandler4") ||
      M.getFunction("__C_specific_handler") ||
      M.getFunction("RaiseException") ||
      M.getFunction("\001_RaiseException@16"))
    return WindowsExceptions(M).run();
  for (Function &F : M)
    for (Instruction &I : instructions(F))
      if (isa<FuncletPadInst, CatchSwitchInst>(I))
        return createStringError("Windows SEH personalities are unsupported");
  return Error::success();
}
