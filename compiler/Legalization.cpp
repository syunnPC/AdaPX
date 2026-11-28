// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/bit.h"
#include "llvm/Analysis/CGSCCPassManager.h"
#include "llvm/Analysis/TargetTransformInfo.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Transforms/Coroutines/CoroCleanup.h"
#include "llvm/Transforms/Coroutines/CoroEarly.h"
#include "llvm/Transforms/Coroutines/CoroSplit.h"
#include "llvm/Transforms/Scalar/DCE.h"
#include "llvm/Transforms/Scalar/InstSimplifyPass.h"
#include "llvm/Transforms/Scalar/LowerConstantIntrinsics.h"
#include "llvm/Transforms/Scalar/LowerExpectIntrinsic.h"
#include "llvm/Transforms/Scalar/SROA.h"
#include "llvm/Transforms/Scalar/Scalarizer.h"
#include "llvm/Transforms/Utils/LowerMemIntrinsics.h"
#include "llvm/Transforms/Utils/LowerSwitch.h"

using namespace llvm;

namespace {
struct Analyses {
  LoopAnalysisManager Loops;
  FunctionAnalysisManager Functions;
  CGSCCAnalysisManager CallGraph;
  ModuleAnalysisManager Modules;

  Analyses() {
    PassBuilder Builder;
    Builder.registerModuleAnalyses(Modules);
    Builder.registerCGSCCAnalyses(CallGraph);
    Builder.registerFunctionAnalyses(Functions);
    Builder.registerLoopAnalyses(Loops);
    Builder.crossRegisterProxies(Loops, Functions, CallGraph, Modules);
  }
};

Value *overflow(IRBuilder<> &B, BinaryOpIntrinsic &I) {
  Value *A = I.getLHS(), *C = I.getRHS();
  auto Op = I.getBinaryOp();
  Type *T = A->getType();
  unsigned Bits = T->getIntegerBitWidth();
  Value *Result = B.CreateBinOp(Op, A, C);
  Value *Flag;
  if (Op == Instruction::Mul) {
    Type *Wide = B.getIntNTy(2 * Bits);
    Value *Full = B.CreateMul(B.CreateIntCast(A, Wide, I.isSigned()),
                              B.CreateIntCast(C, Wide, I.isSigned()));
    Flag = B.CreateICmpNE(Full, B.CreateIntCast(Result, Wide, I.isSigned()));
  } else if (!I.isSigned()) {
    Flag = Op == Instruction::Add ? B.CreateICmpULT(Result, A)
                                  : B.CreateICmpULT(A, C);
  } else {
    Value *Signs = B.CreateXor(Op == Instruction::Add ? Result : A, C);
    Flag = B.CreateIsNeg(B.CreateAnd(Signs, B.CreateXor(Result, A)));
  }
  if (isa<WithOverflowInst>(I)) {
    Value *Pair = B.CreateInsertValue(PoisonValue::get(I.getType()), Result, 0);
    return B.CreateInsertValue(Pair, Flag, 1);
  }
  Value *Limit;
  if (I.isSigned())
    Limit = B.CreateSelect(B.CreateIsNeg(A),
                           B.getInt(APInt::getSignedMinValue(Bits)),
                           B.getInt(APInt::getSignedMaxValue(Bits)));
  else
    Limit = B.getInt(Op == Instruction::Add ? APInt::getAllOnes(Bits)
                                            : APInt::getZero(Bits));
  return B.CreateSelect(Flag, Limit, Result);
}

Value *popCount(IRBuilder<> &B, Value *V) {
  const unsigned Bits = V->getType()->getIntegerBitWidth();
  for (unsigned K = 1; K < Bits; K *= 2) {
    APInt Mask(Bits, 0);
    for (unsigned I = 0; I < Bits; I += 2 * K)
      Mask.setBits(I, std::min(Bits, I + K));
    V = B.CreateAdd(B.CreateAnd(V, Mask),
                    B.CreateAnd(B.CreateLShr(V, K), Mask));
  }
  return V;
}

Value *bitsIntrinsic(IRBuilder<> &B, IntrinsicInst &I) {
  Value *V = I.getArgOperand(0);
  Type *Ty = V->getType();
  if (!Ty->isIntegerTy())
    return nullptr;
  unsigned Bits = Ty->getIntegerBitWidth();
  switch (I.getIntrinsicID()) {
  case Intrinsic::ctpop:
    return popCount(B, V);
  case Intrinsic::ctlz:
    for (unsigned K = 1; K < Bits; K *= 2)
      V = B.CreateOr(V, B.CreateLShr(V, K));
    return popCount(B, B.CreateNot(V));
  case Intrinsic::cttz:
    return popCount(B, B.CreateAnd(B.CreateNot(V),
                                   B.CreateSub(V, ConstantInt::get(Ty, 1))));
  case Intrinsic::bswap:
  case Intrinsic::bitreverse: {
    const unsigned Width = I.getIntrinsicID() == Intrinsic::bswap ? 8 : 1;
    Value *Result = ConstantInt::get(Ty, 0);
    for (unsigned K = 0; K < Bits; K += Width) {
      Value *Part =
          B.CreateAnd(B.CreateLShr(V, K), APInt::getLowBitsSet(Bits, Width));
      Result = B.CreateOr(Result, B.CreateShl(Part, Bits - Width - K));
    }
    return Result;
  }
  case Intrinsic::fshl:
  case Intrinsic::fshr: {
    Value *Other = I.getArgOperand(1);
    Value *N = ConstantInt::get(Ty, Bits);
    Value *Count = B.CreateURem(I.getArgOperand(2), N);
    Value *Opposite = B.CreateSub(N, Count);
    bool Left = I.getIntrinsicID() == Intrinsic::fshl;
    Value *Merged = B.CreateOr(B.CreateShl(V, Left ? Count : Opposite),
                               B.CreateLShr(Other, Left ? Opposite : Count));
    return B.CreateSelect(B.CreateIsNull(Count), Left ? V : Other, Merged);
  }
  default:
    return nullptr;
  }
}

void expandIntrinsics(Function &F, const TargetTransformInfo &TTI) {
  SmallVector<IntrinsicInst *> Intrinsics;
  for (Instruction &I : instructions(F))
    if (auto *Call = dyn_cast<IntrinsicInst>(&I))
      Intrinsics.push_back(Call);

  for (IntrinsicInst *I : Intrinsics) {
    IRBuilder<> Builder(I);
    Value *Replacement = nullptr;
    if (auto *Copy = dyn_cast<MemCpyInst>(I)) {
      expandMemCpyAsLoop(Copy, TTI);
    } else if (auto *Move = dyn_cast<MemMoveInst>(I)) {
      if (!expandMemMoveAsLoop(Move, TTI))
        continue;
    } else if (auto *Set = dyn_cast<MemSetInst>(I)) {
      expandMemSetAsLoop(Set);
    } else if (auto *Checked = dyn_cast<BinaryOpIntrinsic>(I);
               Checked && Checked->getLHS()->getType()->isIntegerTy()) {
      Replacement = overflow(Builder, *Checked);
    } else if (auto *Ordering = dyn_cast<CmpIntrinsic>(I)) {
      Value *LHS = Ordering->getLHS();
      Value *RHS = Ordering->getRHS();
      auto ExtendComparison = [&](CmpInst::Predicate Predicate) {
        return Builder.CreateZExt(Builder.CreateICmp(Predicate, LHS, RHS),
                                  I->getType());
      };
      Value *Greater = ExtendComparison(Ordering->getGTPredicate());
      Value *Less = ExtendComparison(Ordering->getLTPredicate());
      Replacement = Builder.CreateSub(Greater, Less);
    } else if (auto *MinMax = dyn_cast<MinMaxIntrinsic>(I)) {
      Value *A = I->getArgOperand(0);
      Value *B = I->getArgOperand(1);
      Replacement = Builder.CreateSelect(
          Builder.CreateICmp(MinMax->getPredicate(), A, B), A, B);
    } else {
      switch (I->getIntrinsicID()) {
      case Intrinsic::copysign:
      case Intrinsic::fabs: {
        Type *Ty = I->getType();
        if (!Ty->isFloatTy() && !Ty->isDoubleTy())
          continue;
        unsigned Bits = Ty->isFloatTy() ? 32 : 64;
        Value *Raw =
            Builder.CreateBitCast(I->getArgOperand(0), Builder.getIntNTy(Bits));
        APInt Max = APInt::getSignedMaxValue(Bits);
        Value *Magnitude = Builder.CreateAnd(Raw, Max);
        if (I->getIntrinsicID() == Intrinsic::copysign) {
          Value *Sign =
              Builder.CreateBitCast(I->getArgOperand(1), Raw->getType());
          Magnitude =
              Builder.CreateOr(Magnitude, Builder.CreateAnd(Sign, ~Max));
        }
        Replacement = Builder.CreateBitCast(Magnitude, Ty);
        break;
      }
      case Intrinsic::abs: {
        Value *A = I->getArgOperand(0);
        Replacement = Builder.CreateSelect(Builder.CreateIsNeg(A),
                                           Builder.CreateNeg(A), A);
        break;
      }
      case Intrinsic::load_relative: {
        Value *Base = I->getArgOperand(0);
        Value *Slot =
            Builder.CreateGEP(Builder.getInt8Ty(), Base, I->getArgOperand(1));
        Value *Offset =
            Builder.CreateAlignedLoad(Builder.getInt32Ty(), Slot, Align(1));
        Replacement = Builder.CreateGEP(Builder.getInt8Ty(), Base, Offset);
        break;
      }
      case Intrinsic::threadlocal_address:
        Replacement = I->getArgOperand(0);
        break;
      case Intrinsic::arithmetic_fence: {
        IRBuilder<> Entry(&*F.getEntryBlock().getFirstInsertionPt());
        auto *Slot = Entry.CreateAlloca(I->getType());
        Builder.CreateStore(I->getArgOperand(0), Slot, true);
        Replacement = Builder.CreateLoad(I->getType(), Slot, true);
        break;
      }
      case Intrinsic::ptrmask: {
        Value *Base = I->getArgOperand(0);
        auto *Index = F.getDataLayout().getIndexType(Base->getType());
        Value *Bits = Builder.CreatePtrToInt(Base, Index);
        Value *Mask = Builder.CreateSExtOrTrunc(I->getArgOperand(1), Index);
        Value *Delta = Builder.CreateSub(Builder.CreateAnd(Bits, Mask), Bits);
        Replacement = Builder.CreateGEP(Builder.getInt8Ty(), Base, Delta);
        break;
      }
      case Intrinsic::sideeffect:
      case Intrinsic::clear_cache:
        Builder.CreateCall(F.getParent()->getOrInsertFunction(
            "__adapx.compiler.barrier", Builder.getVoidTy()));
        break;
      case Intrinsic::prefetch:
        break;
      case Intrinsic::invariant_start:
        Replacement = Constant::getNullValue(I->getType());
        break;
      case Intrinsic::strip_invariant_group:
      case Intrinsic::launder_invariant_group:
        Replacement = I->getArgOperand(0);
        break;
      case Intrinsic::invariant_end:
      case Intrinsic::experimental_noalias_scope_decl:
      case Intrinsic::lifetime_start:
      case Intrinsic::lifetime_end:
      case Intrinsic::assume:
        break;
      default:
        if (!I->arg_empty())
          Replacement = bitsIntrinsic(Builder, *I);
        if (!Replacement)
          continue;
      }
    }
    if (Replacement)
      I->replaceAllUsesWith(Replacement);
    I->eraseFromParent();
  }
}
} // namespace

