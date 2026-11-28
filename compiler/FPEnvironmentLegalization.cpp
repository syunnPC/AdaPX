// SPDX-License-Identifier: Apache-2.0

#include "FPEnvironmentLegalization.h"
#include "FPConversionLegalization.h"
#include "FloatOperations.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"

using namespace llvm;

namespace {
constexpr unsigned DefaultRounding = 1;
constexpr unsigned ExceptionOffset = 8;
constexpr unsigned ExceptionMask = 31;
constexpr unsigned TrapOffset = 3;
constexpr unsigned RoundingMask = 7;
constexpr unsigned ModeMask = RoundingMask | (ExceptionMask << TrapOffset);

StringRef binaryRoutine(Type *Ty) {
  if (Ty->isHalfTy())
    return "__roundbinaryhf";
  if (Ty->isBFloatTy())
    return "__roundbinarybf";
  if (Ty->isFloatTy())
    return "__roundbinarysf";
  if (Ty->isDoubleTy())
    return "__roundbinarydf";
  if (Ty->isX86_FP80Ty())
    return "__roundbinaryxf";
  if (Ty->isFP128Ty())
    return "__roundbinarytf";
  return {};
}

std::optional<unsigned> binaryIndex(Intrinsic::ID ID) {
  switch (ID) {
  case Intrinsic::experimental_constrained_fadd:
    return 0;
  case Intrinsic::experimental_constrained_fsub:
    return 1;
  case Intrinsic::experimental_constrained_fmul:
    return 2;
  case Intrinsic::experimental_constrained_fdiv:
    return 3;
  case Intrinsic::experimental_constrained_frem:
    return 4;
  default:
    return std::nullopt;
  }
}

unsigned ieeeRounding(RoundingMode Mode) {
  switch (Mode) {
  case RoundingMode::TowardZero:
    return 0;
  case RoundingMode::NearestTiesToEven:
    return DefaultRounding;
  case RoundingMode::TowardPositive:
    return 2;
  case RoundingMode::TowardNegative:
    return 3;
  case RoundingMode::NearestTiesToAway:
    return 4;
  default:
    llvm_unreachable("rounding mode not determined statically");
  }
}

std::optional<unsigned> conversion(Intrinsic::ID ID) {
  switch (ID) {
  case Intrinsic::experimental_constrained_fpext:
    return Instruction::FPExt;
  case Intrinsic::experimental_constrained_fptrunc:
    return Instruction::FPTrunc;
  case Intrinsic::experimental_constrained_fptosi:
    return Instruction::FPToSI;
  case Intrinsic::experimental_constrained_fptoui:
    return Instruction::FPToUI;
  case Intrinsic::experimental_constrained_sitofp:
    return Instruction::SIToFP;
  case Intrinsic::experimental_constrained_uitofp:
    return Instruction::UIToFP;
  default:
    return std::nullopt;
  }
}

class Environment {
  Module &M;
  StringMap<Function *> &Routines;
  GlobalVariable *Mode = nullptr;
  GlobalVariable *Status = nullptr;

  GlobalVariable *state(GlobalVariable *&Location, unsigned Initial,
                        StringRef Name) {
    if (!Location) {
      auto *Word = Type::getInt32Ty(M.getContext());
      Location =
          new GlobalVariable(M, Word, false, GlobalValue::InternalLinkage,
                             ConstantInt::get(Word, Initial), Name);
      Location->setAlignment(Align(4));
    }
    return Location;
  }

  GlobalVariable *mode() {
    return state(Mode, DefaultRounding, "__adapx.fp.rounding");
  }
  GlobalVariable *status() { return state(Status, 0, "__adapx.fp.exceptions"); }

  Value *loadMode(IRBuilder<> &B) {
    return B.CreateLoad(B.getInt32Ty(), mode());
  }
  Value *loadStatus(IRBuilder<> &B) {
    return B.CreateLoad(B.getInt32Ty(), status());
  }

  Value *roundingValue(IRBuilder<> &B, std::optional<RoundingMode> Rounding) {
    if (Rounding == RoundingMode::Dynamic)
      return B.CreateAnd(loadMode(B), RoundingMask);
    return B.getInt32(Rounding ? ieeeRounding(*Rounding) : DefaultRounding);
  }

  void raise(Instruction &At, IRBuilder<> &B, Value *Flags,
             fp::ExceptionBehavior Behavior) {
    if (Behavior == fp::ebIgnore)
      return;
    B.CreateStore(B.CreateOr(loadStatus(B), Flags), status());
    Value *Enabled = B.CreateLShr(loadMode(B), TrapOffset);
    Value *Trapping = B.CreateIsNotNull(B.CreateAnd(Enabled, Flags));
    Instruction *End = SplitBlockAndInsertIfThen(Trapping, &At, true);
    IRBuilder<> Trap(End);
    Trap.CreateIntrinsic(Intrinsic::trap, ArrayRef<Value *>{});
    B.SetInsertPoint(&At);
  }

