// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"

using namespace llvm;

namespace {

Constant *builtinType(Module &M, StringRef Encoding) {
  std::string Name = (Twine("_ZTI") + Encoding).str();
  GlobalVariable *Existing = M.getNamedGlobal(Name);
  if (Existing && !Existing->isDeclaration())
    return Existing;
  IRBuilder<> B(M.getContext());
  bool Pointer = Encoding.consume_front("P");
  unsigned Flags = 0;
  Constant *Pointee = nullptr;
  if (Pointer) {
    while (!Encoding.empty()) {
      if (Encoding.consume_front("K"))
        Flags |= 1;
      else if (Encoding.consume_front("V"))
        Flags |= 2;
      else if (Encoding.consume_front("r"))
        Flags |= 4;
      else
        break;
    }
    Pointee = builtinType(M, Encoding);
    if (!Pointee)
      return nullptr;
  } else if (!(Encoding.size() == 1 &&
               StringRef("vwbcahstijlmxynofdegz").contains(Encoding)) &&
             Encoding != "Dn" && Encoding != "Dh" && Encoding != "Di" &&
             Encoding != "Ds" && Encoding != "Du") {
    return nullptr;
  }
  StringRef TableName = Pointer ? "_ZTVN10__cxxabiv119__pointer_type_infoE"
                                : "_ZTVN10__cxxabiv123__fundamental_type_infoE";
  auto *Table = M.getOrInsertGlobal(TableName, ArrayType::get(B.getPtrTy(), 3));
  auto *VPtr =
      ConstantExpr::getGetElementPtr(B.getPtrTy(), Table, B.getInt32(2));
  auto *Spelling =
      B.CreateGlobalString(StringRef(Name).drop_front(4), ".typename", 0, &M);
  SmallVector<Constant *> Fields{VPtr, Spelling};
  if (Pointer) {
    Fields.push_back(B.getInt32(Flags));
    Fields.push_back(Pointee);
  }
  auto *Data = ConstantStruct::getAnon(Fields);
  auto *Object = new GlobalVariable(M, Data->getType(), true,
                                    GlobalValue::InternalLinkage, Data);
  if (Existing) {
    Existing->replaceAllUsesWith(Object);
    Existing->eraseFromParent();
  }
  Object->setName(Name);
  return Object;
}

class Exceptions {
  Module &M;
  IRBuilder<> B;
  PointerType *Ptr;
  Constant *Null;
  GlobalVariable *Pending;
  DenseMap<Function *, BasicBlock *> Exits;
  SmallPtrSet<Function *, 32> Raises;

  void findRaisingFunctions() {
    SmallVector<Function *> Work;
    auto Add = [&](Function *F) {
      if (Raises.insert(F).second)
        Work.push_back(F);
    };
    for (Function &F : M) {
      StringRef Name = F.getName();
      if (Name == "__cxa_throw" || Name == "__cxa_rethrow" ||
          Name.starts_with("__adapx_win_throw") ||
          Name == "__adapx_seh_raise" || Name.starts_with("__gnat_raise") ||
          Name.starts_with("__gnat_rcheck") ||
          Name.starts_with("__gnat_reraise"))
        Add(&F);
      for (Instruction &I : instructions(F))
        if (auto *S = dyn_cast<StoreInst>(&I);
            S && S->getPointerOperand()->stripPointerCasts() == Pending &&
            !isa<ConstantPointerNull>(S->getValueOperand()))
          Add(&F);
    }
    while (!Work.empty()) {
      Function *F = Work.pop_back_val();
      for (User *U : F->users())
        if (auto *Call = dyn_cast<CallBase>(U);
            Call && Call->getCalledFunction() == F)
          Add(Call->getFunction());
    }
    for (Function *F : Raises)
      allowUnwindReturn(*F);
  }

  template <typename Callable> void allowUnwindReturn(Callable &F) {
    F.removeFnAttr(Attribute::NoReturn);
    F.removeFnAttr(Attribute::Memory);
    for (auto Attr :
         {Attribute::Range, Attribute::NonNull, Attribute::Dereferenceable,
          Attribute::DereferenceableOrNull})
      F.removeRetAttr(Attr);
    for (unsigned I = 0; I < F.arg_size(); ++I)
      F.removeParamAttr(I, Attribute::Returned);
  }

