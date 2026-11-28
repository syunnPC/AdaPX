/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_INTEGER_LEGALIZATION_H
#define ADAPX_INTEGER_LEGALIZATION_H

#include "llvm/Support/Error.h"

namespace llvm {
class Module;
}

namespace adapx {
llvm::Error legalizeIntegers(llvm::Module &M);
}

#endif