  Value *convert(ConstrainedFPIntrinsic &I, unsigned Opcode,
                 fp::ExceptionBehavior Behavior,
                 std::optional<RoundingMode> Rounding) {
    IRBuilder<> B(&I);
    auto Result = adapx::convertWithRounding(
        B, Opcode, I.getArgOperand(0), I.getType(), roundingValue(B, Rounding));
    if (!Result && Behavior == fp::ebIgnore &&
        (!Rounding || Rounding == RoundingMode::NearestTiesToEven) &&
        (I.getType()->isPPC_FP128Ty() ||
         I.getArgOperand(0)->getType()->isPPC_FP128Ty()))
      return B.CreateCast(static_cast<Instruction::CastOps>(Opcode),
                          I.getArgOperand(0), I.getType());
    if (!Result)
      return nullptr;
    raise(I, B, Result->Exceptions, Behavior);
    return Result->Result;
  }

  Value *rounded(ConstrainedFPIntrinsic &I, StringRef Operation,
                 ArrayRef<Value *> Operands, std::optional<unsigned> Opcode,
                 fp::ExceptionBehavior Behavior, Value *Rounding) {
    Type *Ty = I.getType();
    StringRef Typed = binaryRoutine(Ty);
    if (Typed.empty())
      return nullptr;
    std::string Name = ("__round" + Operation + Typed.take_back(2)).str();
    IRBuilder<> B(&I);
    Type *Ptr = B.getPtrTy();
    Type *Word = B.getInt32Ty();
    auto [Entry, Inserted] = Routines.try_emplace(Name, nullptr);
    if (Inserted) {
      SmallVector<Type *> Parameters(Operands.size() + 1, Ptr);
      if (Opcode)
        Parameters.push_back(Word);
      Parameters.append({Word, Ptr});
      auto *Signature = FunctionType::get(B.getVoidTy(), Parameters, false);
      Entry->second = Function::Create(Signature, GlobalValue::ExternalLinkage,
                                       "__adapx.fp.operation", M);
    }

    IRBuilder<> Start(&*I.getFunction()->getEntryBlock().getFirstInsertionPt());
    auto *Bits = B.getIntNTy(Ty->getScalarSizeInBits());
    auto *Result = Start.CreateAlloca(Bits);
    SmallVector<Value *> Arguments{Result};
    for (Value *Operand : Operands) {
      auto *Input = Start.CreateAlloca(Bits);
      B.CreateStore(B.CreateBitCast(Operand, Bits), Input);
      Arguments.push_back(Input);
    }
    if (Opcode)
      Arguments.push_back(B.getInt32(*Opcode));
    auto *Flags = Start.CreateAlloca(Word);
    B.CreateStore(B.getInt32(0), Flags);
    Arguments.append({Rounding, Flags});
    B.CreateCall(Entry->second, Arguments);
    if (Behavior != fp::ebIgnore)
      raise(I, B, B.CreateLoad(Word, Flags), Behavior);
    return B.CreateBitCast(B.CreateLoad(Bits, Result), Ty);
  }

  Value *compare(ConstrainedFPCmpIntrinsic &I, fp::ExceptionBehavior Behavior) {
    IRBuilder<> B(&I);
    Value *A = I.getArgOperand(0);
    Value *C = I.getArgOperand(1);
    if (A->getType()->isPPC_FP128Ty() && Behavior == fp::ebIgnore)
      return B.CreateFCmp(I.getPredicate(), A, C);
    if (binaryRoutine(A->getType()).empty())
      return nullptr;
    if (Behavior != fp::ebIgnore) {
      Value *Raise = B.CreateOr(adapx::isFloatNaN(B, A, !I.isSignaling()),
                                adapx::isFloatNaN(B, C, !I.isSignaling()));
      raise(I, B, B.CreateZExt(Raise, B.getInt32Ty()), Behavior);
    }
    return B.CreateFCmp(I.getPredicate(), A, C);
  }

  Value *roundIntegral(ConstrainedFPIntrinsic &I, RoundingMode Direction,
                       std::optional<RoundingMode> Metadata,
                       fp::ExceptionBehavior Behavior) {
    IRBuilder<> B(&I);
    Value *Selected = roundingValue(
        B, Direction == RoundingMode::Dynamic ? Metadata : Direction);
    auto Rounded =
        adapx::buildFloatRound(B, I.getArgOperand(0), I.getType(), Selected);
    if (!Rounded)
      return nullptr;
    if (Behavior != fp::ebIgnore) {
      Value *Flags = B.CreateZExt(Rounded->Invalid, B.getInt32Ty());
      auto ID = I.getIntrinsicID();
      if (ID == Intrinsic::experimental_constrained_rint ||
          ID == Intrinsic::experimental_constrained_lrint ||
          ID == Intrinsic::experimental_constrained_llrint)
        Flags =
            B.CreateOr(Flags, B.CreateSelect(Rounded->Inexact, B.getInt32(16),
                                             B.getInt32(0)));
      raise(I, B, Flags, Behavior);
    }
    return Rounded->Result;
  }

