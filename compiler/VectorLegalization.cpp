// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"

using namespace llvm;

namespace {
Value *scalarBits(IRBuilder<> &B, Value *V, IntegerType *Ty) {
  if (V->getType()->isPointerTy())
    return B.CreatePtrToInt(V, Ty);
  return B.CreateBitCast(V, Ty);
}

Value *pack(IRBuilder<> &B, Value *V, const DataLayout &DL) {
  auto *VT = dyn_cast<FixedVectorType>(V->getType());
  const unsigned Bits =
      static_cast<unsigned>(DL.getTypeSizeInBits(V->getType()).getFixedValue());
  IntegerType *Word = B.getIntNTy(Bits);
  if (!VT)
    return scalarBits(B, V, Word);
  const unsigned LaneBits = Bits / VT->getNumElements();
  Value *Out = ConstantInt::get(Word, 0);
  for (unsigned I = 0; I < VT->getNumElements(); ++I) {
    Value *Lane = B.CreateExtractElement(V, I);
    Lane =
        B.CreateZExtOrTrunc(scalarBits(B, Lane, B.getIntNTy(LaneBits)), Word);
    Out = B.CreateOr(
        Out, B.CreateShl(Lane,
                         (DL.isBigEndian() ? VT->getNumElements() - I - 1 : I) *
                             LaneBits));
  }
  return Out;
}

Value *unpack(IRBuilder<> &B, Value *V, Type *Ty, const DataLayout &DL) {
  auto *VT = dyn_cast<FixedVectorType>(Ty);
  if (!VT)
    return Ty->isPointerTy() ? B.CreateIntToPtr(V, Ty) : B.CreateBitCast(V, Ty);
  const unsigned LaneBits =
      V->getType()->getIntegerBitWidth() / VT->getNumElements();
  Type *Element = VT->getElementType();
  Value *Out = PoisonValue::get(Ty);
  for (unsigned I = 0; I < VT->getNumElements(); ++I) {
    Value *Lane = B.CreateTruncOrBitCast(
        B.CreateLShr(V, (DL.isBigEndian() ? VT->getNumElements() - I - 1 : I) *
                            LaneBits),
        B.getIntNTy(LaneBits));
    Lane = Element->isPointerTy() ? B.CreateIntToPtr(Lane, Element)
                                  : B.CreateBitCast(Lane, Element);
    Out = B.CreateInsertElement(Out, Lane, I);
  }
  return Out;
}

Value *reduce(IRBuilder<> &B, IntrinsicInst *Call) {
  Value *V = Call->getArgOperand(Call->arg_size() - 1);
  auto *Ty = dyn_cast<FixedVectorType>(V->getType());
  if (!Ty)
    return nullptr;
  Value *Acc = Call->arg_size() == 2 ? Call->getArgOperand(0) : nullptr;
  for (unsigned I = 0; I < Ty->getNumElements(); ++I) {
    Value *Lane = B.CreateExtractElement(V, I);
    if (!Acc) {
      Acc = Lane;
      continue;
    }
    switch (Call->getIntrinsicID()) {
    case Intrinsic::vector_reduce_add:
      Acc = B.CreateAdd(Acc, Lane);
      break;
    case Intrinsic::vector_reduce_mul:
      Acc = B.CreateMul(Acc, Lane);
      break;
    case Intrinsic::vector_reduce_and:
      Acc = B.CreateAnd(Acc, Lane);
      break;
    case Intrinsic::vector_reduce_or:
      Acc = B.CreateOr(Acc, Lane);
      break;
    case Intrinsic::vector_reduce_xor:
      Acc = B.CreateXor(Acc, Lane);
      break;
    case Intrinsic::vector_reduce_fadd:
      Acc = B.CreateFAdd(Acc, Lane);
      break;
    case Intrinsic::vector_reduce_fmul:
      Acc = B.CreateFMul(Acc, Lane);
      break;
    case Intrinsic::vector_reduce_smax:
      Acc = B.CreateSelect(B.CreateICmpSGT(Acc, Lane), Acc, Lane);
      break;
    case Intrinsic::vector_reduce_smin:
      Acc = B.CreateSelect(B.CreateICmpSLT(Acc, Lane), Acc, Lane);
      break;
    case Intrinsic::vector_reduce_umax:
      Acc = B.CreateSelect(B.CreateICmpUGT(Acc, Lane), Acc, Lane);
      break;
    case Intrinsic::vector_reduce_umin:
      Acc = B.CreateSelect(B.CreateICmpULT(Acc, Lane), Acc, Lane);
      break;
    default:
      return nullptr;
    }
  }
  return Acc;
}
} // namespace

void adapx::legalizeVectors(Function &F) {
  const DataLayout &DL = F.getDataLayout();
  for (Instruction &I : make_early_inc_range(instructions(F))) {
    IRBuilder<> B(&I);
    Value *Result = nullptr;
    if (auto *Cast = dyn_cast<BitCastInst>(&I)) {
      Type *From = Cast->getSrcTy(), *To = Cast->getDestTy();
      if ((isa<FixedVectorType>(From) || isa<FixedVectorType>(To)) &&
          !(isa<ScalableVectorType>(From) || isa<ScalableVectorType>(To)))
        Result = unpack(B, pack(B, Cast->getOperand(0), DL), To, DL);
    } else if (auto *Call = dyn_cast<IntrinsicInst>(&I);
               Call && Call->getCalledFunction()->getName().starts_with(
                           "llvm.vector.reduce.")) {
      Result = reduce(B, Call);
    } else {
      auto *L = dyn_cast<LoadInst>(&I);
      auto *S = dyn_cast<StoreInst>(&I);
      if (!L && !S)
        continue;
      Type *T = L ? L->getType() : S->getValueOperand()->getType();
      auto *VT = dyn_cast<FixedVectorType>(T);
      if (!VT)
        continue;
      unsigned Bits =
          static_cast<unsigned>(DL.getTypeSizeInBits(T).getFixedValue());
      if ((Bits / VT->getNumElements()) % 8 == 0 &&
          !(L ? L->isVolatile() : S->isVolatile()))
        continue;
      if (L) {
        Value *N =
            B.CreateAlignedLoad(B.getIntNTy(Bits), L->getPointerOperand(),
                                L->getAlign(), L->isVolatile());
        Result = unpack(B, N, T, DL);
      } else {
        B.CreateAlignedStore(pack(B, S->getValueOperand(), DL),
                             S->getPointerOperand(), S->getAlign(),
                             S->isVolatile());
        S->eraseFromParent();
        continue;
      }
    }
    if (Result) {
      I.replaceAllUsesWith(Result);
      I.eraseFromParent();
    }
  }
}
