// SPDX-License-Identifier: Apache-2.0

#include "GDPEmitter.h"
#include "Legalization.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"

using namespace llvm;

void adapx::legalizeStack(Module &M) {
  SmallVector<Instruction *> Work;
  Align StackAlign(4);
  for (Function &F : M)
    for (Instruction &I : instructions(F)) {
      if (auto *A = dyn_cast<AllocaInst>(&I)) {
        StackAlign = std::max(A->getAlign(), StackAlign);
        if (!A->isStaticAlloca())
          Work.push_back(A);
      } else if (auto *Call = dyn_cast<IntrinsicInst>(&I)) {
        if (Call->getIntrinsicID() == Intrinsic::stacksave ||
            Call->getIntrinsicID() == Intrinsic::stackrestore)
          Work.push_back(Call);
      }
    }
  if (Work.empty())
    return;
  LLVMContext &C = M.getContext();
  Type *Word = Type::getInt32Ty(C);
  auto Limit = M.getOrInsertFunction("__adapx.heap.limit", Word);
  auto Get = M.getOrInsertFunction("__adapx.stack.get", Word);
  auto Set =
      M.getOrInsertFunction("__adapx.stack.set", Type::getVoidTy(C), Word);
  for (Instruction *I : Work) {
    IRBuilder<> B(I);
    if (auto *A = dyn_cast<AllocaInst>(I)) {
      const TypeSize Size =
          M.getDataLayout().getTypeAllocSize(A->getAllocatedType());
      if (Size.isScalable())
        continue;
      Value *Count = A->getArraySize();
      const uint64_t Alignment = StackAlign.value();
      Value *Base = B.CreateAnd(
          B.CreateAdd(B.CreateCall(Get),
                      B.getInt32(static_cast<unsigned>(Alignment - 1))),
          0U - static_cast<unsigned>(Alignment));
      Value *LimitValue = B.CreateCall(Limit);
      Value *Ceiling = B.getInt32(GDPEmitter::DataBytes - 1);
      Value *EndLimit =
          B.CreateAnd(B.CreateSelect(B.CreateICmpULT(LimitValue, Ceiling),
                                     LimitValue, Ceiling),
                      0U - static_cast<unsigned>(Alignment));
      Value *Room = B.CreateSub(EndLimit, Base);
      Value *TooLarge = B.getFalse();
      if (Alignment > GDPEmitter::DataBytes ||
          Size.getFixedValue() > GDPEmitter::DataBytes) {
        TooLarge = B.getTrue();
      } else if (Size.getFixedValue()) {
        Value *Max = B.CreateUDiv(
            Room, B.getInt32(static_cast<unsigned>(Size.getFixedValue())));
        if (Count->getType()->getIntegerBitWidth() < 32)
          Count = B.CreateZExt(Count, Word);
        TooLarge =
            B.CreateICmpUGT(Count, B.CreateZExtOrTrunc(Max, Count->getType()));
      }
      TooLarge = B.CreateOr(TooLarge, B.CreateICmpUGT(Base, EndLimit));
      Instruction *Abort = SplitBlockAndInsertIfThen(TooLarge, A, true);
      IRBuilder<>(Abort).CreateIntrinsic(B.getVoidTy(), Intrinsic::trap, {});
      B.SetInsertPoint(A);
      Value *Bytes =
          B.CreateMul(B.CreateZExtOrTrunc(Count, Word),
                      B.getInt32(static_cast<unsigned>(Size.getFixedValue())));
      Value *End = B.CreateAdd(Base, Bytes);
      Value *Aligned = B.CreateAnd(
          B.CreateAdd(End, B.getInt32(static_cast<unsigned>(Alignment - 1))),
          0U - static_cast<unsigned>(Alignment));
      B.CreateCall(Set, {Aligned});
      I->replaceAllUsesWith(B.CreateIntToPtr(Base, A->getType()));
    } else if (auto *Call = cast<IntrinsicInst>(I);
               Call->getIntrinsicID() == Intrinsic::stacksave) {
      I->replaceAllUsesWith(B.CreateIntToPtr(B.CreateCall(Get), I->getType()));
    } else {
      B.CreateCall(Set, {B.CreatePtrToInt(Call->getArgOperand(0), Word)});
    }
    I->eraseFromParent();
  }
}