  Value *minmax(ConstrainedFPIntrinsic &I, fp::ExceptionBehavior Behavior) {
    auto ID = I.getIntrinsicID();
    bool Maximum = ID == Intrinsic::experimental_constrained_maxnum ||
                   ID == Intrinsic::experimental_constrained_maximum;
    bool Propagates = ID == Intrinsic::experimental_constrained_minimum ||
                      ID == Intrinsic::experimental_constrained_maximum;
    if ((!Maximum && !Propagates &&
         ID != Intrinsic::experimental_constrained_minnum) ||
        (binaryRoutine(I.getType()).empty() && !I.getType()->isPPC_FP128Ty()))
      return nullptr;
    IRBuilder<> B(&I);
    Value *A = I.getArgOperand(0);
    Value *C = I.getArgOperand(1);
    if (Behavior != fp::ebIgnore) {
      Value *Invalid = B.CreateOr(adapx::isFloatNaN(B, A, true),
                                  adapx::isFloatNaN(B, C, true));
      raise(I, B, B.CreateZExt(Invalid, B.getInt32Ty()), Behavior);
    }
    return adapx::buildFloatMinMax(B, A, C, Maximum, Propagates);
  }

  Error lowerConstrained(ConstrainedFPIntrinsic &I) {
    if (auto *Vector = dyn_cast<FixedVectorType>(I.getType())) {
      SmallVector<Type *> Overloads;
      if (!Intrinsic::getIntrinsicSignature(I.getCalledFunction(), Overloads))
        return createStringError("invalid constrained vector signature");
      for (Type *&Type : Overloads)
        Type = Type->getScalarType();
      auto *Scalar =
          Intrinsic::getOrInsertDeclaration(&M, I.getIntrinsicID(), Overloads);
      IRBuilder<> B(&I);
      Value *Result = PoisonValue::get(Vector);
      for (unsigned Lane = 0; Lane < Vector->getNumElements(); ++Lane) {
        B.SetInsertPoint(&I);
        SmallVector<Value *> Arguments;
        for (Value *Arg : I.args())
          Arguments.push_back(Arg->getType()->isVectorTy()
                                  ? B.CreateExtractElement(Arg, Lane)
                                  : Arg);
        auto *Call =
            cast<ConstrainedFPIntrinsic>(B.CreateCall(Scalar, Arguments));
        Result = B.CreateInsertElement(Result, Call, Lane);
        if (Error E = lowerConstrained(*Call))
          return E;
      }
      I.replaceAllUsesWith(Result);
      I.eraseFromParent();
      return Error::success();
    }
    auto Behavior = I.getExceptionBehavior();
    if (!Behavior)
      return createStringError(
          "invalid constrained floating-point exception mode");
    auto Rounding = I.getRoundingMode();
    Value *Result = nullptr;
    auto ID = I.getIntrinsicID();
    if (auto Operation = binaryIndex(ID)) {
      IRBuilder<> B(&I);
      if (I.getType()->isPPC_FP128Ty() && *Behavior == fp::ebIgnore &&
          (!Rounding || Rounding == RoundingMode::NearestTiesToEven)) {
        constexpr Instruction::BinaryOps Opcodes[] = {
            Instruction::FAdd, Instruction::FSub, Instruction::FMul,
            Instruction::FDiv, Instruction::FRem};
        Result = B.CreateBinOp(Opcodes[*Operation], I.getArgOperand(0),
                               I.getArgOperand(1));
      } else {
        Result = rounded(I, "binary", {I.getArgOperand(0), I.getArgOperand(1)},
                         Operation, *Behavior, roundingValue(B, Rounding));
      }
    } else if (ID == Intrinsic::experimental_constrained_sqrt ||
               ID == Intrinsic::experimental_constrained_fma ||
               ID == Intrinsic::experimental_constrained_fmuladd) {
      IRBuilder<> B(&I);
      Value *Selected = roundingValue(B, Rounding);
      Value *Left = I.getArgOperand(0);
      if (ID == Intrinsic::experimental_constrained_sqrt) {
        Result = rounded(I, "sqrt", {Left}, std::nullopt, *Behavior, Selected);
      } else {
        Value *Right = I.getArgOperand(1);
        Value *Extra = I.getArgOperand(2);
        if (ID == Intrinsic::experimental_constrained_fma) {
          Result = rounded(I, "fma", {Left, Right, Extra}, std::nullopt,
                           *Behavior, Selected);
        } else if (Value *Product = rounded(
                       I, "binary", {Left, Right},
                       binaryIndex(Intrinsic::experimental_constrained_fmul),
                       *Behavior, Selected)) {
          Result =
              rounded(I, "binary", {Product, Extra},
                      binaryIndex(Intrinsic::experimental_constrained_fadd),
                      *Behavior, Selected);
        }
      }
    } else if (auto Opcode = conversion(I.getIntrinsicID())) {
      Result = convert(I, *Opcode, *Behavior, Rounding);
    } else if (auto *Cmp = dyn_cast<ConstrainedFPCmpIntrinsic>(&I)) {
      Result = compare(*Cmp, *Behavior);
    } else if (auto Direction = adapx::integralRounding(ID)) {
      Result = roundIntegral(I, *Direction, Rounding, *Behavior);
    } else {
      Result = minmax(I, *Behavior);
    }
    if (!Result)
      return createStringError(
          "unsupported constrained floating-point intrinsic: " +
          I.getCalledFunction()->getName());
    I.replaceAllUsesWith(Result);
    I.eraseFromParent();
    return Error::success();
  }

