/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_MATH_RUNTIME_H
#define ADAPX_COMPILER_MATH_RUNTIME_H

#include "llvm/Support/Error.h"

namespace llvm {
class Module;
}

namespace adapx {
llvm::Expected<bool> legalizeMathRuntime(llvm::Module &M);
}

#endif
