// SPDX-License-Identifier: Apache-2.0

#include "AtomicLegalization.h"
#include "BankLegalization.h"
#include "FloatOperations.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"

using namespace llvm;

namespace {
using RMW = AtomicRMWInst;

bool nativeRMW(const RMW &I, const DataLayout &DL) {
  if (DL.isBigEndian() || adapx::bankedSize(*I.getModule()))
    return false;
  auto Size = DL.getTypeStoreSize(I.getType()).getFixedValue();
  if (Size != 2 && Size != 4)
    return false;
  switch (I.getOperation()) {
  case RMW::Xchg:
  case RMW::Add:
  case RMW::Sub:
    return !I.getType()->isIntegerTy() ||
           I.getType()->isIntegerTy(static_cast<unsigned>(Size * 8));
  case RMW::And:
  case RMW::Or:
    if (const auto *Mask = dyn_cast<ConstantInt>(I.getValOperand())) {
      APInt Value = Mask->getValue();
      if (Value.getBitWidth() != Size * 8)
        return false;
      if (I.getOperation() == RMW::And)
        Value.flipAllBits();
      return Value.isZero() || Value.isShiftedMask();
    }
    return false;
  default:
    return false;
  }
}

Value *calculate(IRBuilder<> &B, RMW::BinOp Op, Value *Old, Value *Arg) {
  switch (Op) {
  case RMW::Xchg:
    return Arg;
  case RMW::Add:
    return B.CreateAdd(Old, Arg);
  case RMW::Sub:
    return B.CreateSub(Old, Arg);
  case RMW::And:
    return B.CreateAnd(Old, Arg);
  case RMW::Nand:
    return B.CreateNot(B.CreateAnd(Old, Arg));
  case RMW::Or:
    return B.CreateOr(Old, Arg);
  case RMW::Xor:
    return B.CreateXor(Old, Arg);
  case RMW::Max:
    return B.CreateSelect(B.CreateICmpSGT(Old, Arg), Old, Arg);
  case RMW::Min:
    return B.CreateSelect(B.CreateICmpSLT(Old, Arg), Old, Arg);
  case RMW::UMax:
    return B.CreateSelect(B.CreateICmpUGT(Old, Arg), Old, Arg);
  case RMW::UMin:
    return B.CreateSelect(B.CreateICmpULT(Old, Arg), Old, Arg);
  case RMW::FAdd:
    return B.CreateFAdd(Old, Arg);
  case RMW::FSub:
    return B.CreateFSub(Old, Arg);
  case RMW::FMax:
  case RMW::FMin:
  case RMW::FMaximum:
  case RMW::FMinimum:
    return adapx::buildFloatMinMax(B, Old, Arg,
                                   Op == RMW::FMax || Op == RMW::FMaximum,
                                   Op == RMW::FMaximum || Op == RMW::FMinimum);
  case RMW::UIncWrap: {
    auto *Ty = cast<IntegerType>(Old->getType());
    return B.CreateSelect(B.CreateICmpUGE(Old, Arg), ConstantInt::get(Ty, 0),
                          B.CreateAdd(Old, ConstantInt::get(Ty, 1)));
  }
  case RMW::UDecWrap: {
    auto *Ty = cast<IntegerType>(Old->getType());
    Value *Reset = B.CreateOr(B.CreateIsNull(Old), B.CreateICmpUGT(Old, Arg));
    return B.CreateSelect(Reset, Arg,
                          B.CreateSub(Old, ConstantInt::get(Ty, 1)));
  }
  case RMW::USubCond:
    return B.CreateSelect(B.CreateICmpUGE(Old, Arg), B.CreateSub(Old, Arg),
                          Old);
  case RMW::USubSat:
    return B.CreateSelect(B.CreateICmpUGE(Old, Arg), B.CreateSub(Old, Arg),
                          ConstantInt::get(Old->getType(), 0));
  default:
    llvm_unreachable("invalid atomic RMW operation");
  }
}

void lowerCompareExchange(AtomicCmpXchgInst &I, FunctionCallee Lock,
                          FunctionCallee Unlock) {
  IRBuilder<> B(&I);
  Type *Ty = I.getCompareOperand()->getType();
  Value *Ptr = I.getPointerOperand();
  B.CreateCall(Lock);
  Value *Old = B.CreateAlignedLoad(Ty, Ptr, I.getAlign(), I.isVolatile());
  Value *Success = B.CreateICmpEQ(Old, I.getCompareOperand());

  BasicBlock *Entry = I.getParent();
  BasicBlock *Join = Entry->splitBasicBlock(I.getIterator(), "atomic.done");
  BasicBlock *Update =
      BasicBlock::Create(I.getContext(), "atomic.write", I.getFunction(), Join);
  Entry->getTerminator()->eraseFromParent();
  IRBuilder<>(Entry).CreateCondBr(Success, Update, Join);
  B.SetInsertPoint(Update);
  B.CreateAlignedStore(I.getNewValOperand(), Ptr, I.getAlign(), I.isVolatile());
  B.CreateBr(Join);

  B.SetInsertPoint(&I);
  B.CreateCall(Unlock);
  Value *Result = B.CreateInsertValue(PoisonValue::get(I.getType()), Old, 0);
  Result = B.CreateInsertValue(Result, Success, 1);
  I.replaceAllUsesWith(Result);
  I.eraseFromParent();
}

void wrapAtomic(Instruction &I, FunctionCallee Lock, FunctionCallee Unlock,
                const DataLayout &DL) {
  if (auto *Cmp = dyn_cast<AtomicCmpXchgInst>(&I)) {
    lowerCompareExchange(*Cmp, Lock, Unlock);
    return;
  }

  IRBuilder<> B(&I);
  B.CreateCall(Lock);
  if (auto *Update = dyn_cast<RMW>(&I)) {
    if (!nativeRMW(*Update, DL)) {
      Value *Ptr = Update->getPointerOperand();
      Value *Old = B.CreateAlignedLoad(
          Update->getType(), Ptr, Update->getAlign(), Update->isVolatile());
      Value *Value =
          calculate(B, Update->getOperation(), Old, Update->getValOperand());
      B.CreateAlignedStore(Value, Ptr, Update->getAlign(),
                           Update->isVolatile());
      B.CreateCall(Unlock);
      Update->replaceAllUsesWith(Old);
      Update->eraseFromParent();
      return;
    }
  } else if (auto *Load = dyn_cast<LoadInst>(&I)) {
    Load->setOrdering(AtomicOrdering::NotAtomic);
  } else if (auto *Store = dyn_cast<StoreInst>(&I)) {
    Store->setOrdering(AtomicOrdering::NotAtomic);
  }
  B.SetInsertPoint(I.getParent(), std::next(I.getIterator()));
  B.CreateCall(Unlock);
  if (isa<FenceInst>(I))
    I.eraseFromParent();
}
} // namespace

Error adapx::legalizeAtomics(Module &M) {
  SmallVector<Instruction *> Atomics;
  for (Function &F : M)
    for (Instruction &I : instructions(F))
      if (I.isAtomic())
        Atomics.push_back(&I);
  if (M.getNamedValue(AcquireAtomicLock) || M.getNamedValue(ReleaseAtomicLock))
    return createStringError("reserved GDP atomic lock symbol in LLVM input");
  if (Atomics.empty())
    return Error::success();
  auto *Signature = FunctionType::get(Type::getVoidTy(M.getContext()), false);
  auto Lock = M.getOrInsertFunction(AcquireAtomicLock, Signature);
  auto Unlock = M.getOrInsertFunction(ReleaseAtomicLock, Signature);
  for (Instruction *I : Atomics)
    wrapAtomic(*I, Lock, Unlock, M.getDataLayout());
  return Error::success();
}