  BasicBlock *unwindExit(Function &F) {
    BasicBlock *&Exit = Exits[&F];
    if (!Exit) {
      allowUnwindReturn(F);
      Exit = BasicBlock::Create(M.getContext(), "propagate", &F);
      IRBuilder<> End(Exit);
      if (F.getName() == "main") {
        End.CreateCall(Intrinsic::getOrInsertDeclaration(&M, Intrinsic::trap));
        End.CreateUnreachable();
      } else if (F.getReturnType()->isVoidTy()) {
        End.CreateRetVoid();
      } else {
        End.CreateRet(Constant::getNullValue(F.getReturnType()));
      }
    }
    return Exit;
  }

  Constant *typeTag(Constant *Type) {
    if (Type->isNullValue())
      return B.getInt32(1);
    return ConstantExpr::getPtrToInt(Type, B.getInt32Ty());
  }

  void lowerPad(LandingPadInst &Pad) {
    B.SetInsertPoint(&Pad);
    Value *Payload = B.CreateLoad(Ptr, Pending);
    Function &F = *Pad.getFunction();
    const auto *Personality =
        dyn_cast<GlobalValue>(F.getPersonalityFn()->stripPointerCasts());
    bool Ada =
        Personality && Personality->getName().starts_with("__gnat_personality");
    FunctionCallee Match = M.getOrInsertFunction(
        Ada ? "__adapx_ada_match" : "__adapx_match", B.getInt32Ty(), Ptr, Ptr);
    auto Matches = [&](Constant *Clause) {
      return B.CreateIsNotNull(B.CreateCall(Match, {Payload, Clause}));
    };
    Value *Selector = B.getInt32(0);
    for (unsigned N = Pad.getNumClauses(); N != 0; --N) {
      Constant *Clause = Pad.getClause(N - 1);
      if (Pad.isFilter(N - 1)) {
        Value *Allowed = B.getFalse();
        for (unsigned I = 0; I != Clause->getType()->getArrayNumElements(); ++I)
          Allowed =
              B.CreateOr(Allowed, Matches(Clause->getAggregateElement(I)));
        Selector = B.CreateSelect(Allowed, Selector, B.getInt32(UINT32_MAX));
      } else
        Selector = B.CreateSelect(Matches(Clause), typeTag(Clause), Selector);
    }
    if (!Pad.isCleanup()) {
      Value *Matched = B.CreateIsNotNull(Selector);
      BasicBlock *From = Pad.getParent();
      BasicBlock *Handler = From->splitBasicBlock(&Pad, "handler");
      From->getTerminator()->eraseFromParent();
      B.SetInsertPoint(From);
      B.CreateCondBr(Matched, Handler, unwindExit(*Pad.getFunction()));
      B.SetInsertPoint(&Pad);
    }
    B.CreateStore(Null, Pending);
    Value *Pair =
        B.CreateInsertValue(PoisonValue::get(Pad.getType()), Payload, 0);
    Pair = B.CreateInsertValue(Pair, Selector, 1);
    Pad.replaceAllUsesWith(Pair);
    Pad.eraseFromParent();
  }

