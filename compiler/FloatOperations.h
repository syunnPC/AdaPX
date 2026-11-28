/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_FLOAT_OPERATIONS_H
#define ADAPX_COMPILER_FLOAT_OPERATIONS_H

#include "llvm/IR/IRBuilder.h"
#include <optional>

namespace adapx {

llvm::Value *buildFloatMinMax(llvm::IRBuilder<> &B, llvm::Value *A,
                              llvm::Value *C, bool Maximum, bool PropagatesNaN);

bool legalizeFloatIntrinsics(llvm::Module &M);

struct FloatRound {
  llvm::Value *Result;
  llvm::Value *Inexact;
  llvm::Value *Invalid;
};

std::optional<llvm::RoundingMode> integralRounding(llvm::Intrinsic::ID ID);
std::optional<FloatRound> buildFloatRound(llvm::IRBuilder<> &B,
                                          llvm::Value *Input,
                                          llvm::Type *Result,
                                          llvm::Value *Mode);

llvm::Value *isFloatNaN(llvm::IRBuilder<> &B, llvm::Value *Input,
                        bool SignalingOnly);

} // namespace adapx

#endif
