// SPDX-License-Identifier: Apache-2.0

#include "ExtendedFloatLegalization.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"
#include <optional>

using namespace llvm;

namespace {
constexpr unsigned ExtendedBias = 16383;
constexpr unsigned ExtendedInfinity = 32767;
constexpr uint64_t ExtendedInteger = uint64_t{1} << 63;
constexpr uint64_t ExtendedQuiet = uint64_t{1} << 62;

struct Format {
  unsigned Bits;
  unsigned Fraction;
  unsigned Bias;
  unsigned Infinity;
};

std::optional<Format> format(const Type *Ty) {
  if (Ty->isHalfTy())
    return Format{16, 10, 15, 31};
  if (Ty->isBFloatTy())
    return Format{16, 7, 127, 255};
  if (Ty->isFloatTy())
    return Format{32, 23, 127, 255};
  if (Ty->isDoubleTy())
    return Format{64, 52, 1023, 2047};
  return std::nullopt;
}

Value *leadingZeros(IRBuilder<> &B, Value *Bits) {
  return B.CreateIntrinsic(Intrinsic::ctlz, {Bits->getType()},
                           {Bits, B.getFalse()});
}

Value *packExtended(IRBuilder<> &B, Value *Sig, Value *Exp, Value *Negative) {
  Value *Sign = B.CreateSelect(Negative, B.getInt16(0x8000), B.getInt16(0));
  Value *Head = B.CreateOr(B.CreateTrunc(Exp, B.getInt16Ty()), Sign);
  Type *RawTy = B.getIntNTy(80);
  Value *Raw = B.CreateOr(B.CreateShl(B.CreateZExt(Head, RawTy), 64),
                          B.CreateZExt(Sig, RawTy));
  return B.CreateBitCast(Raw, Type::getX86_FP80Ty(B.getContext()));
}

struct Extended {
  Value *Sig;
  Value *Exp;
  Value *Negative;
};

Extended unpackExtended(IRBuilder<> &B, Value *V) {
  Value *Raw = B.CreateBitCast(V, B.getIntNTy(80));
  Value *Sig = B.CreateTrunc(Raw, B.getInt64Ty());
  Value *Head = B.CreateTrunc(B.CreateLShr(Raw, 64), B.getInt32Ty());
  Value *Exp = B.CreateAnd(Head, B.getInt32(0x7fff));
  Value *Sign = B.CreateIsNotNull(B.CreateAnd(Head, B.getInt32(0x8000)));
  return {Sig, Exp, Sign};
}

Value *extendReal(IRBuilder<> &B, Value *V, Format F) {
  Value *Bits = B.CreateBitCast(V, B.getIntNTy(F.Bits));
  Value *Raw = B.CreateZExtOrTrunc(Bits, B.getInt64Ty());
  const uint64_t Hidden = uint64_t{1} << F.Fraction;
  const unsigned Delta = ExtendedBias - F.Bias;
  Value *Sign = B.CreateIsNeg(Bits);
  Value *Fraction = B.CreateAnd(Raw, Hidden - 1);
  Value *Exp =
      B.CreateAnd(B.CreateTrunc(B.CreateLShr(Raw, F.Fraction), B.getInt32Ty()),
                  B.getInt32(F.Infinity));
  Value *ZeroExp = B.CreateIsNull(Exp);
  Value *ZeroFraction = B.CreateIsNull(Fraction);
  Value *Ordinary = B.CreateShl(B.CreateOr(Fraction, Hidden), 63 - F.Fraction);
  Value *Leading = leadingZeros(B, Fraction);
  Value *Tiny = B.CreateSelect(ZeroFraction, B.getInt64(0),
                               B.CreateShl(Fraction, Leading));
  Value *TinyExp =
      B.CreateSelect(ZeroFraction, B.getInt32(0),
                     B.CreateSub(B.getInt32(64 + Delta - F.Fraction),
                                 B.CreateTrunc(Leading, B.getInt32Ty())));
  Value *Special = B.CreateICmpEQ(Exp, B.getInt32(F.Infinity));
  Value *NaN = B.CreateAnd(Special, B.CreateNot(ZeroFraction));
  Value *Sig = B.CreateSelect(ZeroExp, Tiny, Ordinary);
  Sig = B.CreateSelect(NaN, B.CreateOr(Sig, ExtendedQuiet), Sig);
  Value *AdjustedExp = B.CreateSelect(
      Special, B.getInt32(ExtendedInfinity),
      B.CreateSelect(ZeroExp, TinyExp, B.CreateAdd(Exp, B.getInt32(Delta))));
  return packExtended(B, Sig, AdjustedExp, Sign);
}

Value *narrowReal(IRBuilder<> &B, Value *V, Type *To, Format F) {
  Extended X = unpackExtended(B, V);
  Value *TargetExp = B.CreateSub(X.Exp, B.getInt32(ExtendedBias - F.Bias));
  Value *Tiny = B.CreateICmpSLT(TargetExp, B.getInt32(1));
  Value *Extra = B.CreateSelect(Tiny, B.CreateSub(B.getInt32(1), TargetExp),
                                B.getInt32(0));
  Value *Shift = B.CreateAdd(B.getInt32(63 - F.Fraction), Extra);
  Value *ZeroDigits = B.CreateICmpUGE(Shift, B.getInt32(64));
  Value *ShiftBeyond = B.CreateICmpUGT(Shift, B.getInt32(64));
  Value *SafeShift = B.CreateSelect(ZeroDigits, B.getInt32(63), Shift);
  Value *Quotient = B.CreateSelect(
      ZeroDigits, B.getInt64(0),
      B.CreateLShr(X.Sig, B.CreateZExt(SafeShift, B.getInt64Ty())));
  Value *HalfShift = B.CreateSelect(ZeroDigits, B.getInt32(63),
                                    B.CreateSub(SafeShift, B.getInt32(1)));
  Value *Half =
      B.CreateShl(B.getInt64(1), B.CreateZExt(HalfShift, B.getInt64Ty()));
  Value *Tail =
      B.CreateAnd(X.Sig, B.CreateSub(B.CreateShl(Half, 1), B.getInt64(1)));
  Value *Above = B.CreateICmpUGT(Tail, Half);
  Value *Tie = B.CreateAnd(B.CreateICmpEQ(Tail, Half),
                           B.CreateIsNotNull(B.CreateAnd(Quotient, 1)));
  Value *Round = B.CreateZExt(B.CreateOr(Above, Tie), B.getInt64Ty());
  Value *Rounded =
      B.CreateSelect(ShiftBeyond, B.getInt64(0), B.CreateAdd(Quotient, Round));
  Value *Base = B.CreateSelect(Tiny, B.getInt32(0),
                               B.CreateSub(TargetExp, B.getInt32(1)));
  Value *Packed = B.CreateAdd(
      B.CreateShl(B.CreateZExt(Base, B.getInt64Ty()), F.Fraction), Rounded);
  const uint64_t Infinity = static_cast<uint64_t>(F.Infinity) << F.Fraction;
  Value *Overflow = B.CreateICmpSGE(TargetExp, B.getInt32(F.Infinity));
  Value *IsNaN =
      B.CreateAnd(B.CreateICmpEQ(X.Exp, B.getInt32(ExtendedInfinity)),
                  B.CreateIsNotNull(B.CreateAnd(X.Sig, ExtendedInteger - 1)));
  Value *Special = B.CreateSelect(
      IsNaN, B.getInt64(Infinity | (uint64_t{1} << (F.Fraction - 1))),
      B.getInt64(Infinity));
  Value *Magnitude = B.CreateSelect(Overflow, Special, Packed);
  Value *SignMask = B.getInt64(uint64_t{1} << (F.Bits - 1));
  Value *Sign = B.CreateSelect(X.Negative, SignMask, B.getInt64(0));
  return B.CreateBitCast(
      B.CreateZExtOrTrunc(B.CreateOr(Magnitude, Sign), B.getIntNTy(F.Bits)),
      To);
}

Value *integerToExtended(IRBuilder<> &B, Value *V, bool Signed) {
  Value *Raw = Signed ? B.CreateSExtOrTrunc(V, B.getInt64Ty())
                      : B.CreateZExtOrTrunc(V, B.getInt64Ty());
  Value *Sign = Signed ? B.CreateIsNeg(Raw) : B.getFalse();
  Value *Magnitude = B.CreateSelect(Sign, B.CreateNeg(Raw), Raw);
  Value *Leading = leadingZeros(B, Magnitude);
  Value *Zero = B.CreateIsNull(Magnitude);
  Value *Sig =
      B.CreateSelect(Zero, B.getInt64(0), B.CreateShl(Magnitude, Leading));
  Value *Exp =
      B.CreateSelect(Zero, B.getInt32(0),
                     B.CreateSub(B.getInt32(ExtendedBias + 63),
                                 B.CreateTrunc(Leading, B.getInt32Ty())));
  return packExtended(B, Sig, Exp, Sign);
}

Value *extendedToInteger(IRBuilder<> &B, Value *V, Type *To, bool Signed) {
  Extended X = unpackExtended(B, V);
  Value *Exp = B.CreateSub(X.Exp, B.getInt32(ExtendedBias));
  Value *Valid = B.CreateICmpULT(Exp, B.getInt32(64));
  Value *Shift = B.CreateZExt(B.CreateSub(B.getInt32(63), Exp), B.getInt64Ty());
  Value *Magnitude =
      B.CreateSelect(Valid, B.CreateLShr(X.Sig, Shift), B.getInt64(0));
  Value *SignedValue = B.CreateSelect(
      X.Negative, Signed ? B.CreateNeg(Magnitude) : B.getInt64(0), Magnitude);
  return B.CreateZExtOrTrunc(SignedValue, To);
}

Value *isNaN(IRBuilder<> &B, Extended V) {
  Value *Special = B.CreateICmpEQ(V.Exp, B.getInt32(ExtendedInfinity));
  Value *NotInfinity = B.CreateICmpNE(V.Sig, B.getInt64(ExtendedInteger));
  Value *NoInteger = B.CreateIsNull(B.CreateAnd(V.Sig, ExtendedInteger));
  return B.CreateOr(B.CreateAnd(Special, NotInfinity),
                    B.CreateAnd(B.CreateIsNotNull(V.Exp), NoInteger));
}

Value *magnitude(IRBuilder<> &B, Extended V) {
  Value *PseudoDenormal =
      B.CreateAnd(B.CreateIsNull(V.Exp),
                  B.CreateIsNotNull(B.CreateAnd(V.Sig, ExtendedInteger)));
  Value *Exp = B.CreateSelect(PseudoDenormal, B.getInt32(1), V.Exp);
  Type *Wide = B.getIntNTy(80);
  return B.CreateOr(B.CreateShl(B.CreateZExt(Exp, Wide), 64),
                    B.CreateZExt(V.Sig, Wide));
}

Value *compare(FCmpInst &I) {
  IRBuilder<> B(&I);
  auto Pred = I.getPredicate();
  if (Pred == CmpInst::FCMP_FALSE || Pred == CmpInst::FCMP_TRUE)
    return B.getInt1(Pred == CmpInst::FCMP_TRUE);
  Extended A = unpackExtended(B, I.getOperand(0));
  Extended C = unpackExtended(B, I.getOperand(1));
  Value *Unordered = B.CreateOr(isNaN(B, A), isNaN(B, C));
  if (Pred == CmpInst::FCMP_UNO || Pred == CmpInst::FCMP_ORD)
    return Pred == CmpInst::FCMP_UNO ? Unordered : B.CreateNot(Unordered);

  if (Pred == CmpInst::FCMP_OGT || Pred == CmpInst::FCMP_OGE ||
      Pred == CmpInst::FCMP_UGT || Pred == CmpInst::FCMP_UGE) {
    Pred = CmpInst::getSwappedPredicate(Pred);
    std::swap(A, C);
  }
  Value *AAbs = magnitude(B, A);
  Value *CAbs = magnitude(B, C);
  Value *Zeroes = B.CreateIsNull(B.CreateOr(AAbs, CAbs));
  Value *SameSign = B.CreateICmpEQ(A.Negative, C.Negative);
  Value *Equal =
      B.CreateOr(Zeroes, B.CreateAnd(SameSign, B.CreateICmpEQ(AAbs, CAbs)));
  Value *Ordered;
  if (Pred == CmpInst::FCMP_OEQ || Pred == CmpInst::FCMP_UEQ) {
    Ordered = Equal;
  } else if (Pred == CmpInst::FCMP_ONE || Pred == CmpInst::FCMP_UNE) {
    Ordered = B.CreateNot(Equal);
  } else {
    Value *LessOnSign = B.CreateAnd(A.Negative, B.CreateNot(Zeroes));
    Value *LessOnValue = B.CreateSelect(A.Negative, B.CreateICmpUGT(AAbs, CAbs),
                                        B.CreateICmpULT(AAbs, CAbs));
    Value *Less = B.CreateSelect(SameSign, LessOnValue, LessOnSign);
    Ordered = Pred == CmpInst::FCMP_OLE || Pred == CmpInst::FCMP_ULE
                  ? B.CreateOr(Less, Equal)
                  : Less;
  }
  return CmpInst::isUnordered(Pred)
             ? B.CreateOr(Ordered, Unordered)
             : B.CreateAnd(Ordered, B.CreateNot(Unordered));
}

Value *extendedToQuad(IRBuilder<> &B, Value *V) {
  Extended X = unpackExtended(B, V);
  auto *Int = B.getIntNTy(128);
  const APInt SignBit = APInt::getSignMask(128);
  Value *HasInteger = B.CreateIsNotNull(B.CreateAnd(X.Sig, ExtendedInteger));
  Value *PseudoDenormal = B.CreateAnd(B.CreateIsNull(X.Exp), HasInteger);
  Value *Unnormal =
      B.CreateAnd(B.CreateIsNotNull(X.Exp), B.CreateNot(HasInteger));
  Value *Exp = B.CreateSelect(PseudoDenormal, B.getInt32(1), X.Exp);
  Value *Fraction = B.CreateShl(
      B.CreateZExt(B.CreateAnd(X.Sig, ExtendedInteger - 1), Int), 49);
  Value *Magnitude =
      B.CreateOr(B.CreateShl(B.CreateZExt(Exp, Int), 112), Fraction);
  APInt QuietNaN =
      (APInt(128, ExtendedInfinity) << 112) | APInt::getOneBitSet(128, 111);
  Magnitude = B.CreateSelect(Unnormal, B.getInt(QuietNaN), Magnitude);
  Value *Sign =
      B.CreateSelect(X.Negative, B.getInt(SignBit), B.getIntN(128, 0));
  return B.CreateBitCast(B.CreateOr(Magnitude, Sign),
                         Type::getFP128Ty(B.getContext()));
}

Extended unpackQuad(IRBuilder<> &B, Value *V) {
  Value *Raw = B.CreateBitCast(V, B.getIntNTy(128));
  Value *Exp =
      B.CreateAnd(B.CreateTrunc(B.CreateLShr(Raw, 112), B.getInt32Ty()),
                  B.getInt32(ExtendedInfinity));
  Value *Fraction = B.CreateAnd(Raw, APInt::getLowBitsSet(128, 112));
  Value *Hidden = B.CreateSelect(B.CreateIsNull(Exp), B.getIntN(128, 0),
                                 B.getInt(APInt::getOneBitSet(128, 112)));
  return {B.CreateOr(Fraction, Hidden), Exp, B.CreateIsNeg(Raw)};
}

Value *narrowQuad(IRBuilder<> &B, Value *V, Type *To, Format F) {
  Extended X = unpackQuad(B, V);
  Value *SourceExp =
      B.CreateSelect(B.CreateIsNull(X.Exp), B.getInt32(1), X.Exp);
  Value *Exp = B.CreateSub(SourceExp, B.getInt32(ExtendedBias - F.Bias));
  Value *Tiny = B.CreateICmpSLT(Exp, B.getInt32(1));
  Value *Extra =
      B.CreateSelect(Tiny, B.CreateSub(B.getInt32(1), Exp), B.getInt32(0));
  Value *Shift = B.CreateAdd(B.getInt32(112 - F.Fraction), Extra);
  Value *ShiftBelowWidth = B.CreateICmpULT(Shift, B.getInt32(128));
  Value *ShiftAtMostWidth = B.CreateICmpULE(Shift, B.getInt32(128));
  Value *SafeShift = B.CreateSelect(ShiftBelowWidth, Shift, B.getInt32(127));
  auto *I128 = B.getIntNTy(128);
  Value *Quotient = B.CreateSelect(
      ShiftBelowWidth, B.CreateLShr(X.Sig, B.CreateZExt(SafeShift, I128)),
      B.getIntN(128, 0));
  Value *HalfShift = B.CreateSelect(
      ShiftBelowWidth, B.CreateSub(SafeShift, B.getInt32(1)), B.getInt32(127));
  Value *Half = B.CreateShl(B.getIntN(128, 1), B.CreateZExt(HalfShift, I128));
  Value *TailMask = B.CreateSub(B.CreateShl(Half, 1), B.getIntN(128, 1));
  Value *Tail = B.CreateAnd(X.Sig, TailMask);
  Value *Round =
      B.CreateOr(B.CreateICmpUGT(Tail, Half),
                 B.CreateAnd(B.CreateICmpEQ(Tail, Half),
                             B.CreateIsNotNull(B.CreateAnd(Quotient, 1))));
  Value *Digits = B.CreateSelect(
      ShiftAtMostWidth, B.CreateAdd(Quotient, B.CreateZExt(Round, I128)),
      B.getIntN(128, 0));

  APInt Hidden = APInt::getOneBitSet(128, F.Fraction);
  Value *Carry = B.CreateICmpUGE(Digits, B.getInt(Hidden << 1));
  Digits = B.CreateSelect(Carry, B.CreateLShr(Digits, 1), Digits);
  Exp = B.CreateAdd(B.CreateSelect(Tiny, B.getInt32(1), Exp),
                    B.CreateZExt(Carry, B.getInt32Ty()));
  Exp = B.CreateSelect(B.CreateICmpULT(Digits, B.getInt(Hidden)), B.getInt32(0),
                       Exp);
  Value *Overflow = B.CreateICmpSGE(Exp, B.getInt32(F.Infinity));
  Value *NaN = B.CreateAnd(
      B.CreateICmpEQ(X.Exp, B.getInt32(ExtendedInfinity)),
      B.CreateIsNotNull(B.CreateAnd(X.Sig, APInt::getLowBitsSet(128, 112))));
  APInt Quiet = APInt::getOneBitSet(128, F.Fraction - 1);
  Value *Special = B.CreateSelect(NaN, B.getInt(Quiet), B.getIntN(128, 0));
  Exp = B.CreateSelect(Overflow, B.getInt32(F.Infinity), Exp);
  if (To->isX86_FP80Ty()) {
    Digits = B.CreateSelect(Overflow, B.CreateOr(Special, Hidden), Digits);
    return packExtended(B, B.CreateTrunc(Digits, B.getInt64Ty()), Exp,
                        X.Negative);
  }
  Digits = B.CreateSelect(Overflow, Special, B.CreateAnd(Digits, Hidden - 1));
  Value *Bits =
      B.CreateOr(B.CreateShl(B.CreateZExt(Exp, I128), F.Fraction), Digits);
  Value *Sign =
      B.CreateSelect(X.Negative, B.getInt(APInt::getOneBitSet(128, F.Bits - 1)),
                     B.getIntN(128, 0));
  return B.CreateBitCast(
      B.CreateTrunc(B.CreateOr(Bits, Sign), B.getIntNTy(F.Bits)), To);
}

Value *integerToQuad(IRBuilder<> &B, Value *V, bool Signed) {
  auto *Int = B.getIntNTy(128);
  Value *Raw =
      Signed ? B.CreateSExtOrTrunc(V, Int) : B.CreateZExtOrTrunc(V, Int);
  Value *Negative = Signed ? B.CreateIsNeg(Raw) : B.getFalse();
  Value *Magnitude = B.CreateSelect(Negative, B.CreateNeg(Raw), Raw);
  Value *Nonzero = B.CreateIsNotNull(Magnitude);
  Value *Most = B.CreateSub(B.getIntN(128, 127), leadingZeros(B, Magnitude));
  Value *NeedsRounding = B.CreateICmpUGT(Most, B.getIntN(128, 112));
  Value *Distance = B.CreateSub(Most, B.getIntN(128, 112));
  Value *Low = B.CreateLShr(Magnitude, Distance);
  Value *Half =
      B.CreateShl(B.getIntN(128, 1), B.CreateSub(Distance, B.getIntN(128, 1)));
  Value *Tail = B.CreateAnd(
      Magnitude, B.CreateSub(B.CreateShl(Half, 1), B.getIntN(128, 1)));
  Value *Tie = B.CreateAnd(B.CreateICmpEQ(Tail, Half),
                           B.CreateIsNotNull(B.CreateAnd(Low, 1)));
  Value *Round =
      B.CreateZExt(B.CreateOr(B.CreateICmpUGT(Tail, Half), Tie), Int);
  Value *Digits = B.CreateSelect(
      NeedsRounding, B.CreateAdd(Low, Round),
      B.CreateShl(Magnitude, B.CreateSub(B.getIntN(128, 112), Most)));
  APInt Hidden = APInt::getOneBitSet(128, 112);
  Value *Carry = B.CreateICmpUGE(Digits, B.getInt(Hidden << 1));
  Digits = B.CreateSelect(Carry, B.CreateLShr(Digits, 1), Digits);
  Value *Exponent = B.CreateAdd(B.CreateAdd(Most, B.getIntN(128, ExtendedBias)),
                                B.CreateZExt(Carry, Int));
  Value *Bits =
      B.CreateOr(B.CreateShl(Exponent, 112), B.CreateAnd(Digits, Hidden - 1));
  Value *Sign = B.CreateSelect(Negative, B.getInt(APInt::getSignMask(128)),
                               B.getIntN(128, 0));
  return B.CreateBitCast(
      B.CreateOr(Sign, B.CreateSelect(Nonzero, Bits, B.getIntN(128, 0))),
      Type::getFP128Ty(B.getContext()));
}

Value *quadToInteger(IRBuilder<> &B, Value *V, Type *To, bool Signed) {
  Extended X = unpackQuad(B, V);
  Value *Exp = B.CreateSub(X.Exp, B.getInt32(ExtendedBias));
  Value *Valid = B.CreateICmpULT(Exp, B.getInt32(To->getIntegerBitWidth()));
  Value *Large = B.CreateICmpUGT(Exp, B.getInt32(112));
  auto *Int = B.getIntNTy(128);
  Value *LeftCount = B.CreateZExt(B.CreateSub(Exp, B.getInt32(112)), Int);
  Value *RightCount = B.CreateZExt(B.CreateSub(B.getInt32(112), Exp), Int);
  Value *Magnitude = B.CreateSelect(Large, B.CreateShl(X.Sig, LeftCount),
                                    B.CreateLShr(X.Sig, RightCount));
  Magnitude = B.CreateSelect(Valid, Magnitude, B.getIntN(128, 0));
  Value *SignedValue = B.CreateSelect(
      X.Negative, Signed ? B.CreateNeg(Magnitude) : B.getIntN(128, 0),
      Magnitude);
  return B.CreateZExtOrTrunc(SignedValue, To);
}

Value *compareQuad(FCmpInst &I) {
  IRBuilder<> B(&I);
  auto *Bits = B.getIntNTy(128);
  APInt SignBit = APInt::getSignMask(128);
  APInt Infinity = APInt(128, ExtendedInfinity) << 112;
  auto Pred = I.getPredicate();
  if (Pred == CmpInst::FCMP_FALSE || Pred == CmpInst::FCMP_TRUE)
    return B.getInt1(Pred == CmpInst::FCMP_TRUE);
  Value *A = B.CreateBitCast(I.getOperand(0), Bits);
  Value *C = B.CreateBitCast(I.getOperand(1), Bits);
  if (Pred == CmpInst::FCMP_OGT || Pred == CmpInst::FCMP_OGE ||
      Pred == CmpInst::FCMP_UGT || Pred == CmpInst::FCMP_UGE) {
    Pred = CmpInst::getSwappedPredicate(Pred);
    std::swap(A, C);
  }
  Value *AbsA = B.CreateAnd(A, ~SignBit);
  Value *AbsC = B.CreateAnd(C, ~SignBit);
  Value *Unordered = B.CreateOr(B.CreateICmpUGT(AbsA, B.getInt(Infinity)),
                                B.CreateICmpUGT(AbsC, B.getInt(Infinity)));
  if (Pred == CmpInst::FCMP_UNO || Pred == CmpInst::FCMP_ORD)
    return Pred == CmpInst::FCMP_UNO ? Unordered : B.CreateNot(Unordered);
  Value *Zeroes = B.CreateIsNull(B.CreateOr(AbsA, AbsC));
  Value *Equal = B.CreateOr(Zeroes, B.CreateICmpEQ(A, C));
  Value *Ordered;
  if (Pred == CmpInst::FCMP_OEQ || Pred == CmpInst::FCMP_UEQ) {
    Ordered = Equal;
  } else if (Pred == CmpInst::FCMP_ONE || Pred == CmpInst::FCMP_UNE) {
    Ordered = B.CreateNot(Equal);
  } else {
    Value *NegA = B.CreateIsNeg(A);
    Value *NegC = B.CreateIsNeg(C);
    Value *SameSign = B.CreateICmpEQ(NegA, NegC);
    Value *ByMagnitude = B.CreateSelect(NegA, B.CreateICmpUGT(AbsA, AbsC),
                                        B.CreateICmpULT(AbsA, AbsC));
    Value *BySign = B.CreateAnd(NegA, B.CreateNot(Zeroes));
    Value *Less = B.CreateSelect(SameSign, ByMagnitude, BySign);
    Ordered = Pred == CmpInst::FCMP_OLE || Pred == CmpInst::FCMP_ULE
                  ? B.CreateOr(Less, Equal)
                  : Less;
  }
  return CmpInst::isUnordered(Pred)
             ? B.CreateOr(Ordered, Unordered)
             : B.CreateAnd(Ordered, B.CreateNot(Unordered));
}

Value *lower(CastInst &I) {
  IRBuilder<> B(&I);
  Value *V = I.getOperand(0);
  Type *From = V->getType();
  Type *To = I.getType();
  if (To->isFP128Ty()) {
    if (I.getOpcode() == Instruction::FPExt) {
      if (From->isX86_FP80Ty())
        return extendedToQuad(B, V);
      if (auto F = format(From))
        return extendedToQuad(B, extendReal(B, V, *F));
    }
    if (From->isIntegerTy() && From->getIntegerBitWidth() <= 128 &&
        (I.getOpcode() == Instruction::SIToFP ||
         I.getOpcode() == Instruction::UIToFP))
      return integerToQuad(B, V, I.getOpcode() == Instruction::SIToFP);
  }
  if (From->isFP128Ty()) {
    if (I.getOpcode() == Instruction::FPTrunc) {
      if (To->isX86_FP80Ty())
        return narrowQuad(B, V, To,
                          Format{80, 63, ExtendedBias, ExtendedInfinity});
      if (auto F = format(To))
        return narrowQuad(B, V, To, *F);
    }
    if (To->isIntegerTy() && To->getIntegerBitWidth() <= 128 &&
        (I.getOpcode() == Instruction::FPToSI ||
         I.getOpcode() == Instruction::FPToUI))
      return quadToInteger(B, V, To, I.getOpcode() == Instruction::FPToSI);
  }
  if (To->isX86_FP80Ty()) {
    if (I.getOpcode() == Instruction::FPExt)
      if (auto F = format(From))
        return extendReal(B, V, *F);
    if (From->isIntegerTy() && From->getIntegerBitWidth() <= 64 &&
        (I.getOpcode() == Instruction::SIToFP ||
         I.getOpcode() == Instruction::UIToFP))
      return integerToExtended(B, V, I.getOpcode() == Instruction::SIToFP);
  }
  if (From->isX86_FP80Ty()) {
    if (I.getOpcode() == Instruction::FPTrunc)
      if (auto F = format(To))
        return narrowReal(B, V, To, *F);
    if (To->isIntegerTy() && To->getIntegerBitWidth() <= 64 &&
        (I.getOpcode() == Instruction::FPToSI ||
         I.getOpcode() == Instruction::FPToUI))
      return extendedToInteger(B, V, To, I.getOpcode() == Instruction::FPToSI);
  }
  return nullptr;
}
} // namespace

bool adapx::legalizeExtendedFloatCasts(Module &M) {
  bool Changed = false;
  for (Function &F : M)
    for (BasicBlock &BB : F)
      for (Instruction &I : make_early_inc_range(BB)) {
        Value *Replacement = nullptr;
        if (auto *Cast = dyn_cast<CastInst>(&I))
          Replacement = lower(*Cast);
        else if (auto *Cmp = dyn_cast<FCmpInst>(&I)) {
          Type *Ty = Cmp->getOperand(0)->getType();
          if (Ty->isX86_FP80Ty())
            Replacement = compare(*Cmp);
          else if (Ty->isFP128Ty())
            Replacement = compareQuad(*Cmp);
        }
        if (Replacement) {
          I.replaceAllUsesWith(Replacement);
          I.eraseFromParent();
          Changed = true;
        }
      }
  return Changed;
}
