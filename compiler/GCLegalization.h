/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_GC_LEGALIZATION_H
#define ADAPX_COMPILER_GC_LEGALIZATION_H

#include "llvm/Support/Error.h"

namespace llvm {
class Module;
}

namespace adapx {
llvm::Error legalizeGarbageCollection(llvm::Module &M);
}

#endif
