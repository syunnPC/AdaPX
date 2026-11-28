// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InlineAsm.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"

using namespace llvm;

llvm::Error adapx::lowerInlineAssembly(Module &M) {
  SmallVector<CallInst *> Work;
  for (Function &F : M)
    for (Instruction &I : instructions(F))
      if (auto *Call = dyn_cast<CallInst>(&I); Call && Call->isInlineAsm())
        Work.push_back(Call);
  for (CallInst *Call : Work) {
    auto *Asm = cast<InlineAsm>(Call->getCalledOperand());
    StringRef Body = Asm->getAsmString().trim();
    if (!Body.empty() && Body != "nop" && Body != "pause" && Body != "yield")
      return createStringError("unsupported inline assembly: " + Body);
    IRBuilder<> B(Call);
    auto Info = Asm->ParseConstraints();
    SmallVector<Value *> Inputs(Info.size());
    unsigned Arg = 0;
    for (size_t I = 0; I < Info.size(); ++I)
      if (Info[I].hasArg())
        Inputs[I] = Call->getArgOperand(Arg++);
    if (Asm->hasSideEffects() || !Body.empty() || !Info.empty())
      B.CreateCall(
          M.getOrInsertFunction("__adapx.compiler.barrier", B.getVoidTy()));
    SmallVector<Value *> Outputs;
    for (const auto &Part : Info) {
      if (Part.Type != InlineAsm::isOutput || Part.isIndirect)
        continue;
      if (!Part.hasMatchingInput())
        return createStringError(
            "empty assembly requires an input tied to each register output");
      Outputs.push_back(Inputs[static_cast<size_t>(Part.MatchingInput)]);
    }
    if (!Call->getType()->isVoidTy()) {
      Value *Result;
      if (Call->getType()->isStructTy()) {
        Result = PoisonValue::get(Call->getType());
        for (unsigned I = 0; I < Outputs.size(); ++I) {
          Value *V = Outputs[I];
          Type *Field = Call->getType()->getStructElementType(I);
          if (!V || !CastInst::isBitCastable(V->getType(), Field))
            return createStringError("incompatible tied assembly output");
          Result = B.CreateInsertValue(Result, B.CreateBitCast(V, Field), I);
        }
      } else {
        if (Outputs.size() != 1 || !Outputs[0] ||
            !CastInst::isBitCastable(Outputs[0]->getType(), Call->getType()))
          return createStringError("incompatible tied assembly output");
        Result = B.CreateBitCast(Outputs[0], Call->getType());
      }
      Call->replaceAllUsesWith(Result);
    }
    Call->eraseFromParent();
  }
  return Error::success();
}
