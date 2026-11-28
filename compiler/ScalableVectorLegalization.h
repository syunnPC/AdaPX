/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_SCALABLE_VECTOR_LEGALIZATION_H
#define ADAPX_COMPILER_SCALABLE_VECTOR_LEGALIZATION_H

#include "llvm/Support/Error.h"
#include <memory>

namespace llvm {
class Module;
}

namespace adapx {

llvm::Expected<std::unique_ptr<llvm::Module>>
specializeScalableVectors(const llvm::Module &M);

} // namespace adapx
#endif