  Error lowerAccess(IntrinsicInst &I) {
    IRBuilder<> B(&I);
    auto ID = I.getIntrinsicID();
    Value *Result = nullptr;
    switch (ID) {
    case Intrinsic::get_rounding:
      Result = B.CreateZExtOrTrunc(B.CreateAnd(loadMode(B), RoundingMask),
                                   I.getType());
      break;
    case Intrinsic::get_fpmode:
      Result = B.CreateZExtOrTrunc(loadMode(B), I.getType());
      break;
    case Intrinsic::get_fpenv:
      if (I.getType()->getIntegerBitWidth() < ExceptionOffset + 5)
        return createStringError(
            "floating-point environment result is too narrow");
      Result = B.CreateZExtOrTrunc(
          B.CreateOr(loadMode(B), B.CreateShl(loadStatus(B), ExceptionOffset)),
          I.getType());
      break;
    case Intrinsic::set_rounding:
    case Intrinsic::set_fpmode:
    case Intrinsic::set_fpenv: {
      Value *Word = B.CreateZExtOrTrunc(I.getArgOperand(0), B.getInt32Ty());
      Value *Selected = B.CreateAnd(
          Word, ID == Intrinsic::set_rounding ? RoundingMask : ModeMask);
      if (ID == Intrinsic::set_rounding)
        Selected = B.CreateOr(
            Selected, B.CreateAnd(loadMode(B), ModeMask & ~RoundingMask));
      B.CreateStore(Selected, mode());
      if (ID == Intrinsic::set_fpenv)
        B.CreateStore(
            B.CreateAnd(B.CreateLShr(Word, ExceptionOffset), ExceptionMask),
            status());
      break;
    }
    case Intrinsic::reset_fpenv:
      B.CreateStore(B.getInt32(0), status());
      [[fallthrough]];
    case Intrinsic::reset_fpmode:
      B.CreateStore(B.getInt32(DefaultRounding), mode());
      break;
    default:
      llvm_unreachable("unexpected floating-point environment operation");
    }
    if (Result)
      I.replaceAllUsesWith(Result);
    I.eraseFromParent();
    return Error::success();
  }

  static bool isEnvironmentAccess(Intrinsic::ID ID) {
    switch (ID) {
    case Intrinsic::get_rounding:
    case Intrinsic::set_rounding:
    case Intrinsic::get_fpenv:
    case Intrinsic::set_fpenv:
    case Intrinsic::reset_fpenv:
    case Intrinsic::get_fpmode:
    case Intrinsic::set_fpmode:
    case Intrinsic::reset_fpmode:
      return true;
    default:
      return false;
    }
  }

public:
  Environment(Module &Input, StringMap<Function *> &Bindings)
      : M(Input), Routines(Bindings) {}

  Expected<bool> run() {
    SmallVector<IntrinsicInst *> Work;
    for (Function &F : M)
      for (Instruction &I : instructions(F))
        if (auto *Call = dyn_cast<IntrinsicInst>(&I))
          if (isa<ConstrainedFPIntrinsic>(Call) ||
              isEnvironmentAccess(Call->getIntrinsicID()))
            Work.push_back(Call);
    for (IntrinsicInst *I : Work) {
      Error E = isa<ConstrainedFPIntrinsic>(I)
                    ? lowerConstrained(cast<ConstrainedFPIntrinsic>(*I))
                    : lowerAccess(*I);
      if (E)
        return E;
    }
    return !Work.empty();
  }
};
} // namespace

Expected<bool> adapx::legalizeFPEnvironment(Module &M,
                                            StringMap<Function *> &Routines) {
  return Environment(M, Routines).run();
}
