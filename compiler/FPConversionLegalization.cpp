// SPDX-License-Identifier: Apache-2.0

#include "FPConversionLegalization.h"

using namespace llvm;
using adapx::ConvertedFP;

namespace {
constexpr unsigned RawWidth = 128;
constexpr unsigned Invalid = 1;
constexpr unsigned Overflow = 4;
constexpr unsigned Underflow = 8;
constexpr unsigned Inexact = 16;

struct Format {
  unsigned Width;
  unsigned Fraction;
  unsigned Bias;
  bool Explicit = false;

  unsigned exponentOffset() const { return Fraction + (Explicit ? 1U : 0U); }
  unsigned maxExponent() const {
    return (1U << (Width - 1 - exponentOffset())) - 1;
  }
  APInt hidden() const { return APInt::getOneBitSet(RawWidth, Fraction); }

  APInt infinity() const {
    return (APInt(RawWidth, maxExponent()) << exponentOffset()) |
           (Explicit ? hidden() : APInt(RawWidth, 0));
  }
};

std::optional<Format> format(const Type *Ty) {
  if (Ty->isHalfTy())
    return Format{16, 10, 15};
  if (Ty->isBFloatTy())
    return Format{16, 7, 127};
  if (Ty->isFloatTy())
    return Format{32, 23, 127};
  if (Ty->isDoubleTy())
    return Format{64, 52, 1023};
  if (Ty->isX86_FP80Ty())
    return Format{80, 63, 16383, true};
  if (Ty->isFP128Ty())
    return Format{128, 112, 16383};
  return std::nullopt;
}

struct Magnitude {
  Value *Digits;
  Value *Power;
  Value *Negative;
};

struct Decoded {
  Magnitude Finite;
  Value *Infinity;
  Value *NaN;
  Value *Signaling;
};

Decoded decode(IRBuilder<> &B, Value *Input, Format F) {
  auto *Small = B.getIntNTy(F.Width);
  auto *Int = B.getIntNTy(RawWidth);
  Value *Bits = B.CreateBitCast(Input, Small);
  Value *Negative = B.CreateIsNeg(Bits);
  Value *Raw = B.CreateZExtOrTrunc(Bits, Int);
  Value *Head =
      B.CreateTrunc(B.CreateLShr(Raw, F.exponentOffset()), B.getInt32Ty());
  Value *Exp = B.CreateAnd(Head, F.maxExponent());
  Value *Subnormal = B.CreateIsNull(Exp);
  Value *Fraction = B.CreateAnd(Raw, F.hidden() - 1);
  Value *Special = B.CreateICmpEQ(Exp, B.getInt32(F.maxExponent()));
  Value *NaN = B.CreateAnd(Special, B.CreateIsNotNull(Fraction));
  Value *Quiet = B.CreateIsNotNull(
      B.CreateAnd(Fraction, APInt::getOneBitSet(RawWidth, F.Fraction - 1)));
  Value *Signaling = B.CreateAnd(NaN, B.CreateNot(Quiet));
  Value *Infinity = B.CreateAnd(Special, B.CreateIsNull(Fraction));
  Value *IntegerBit = F.Explicit
                          ? B.CreateAnd(Raw, F.hidden())
                          : B.CreateSelect(Subnormal, B.getIntN(RawWidth, 0),
                                           B.getInt(F.hidden()));
  if (F.Explicit) {
    Value *Unnormal =
        B.CreateAnd(B.CreateNot(Subnormal), B.CreateIsNull(IntegerBit));
    Infinity = B.CreateAnd(Infinity, B.CreateNot(Unnormal));
    NaN = B.CreateOr(NaN, Unnormal);
    Signaling = B.CreateOr(Signaling, Unnormal);
  }
  Value *Power = B.CreateSub(B.CreateSelect(Subnormal, B.getInt32(1), Exp),
                             B.getInt32(F.Bias + F.Fraction));
  return {{B.CreateOr(Fraction, IntegerBit), Power, Negative},
          Infinity,
          NaN,
          Signaling};
}

struct Shifted {
  Value *Digits;
  Value *Lost;
  Value *AtHalf;
  Value *AboveHalf;
};

// Discard an integer number of low bits. A negative shift adds zeros.
Shifted shift(IRBuilder<> &B, Value *Digits, Value *Count) {
  auto *Ty = B.getIntNTy(RawWidth);
  auto *Zero = B.getIntN(RawWidth, 0);
  auto *One = B.getIntN(RawWidth, 1);
  Value *Discarding = B.CreateICmpSGT(Count, B.getInt32(0));
  Value *UnderWidth = B.CreateICmpULT(Count, B.getInt32(RawWidth));
  Value *AboveWidth = B.CreateICmpSGT(Count, B.getInt32(RawWidth));
  Value *Right = B.CreateLShr(Digits, B.CreateZExt(Count, Ty));
  Value *Left = B.CreateShl(Digits, B.CreateZExt(B.CreateNeg(Count), Ty));
  Value *NewDigits =
      B.CreateSelect(Discarding, B.CreateSelect(UnderWidth, Right, Zero), Left);
  Value *HalfCount = B.CreateSelect(
      UnderWidth, B.CreateSub(Count, B.getInt32(1)), B.getInt32(RawWidth - 1));
  HalfCount = B.CreateSelect(Discarding, HalfCount, B.getInt32(0));
  Value *Half = B.CreateShl(One, B.CreateZExt(HalfCount, Ty));
  Value *Tail = B.CreateAnd(Digits, B.CreateSub(B.CreateShl(Half, 1), One));
  Value *TailNonzero = B.CreateIsNotNull(Tail);
  Value *Lost = B.CreateAnd(
      Discarding,
      B.CreateSelect(AboveWidth, B.CreateIsNotNull(Digits), TailNonzero));
  Value *Eligible = B.CreateAnd(Discarding, B.CreateNot(AboveWidth));
  return {NewDigits, Lost, B.CreateAnd(Eligible, B.CreateICmpEQ(Tail, Half)),
          B.CreateAnd(Eligible, B.CreateICmpUGT(Tail, Half))};
}

ConvertedFP roundReal(IRBuilder<> &B, Magnitude Input, Type *To, Format F,
                      Value *Mode) {
  auto *Int = B.getIntNTy(RawWidth);
  auto *Zero = B.getIntN(RawWidth, 0);
  Value *Leading =
      B.CreateIntrinsic(Intrinsic::ctlz, {Int}, {Input.Digits, B.getFalse()});
  Value *MSB = B.CreateSub(B.getInt32(RawWidth - 1),
                           B.CreateTrunc(Leading, B.getInt32Ty()));
  Value *NoDigits = B.CreateIsNull(Input.Digits);
  Value *Exp = B.CreateAdd(B.CreateAdd(MSB, Input.Power), B.getInt32(F.Bias));
  Value *Tiny = B.CreateICmpSLT(Exp, B.getInt32(1));
  Value *Extra =
      B.CreateSelect(Tiny, B.CreateSub(B.getInt32(1), Exp), B.getInt32(0));
  Value *Discard = B.CreateAdd(B.CreateSub(MSB, B.getInt32(F.Fraction)), Extra);
  Shifted Rounded = shift(B, Input.Digits, Discard);

  Value *Even = B.CreateICmpEQ(Mode, B.getInt32(1));
  Value *Up = B.CreateAnd(B.CreateICmpEQ(Mode, B.getInt32(2)),
                          B.CreateNot(Input.Negative));
  Value *Down =
      B.CreateAnd(B.CreateICmpEQ(Mode, B.getInt32(3)), Input.Negative);
  Value *Away = B.CreateICmpEQ(Mode, B.getInt32(4));
  Value *Directed = B.CreateOr(Up, Down);
  Value *Nearest = B.CreateOr(Even, Away);
  Value *Odd = B.CreateIsNotNull(B.CreateAnd(Rounded.Digits, 1));
  Value *TieUp =
      B.CreateAnd(Rounded.AtHalf, B.CreateOr(Away, B.CreateAnd(Even, Odd)));
  Value *Raise =
      B.CreateOr(TieUp, B.CreateOr(B.CreateAnd(Nearest, Rounded.AboveHalf),
                                   B.CreateAnd(Directed, Rounded.Lost)));
  Value *Digits = B.CreateAdd(Rounded.Digits, B.CreateZExt(Raise, Int));

  const APInt Hidden = F.hidden();
  Value *Carry = B.CreateICmpUGE(Digits, B.getInt(Hidden << 1));
  Digits = B.CreateSelect(Carry, B.CreateLShr(Digits, 1), Digits);
  Value *Small = B.CreateICmpULT(Digits, B.getInt(Hidden));
  Exp = B.CreateAdd(B.CreateSelect(Tiny, B.getInt32(1), Exp),
                    B.CreateZExt(Carry, B.getInt32Ty()));
  Value *TooLarge = B.CreateICmpSGE(Exp, B.getInt32(F.maxExponent()));
  Exp = B.CreateSelect(Small, B.getInt32(0), Exp);
  Value *Bits =
      B.CreateOr(B.CreateShl(B.CreateZExt(Exp, Int), F.exponentOffset()),
                 F.Explicit ? Digits : B.CreateAnd(Digits, Hidden - 1));
  Value *Limit = B.CreateSelect(
      B.CreateOr(Nearest, Directed), B.getInt(F.infinity()),
      B.getInt((APInt(RawWidth, F.maxExponent()) << F.exponentOffset()) - 1));
  Bits = B.CreateSelect(NoDigits, Zero, B.CreateSelect(TooLarge, Limit, Bits));
  Value *Sign = B.CreateSelect(
      Input.Negative, B.getInt(APInt::getOneBitSet(RawWidth, F.Width - 1)),
      Zero);
  Value *Result = B.CreateBitCast(
      B.CreateZExtOrTrunc(B.CreateOr(Bits, Sign), B.getIntNTy(F.Width)), To);

  Value *Under = B.CreateAnd(Small, Rounded.Lost);
  Value *Flags = B.CreateOr(
      B.CreateSelect(Rounded.Lost, B.getInt32(Inexact), B.getInt32(0)),
      B.CreateSelect(Under, B.getInt32(Underflow), B.getInt32(0)));
  Flags = B.CreateSelect(TooLarge, B.getInt32(Overflow | Inexact), Flags);
  return {Result, B.CreateSelect(NoDigits, B.getInt32(0), Flags)};
}

ConvertedFP convertReal(IRBuilder<> &B, Decoded Input, Type *To, Format F,
                        Value *Mode) {
  ConvertedFP Rounded = roundReal(B, Input.Finite, To, F, Mode);
  auto *Bits = B.getIntNTy(F.Width);
  APInt Infinity = F.infinity().zextOrTrunc(F.Width);
  APInt Quiet = APInt::getOneBitSet(F.Width, F.Fraction - 1);
  Value *Special =
      B.CreateSelect(Input.NaN, B.getInt(Infinity | Quiet), B.getInt(Infinity));
  Value *Sign = B.CreateSelect(Input.Finite.Negative,
                               B.getInt(APInt::getSignMask(F.Width)),
                               ConstantInt::get(Bits, 0));
  Value *SpecialValue = B.CreateBitCast(B.CreateOr(Special, Sign), To);
  Value *IsSpecial = B.CreateOr(Input.NaN, Input.Infinity);
  Value *Flags =
      B.CreateSelect(Input.Signaling, B.getInt32(Invalid), B.getInt32(0));
  return {B.CreateSelect(IsSpecial, SpecialValue, Rounded.Result),
          B.CreateSelect(IsSpecial, Flags, Rounded.Exceptions)};
}

ConvertedFP convertInteger(IRBuilder<> &B, Decoded Input, Type *To,
                           bool Signed) {
  unsigned Width = To->getIntegerBitWidth();
  auto *Int = B.getIntNTy(RawWidth);
  auto *Zero = B.getIntN(RawWidth, 0);
  Value *Power = Input.Finite.Power;
  Value *Digits = Input.Finite.Digits;
  Value *Leading =
      B.CreateIntrinsic(Intrinsic::ctlz, {Int}, {Digits, B.getFalse()});
  Value *Available =
      B.CreateAdd(B.CreateAdd(Power, B.getInt32(RawWidth)),
                  B.CreateNeg(B.CreateTrunc(Leading, B.getInt32Ty())));
  Value *TooMany = B.CreateICmpSGT(Available, B.getInt32(Width));
  Shifted End = shift(B, Digits, B.CreateNeg(Power));
  Value *Large = B.CreateAnd(B.CreateIsNotNull(Digits), TooMany);
  Value *Magnitude = B.CreateSelect(Large, Zero, End.Digits);
  Value *Negative = Input.Finite.Negative;
  Value *InvalidSign;
  if (Signed) {
    APInt NegativeMax = APInt::getOneBitSet(RawWidth, Width - 1);
    Value *Limit = B.CreateSelect(Negative, B.getInt(NegativeMax),
                                  B.getInt(NegativeMax - 1));
    InvalidSign = B.CreateICmpUGT(Magnitude, Limit);
  } else {
    InvalidSign = B.CreateAnd(Negative, B.CreateIsNotNull(Magnitude));
  }
  Value *Bad = B.CreateOr(B.CreateOr(Input.NaN, Input.Infinity),
                          B.CreateOr(Large, InvalidSign));
  Value *Result = B.CreateSelect(Negative, B.CreateNeg(Magnitude), Magnitude);
  Value *Flags = B.CreateSelect(
      Bad, B.getInt32(Invalid),
      B.CreateSelect(End.Lost, B.getInt32(Inexact), B.getInt32(0)));
  return {B.CreateZExtOrTrunc(B.CreateSelect(Bad, Zero, Result), To), Flags};
}
} // namespace

