// SPDX-License-Identifier: Apache-2.0

#include "DoubleDoubleLegalization.h"
#include "FPConversionLegalization.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"

using namespace llvm;

namespace {
struct Pair {
  Value *High;
  Value *Low;
};

class DoubleDouble {
  Module &M;
  StringMap<Function *> &Bindings;

  unsigned highShift() const {
    return M.getDataLayout().isBigEndian() ? 64 : 0;
  }
  unsigned lowShift() const { return 64 - highShift(); }

  Pair split(IRBuilder<> &B, Value *V) {
    Value *Bits = B.CreateBitCast(V, B.getIntNTy(128));
    auto Word = [&](unsigned Shift) {
      return B.CreateBitCast(
          B.CreateTrunc(B.CreateLShr(Bits, Shift), B.getInt64Ty()),
          B.getDoubleTy());
    };
    return {Word(highShift()), Word(lowShift())};
  }

  Value *join(IRBuilder<> &B, Pair V) {
    auto Word = [&](Value *Part, unsigned Shift) {
      return B.CreateShl(
          B.CreateZExt(B.CreateBitCast(Part, B.getInt64Ty()), B.getIntNTy(128)),
          Shift);
    };
    return B.CreateBitCast(
        B.CreateOr(Word(V.High, highShift()), Word(V.Low, lowShift())),
        Type::getPPC_FP128Ty(M.getContext()));
  }

  Value *joinRounded(IRBuilder<> &B, Pair V) {
    constexpr uint64_t Sign = UINT64_C(0x8000000000000000);
    Value *High = B.CreateBitCast(V.High, B.getInt64Ty());
    Value *Low = B.CreateBitCast(V.Low, B.getInt64Ty());
    Value *Exp = B.CreateAnd(B.CreateLShr(High, 52), 2047);
    Value *Normal = B.CreateShl(B.CreateSub(Exp, B.getInt64(53)), 52);
    Value *Subnormal = B.CreateShl(
        B.getInt64(1), B.CreateAnd(B.CreateSub(Exp, B.getInt64(2)), 63));
    Value *HalfULP =
        B.CreateSelect(B.CreateICmpUGT(Exp, B.getInt64(53)), Normal, Subnormal);
    Value *Valid = B.CreateAnd(B.CreateICmpUGT(Exp, B.getInt64(1)),
                               B.CreateICmpULT(Exp, B.getInt64(2047)));
    Value *Tie = B.CreateICmpEQ(B.CreateAnd(Low, ~Sign), HalfULP);
    Value *Odd = B.CreateIsNotNull(B.CreateAnd(High, 1));
    Value *Change = B.CreateAnd(Valid, B.CreateAnd(Tie, Odd));
    Value *Outward = B.CreateIsNull(B.CreateAnd(B.CreateXor(High, Low), Sign));
    Value *Step =
        B.CreateSelect(Outward, B.getInt64(1), B.getInt64(UINT64_MAX));
    Value *RoundedHigh = B.CreateSelect(Change, B.CreateAdd(High, Step), High);
    Value *RoundedLow = B.CreateSelect(Change, B.CreateXor(Low, Sign), Low);
    Value *Special = B.CreateICmpUGE(B.CreateAnd(RoundedHigh, ~Sign),
                                     B.getInt64(UINT64_C(0x7ff0000000000000)));
    return join(
        B, {B.CreateBitCast(RoundedHigh, B.getDoubleTy()),
            B.CreateBitCast(B.CreateSelect(Special, B.getInt64(0), RoundedLow),
                            B.getDoubleTy())});
  }