void adapx::lowerHeapAllocas(Module &M) {
  const DataLayout &DL = M.getDataLayout();
  IRBuilder<> B(M.getContext());
  Type *Word = B.getInt32Ty(), *Ptr = B.getPtrTy();
  for (Function &F : M) {
    if (F.isDeclaration())
      continue;
    SmallVector<AllocaInst *> Allocas;
    SmallVector<Instruction *> Restore;
    SmallVector<IntrinsicInst *> Saves;
    bool NeedsHeap = false;
    for (Instruction &I : instructions(F)) {
      if (auto *A = dyn_cast<AllocaInst>(&I)) {
        auto Size = A->getAllocationSize(DL);
        if (!Size || Size->isScalable() || Size->getFixedValue() > 32 * 1024)
          NeedsHeap = true;
        if (!A->isStaticAlloca() || !Size || Size->isScalable() ||
            Size->getFixedValue() > 32 * 1024)
          Allocas.push_back(A);
      } else if (isa<ReturnInst>(I))
        Restore.push_back(&I);
      else if (auto *Call = dyn_cast<IntrinsicInst>(&I)) {
        if (Call->getIntrinsicID() == Intrinsic::stackrestore)
          Restore.push_back(Call);
        else if (Call->getIntrinsicID() == Intrinsic::stacksave)
          Saves.push_back(Call);
      }
    }
    if (!NeedsHeap)
      continue;
    auto Mark = M.getOrInsertFunction("__adapx_frame_mark", Ptr);
    auto Allocate =
        M.getOrInsertFunction("__adapx_frame_alloc", Ptr, Word, Word, Word);
    auto Release =
        M.getOrInsertFunction("__adapx_frame_release", B.getVoidTy(), Ptr);
    B.SetInsertPoint(&*F.getEntryBlock().getFirstInsertionPt());
    Value *Frame = B.CreateCall(Mark);
    for (auto *A : Allocas) {
      TypeSize Stride = DL.getTypeAllocSize(A->getAllocatedType());
      if (Stride.isScalable())
        continue;
      B.SetInsertPoint(A);
      Value *Count = A->getArraySize();
      if (Count->getType()->getIntegerBitWidth() > 32) {
        Value *Limit = ConstantInt::get(Count->getType(), UINT32_MAX);
        Count = B.CreateSelect(B.CreateICmpUGT(Count, Limit), Limit, Count);
      }
      unsigned Element = static_cast<unsigned>(
          std::min<uint64_t>(Stride.getFixedValue(), UINT32_MAX));
      unsigned Alignment = static_cast<unsigned>(
          std::min<uint64_t>(A->getAlign().value(), 1U << 30));
      Value *Data =
          B.CreateCall(Allocate, {B.CreateZExtOrTrunc(Count, Word),
                                  B.getInt32(Element), B.getInt32(Alignment)});
      A->replaceAllUsesWith(B.CreatePointerCast(Data, A->getType()));
      A->eraseFromParent();
    }
    for (auto *Save : Saves) {
      B.SetInsertPoint(Save);
      Save->replaceAllUsesWith(B.CreateCall(Mark));
      Save->eraseFromParent();
    }
    for (auto *Point : Restore) {
      B.SetInsertPoint(Point);
      if (auto *Call = dyn_cast<IntrinsicInst>(Point)) {
        B.CreateCall(Release, {Call->getArgOperand(0)});
        Call->eraseFromParent();
      } else
        B.CreateCall(Release, {Frame});
    }
  }
}
