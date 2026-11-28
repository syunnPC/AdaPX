// SPDX-License-Identifier: Apache-2.0

#include "FloatLegalization.h"
#include "DoubleDoubleLegalization.h"
#include "ExtendedFloatLegalization.h"
#include "FPEnvironmentLegalization.h"
#include "FloatOperations.h"
#include "Legalization.h"
#include "MathRuntime.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/StringMap.h"
#include "llvm/Analysis/ConstantFolding.h"
#include "llvm/Bitcode/BitcodeReader.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/Linker/Linker.h"
#include "llvm/Support/MemoryBufferRef.h"
#include <optional>

using namespace llvm;

namespace {
constexpr unsigned char RuntimeBitcode[] = {
#include "FloatRuntime.inc"
};

enum class RuntimeOp {
  Add,
  Subtract,
  Multiply,
  Divide,
  Remainder,
  FusedMultiplyAdd,
  Extend,
  Narrow,
  ExtendHalf,
  NarrowHalf,
  NarrowBFloat,
  ToSignedWide,
  ToUnsignedWide,
  FromSignedWide,
  FromUnsignedWide,
};

struct Format {
  unsigned FractionBits;
  unsigned MaxExponent;
  unsigned Bias;
};

Format format(const Type *Ty) {
  if (Ty->isFloatTy())
    return {23, 255, 127};
  if (Ty->isX86_FP80Ty())
    return {63, 32767, 16383};
  return {52, 2047, 1023};
}

Value *exponent(IRBuilder<> &Builder, Value *V) {
  Format F = format(V->getType());
  bool Extended = V->getType()->isX86_FP80Ty();
  Type *Bits = Builder.getIntNTy(Extended               ? 80
                                 : F.FractionBits == 23 ? 32
                                                        : 64);
  Value *Raw = Builder.CreateBitCast(V, Bits);
  Value *Exp = Builder.CreateLShr(Raw, F.FractionBits + (Extended ? 1U : 0U));
  return Builder.CreateAnd(Builder.CreateZExtOrTrunc(Exp, Builder.getInt32Ty()),
                           F.MaxExponent);
}

Value *inside(IRBuilder<> &Builder, Value *E, unsigned Low, unsigned High) {
  Value *Above = Builder.CreateICmpUGE(E, Builder.getInt32(Low));
  Value *Below = Builder.CreateICmpULE(E, Builder.getInt32(High));
  return Builder.CreateAnd(Above, Below);
}

Value *hasIntegerBit(IRBuilder<> &B, Value *V) {
  Value *Raw = B.CreateBitCast(V, B.getIntNTy(80));
  Value *Low = B.CreateTrunc(Raw, B.getInt64Ty());
  return B.CreateIsNeg(Low);
}

bool usesExtendedBinary(RuntimeOp Op, Type *Ty) {
  return Ty->isX86_FP80Ty() && Op <= RuntimeOp::Remainder;
}

Value *canUseGDP(IRBuilder<> &Builder, Instruction &I, RuntimeOp Op) {
  if (I.getType()->isFP128Ty())
    return Builder.getFalse();
  if (Op == RuntimeOp::Remainder || Op == RuntimeOp::FusedMultiplyAdd ||
      Op == RuntimeOp::ExtendHalf || Op == RuntimeOp::NarrowHalf ||
      Op == RuntimeOp::NarrowBFloat || Op == RuntimeOp::ToSignedWide ||
      Op == RuntimeOp::ToUnsignedWide || Op == RuntimeOp::FromSignedWide ||
      Op == RuntimeOp::FromUnsignedWide)
    return Builder.getFalse();
  Value *A = I.getOperand(0);
  Format F = format(A->getType());
  Value *EA = exponent(Builder, A);
  if (Op == RuntimeOp::Extend)
    return inside(Builder, EA, 1, F.MaxExponent - 1);
  if (Op == RuntimeOp::Narrow) {
    const Format Result = format(I.getType());
    unsigned BiasDelta = F.Bias - Result.Bias;
    return inside(Builder, EA, BiasDelta + 1,
                  BiasDelta + Result.MaxExponent - 2);
  }
  Value *Other = I.getOperand(1);
  Value *EB = exponent(Builder, Other);
  Value *Inputs = Builder.getTrue();
  if (A->getType()->isX86_FP80Ty())
    Inputs = Builder.CreateAnd(hasIntegerBit(Builder, A),
                               hasIntegerBit(Builder, Other));
  if (Op == RuntimeOp::Add || Op == RuntimeOp::Subtract) {
    // Cancellation can consume an entire significand.
    unsigned Minimum = F.FractionBits + 2;
    unsigned Maximum = F.MaxExponent - 2;
    return Builder.CreateAnd(
        Inputs, Builder.CreateAnd(inside(Builder, EA, Minimum, Maximum),
                                  inside(Builder, EB, Minimum, Maximum)));
  }

  Value *Estimate = Op == RuntimeOp::Multiply
                        ? Builder.CreateSub(Builder.CreateAdd(EA, EB),
                                            Builder.getInt32(F.Bias))
                        : Builder.CreateAdd(Builder.CreateSub(EA, EB),
                                            Builder.getInt32(F.Bias));
  Value *BothNormal =
      Builder.CreateAnd(inside(Builder, EA, 1, F.MaxExponent - 1),
                        inside(Builder, EB, 1, F.MaxExponent - 1));
  return Builder.CreateAnd(
      Inputs, Builder.CreateAnd(
                  BothNormal, inside(Builder, Estimate, 2, F.MaxExponent - 3)));
}

StringRef builtinName(RuntimeOp Op, Type *Operand, Type *Result) {
  if (usesExtendedBinary(Op, Result))
    return "__binaryxf4";
  switch (Op) {
  case RuntimeOp::Add:
  case RuntimeOp::Subtract:
    return Operand->isFloatTy() ? "__addsf3" : "__adddf3";
  case RuntimeOp::Multiply:
    return Operand->isFloatTy() ? "__mulsf3" : "__muldf3";
  case RuntimeOp::Divide:
    return Operand->isFloatTy() ? "__divsf3" : "__divdf3";
  case RuntimeOp::Remainder:
    return Operand->isFloatTy() ? "__modsf3" : "__moddf3";
  case RuntimeOp::FusedMultiplyAdd:
    if (Result->isHalfTy())
      return "__fmahf4";
    if (Result->isBFloatTy())
      return "__fmabf4";
    return Result->isFloatTy() ? "__fmasf4" : "__fmadf4";
  case RuntimeOp::Extend:
    return "__extendsfdf2";
  case RuntimeOp::Narrow:
    return "__truncdfsf2";
  case RuntimeOp::ExtendHalf:
    return Result->isFloatTy() ? "__extendhfsf2" : "__extendhfdf2";
  case RuntimeOp::NarrowHalf:
    return Operand->isFloatTy() ? "__truncsfhf2" : "__truncdfhf2";
  case RuntimeOp::NarrowBFloat:
    return Operand->isFloatTy() ? "__truncsfbf2" : "__truncdfbf2";
  case RuntimeOp::ToSignedWide:
    return Operand->isFloatTy() ? "__fixsfdi" : "__fixdfdi";
  case RuntimeOp::ToUnsignedWide:
    return Operand->isFloatTy() ? "__fixunssfdi" : "__fixunsdfdi";
  case RuntimeOp::FromSignedWide:
    return Result->isFloatTy() ? "__floatdisf" : "__floatdidf";
  case RuntimeOp::FromUnsignedWide:
    return Result->isFloatTy() ? "__floatundisf" : "__floatundidf";
  }
  llvm_unreachable("unknown floating operation");
}

std::string privateName(StringRef Name) {
  return (Twine("__adapx_float_") + Name.drop_front(2)).str();
}

void replaceWithPath(Instruction &I, Value *Native, FunctionCallee Fallback,
                     RuntimeOp Op) {
  BasicBlock *Entry = I.getParent();
  BasicBlock *Join = Entry->splitBasicBlock(I.getIterator(), "fp.done");
  Function *F = Entry->getParent();
  BasicBlock *Hardware =
      BasicBlock::Create(I.getContext(), "fp.native", F, Join);
  BasicBlock *Software = BasicBlock::Create(I.getContext(), "fp.soft", F, Join);
  Entry->getTerminator()->eraseFromParent();
  IRBuilder<>(Entry).CreateCondBr(Native, Hardware, Software);
  I.moveBefore(*Hardware, Hardware->end());
  IRBuilder<>(Hardware).CreateBr(Join);

  IRBuilder<> Builder(Software);
  SmallVector<Value *, 2> Args;
  Args.push_back(I.getOperand(0));
  if (I.getNumOperands() == 2) {
    Value *Right = I.getOperand(1);
    if (Op == RuntimeOp::Subtract && !usesExtendedBinary(Op, I.getType()))
      Right = Builder.CreateFNeg(Right);
    Args.push_back(Right);
  }
  if (usesExtendedBinary(Op, I.getType()))
    Args.push_back(Builder.getInt32(static_cast<unsigned>(Op)));
  Value *Soft = Builder.CreateCall(Fallback, Args);
  Builder.CreateBr(Join);

  Builder.SetInsertPoint(Join, Join->begin());
  PHINode *Result = Builder.CreatePHI(I.getType(), 2);
  I.replaceAllUsesWith(Result);
  Result->addIncoming(&I, Hardware);
  Result->addIncoming(Soft, Software);
}

Value *extendSmallFloat(IRBuilder<> &Builder, Value *V, Type *To) {
  if (V->getType()->isHalfTy())
    return Builder.CreateFPExt(V, To);
  Value *Raw = Builder.CreateBitCast(V, Builder.getInt16Ty());
  Value *Word =
      Builder.CreateShl(Builder.CreateZExt(Raw, Builder.getInt32Ty()), 16);
  Value *Single = Builder.CreateBitCast(Word, Builder.getFloatTy());
  return To->isFloatTy() ? Single : Builder.CreateFPExt(Single, To);
}

void guardSquareRoot(IntrinsicInst &I) {
  IRBuilder<> Builder(&I);
  Type *Ty = I.getType();
  Format F = format(Ty);
  const unsigned Bits = Ty->isFloatTy() ? 32 : 64;
  const unsigned Scale = (F.FractionBits + 2) & ~1U;
  const APInt Sign = APInt::getSignMask(Bits);
  const APInt Infinity = APInt(Bits, F.MaxExponent) << F.FractionBits;
  const APInt Quiet = APInt::getOneBitSet(Bits, F.FractionBits - 1);
  const APInt Implicit = APInt::getOneBitSet(Bits, F.FractionBits);
  Value *Raw =
      Builder.CreateBitCast(I.getArgOperand(0), Builder.getIntNTy(Bits));
  Value *Magnitude = Builder.CreateAnd(Raw, ~Sign);
  Value *IsZero = Builder.CreateIsNull(Magnitude);
  Value *IsNaN = Builder.CreateICmpUGT(Magnitude, Builder.getInt(Infinity));
  Value *IsNegative = Builder.CreateICmpSLT(Raw, Builder.getIntN(Bits, 0));
  Value *Exceptional = Builder.CreateOr(
      Builder.CreateOr(IsZero, IsNegative),
      Builder.CreateICmpUGE(Magnitude, Builder.getInt(Infinity)));
  Value *Invalid = Builder.CreateAnd(IsNegative, Builder.CreateNot(IsZero));
  Value *SpecialBits = Builder.CreateSelect(
      IsNaN, Builder.CreateOr(Raw, Quiet),
      Builder.CreateSelect(Invalid, Builder.getInt(Infinity | Quiet), Raw));
  Value *Special = Builder.CreateBitCast(SpecialBits, Ty);

  Value *Subnormal = Builder.CreateICmpULT(Magnitude, Builder.getInt(Implicit));
  auto &Context = I.getContext();
  BasicBlock *Entry = I.getParent();
  Function *Parent = Entry->getParent();
  BasicBlock *Join = Entry->splitBasicBlock(I.getIterator(), "sqrt.done");
  BasicBlock *Compute =
      BasicBlock::Create(Context, "sqrt.native", Parent, Join);
  Entry->getTerminator()->eraseFromParent();
  IRBuilder<>(Entry).CreateCondBr(Exceptional, Join, Compute);
  Builder.SetInsertPoint(Join, Join->begin());
  PHINode *Result = Builder.CreatePHI(Ty, 2);
  I.replaceAllUsesWith(Result);

  Builder.SetInsertPoint(Compute);
  Value *Leading = Builder.CreateIntrinsic(Intrinsic::ctlz, {Raw->getType()},
                                           {Magnitude, Builder.getFalse()});
  Value *MSB = Builder.CreateSub(Builder.getIntN(Bits, Bits - 1), Leading);
  Value *Shift = Builder.CreateSub(Builder.getIntN(Bits, F.FractionBits), MSB);
  Value *Fraction =
      Builder.CreateAnd(Builder.CreateShl(Magnitude, Shift), Implicit - 1);
  Value *ScaledExponent =
      Builder.CreateAdd(MSB, Builder.getIntN(Bits, 1 + Scale - F.FractionBits));
  Value *Scaled = Builder.CreateOr(
      Builder.CreateShl(ScaledExponent, F.FractionBits), Fraction);
  Value *RootInput =
      Builder.CreateBitCast(Builder.CreateSelect(Subnormal, Scaled, Raw), Ty);
  I.moveBefore(*Compute, Compute->end());
  I.setArgOperand(0, RootInput);
  Builder.SetInsertPoint(Compute);
  Value *RootBits = Builder.CreateBitCast(&I, Raw->getType());
  const APInt Adjustment = APInt(Bits, Scale / 2) << F.FractionBits;
  Value *Corrected = Builder.CreateSub(RootBits, Builder.getInt(Adjustment));
  Value *Root = Builder.CreateBitCast(
      Builder.CreateSelect(Subnormal, Corrected, RootBits), Ty);
  Builder.CreateBr(Join);

  Result->addIncoming(Special, Entry);
  Result->addIncoming(Root, Compute);
}

bool prepareSquareRoots(Module &M) {
  SmallVector<IntrinsicInst *> Roots;
  for (Function &F : M)
    for (Instruction &I : instructions(F))
      if (auto *Call = dyn_cast<IntrinsicInst>(&I))
        if (Call->getIntrinsicID() == Intrinsic::sqrt &&
            (I.getType()->isFloatTy() || I.getType()->isDoubleTy()))
          Roots.push_back(Call);
  for (IntrinsicInst *Root : Roots)
    guardSquareRoot(*Root);
  return !Roots.empty();
}

void expandMultiplyAdd(Module &M) {
  for (Function &F : M)
    for (BasicBlock &BB : F)
      for (Instruction &I : make_early_inc_range(BB)) {
        auto *Call = dyn_cast<IntrinsicInst>(&I);
        if (!Call || Call->getIntrinsicID() != Intrinsic::fmuladd)
          continue;
        IRBuilder<> Builder(Call);
        Value *Product =
            Builder.CreateFMul(Call->getArgOperand(0), Call->getArgOperand(1));
        Value *Result = Builder.CreateFAdd(Product, Call->getArgOperand(2));
        Call->replaceAllUsesWith(Result);
        Call->eraseFromParent();
      }
}

void promoteSmallFloats(Module &M) {
  for (Function &F : M) {
    for (BasicBlock &BB : F) {
      for (Instruction &I : make_early_inc_range(BB)) {
        IRBuilder<> Builder(&I);
        Type *Result = I.getType();
        Type *Input =
            I.getNumOperands() == 0 ? nullptr : I.getOperand(0)->getType();
        Value *Replacement = nullptr;
        switch (I.getOpcode()) {
        case Instruction::Call:
          if (auto *Call = dyn_cast<IntrinsicInst>(&I)) {
            if (Call->getIntrinsicID() == Intrinsic::sqrt &&
                Result->is16bitFPTy()) {
              Type *Working = Result->isHalfTy() ? Builder.getFloatTy()
                                                 : Builder.getDoubleTy();
              Value *Argument =
                  extendSmallFloat(Builder, Call->getArgOperand(0), Working);
              Value *Root =
                  Builder.CreateUnaryIntrinsic(Intrinsic::sqrt, Argument);
              Replacement = Builder.CreateFPTrunc(Root, Result);
            }
          }
          break;
        case Instruction::FAdd:
        case Instruction::FSub:
        case Instruction::FMul:
        case Instruction::FDiv:
        case Instruction::FRem:
          if (Result->is16bitFPTy()) {
            Type *Working = Result->isHalfTy() ? Builder.getFloatTy()
                                               : Builder.getDoubleTy();
            Value *A = extendSmallFloat(Builder, I.getOperand(0), Working);
            Value *B = extendSmallFloat(Builder, I.getOperand(1), Working);
            Value *Wide = Builder.CreateBinOp(
                static_cast<Instruction::BinaryOps>(I.getOpcode()), A, B);
            Replacement = Builder.CreateFPTrunc(Wide, Result);
          }
          break;
        case Instruction::FCmp:
          if (Input->is16bitFPTy()) {
            Value *A = extendSmallFloat(Builder, I.getOperand(0),
                                        Builder.getFloatTy());
            Value *B = extendSmallFloat(Builder, I.getOperand(1),
                                        Builder.getFloatTy());
            Replacement =
                Builder.CreateFCmp(cast<FCmpInst>(I).getPredicate(), A, B);
          }
          break;
        case Instruction::FPExt:
          if (Input->isBFloatTy() &&
              (Result->isFloatTy() || Result->isDoubleTy()))
            Replacement = extendSmallFloat(Builder, I.getOperand(0), Result);
          break;
        case Instruction::FPToUI:
        case Instruction::FPToSI:
          if (Input->is16bitFPTy()) {
            Value *Wide = extendSmallFloat(Builder, I.getOperand(0),
                                           Builder.getFloatTy());
            Replacement = Builder.CreateCast(
                static_cast<Instruction::CastOps>(I.getOpcode()), Wide, Result);
          }
          break;
        case Instruction::UIToFP:
        case Instruction::SIToFP:
          if (Result->is16bitFPTy()) {
            Value *Wide = Builder.CreateCast(
                static_cast<Instruction::CastOps>(I.getOpcode()),
                I.getOperand(0), Builder.getDoubleTy());
            Replacement = Builder.CreateFPTrunc(Wide, Result);
          }
          break;
        default:
          break;
        }
        if (Replacement) {
          I.replaceAllUsesWith(Replacement);
          I.eraseFromParent();
        }
      }
    }
  }
}

void addSoftwarePaths(Module &M, StringMap<Function *> &Routines) {
  SmallVector<Instruction *> Work;
  for (Function &F : M)
    if (!F.isDeclaration())
      for (Instruction &I : instructions(F))
        if (I.getType()->is16bitFPTy() || I.getType()->isFloatTy() ||
            I.getType()->isDoubleTy() || I.getType()->isX86_FP80Ty() ||
            I.getType()->isFP128Ty() || I.getType()->isIntegerTy(64))
          Work.push_back(&I);

  for (Instruction *I : Work) {
    std::optional<RuntimeOp> Op;
    switch (I->getOpcode()) {
    case Instruction::Call:
      if (const auto *Call = dyn_cast<IntrinsicInst>(I))
        if (Call->getIntrinsicID() == Intrinsic::fma &&
            !I->getType()->isX86_FP80Ty() && !I->getType()->isFP128Ty())
          Op = RuntimeOp::FusedMultiplyAdd;
      break;
    case Instruction::FAdd:
      Op = RuntimeOp::Add;
      break;
    case Instruction::FSub:
      Op = RuntimeOp::Subtract;
      break;
    case Instruction::FMul:
      Op = RuntimeOp::Multiply;
      break;
    case Instruction::FDiv:
      Op = RuntimeOp::Divide;
      break;
    case Instruction::FRem:
      Op = RuntimeOp::Remainder;
      break;
    case Instruction::FPToSI:
    case Instruction::FPToUI:
      if (I->getType()->isIntegerTy(64) &&
          (I->getOperand(0)->getType()->isFloatTy() ||
           I->getOperand(0)->getType()->isDoubleTy()))
        Op = I->getOpcode() == Instruction::FPToSI ? RuntimeOp::ToSignedWide
                                                   : RuntimeOp::ToUnsignedWide;
      break;
    case Instruction::SIToFP:
    case Instruction::UIToFP:
      if (I->getOperand(0)->getType()->isIntegerTy(64) &&
          !I->getType()->isX86_FP80Ty() && !I->getType()->isFP128Ty())
        Op = I->getOpcode() == Instruction::SIToFP
                 ? RuntimeOp::FromSignedWide
                 : RuntimeOp::FromUnsignedWide;
      break;
    case Instruction::FPExt:
      if (I->getOperand(0)->getType()->isHalfTy() &&
          (I->getType()->isFloatTy() || I->getType()->isDoubleTy()))
        Op = RuntimeOp::ExtendHalf;
      else if (I->getOperand(0)->getType()->isFloatTy() &&
               I->getType()->isDoubleTy())
        Op = RuntimeOp::Extend;
      break;
    case Instruction::FPTrunc:
      if (I->getOperand(0)->getType()->isFloatTy() ||
          I->getOperand(0)->getType()->isDoubleTy()) {
        if (I->getType()->isHalfTy())
          Op = RuntimeOp::NarrowHalf;
        else if (I->getType()->isBFloatTy())
          Op = RuntimeOp::NarrowBFloat;
        else if (I->getType()->isFloatTy())
          Op = RuntimeOp::Narrow;
      }
      break;
    default:
      break;
    }
    if (!Op)
      continue;
    if (Constant *Folded = ConstantFoldInstruction(I, M.getDataLayout())) {
      I->replaceAllUsesWith(Folded);
      I->eraseFromParent();
      continue;
    }
    if (I->getType()->isFP128Ty() && *Op <= RuntimeOp::Remainder) {
      IRBuilder<> B(I);
      Type *Ptr = B.getPtrTy();
      Type *Int = B.getIntNTy(128);
      auto [Entry, Inserted] = Routines.try_emplace("__binarytf4", nullptr);
      if (Inserted) {
        auto *Signature = FunctionType::get(
            B.getVoidTy(), {Ptr, Ptr, Ptr, B.getInt32Ty()}, false);
        Entry->second =
            Function::Create(Signature, GlobalValue::ExternalLinkage,
                             privateName("__binarytf4"), M);
      }
      IRBuilder<> AtEntry(
          &*I->getFunction()->getEntryBlock().getFirstInsertionPt());
      auto *Result = AtEntry.CreateAlloca(Int);
      auto *Left = AtEntry.CreateAlloca(Int);
      auto *Right = AtEntry.CreateAlloca(Int);
      B.CreateStore(B.CreateBitCast(I->getOperand(0), Int), Left);
      B.CreateStore(B.CreateBitCast(I->getOperand(1), Int), Right);
      B.CreateCall(Entry->second, {Result, Left, Right,
                                   B.getInt32(static_cast<unsigned>(*Op))});
      I->replaceAllUsesWith(
          B.CreateBitCast(B.CreateLoad(Int, Result), I->getType()));
      I->eraseFromParent();
      continue;
    }
    IRBuilder<> Builder(I);
    Value *Native = I->getFunction()->hasFnAttribute("adapx.math.runtime")
                        ? Builder.getFalse()
                        : canUseGDP(Builder, *I, *Op);
    if (auto *Known = dyn_cast<ConstantInt>(Native); Known && Known->isOne())
      continue;
    SmallVector<Value *, 3> Args;
    if (auto *Call = dyn_cast<CallBase>(I))
      Args.append(Call->arg_begin(), Call->arg_end());
    else
      Args.append(I->op_begin(), I->op_end());
    Type *Arg = Args.front()->getType();
    bool NarrowFMA = *Op == RuntimeOp::FusedMultiplyAdd && Arg->is16bitFPTy();
    Type *Param =
        *Op == RuntimeOp::ExtendHalf || NarrowFMA ? Builder.getInt16Ty() : Arg;
    Type *Return = *Op == RuntimeOp::NarrowHalf || NarrowFMA
                       ? Builder.getInt16Ty()
                       : I->getType();
    SmallVector<Type *, 3> ArgumentTypes(Args.size(), Param);
    bool ExtendedBinary = usesExtendedBinary(*Op, I->getType());
    if (ExtendedBinary)
      ArgumentTypes.push_back(Builder.getInt32Ty());
    auto *Signature = FunctionType::get(Return, ArgumentTypes, false);
    StringRef Name = builtinName(*Op, Arg, I->getType());
    auto [Entry, Inserted] = Routines.try_emplace(Name, nullptr);
    if (Inserted)
      Entry->second = Function::Create(Signature, GlobalValue::ExternalLinkage,
                                       privateName(Name), M);
    Function *Soft = Entry->second;
    if (isa<ConstantInt>(Native)) {
      if (*Op == RuntimeOp::Subtract && !ExtendedBinary)
        Args[1] = Builder.CreateFNeg(Args[1]);
      if (Param != Arg)
        for (Value *&V : Args)
          V = Builder.CreateBitCast(V, Param);
      if (ExtendedBinary)
        Args.push_back(Builder.getInt32(static_cast<unsigned>(*Op)));
      Value *Value = Builder.CreateCall(Soft, Args);
      if (Return != I->getType())
        Value = Builder.CreateBitCast(Value, I->getType());
      I->replaceAllUsesWith(Value);
      I->eraseFromParent();
    } else {
      replaceWithPath(*I, Native, Soft, *Op);
    }
  }
}
} // namespace

