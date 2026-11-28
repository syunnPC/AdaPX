// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"

using namespace llvm;

namespace {
void prepareArea(IntrinsicInst &Setup) {
  const DataLayout &DL = Setup.getModule()->getDataLayout();
  DenseMap<unsigned, Align> Alignment;
  DenseMap<unsigned, AllocaInst *> Slots;
  SmallVector<CallBase *> Users;
  for (User *U : Setup.users()) {
    auto *Call = cast<CallBase>(U);
    Users.push_back(Call);
    if (Call->getIntrinsicID() != Intrinsic::not_intrinsic)
      continue;
    unsigned Index = 0;
    for (unsigned N = 0; N < Call->arg_size(); ++N)
      if (Call->getParamPreallocatedType(N)) {
        MaybeAlign A = Call->getParamAlign(N);
        if (auto *F = Call->getCalledFunction(); !A && F)
          A = F->getParamAlign(N);
        Alignment[Index++] = A.valueOrOne();
      }
  }
  IRBuilder<> Entry(
      &*Setup.getFunction()->getEntryBlock().getFirstInsertionPt());
  for (CallBase *Call : Users) {
    if (Call->getIntrinsicID() == Intrinsic::call_preallocated_arg) {
      unsigned Index = static_cast<unsigned>(
          cast<ConstantInt>(Call->getArgOperand(1))->getZExtValue());
      AllocaInst *&Slot = Slots[Index];
      if (!Slot) {
        Type *T = Call->getFnAttr(Attribute::Preallocated).getValueAsType();
        Slot = Entry.CreateAlloca(T, nullptr, "argument");
        Slot->setAlignment(
            std::max(Alignment.lookup(Index), DL.getABITypeAlign(T)));
      }
      Call->replaceAllUsesWith(Slot);
    } else if (Call->getIntrinsicID() !=
               Intrinsic::call_preallocated_teardown) {
      auto *New = CallBase::removeOperandBundle(
          Call, LLVMContext::OB_preallocated, Call->getIterator());
      New->takeName(Call);
      Call->replaceAllUsesWith(New);
    }
    Call->eraseFromParent();
  }
  Setup.eraseFromParent();
}

void copyByValue(Module &M) {
  for (Function &F : M) {
    for (Instruction &I : make_early_inc_range(instructions(F))) {
      auto *Call = dyn_cast<CallInst>(&I);
      if (!Call)
        continue;
      for (unsigned N = 0; N < Call->arg_size(); ++N) {
        Type *T = Call->getParamByValType(N);
        // The variadic area must copy these values inline according to the
        // target ABI, so retain their byval type and alignment until then.
        if (!T || N >= Call->getFunctionType()->getNumParams())
          continue;
        IRBuilder<> Entry(&*F.getEntryBlock().getFirstInsertionPt()), B(Call);
        auto *Storage = Entry.CreateAlloca(T);
        Align Alignment = Call->getParamAlign(N).value_or(
            M.getDataLayout().getABITypeAlign(T));
        Storage->setAlignment(Alignment);
        B.CreateMemCpy(Storage, Alignment, Call->getArgOperand(N), Alignment,
                       M.getDataLayout().getTypeAllocSize(T).getFixedValue());
        Call->setArgOperand(N, Storage);
        Call->removeParamAttr(N, Attribute::ByVal);
      }
    }
  }
  for (Function &F : M)
    for (Argument &Arg : F.args())
      if (Arg.hasByValAttr())
        F.removeParamAttr(Arg.getArgNo(), Attribute::ByVal);
}

} // namespace

void adapx::preparePreallocatedArguments(Module &M) {
  SmallVector<IntrinsicInst *> Setups;
  for (Function &F : M)
    for (Instruction &I : instructions(F))
      if (auto *Call = dyn_cast<IntrinsicInst>(&I);
          Call && Call->getIntrinsicID() == Intrinsic::call_preallocated_setup)
        Setups.push_back(Call);
  for (auto *Setup : Setups)
    prepareArea(*Setup);
}

void adapx::prepareMemoryArguments(Module &M) {
  copyByValue(M);
  for (Function &F : M) {
    for (Instruction &I : instructions(F)) {
      if (auto *A = dyn_cast<AllocaInst>(&I))
        A->setUsedWithInAlloca(false);
      auto *Call = dyn_cast<CallInst>(&I);
      if (!Call)
        continue;
      for (unsigned N = 0; N < Call->arg_size(); ++N) {
        if (Call->paramHasAttr(N, Attribute::InAlloca)) {
          auto *A =
              dyn_cast<AllocaInst>(getUnderlyingObject(Call->getArgOperand(N)));
          if (A && !A->isStaticAlloca() && !Call->isMustTailCall()) {
            auto *Mark = IRBuilder<>(A).CreateStackSave();
            IRBuilder<>(Call->getNextNode()).CreateStackRestore(Mark);
          }
          Call->removeParamAttr(N, Attribute::InAlloca);
        }
        Call->removeParamAttr(N, Attribute::Preallocated);
      }
    }
    for (Argument &Arg : F.args()) {
      F.removeParamAttr(Arg.getArgNo(), Attribute::InAlloca);
      F.removeParamAttr(Arg.getArgNo(), Attribute::Preallocated);
    }
  }
}