void adapx::prepareFrontendIR(Module &M) {
  bool Coroutines = false;
  bool Constants = false;
  for (Function &F : M) {
    if (!F.isIntrinsic() || F.use_empty())
      continue;
    Coroutines |= F.getName().starts_with("llvm.coro.");
    Constants |= F.getIntrinsicID() == Intrinsic::is_constant ||
                 F.getIntrinsicID() == Intrinsic::objectsize;
  }
  if (!Coroutines && !Constants)
    return;
  Analyses Analysis;
  ModulePassManager Passes;
  if (Coroutines) {
    Passes.addPass(CoroEarlyPass());
    Passes.addPass(createModuleToPostOrderCGSCCPassAdaptor(CoroSplitPass()));
    Passes.addPass(CoroCleanupPass());
  }
  if (Constants)
    Passes.addPass(
        createModuleToFunctionPassAdaptor(LowerConstantIntrinsicsPass()));
  Passes.run(M, Analysis.Modules);
}

void adapx::legalizeModule(Module &M) {
  legalizeCalls(M);
  legalizeArguments(M);
  legalizeValueArguments(M);
  legalizeStack(M);
  Analyses Analysis;

  ScalarizerPass Scalarize;
  Scalarize.setScalarizeLoadStore(true);
  FunctionPassManager Prepare;
  Prepare.addPass(LowerExpectIntrinsicPass());
  Prepare.addPass(SROAPass(SROAOptions::ModifyCFG));
  FunctionPassManager Passes;
  Passes.addPass(std::move(Scalarize));
  FunctionPassManager Simplify;
  Simplify.addPass(InstSimplifyPass());
  FunctionPassManager Cleanup;
  Cleanup.addPass(DCEPass());
  Cleanup.addPass(LowerSwitchPass());
  TargetTransformInfo TTI(M.getDataLayout());
  for (Function &F : M) {
    if (F.isDeclaration())
      continue;
    legalizeVectors(F);
    expandIntrinsics(F, TTI);
    Prepare.run(F, Analysis.Functions);
    legalizeVectors(F);
    Analysis.Functions.invalidate(F, PreservedAnalyses::none());
    Passes.run(F, Analysis.Functions);
    // Target-independent folding can fuse constrained fmuladd before lowering.
    if (none_of(instructions(F), [](const Instruction &I) {
          return isa<ConstrainedFPIntrinsic>(I);
        }))
      Simplify.run(F, Analysis.Functions);
    Cleanup.run(F, Analysis.Functions);
  }
}
