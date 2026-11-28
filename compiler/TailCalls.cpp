// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/ADT/SetVector.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"

using namespace llvm;

namespace {
using Members = SmallSetVector<Function *, 4>;

void mergeTailCalls(Module &M, const Members &Group) {
  Function &First = **Group.begin();
  auto *Signature = First.getFunctionType();
  IRBuilder<> B(M.getContext());
  SmallVector<llvm::Type *> Params(Signature->params());
  Params.push_back(B.getInt32Ty());
  auto *Dispatch = Function::Create(
      FunctionType::get(Signature->getReturnType(), Params, false),
      Function::InternalLinkage, "__adapx.tail", M);
  auto Block = [&](StringRef Name) {
    return BasicBlock::Create(M.getContext(), Name, Dispatch);
  };
  auto *Entry = Block("entry"), *Loop = Block("tail"),
       *Invalid = Block("invalid");
  B.SetInsertPoint(Entry);
  bool HasAllocas = llvm::any_of(Group, [](Function *F) {
    return llvm::any_of(instructions(F),
                        [](Instruction &I) { return isa<AllocaInst>(I); });
  });
  Value *Stack = HasAllocas ? B.CreateStackSave() : nullptr;
  B.CreateBr(Loop);
  B.SetInsertPoint(Invalid);
  B.CreateUnreachable();
  B.SetInsertPoint(Loop);
  SmallVector<PHINode *> Args;
  for (Argument &A : Dispatch->args()) {
    auto *Phi = B.CreatePHI(A.getType(), 2);
    Phi->addIncoming(&A, Entry);
    Args.push_back(Phi);
  }
  PHINode *Selector = Args.pop_back_val();
  auto *Switch = B.CreateSwitch(Selector, Invalid);
  DenseMap<Function *, ConstantInt *> Tags;
  SmallVector<CallInst *> Tails;
  for (Function *F : Group) {
    auto *Tag = B.getInt32(static_cast<unsigned>(Tags.size()));
    Tags[F] = Tag;
    Switch->addCase(Tag, &F->getEntryBlock());
    for (Instruction &I : instructions(F))
      if (auto *C = dyn_cast<CallInst>(&I); C && C->isMustTailCall())
        Tails.push_back(C);
    for (Argument &A : F->args())
      A.replaceAllUsesWith(Args[A.getArgNo()]);
    Dispatch->splice(Dispatch->end(), F);
    B.SetInsertPoint(BasicBlock::Create(M.getContext(), "entry", F));
    SmallVector<Value *> WrapperArgs;
    for (Argument &A : F->args())
      WrapperArgs.push_back(&A);
    WrapperArgs.push_back(Tag);
    auto *Result = B.CreateCall(Dispatch, WrapperArgs);
    if (Signature->getReturnType()->isVoidTy())
      B.CreateRetVoid();
    else
      B.CreateRet(Result);
  }
  for (CallInst *C : Tails) {
    Function *Target = C->getCalledFunction();
    if (C->getFunctionType() != Signature || (Target && !Tags.contains(Target)))
      continue;
    B.SetInsertPoint(C);
    Value *Tag = Target ? Tags.lookup(Target) : B.getInt32(UINT32_MAX);
    if (!Target)
      for (Function *F : Group)
        if (F->hasAddressTaken() && F->getCallingConv() == C->getCallingConv())
          Tag = B.CreateSelect(B.CreateICmpEQ(C->getCalledOperand(), F),
                               Tags.lookup(F), Tag);
    BasicBlock *Source = C->getParent();
    Selector->addIncoming(Tag, Source);
    for (unsigned N = 0; N < Args.size(); ++N)
      Args[N]->addIncoming(C->getArgOperand(N), Source);
    if (Stack)
      B.CreateStackRestore(Stack);
    while (&Source->back() != C)
      Source->back().eraseFromParent();
    C->eraseFromParent();
    BranchInst::Create(Loop, Source);
  }
}
} // namespace

void adapx::lowerTailCalls(Module &M) {
  MapVector<FunctionType *, Members> Groups;
  for (Function &F : M) {
    auto *Signature = F.getFunctionType();
    if (Signature->isVarArg())
      continue;
    for (Instruction &I : instructions(F)) {
      auto *C = dyn_cast<CallInst>(&I);
      if (!C || !C->isMustTailCall() || C->getFunctionType() != Signature)
        continue;
      auto &Group = Groups[Signature];
      if (auto *Target = C->getCalledFunction()) {
        if (!Target->isDeclaration()) {
          Group.insert(&F);
          Group.insert(Target);
        }
      } else {
        Group.insert(&F);
        for (Function &Candidate : M)
          if (Candidate.hasAddressTaken() && !Candidate.isDeclaration() &&
              Candidate.getFunctionType() == Signature &&
              Candidate.getCallingConv() == C->getCallingConv())
            Group.insert(&Candidate);
      }
    }
  }
  for (auto &Group : Groups)
    if (!Group.second.empty())
      mergeTailCalls(M, Group.second);
}
