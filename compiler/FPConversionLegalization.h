/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_FP_CONVERSION_LEGALIZATION_H
#define ADAPX_COMPILER_FP_CONVERSION_LEGALIZATION_H

#include "llvm/IR/IRBuilder.h"
#include <optional>

namespace adapx {

struct ConvertedFP {
  llvm::Value *Result;
  llvm::Value *Exceptions;
};

std::optional<ConvertedFP>
convertWithRounding(llvm::IRBuilder<> &B, unsigned Opcode, llvm::Value *Input,
                    llvm::Type *Result, llvm::Value *Rounding);

} // namespace adapx
#endif