std::optional<adapx::ConvertedFP>
adapx::convertWithRounding(IRBuilder<> &B, unsigned Opcode, Value *Input,
                           Type *To, Value *Rounding) {
  Type *From = Input->getType();
  if (auto Source = format(From)) {
    Decoded Physical = decode(B, Input, *Source);
    if (auto Target = format(To))
      return convertReal(B, Physical, To, *Target, Rounding);
    if (To->isIntegerTy() && To->getIntegerBitWidth() <= RawWidth)
      return convertInteger(B, Physical, To, Opcode == Instruction::FPToSI);
  } else if (From->isIntegerTy() && From->getIntegerBitWidth() <= RawWidth) {
    if (auto Target = format(To)) {
      const bool Signed = Opcode == Instruction::SIToFP;
      auto *Int = B.getIntNTy(RawWidth);
      Value *Bits = Signed ? B.CreateSExtOrTrunc(Input, Int)
                           : B.CreateZExtOrTrunc(Input, Int);
      Value *Negative = Signed ? B.CreateIsNeg(Bits) : B.getFalse();
      Value *Abs = B.CreateSelect(Negative, B.CreateNeg(Bits), Bits);
      return roundReal(B, {Abs, B.getInt32(0), Negative}, To, *Target,
                       Rounding);
    }
  }
  return std::nullopt;
}
