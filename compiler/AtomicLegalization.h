/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_ATOMIC_LEGALIZATION_H
#define ADAPX_COMPILER_ATOMIC_LEGALIZATION_H

#include "llvm/Support/Error.h"

namespace llvm {
class Module;
}

namespace adapx {

constexpr char AcquireAtomicLock[] = "__adapx_atomic_lock";
constexpr char ReleaseAtomicLock[] = "__adapx_atomic_unlock";

llvm::Error legalizeAtomics(llvm::Module &M);

} // namespace adapx

#endif
