/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_NONLOCAL_LEGALIZATION_H
#define ADAPX_NONLOCAL_LEGALIZATION_H

#include "llvm/ADT/StringRef.h"
#include "llvm/Support/Error.h"

namespace llvm {
class Module;
}

namespace adapx {
inline constexpr llvm::StringLiteral JumpFrame = "__adapx.jump.frame";
inline constexpr llvm::StringLiteral JumpResume = "__adapx.jump.resume";
inline constexpr llvm::StringLiteral JumpTransfer = "__adapx.jump.transfer";

llvm::Error legalizeNonlocalJumps(llvm::Module &M);
} // namespace adapx

#endif