  void lowerCall(CallBase &Call) {
    Function *Target = Call.getCalledFunction();
    StringRef Name = Target ? Target->getName() : StringRef();
    bool Raise = Name == "__cxa_throw" || Name == "__cxa_rethrow";
    auto *Invoke = dyn_cast<InvokeInst>(&Call);
    if (!Invoke && !Raise && !Raises.contains(Target) &&
        (Call.doesNotThrow() || (Target && Target->isIntrinsic())))
      return;
    allowUnwindReturn(Call);
    // The tail callee returns the pending exception directly to our caller.
    if (auto *CI = dyn_cast<CallInst>(&Call);
        CI && CI->isMustTailCall() && !Raise &&
        CI->getFunction()->getName() != "main")
      return;
    B.SetInsertPoint(&Call);
    if (Raise || Invoke) {
      Value *Callee = Call.getCalledOperand();
      if (Raise) {
        StringRef Helper =
            Name == "__cxa_throw" ? "__adapx_raise" : "__adapx_rethrow";
        Callee =
            M.getOrInsertFunction(Helper, Call.getFunctionType()).getCallee();
      }
      SmallVector<Value *> Args(Call.args());
      CallInst *New = B.CreateCall(Call.getFunctionType(), Callee, Args);
      New->setCallingConv(Call.getCallingConv());
      if (!Raise) {
        New->setAttributes(Call.getAttributes());
        New->removeFnAttr(Attribute::NoReturn);
      }
      Call.replaceAllUsesWith(New);
    }
    BasicBlock *From = Call.getParent();
    Function *F = From->getParent();
    BasicBlock *Normal;
    BasicBlock *Unwind;
    if (Invoke) {
      Normal = Invoke->getNormalDest();
      Unwind = Invoke->getUnwindDest();
      Invoke->eraseFromParent();
    } else {
      Normal = From->splitBasicBlock(Call.getNextNode(), "continue");
      From->getTerminator()->eraseFromParent();
      Unwind = unwindExit(*F);
      if (Raise)
        Call.eraseFromParent();
      else if (auto *CI = dyn_cast<CallInst>(&Call))
        CI->setTailCallKind(CallInst::TCK_None);
    }
    B.SetInsertPoint(From);
    Value *Payload = B.CreateLoad(Ptr, Pending);
    B.CreateCondBr(B.CreateIsNotNull(Payload), Unwind, Normal);
  }

public:
  explicit Exceptions(Module &Mod)
      : M(Mod), B(Mod.getContext()), Ptr(B.getPtrTy()),
        Null(ConstantPointerNull::get(Ptr)),
        Pending(cast<GlobalVariable>(
            M.getOrInsertGlobal("__adapx_pending_exception", Ptr))) {}

  Error run() {
    findRaisingFunctions();
    SmallVector<CallBase *> Calls;
    SmallVector<LandingPadInst *> Pads;
    SmallVector<ResumeInst *> Resumes;
    for (Function &F : M)
      for (Instruction &I : instructions(F)) {
        if (auto *Call = dyn_cast<CallBase>(&I)) {
          if (isa<CallBrInst>(Call))
            return createStringError("unsupported callbr in exception module");
          Calls.push_back(Call);
        } else if (auto *Pad = dyn_cast<LandingPadInst>(&I))
          Pads.push_back(Pad);
        else if (auto *Resume = dyn_cast<ResumeInst>(&I))
          Resumes.push_back(Resume);
      }
    for (CallBase *Call : Calls) {
      if (Call->getIntrinsicID() == Intrinsic::eh_typeid_for) {
        Constant *Arg = dyn_cast<Constant>(Call->getArgOperand(0));
        if (!Arg)
          return createStringError("expected a constant exception type");
        Call->replaceAllUsesWith(typeTag(Arg));
        Call->eraseFromParent();
      } else
        lowerCall(*Call);
    }
    for (LandingPadInst *Pad : Pads)
      lowerPad(*Pad);
    for (ResumeInst *Resume : Resumes) {
      B.SetInsertPoint(Resume);
      B.CreateStore(B.CreateExtractValue(Resume->getValue(), 0), Pending);
      B.CreateBr(unwindExit(*Resume->getFunction()));
      Resume->eraseFromParent();
    }
    for (Function &F : M)
      if (F.hasPersonalityFn())
        F.setPersonalityFn(nullptr);
    SmallVector<std::string> Builtins;
    for (GlobalVariable &G : M.globals())
      if (G.isDeclaration() && G.getName().starts_with("_ZTI") &&
          !G.use_empty())
        Builtins.push_back(G.getName().drop_front(4).str());
    for (const std::string &Name : Builtins)
      builtinType(M, Name);
    return Error::success();
  }
};
} // namespace

llvm::Error adapx::lowerExceptions(Module &M) {
  if (Error E = lowerWindowsExceptions(M))
    return E;
  for (Function &F : M)
    if (F.hasPersonalityFn() || F.getName() == "__cxa_throw" ||
        F.getName() == "__cxa_rethrow" ||
        F.getName().starts_with("__adapx_win_throw") ||
        F.getName() == "__adapx_seh_raise" ||
        F.getName().starts_with("__gnat_rcheck") ||
        F.getName().starts_with("__gnat_raise"))
      return Exceptions(M).run();
  return Error::success();
}