  Value *binary(BinaryOperator &I, StringRef Name) {
    IRBuilder<> B(&I);
    IRBuilder<> Start(&*I.getFunction()->getEntryBlock().getFirstInsertionPt());
    auto *Ty = I.getType();
    auto *Result = Start.CreateAlloca(Ty);
    auto *Left = Start.CreateAlloca(Ty);
    auto *Right = Start.CreateAlloca(Ty);
    B.CreateStore(I.getOperand(0), Left);
    B.CreateStore(I.getOperand(1), Right);
    auto [Entry, Inserted] = Bindings.try_emplace(Name, nullptr);
    if (Inserted) {
      auto *Ptr = B.getPtrTy();
      auto *Signature =
          FunctionType::get(B.getVoidTy(), {Ptr, Ptr, Ptr}, false);
      Entry->second = Function::Create(Signature, GlobalValue::ExternalLinkage,
                                       "__adapx.fp.ibm.binary", M);
    }
    B.CreateCall(Entry->second, {Result, Left, Right});
    return B.CreateLoad(Ty, Result);
  }

  Value *compare(FCmpInst &I) {
    IRBuilder<> B(&I);
    Pair A = split(B, I.getOperand(0));
    Pair C = split(B, I.getOperand(1));
    auto Predicate = I.getPredicate();
    if (Predicate == CmpInst::FCMP_TRUE || Predicate == CmpInst::FCMP_FALSE)
      return B.getInt1(Predicate == CmpInst::FCMP_TRUE);
    if (Predicate == CmpInst::FCMP_ORD || Predicate == CmpInst::FCMP_UNO)
      return B.CreateFCmp(Predicate, A.High, C.High);
    Value *Equal = B.CreateFCmpOEQ(A.High, C.High);
    return B.CreateSelect(Equal, B.CreateFCmp(Predicate, A.Low, C.Low),
                          B.CreateFCmp(Predicate, A.High, C.High));
  }

  Value *toQuad(IRBuilder<> &B, Pair V) {
    Type *Quad = Type::getFP128Ty(M.getContext());
    Value *High = B.CreateFPExt(V.High, Quad);
    Value *Low = B.CreateFPExt(V.Low, Quad);
    Value *Zero = ConstantFP::getZero(B.getDoubleTy());
    return B.CreateSelect(B.CreateFCmpOEQ(V.Low, Zero), High,
                          B.CreateFAdd(High, Low));
  }

  Value *narrow(IRBuilder<> &B, Pair V, Type *To) {
    const unsigned Fraction = To->isFloatTy() ? 23 : To->isHalfTy() ? 10 : 7;
    const unsigned Bias = To->isHalfTy() ? 15 : 127;
    constexpr uint64_t Sign = UINT64_C(0x8000000000000000);
    constexpr uint64_t Hidden = UINT64_C(0x0010000000000000);
    Value *High = B.CreateBitCast(V.High, B.getInt64Ty());
    Value *Low = B.CreateBitCast(V.Low, B.getInt64Ty());
    Value *Exponent = B.CreateAnd(B.CreateLShr(High, 52), 2047);
    const unsigned Minimum = 1024 - Bias;
    const unsigned Maximum = 1023 + Bias;
    Value *Subnormal = B.CreateICmpULT(Exponent, B.getInt64(Minimum));
    Value *Shift = B.CreateSelect(
        Subnormal, B.CreateSub(B.getInt64(Minimum), Exponent), B.getInt64(0));
    Shift = B.CreateAdd(Shift, B.getInt64(51 - Fraction));
    Value *Valid = B.CreateAnd(B.CreateICmpULE(Shift, B.getInt64(52)),
                               B.CreateICmpULE(Exponent, B.getInt64(Maximum)));
    Value *Half = B.CreateShl(B.getInt64(1), B.CreateAnd(Shift, 63));
    Value *Mask = B.CreateSub(B.CreateShl(Half, 1), B.getInt64(1));
    Value *Digits = B.CreateOr(B.CreateAnd(High, Hidden - 1), Hidden);
    Value *Tie = B.CreateICmpEQ(B.CreateAnd(Digits, Mask), Half);
    // The residual can affect narrowing only when the high component is a tie.
    Value *HasResidual = B.CreateIsNotNull(B.CreateAnd(Low, ~Sign));
    Value *SameSign = B.CreateIsNull(B.CreateAnd(B.CreateXor(High, Low), Sign));
    Value *Step =
        B.CreateSelect(SameSign, B.getInt64(1), B.getInt64(UINT64_MAX));
    Value *Adjust = B.CreateAnd(Valid, B.CreateAnd(Tie, HasResidual));
    Value *Raw = B.CreateSelect(Adjust, B.CreateAdd(High, Step), High);
    return B.CreateFPTrunc(B.CreateBitCast(Raw, B.getDoubleTy()), To);
  }

