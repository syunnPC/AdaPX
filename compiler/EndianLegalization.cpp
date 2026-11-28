// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"

using namespace llvm;

namespace {
Value *reverseBytes(IRBuilder<> &B, Value *V) {
  const unsigned Bytes = V->getType()->getIntegerBitWidth() / 8;
  if (Bytes <= 1)
    return V;
  Value *Result = ConstantInt::get(V->getType(), 0);
  for (unsigned Offset = 0; Offset < Bytes; Offset += 4) {
    unsigned Count = std::min(4U, Bytes - Offset);
    Value *Word =
        B.CreateZExtOrTrunc(B.CreateLShr(V, Offset * 8), B.getInt32Ty());
    Word = B.CreateOr(B.CreateShl(B.CreateAnd(Word, 0x00ff00ff), 8),
                      B.CreateAnd(B.CreateLShr(Word, 8), 0x00ff00ff));
    Word = B.CreateOr(B.CreateShl(Word, 16), B.CreateLShr(Word, 16));
    if (Count < 4)
      Word = B.CreateLShr(Word, (4 - Count) * 8);
    Value *Placed = B.CreateShl(B.CreateZExtOrTrunc(Word, V->getType()),
                                (Bytes - Offset - Count) * 8);
    Result = B.CreateOr(Result, Placed);
  }
  return Result;
}
} // namespace

Error adapx::legalizeByteOrder(Module &M) {
  const DataLayout &DL = M.getDataLayout();
  if (DL.isLittleEndian())
    return Error::success();
  for (Function &F : M)
    for (Instruction &I : make_early_inc_range(instructions(F))) {
      auto *Store = dyn_cast<StoreInst>(&I);
      auto *Load = dyn_cast<LoadInst>(&I);
      if (!Store && !Load)
        continue;
      Value *Ptr =
          Store ? Store->getPointerOperand() : Load->getPointerOperand();
      if (const auto *Heap = dyn_cast<GlobalVariable>(getUnderlyingObject(Ptr));
          Heap && (Heap->getName() == "__adapx_heap_floor" ||
                   Heap->getName() == "__adapx_far_heap_end"))
        continue;
      Type *Ty = Store ? Store->getValueOperand()->getType() : Load->getType();
      TypeSize Size = DL.getTypeStoreSize(Ty);
      if (Size.isScalable())
        return createStringError(
            "a big-endian access requires a concrete vector length");
      if (Size <= 1)
        continue;
      IRBuilder<> B(&I);
      auto *Bits = B.getIntNTy(
          static_cast<unsigned>(DL.getTypeSizeInBits(Ty).getFixedValue()));
      auto *Storage =
          B.getIntNTy(static_cast<unsigned>(Size.getFixedValue() * 8));
      if (Store) {
        Value *V = Store->getValueOperand();
        V = Ty->isPointerTy() ? B.CreatePtrToInt(V, Bits)
                              : B.CreateBitCast(V, Bits);
        V = reverseBytes(B, B.CreateZExtOrTrunc(V, Storage));
        B.CreateAlignedStore(V, Ptr, Store->getAlign(), Store->isVolatile());
      } else {
        Value *V = B.CreateAlignedLoad(Storage, Ptr, Load->getAlign(),
                                       Load->isVolatile());
        V = B.CreateTruncOrBitCast(reverseBytes(B, V), Bits);
        V = Ty->isPointerTy() ? B.CreateIntToPtr(V, Ty)
                              : B.CreateBitCast(V, Ty);
        I.replaceAllUsesWith(V);
      }
      I.eraseFromParent();
    }
  return Error::success();
}
