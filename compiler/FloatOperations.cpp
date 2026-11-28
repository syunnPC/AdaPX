// SPDX-License-Identifier: Apache-2.0

#include "FloatOperations.h"
#include "FPConversionLegalization.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include <optional>

using namespace llvm;

namespace {
struct Format {
  unsigned Bits;
  unsigned Fraction;
  unsigned Bias;
  bool ExplicitInteger = false;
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

Value *signBits(IRBuilder<> &B, IntrinsicInst &I) {
  Type *Ty = I.getType();
  unsigned Bits =
      static_cast<unsigned>(Ty->getPrimitiveSizeInBits().getFixedValue());
  auto *Int = B.getIntNTy(Bits);
  APInt Sign = APInt::getSignMask(Bits);
  Value *A = B.CreateBitCast(I.getArgOperand(0), Int);
  if (Ty->isPPC_FP128Ty()) {
    unsigned HighSign = I.getDataLayout().isBigEndian() ? 127 : 63;
    APInt HighMask = APInt::getOneBitSet(Bits, HighSign);
    APInt Both = HighMask | APInt::getOneBitSet(Bits, HighSign ^ 64);
    Value *Desired = ConstantInt::get(Int, 0);
    if (I.getIntrinsicID() == Intrinsic::copysign)
      Desired = B.CreateBitCast(I.getArgOperand(1), Int);
    Value *Flip =
        B.CreateIsNotNull(B.CreateAnd(B.CreateXor(A, Desired), HighMask));
    return B.CreateBitCast(B.CreateSelect(Flip, B.CreateXor(A, Both), A), Ty);
  }
  Value *Magnitude = B.CreateAnd(A, ~Sign);
  if (I.getIntrinsicID() == Intrinsic::copysign) {
    Value *C = B.CreateBitCast(I.getArgOperand(1), Int);
    Magnitude = B.CreateOr(Magnitude, B.CreateAnd(C, Sign));
  }
  return B.CreateBitCast(Magnitude, Ty);
}

struct Encoding {
  Value *Raw;
  Value *Magnitude;
  Format Layout;
  unsigned Offset;
  unsigned Width;
};

Encoding encode(IRBuilder<> &B, Value *Input) {
  Type *Ty = Input->getType();
  auto F = format(Ty);
  unsigned Offset = 0;
  if (Ty->isPPC_FP128Ty()) {
    F = format(B.getDoubleTy());
    Offset = B.GetInsertBlock()->getDataLayout().isBigEndian() ? 64 : 0;
  }
  unsigned Width = Ty->getScalarSizeInBits();
  assert(F && "expected an implemented floating format");
  Value *Raw = B.CreateBitCast(Input, B.getIntNTy(Width));
  if (Ty->isPPC_FP128Ty())
    Raw = B.CreateTrunc(B.CreateLShr(Raw, Offset), B.getInt64Ty());
  Value *Magnitude = B.CreateAnd(Raw, ~APInt::getSignMask(F->Bits));
  return {Raw, Magnitude, *F, Offset, Width};
}

struct NaNInfo {
  Value *IsNaN;
  Value *Signaling;
  APInt QuietBit;
};

unsigned exponentShift(Format F) {
  return F.Fraction + (F.ExplicitInteger ? 1U : 0U);
}

APInt infinity(Format F) {
  APInt Result = APInt(F.Bits, 2 * F.Bias + 1) << exponentShift(F);
  if (F.ExplicitInteger)
    Result.setBit(F.Fraction);
  return Result;
}

NaNInfo classifyNaN(IRBuilder<> &B, Encoding E) {
  Format F = E.Layout;
  APInt QuietBit = APInt::getOneBitSet(F.Bits, F.Fraction - 1);
  Value *NaN = B.CreateICmpUGT(E.Magnitude, B.getInt(infinity(F)));
  Value *Signaling =
      B.CreateAnd(NaN, B.CreateIsNull(B.CreateAnd(E.Raw, QuietBit)));
  return {NaN, Signaling, QuietBit.zextOrTrunc(E.Width) << E.Offset};
}

Value *classify(IRBuilder<> &B, Value *Input, unsigned Mask) {
  Type *Ty = Input->getType();
  if (!format(Ty) && !Ty->isPPC_FP128Ty())
    return nullptr;
  Encoding E = encode(B, Input);
  NaNInfo N = classifyNaN(B, E);
  auto *Inf = B.getInt(infinity(E.Layout));
  if (Mask == fcFinite)
    return B.CreateICmpULT(E.Magnitude, Inf);
  if (Mask == fcNan)
    return N.IsNaN;
  Value *Negative = B.CreateIsNeg(E.Raw);
  Value *Zero = B.CreateIsNull(E.Magnitude);
  unsigned MinimumBit = E.Layout.Fraction;
  auto *MinNormal = B.getInt(APInt::getOneBitSet(E.Layout.Bits, MinimumBit));
  Value *BelowNormal = B.CreateICmpULT(E.Magnitude, MinNormal);
  Value *Result = B.getFalse();
  auto Include = [&](Value *Matches, unsigned NegativeMask,
                     unsigned PositiveMask) {
    if (!(Mask & (NegativeMask | PositiveMask)))
      return;
    if (!(Mask & NegativeMask))
      Matches = B.CreateAnd(Matches, B.CreateNot(Negative));
    else if (!(Mask & PositiveMask))
      Matches = B.CreateAnd(Matches, Negative);
    Result = B.CreateOr(Result, Matches);
  };
  if (Mask & fcSNan)
    Result = B.CreateOr(Result, N.Signaling);
  if (Mask & fcQNan)
    Result = B.CreateOr(Result, B.CreateAnd(N.IsNaN, B.CreateNot(N.Signaling)));
  Include(B.CreateICmpEQ(E.Magnitude, Inf), fcNegInf, fcPosInf);
  Include(
      B.CreateAnd(B.CreateICmpULT(E.Magnitude, Inf), B.CreateNot(BelowNormal)),
      fcNegNormal, fcPosNormal);
  Include(B.CreateAnd(BelowNormal, B.CreateNot(Zero)), fcNegSubnormal,
          fcPosSubnormal);
  Include(Zero, fcNegZero, fcPosZero);
  return Result;
}

enum class NaNSelection { Propagate, LegacyNumber, Number };

Value *minmax(IRBuilder<> &B, Value *A, Value *C, bool Maximum,
              NaNSelection Selection) {
  Type *Ty = A->getType();
  auto *Int = B.getIntNTy(Ty->getScalarSizeInBits());
  Value *RawA = B.CreateBitCast(A, Int);
  Value *RawC = B.CreateBitCast(C, Int);
  Value *Before = Maximum ? B.CreateFCmpOGT(A, C) : B.CreateFCmpOLT(A, C);
  Value *Equal = B.CreateFCmpOEQ(A, C);
  Value *Tied = Maximum ? B.CreateAnd(RawA, RawC) : B.CreateOr(RawA, RawC);
  Value *Ordered = B.CreateSelect(Equal, B.CreateBitCast(Tied, Ty),
                                  B.CreateSelect(Before, A, C));
  NaNInfo NaNA = classifyNaN(B, encode(B, A));
  NaNInfo NaNC = classifyNaN(B, encode(B, C));
  Value *QuietA = B.CreateBitCast(B.CreateOr(RawA, NaNA.QuietBit), Ty);
  Value *QuietC = B.CreateBitCast(B.CreateOr(RawC, NaNC.QuietBit), Ty);
  if (Selection == NaNSelection::Propagate)
    return B.CreateSelect(NaNA.IsNaN, QuietA,
                          B.CreateSelect(NaNC.IsNaN, QuietC, Ordered));
  Value *Number =
      B.CreateSelect(NaNA.IsNaN, B.CreateSelect(NaNC.IsNaN, QuietA, C),
                     B.CreateSelect(NaNC.IsNaN, A, Ordered));
  if (Selection == NaNSelection::LegacyNumber)
    return B.CreateSelect(NaNA.Signaling, QuietA,
                          B.CreateSelect(NaNC.Signaling, QuietC, Number));
  return Number;
}

Value *lower(IntrinsicInst &I) {
  IRBuilder<> B(&I);
  auto ID = I.getIntrinsicID();
  if (ID == Intrinsic::is_fpclass) {
    if (auto *Mask = dyn_cast<ConstantInt>(I.getArgOperand(1)))
      return classify(B, I.getArgOperand(0),
                      static_cast<unsigned>(Mask->getZExtValue()));
    return nullptr;
  }
  if (!isa<ConstrainedFPIntrinsic>(I))
    if (auto Round = adapx::integralRounding(ID)) {
      RoundingMode Mode = *Round == RoundingMode::Dynamic
                              ? RoundingMode::NearestTiesToEven
                              : *Round;
      if (auto Rounded =
              adapx::buildFloatRound(B, I.getArgOperand(0), I.getType(),
                                     B.getInt32(static_cast<unsigned>(Mode))))
        return Rounded->Result;
      return nullptr;
    }
  Type *Ty = I.getType();
  if (!format(Ty) && !Ty->isPPC_FP128Ty())
    return nullptr;
  switch (ID) {
  case Intrinsic::fabs:
  case Intrinsic::copysign:
    return signBits(B, I);
  case Intrinsic::maxnum:
  case Intrinsic::minnum:
  case Intrinsic::maximum:
  case Intrinsic::minimum:
  case Intrinsic::maximumnum:
  case Intrinsic::minimumnum: {
    bool Maximum = ID == Intrinsic::maxnum || ID == Intrinsic::maximum ||
                   ID == Intrinsic::maximumnum;
    auto Selection = ID == Intrinsic::maximum || ID == Intrinsic::minimum
                         ? NaNSelection::Propagate
                     : ID == Intrinsic::maxnum || ID == Intrinsic::minnum
                         ? NaNSelection::LegacyNumber
                         : NaNSelection::Number;
    return minmax(B, I.getArgOperand(0), I.getArgOperand(1), Maximum,
                  Selection);
  }
  default:
    return nullptr;
  }
}
} // namespace

std::optional<RoundingMode> adapx::integralRounding(Intrinsic::ID ID) {
  switch (ID) {
  case Intrinsic::trunc:
  case Intrinsic::experimental_constrained_trunc:
    return RoundingMode::TowardZero;
  case Intrinsic::ceil:
  case Intrinsic::experimental_constrained_ceil:
    return RoundingMode::TowardPositive;
  case Intrinsic::floor:
  case Intrinsic::experimental_constrained_floor:
    return RoundingMode::TowardNegative;
  case Intrinsic::round:
  case Intrinsic::lround:
  case Intrinsic::llround:
  case Intrinsic::experimental_constrained_round:
  case Intrinsic::experimental_constrained_lround:
  case Intrinsic::experimental_constrained_llround:
    return RoundingMode::NearestTiesToAway;
  case Intrinsic::roundeven:
  case Intrinsic::experimental_constrained_roundeven:
    return RoundingMode::NearestTiesToEven;
  case Intrinsic::nearbyint:
  case Intrinsic::rint:
  case Intrinsic::lrint:
  case Intrinsic::llrint:
  case Intrinsic::experimental_constrained_nearbyint:
  case Intrinsic::experimental_constrained_rint:
  case Intrinsic::experimental_constrained_lrint:
  case Intrinsic::experimental_constrained_llrint:
    return RoundingMode::Dynamic;
  default:
    return std::nullopt;
  }
}

std::optional<adapx::FloatRound> adapx::buildFloatRound(IRBuilder<> &B,
                                                        Value *Input,
                                                        Type *Target,
                                                        Value *Mode) {
  Type *Ty = Input->getType();
  auto F = format(Ty);
  if (!F || (Target != Ty &&
             (!Target->isIntegerTy() || Target->getIntegerBitWidth() > 128)))
    return std::nullopt;
  auto *Int = B.getIntNTy(F->Bits);
  APInt SignMask = APInt::getSignMask(F->Bits);
  unsigned ExponentShift = F->Fraction + (F->ExplicitInteger ? 1U : 0U);
  APInt Explicit(F->Bits, 0);
  if (F->ExplicitInteger)
    Explicit.setBit(F->Fraction);
  APInt EncodedOne = (APInt(F->Bits, F->Bias) << ExponentShift) | Explicit;
  APInt EncodedHalf = (APInt(F->Bits, F->Bias - 1) << ExponentShift) | Explicit;
  Value *Raw = B.CreateBitCast(Input, Int);
  Value *Negative = B.CreateIsNeg(Raw);
  Value *Magnitude = B.CreateAnd(Raw, ~SignMask);
  Value *Exp = B.CreateLShr(Magnitude, ExponentShift);
  if (F->ExplicitInteger) {
    Value *Pseudo =
        B.CreateAnd(B.CreateIsNull(Exp),
                    B.CreateIsNotNull(B.CreateAnd(Magnitude, Explicit)));
    Magnitude = B.CreateSelect(
        Pseudo,
        B.CreateOr(Magnitude, APInt::getOneBitSet(F->Bits, ExponentShift)),
        Magnitude);
    Exp = B.CreateLShr(Magnitude, ExponentShift);
  }
  Value *Zero = ConstantInt::get(Int, 0);
  Value *One = ConstantInt::get(Int, 1);
  Value *IntegralExponent = ConstantInt::get(Int, F->Bias + F->Fraction);
  Value *Integral = B.CreateICmpUGE(Exp, IntegralExponent);
  Value *Tiny = B.CreateICmpULT(Exp, ConstantInt::get(Int, F->Bias));
  Value *Nonzero = B.CreateIsNotNull(Magnitude);
  Value *Discard = B.CreateSelect(B.CreateOr(Integral, Tiny), One,
                                  B.CreateSub(IntegralExponent, Exp));
  Value *Unit = B.CreateShl(One, Discard);
  Value *TailMask = B.CreateSub(Unit, One);
  Value *Head = B.CreateAnd(Magnitude, B.CreateNot(TailMask));
  Value *Tail = B.CreateAnd(Magnitude, TailMask);
  Value *Half = B.CreateLShr(Unit, 1);
  Value *HasTail = B.CreateIsNotNull(Tail);
  auto ModeIs = [&](RoundingMode M) {
    return B.CreateICmpEQ(Mode, B.getInt32(static_cast<unsigned>(M)));
  };
  Value *Directed =
      B.CreateSelect(Negative, ModeIs(RoundingMode::TowardNegative),
                     ModeIs(RoundingMode::TowardPositive));
  Value *Even = ModeIs(RoundingMode::NearestTiesToEven);
  Value *Away = ModeIs(RoundingMode::NearestTiesToAway);
  Value *Near = B.CreateOr(Even, Away);
  Value *Halfway = B.CreateICmpEQ(Magnitude, B.getInt(EncodedHalf));
  Value *TinyUp = B.CreateOr(
      B.CreateAnd(Directed, Nonzero),
      B.CreateOr(
          B.CreateAnd(Near, B.CreateICmpUGT(Magnitude, B.getInt(EncodedHalf))),
          B.CreateAnd(Away, Halfway)));
  Value *Odd = B.CreateIsNotNull(B.CreateAnd(Head, Unit));
  Value *Increment = B.CreateOr(
      B.CreateAnd(Directed, HasTail),
      B.CreateOr(B.CreateAnd(Near, B.CreateICmpUGT(Tail, Half)),
                 B.CreateAnd(B.CreateICmpEQ(Tail, Half),
                             B.CreateOr(Away, B.CreateAnd(Even, Odd)))));
  Value *Rounded = B.CreateAdd(Head, B.CreateSelect(Increment, Unit, Zero));
  if (F->ExplicitInteger)
    Rounded = B.CreateOr(Rounded, Explicit);
  NaNInfo NaN = classifyNaN(B, encode(B, Input));
  Value *Special = B.CreateSelect(
      NaN.Signaling, B.CreateOr(Magnitude, NaN.QuietBit), Magnitude);
  Value *Result = B.CreateSelect(
      Integral, Special,
      B.CreateSelect(Tiny, B.CreateSelect(TinyUp, B.getInt(EncodedOne), Zero),
                     Rounded));
  Result = B.CreateBitCast(B.CreateOr(Result, B.CreateAnd(Raw, SignMask)), Ty);
  Value *Inexact = B.CreateAnd(B.CreateNot(Integral),
                               B.CreateSelect(Tiny, Nonzero, HasTail));
  Value *Invalid = NaN.Signaling;
  if (Target != Ty) {
    auto Converted = convertWithRounding(B, Instruction::FPToSI, Result, Target,
                                         B.getInt32(0));
    Invalid = B.CreateOr(
        Invalid, B.CreateIsNotNull(B.CreateAnd(Converted->Exceptions, 1)));
    Inexact = B.CreateAnd(Inexact, B.CreateNot(Invalid));
    Result = Converted->Result;
  }
  return FloatRound{Result, Inexact, Invalid};
}

Value *adapx::isFloatNaN(IRBuilder<> &B, Value *Input, bool SignalingOnly) {
  auto NaN = classifyNaN(B, encode(B, Input));
  return SignalingOnly ? NaN.Signaling : NaN.IsNaN;
}

Value *adapx::buildFloatMinMax(IRBuilder<> &B, Value *A, Value *C, bool Maximum,
                               bool PropagatesNaN) {
  return minmax(B, A, C, Maximum,
                PropagatesNaN ? NaNSelection::Propagate
                              : NaNSelection::LegacyNumber);
}

bool adapx::legalizeFloatIntrinsics(Module &M) {
  bool Changed = false;
  for (Function &F : M)
    for (BasicBlock &BB : F)
      for (Instruction &I : make_early_inc_range(BB))
        if (auto *Intrinsic = dyn_cast<IntrinsicInst>(&I))
          if (Value *Replacement = lower(*Intrinsic)) {
            I.replaceAllUsesWith(Replacement);
            I.eraseFromParent();
            Changed = true;
          }
  return Changed;
}
