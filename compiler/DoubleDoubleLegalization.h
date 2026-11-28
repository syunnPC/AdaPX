/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_DOUBLE_DOUBLE_LEGALIZATION_H
#define ADAPX_COMPILER_DOUBLE_DOUBLE_LEGALIZATION_H

#include "llvm/ADT/StringMap.h"

namespace llvm {
class Function;
class Module;
} // namespace llvm

namespace adapx {
bool legalizeDoubleDouble(llvm::Module &M,
                          llvm::StringMap<llvm::Function *> &Routines);
}

#endif
