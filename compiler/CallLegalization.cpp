// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/IR/GlobalAlias.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"

using namespace llvm;

namespace {
void callInitializers(Module &M, StringRef Name, IRBuilder<> &B, bool OnExit) {
  GlobalVariable *List = M.getNamedGlobal(Name);
  if (!List || !List->hasInitializer())
    return;
  SmallVector<std::pair<uint32_t, Function *>> Functions;
  for (Value *V : List->getInitializer()->operands()) {
    const auto *Entry = dyn_cast<ConstantStruct>(V);
    if (!Entry)
      continue;
    auto *F = dyn_cast<Function>(Entry->getOperand(1)->stripPointerCasts());
    auto *Priority = dyn_cast<ConstantInt>(Entry->getOperand(0));
    if (F && Priority)
      Functions.emplace_back(static_cast<uint32_t>(Priority->getZExtValue()),
                             F);
  }
  llvm::stable_sort(Functions, [OnExit](auto L, auto R) {
    return OnExit ? L.first > R.first : L.first < R.first;
  });
  for (const auto &Entry : Functions)
    B.CreateCall(Entry.second);
  List->eraseFromParent();
}
} // namespace

void adapx::prepareCalls(Module &M) {
  for (GlobalValue &G : M.global_values()) {
    SmallVector<Constant *> LocalAddresses;
    for (User *U : G.users())
      if (isa<DSOLocalEquivalent, NoCFIValue>(U))
        LocalAddresses.push_back(cast<Constant>(U));
    for (Constant *Address : LocalAddresses) {
      Address->replaceAllUsesWith(&G);
      Address->destroyConstant();
    }
  }
  for (GlobalAlias &Alias : make_early_inc_range(M.aliases())) {
    Alias.replaceAllUsesWith(Alias.getAliasee());
    Alias.eraseFromParent();
  }
  Function &Main = *M.getFunction("main");
  IRBuilder<> B(&*Main.getEntryBlock().getFirstInsertionPt());
  callInitializers(M, "llvm.global_ctors", B, false);
  auto Uses = [&](StringRef Name) {
    Function *F = M.getFunction(Name);
    return F && !F->use_empty();
  };
  bool Registered = Uses("atexit") || Uses("__cxa_atexit");
  if (Registered || Uses("exit") || M.getNamedGlobal("llvm.global_dtors")) {
    Function *Finish = Function::Create(FunctionType::get(B.getVoidTy(), false),
                                        GlobalValue::ExternalLinkage,
                                        "__adapx_run_exit_handlers", M);
    B.SetInsertPoint(BasicBlock::Create(M.getContext(), "entry", Finish));
    if (Registered) {
      auto Finalize =
          M.getOrInsertFunction("__cxa_finalize", B.getVoidTy(), B.getPtrTy());
      B.CreateCall(Finalize, {ConstantPointerNull::get(B.getPtrTy())});
    }
    callInitializers(M, "llvm.global_dtors", B, true);
    B.CreateRetVoid();
    for (BasicBlock &BB : Main)
      if (auto *Ret = dyn_cast<ReturnInst>(BB.getTerminator())) {
        B.SetInsertPoint(Ret);
        B.CreateCall(Finish);
      }
  }
  for (StringRef Name : {"llvm.used", "llvm.compiler.used"})
    if (GlobalVariable *List = M.getNamedGlobal(Name))
      List->eraseFromParent();
}

void adapx::legalizeCalls(Module &M) {
  MapVector<Function *, uint32_t> Addresses;
  SmallVector<CallInst *> Indirect;
  for (Function &F : M) {
    if (F.hasAddressTaken() && !F.isIntrinsic())
      Addresses.insert(
          {&F, 0x20000000U + static_cast<uint32_t>(Addresses.size()) * 4});
    for (Instruction &I : instructions(F))
      if (auto *Call = dyn_cast<CallInst>(&I))
        if (!Call->getCalledFunction() && !Call->isInlineAsm())
          Indirect.push_back(Call);
  }

  // References in data and registers carry stable function tokens.
  for (auto [F, Token] : Addresses) {
    SmallVector<CallBase *> Direct;
    for (Use &U : F->uses())
      if (auto *Call = dyn_cast<CallBase>(U.getUser());
          Call && Call->isCallee(&U))
        Direct.push_back(Call);
    Constant *Address =
        ConstantInt::get(Type::getInt32Ty(M.getContext()), Token);
    F->replaceAllUsesWith(ConstantExpr::getIntToPtr(Address, F->getType()));
    for (CallBase *Call : Direct)
      Call->setCalledOperand(F);
  }

  for (CallInst *Old : Indirect) {
    IRBuilder<> B(Old);
    SmallVector<Value *> Args(Old->args());
    SmallVector<Value *> PlainArgs;
    SmallVector<Type *> PlainTypes;
    SmallVector<AttributeSet> PlainAttrs;
    for (unsigned N = 0; N < Args.size(); ++N) {
      if (Old->paramHasAttr(N, Attribute::Nest))
        continue;
      PlainArgs.push_back(Args[N]);
      PlainTypes.push_back(Args[N]->getType());
      PlainAttrs.push_back(Old->getAttributes().getParamAttrs(N));
    }
    FunctionType *PlainType = FunctionType::get(
        Old->getType(), PlainTypes, Old->getFunctionType()->isVarArg());
    AttributeList WithoutNest =
        AttributeList::get(M.getContext(), Old->getAttributes().getFnAttrs(),
                           Old->getAttributes().getRetAttrs(), PlainAttrs);
    BasicBlock *Before = Old->getParent();
    BasicBlock *Join = Before->splitBasicBlock(Old, "callback.return");
    Before->getTerminator()->eraseFromParent();
    auto &C = M.getContext();
    BasicBlock *Invalid =
        BasicBlock::Create(C, "invalid.callback", Old->getFunction(), Join);
    B.SetInsertPoint(Invalid);
    B.CreateUnreachable();
    B.SetInsertPoint(Before);
    Value *Address = B.CreatePtrToInt(Old->getCalledOperand(), B.getInt32Ty());
    SwitchInst *Dispatch = B.CreateSwitch(Address, Invalid);
    B.SetInsertPoint(Old);
    PHINode *Result =
        Old->getType()->isVoidTy() ? nullptr : B.CreatePHI(Old->getType(), 0);
    for (auto [Target, Token] : Addresses) {
      bool Plain = Target->getFunctionType() != Old->getFunctionType();
      if ((Plain && Target->getFunctionType() != PlainType) ||
          Target->getCallingConv() != Old->getCallingConv())
        continue;
      BasicBlock *Arm =
          BasicBlock::Create(C, "callback", Old->getFunction(), Join);
      Dispatch->addCase(B.getInt32(Token), Arm);
      B.SetInsertPoint(Arm);
      CallInst *Call = B.CreateCall(Target, Plain ? PlainArgs : Args);
      Call->setCallingConv(Old->getCallingConv());
      Call->setAttributes(Plain ? WithoutNest : Old->getAttributes());
      B.CreateBr(Join);
      if (Result)
        Result->addIncoming(Call, Arm);
    }
    if (Result) {
      if (Result->getNumIncomingValues()) {
        Old->replaceAllUsesWith(Result);
      } else {
        Old->replaceAllUsesWith(PoisonValue::get(Old->getType()));
        Result->eraseFromParent();
      }
    }
    Old->eraseFromParent();
  }
}