  Value *fromQuad(IRBuilder<> &B, Value *V) {
    auto *Double = B.getDoubleTy();
    auto *Zero = ConstantFP::getZero(Double);
    Value *High = B.CreateFPTrunc(V, Double);
    Value *HighQuad = B.CreateFPExt(High, V->getType());
    Value *Rest = B.CreateFSub(V, HighQuad);
    Value *Bits = B.CreateBitCast(High, B.getInt64Ty());
    Value *Exponent = B.CreateAnd(Bits, UINT64_C(0x7ff0000000000000));
    Value *Special =
        B.CreateICmpEQ(Exponent, B.getInt64(UINT64_C(0x7ff0000000000000)));
    Value *Low = B.CreateSelect(Special, Zero, B.CreateFPTrunc(Rest, Double));
    return joinRounded(B, {High, Low});
  }

  Value *integerToPair(IRBuilder<> &B, Value *V, bool Signed) {
    auto *Int = B.getIntNTy(128);
    Type *Double = B.getDoubleTy();
    Value *Raw = B.CreateIntCast(V, Int, Signed);
    Value *Negative = Signed ? B.CreateIsNeg(Raw) : B.getFalse();
    Value *Magnitude = B.CreateSelect(Negative, B.CreateNeg(Raw), Raw);
    Value *High = adapx::convertWithRounding(B, Instruction::UIToFP, Magnitude,
                                             Double, B.getInt32(1))
                      ->Result;
    Value *Base = adapx::convertWithRounding(B, Instruction::FPToUI, High, Int,
                                             B.getInt32(0))
                      ->Result;
    Value *Residual = B.CreateSub(Magnitude, Base);
    Value *Low = adapx::convertWithRounding(B, Instruction::SIToFP, Residual,
                                            Double, B.getInt32(1))
                     ->Result;
    return joinRounded(B, {B.CreateSelect(Negative, B.CreateFNeg(High), High),
                           B.CreateSelect(Negative, B.CreateFNeg(Low), Low)});
  }

  Value *pairToInteger(IRBuilder<> &B, Pair V, Type *To) {
    auto *Int = B.getIntNTy(128);
    Value *Negative = B.CreateIsNeg(B.CreateBitCast(V.High, B.getInt64Ty()));
    Value *High = B.CreateSelect(Negative, B.CreateFNeg(V.High), V.High);
    Value *Low = B.CreateSelect(Negative, B.CreateFNeg(V.Low), V.Low);
    auto Base = adapx::convertWithRounding(B, Instruction::FPToUI, High, Int,
                                           B.getInt32(0));
    auto Offset = adapx::convertWithRounding(B, Instruction::FPToSI, Low, Int,
                                             B.getInt32(0));
    Value *BaseIntegral = B.CreateIsNull(Base->Exceptions);
    Value *LowFraction = B.CreateICmpEQ(Offset->Exceptions, B.getInt32(16));
    Value *LowNegative = B.CreateIsNeg(B.CreateBitCast(Low, B.getInt64Ty()));
    // A negative fractional residual crosses an integer high component.
    Value *Borrow =
        B.CreateAnd(BaseIntegral, B.CreateAnd(LowFraction, LowNegative));
    Value *Magnitude = B.CreateSub(B.CreateAdd(Base->Result, Offset->Result),
                                   B.CreateZExt(Borrow, Int));
    return B.CreateTruncOrBitCast(
        B.CreateSelect(Negative, B.CreateNeg(Magnitude), Magnitude), To);
  }

