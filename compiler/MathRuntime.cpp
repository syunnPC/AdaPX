// SPDX-License-Identifier: Apache-2.0

#include "MathRuntime.h"
#include "Legalization.h"
#include "llvm/ADT/StringSwitch.h"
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
constexpr unsigned char MathRuntime[] = {
#include "MathRuntime.inc"
};

StringRef mathName(const CallInst &I) {
  auto *F = I.getCalledFunction();
  if (!F || !F->isDeclaration() || F->isVarArg())
    return {};
  switch (F->getIntrinsicID()) {
  case Intrinsic::exp:
    return "exp";
  case Intrinsic::exp2:
    return "exp2";
  case Intrinsic::log:
    return "log";
  case Intrinsic::log2:
    return "log2";
  case Intrinsic::log10:
    return "log10";
  case Intrinsic::sin:
    return "sin";
  case Intrinsic::cos:
    return "cos";
  case Intrinsic::pow:
    return "pow";
  case Intrinsic::powi:
    return "powi";
  default:
    break;
  }
  StringRef Name = F->getName();
  if (I.getType()->isFloatTy() && !Name.consume_back("f"))
    return {};
  return StringSwitch<StringRef>(Name)
      .Cases("exp", "exp2", "log", "log2", Name)
      .Cases("log10", "sin", "cos", "pow", Name)
      .Default({});
}

bool valid(const CallInst &I, StringRef Name) {
  Type *Ty = I.getType();
  Type *Element = Ty->getScalarType();
  if ((!Element->isDoubleTy() && !Element->isFloatTy()) ||
      (!Ty->isFloatingPointTy() && !isa<FixedVectorType>(Ty)))
    return false;
  if (I.arg_size() != (Name == "pow" || Name == "powi" ? 2U : 1U) ||
      I.getArgOperand(0)->getType() != Ty)
    return false;
  if (Name == "pow" && I.getArgOperand(1)->getType() != Ty)
    return false;
  if (Name == "powi") {
    auto *Exponent = dyn_cast<IntegerType>(I.getArgOperand(1)->getType());
    return Exponent && Exponent->getBitWidth() <= 64;
  }
  return true;
}

Value *lower(Module &M, CallInst &I, StringRef Name) {
  IRBuilder<> B(&I);
  auto *Double = B.getDoubleTy();
  Type *Ty = I.getType();
  Type *Element = Ty->getScalarType();
  SmallVector<Type *> Parameters{Double};
  if (Name == "pow" || Name == "powi")
    Parameters.push_back(Name == "pow" ? static_cast<Type *>(Double)
                                       : B.getInt64Ty());
  auto Routine =
      M.getOrInsertFunction(("__adapx_math_" + Name).str(),
                            FunctionType::get(Double, Parameters, false));
  auto calculate = [&](std::optional<unsigned> Lane) -> Value * {
    SmallVector<Value *> Arguments;
    for (Value *Argument : I.args()) {
      if (Lane && Argument->getType()->isVectorTy())
        Argument = B.CreateExtractElement(Argument, *Lane);
      if (Argument->getType()->isFloatTy())
        Argument = B.CreateFPExt(Argument, Double);
      else if (Argument->getType()->isIntegerTy())
        Argument = B.CreateSExtOrTrunc(Argument, B.getInt64Ty());
      Arguments.push_back(Argument);
    }
    Value *Result = B.CreateCall(Routine, Arguments);
    return Element->isFloatTy() ? B.CreateFPTrunc(Result, Element) : Result;
  };

  auto *Vector = dyn_cast<FixedVectorType>(Ty);
  if (!Vector)
    return calculate(std::nullopt);
  Value *Result = PoisonValue::get(Vector);
  for (unsigned Lane = 0; Lane < Vector->getNumElements(); ++Lane)
    Result = B.CreateInsertElement(Result, calculate(Lane), Lane);
  return Result;
}
} // namespace

Expected<bool> adapx::legalizeMathRuntime(Module &M) {
  SmallVector<std::pair<CallInst *, StringRef>> Calls;
  for (Function &F : M)
    for (Instruction &I : instructions(F))
      if (auto *Call = dyn_cast<CallInst>(&I)) {
        StringRef Name = mathName(*Call);
        if (!Name.empty() && valid(*Call, Name))
          Calls.emplace_back(Call, Name);
      }
  if (Calls.empty())
    return false;
  for (auto [Call, Name] : Calls) {
    Call->replaceAllUsesWith(lower(M, *Call, Name));
    Call->eraseFromParent();
  }

  StringRef Data(reinterpret_cast<const char *>(MathRuntime),
                 sizeof MathRuntime);
  auto Library = parseBitcodeFile(MemoryBufferRef(Data, "AdaPX math runtime"),
                                  M.getContext());
  if (!Library)
    return Library.takeError();
  adapx::setRuntimeTarget(**Library, M);
  for (Function &F : **Library)
    if (!F.isDeclaration())
      F.addFnAttr("adapx.math.runtime");
  if (Linker::linkModules(M, std::move(*Library),
                          Linker::Flags::LinkOnlyNeeded))
    return createStringError("could not link the AdaPX math runtime");
  return true;
}