Expected<bool> adapx::legalizeFloats(Module &M) {
  StringMap<Function *> Routines;
  auto Environment = legalizeFPEnvironment(M, Routines);
  if (!Environment)
    return Environment.takeError();
  auto Math = legalizeMathRuntime(M);
  if (!Math)
    return Math.takeError();
  expandMultiplyAdd(M);
  const bool Intrinsics = legalizeFloatIntrinsics(M);
  const bool DoubleDouble = legalizeDoubleDouble(M, Routines);
  promoteSmallFloats(M);
  const bool ExtendedCasts = legalizeExtendedFloatCasts(M);
  const bool SquareRoots = prepareSquareRoots(M);
  addSoftwarePaths(M, Routines);
  if (Routines.empty())
    return *Math || *Environment || SquareRoots || ExtendedCasts ||
           Intrinsics || DoubleDouble;

  StringRef Data(reinterpret_cast<const char *>(RuntimeBitcode),
                 sizeof RuntimeBitcode);
  auto Runtime = parseBitcodeFile(MemoryBufferRef(Data, "AdaPX float runtime"),
                                  M.getContext());
  if (!Runtime)
    return Runtime.takeError();
  adapx::setRuntimeTarget(**Runtime, M);
  for (Function &F : **Runtime) {
    if (F.isDeclaration())
      continue;
    auto Entry = Routines.find(F.getName());
    if (Entry != Routines.end())
      F.setName(Entry->second->getName());
    else
      F.setName(privateName(F.getName()));
  }
  if (Linker::linkModules(M, std::move(*Runtime),
                          Linker::Flags::LinkOnlyNeeded))
    return createStringError("could not link the AdaPX floating-point runtime");
  return true;
}