  Value *convert(CastInst &I) {
    Type *From = I.getOperand(0)->getType();
    Type *To = I.getType();
    IRBuilder<> B(&I);
    Value *Input = I.getOperand(0);
    Type *Quad = Type::getFP128Ty(B.getContext());
    if (From->isPPC_FP128Ty()) {
      if (I.getOpcode() == Instruction::BitCast)
        return nullptr;
      Pair Value = split(B, Input);
      if (To->isDoubleTy())
        return Value.High;
      if (To->isIntegerTy() && To->getIntegerBitWidth() <= 128)
        return pairToInteger(B, Value, To);
      if (To->isFloatTy() || To->is16bitFPTy())
        return narrow(B, Value, To);
      if (To == Quad)
        return toQuad(B, Value);
      return B.CreateFPTrunc(toQuad(B, Value), To);
    }
    if (!To->isPPC_FP128Ty())
      return nullptr;
    if (I.getOpcode() == Instruction::FPExt && !From->isX86_FP80Ty()) {
      Value *High =
          From->isDoubleTy() ? Input : B.CreateFPExt(Input, B.getDoubleTy());
      return join(B, {High, ConstantFP::getZero(B.getDoubleTy())});
    }
    switch (I.getOpcode()) {
    case Instruction::UIToFP:
    case Instruction::SIToFP:
      if (From->getIntegerBitWidth() <= 128)
        return integerToPair(B, Input, I.getOpcode() == Instruction::SIToFP);
      return nullptr;
    case Instruction::FPTrunc:
    case Instruction::FPExt:
      return fromQuad(B, From == Quad ? Input : B.CreateFPExt(Input, Quad));
    default:
      return nullptr;
    }
  }

public:
  DoubleDouble(Module &Input, StringMap<Function *> &Routines)
      : M(Input), Bindings(Routines) {}

  bool run() {
    bool Changed = false;
    for (Function &F : M)
      for (Instruction &I : make_early_inc_range(instructions(F))) {
        Value *Result = nullptr;
        if (auto *Cast = dyn_cast<CastInst>(&I)) {
          Result = convert(*Cast);
        } else if (auto *Cmp = dyn_cast<FCmpInst>(&I);
                   Cmp && Cmp->getOperand(0)->getType()->isPPC_FP128Ty()) {
          Result = compare(*Cmp);
        } else if (I.getType()->isPPC_FP128Ty()) {
          switch (I.getOpcode()) {
          case Instruction::FAdd:
            Result = binary(cast<BinaryOperator>(I), "__ibm_double_add");
            break;
          case Instruction::FSub:
            Result = binary(cast<BinaryOperator>(I), "__ibm_double_sub");
            break;
          case Instruction::FMul:
            Result = binary(cast<BinaryOperator>(I), "__ibm_double_mul");
            break;
          case Instruction::FDiv:
            Result = binary(cast<BinaryOperator>(I), "__ibm_double_div");
            break;
          case Instruction::FRem:
            Result = binary(cast<BinaryOperator>(I), "__ibm_double_rem");
            break;
          case Instruction::FNeg: {
            IRBuilder<> B(&I);
            Pair V = split(B, I.getOperand(0));
            Result = join(B, {B.CreateFNeg(V.High), B.CreateFNeg(V.Low)});
            break;
          }
          default:
            break;
          }
        }
        if (Result) {
          I.replaceAllUsesWith(Result);
          I.eraseFromParent();
          Changed = true;
        }
      }
    return Changed;
  }
};
} // namespace

bool adapx::legalizeDoubleDouble(Module &M, StringMap<Function *> &Routines) {
  return DoubleDouble(M, Routines).run();
}
