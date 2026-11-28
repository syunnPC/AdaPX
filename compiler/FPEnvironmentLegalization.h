/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_FP_ENVIRONMENT_LEGALIZATION_H
#define ADAPX_COMPILER_FP_ENVIRONMENT_LEGALIZATION_H

#include "llvm/ADT/StringMap.h"
#include "llvm/Support/Error.h"

namespace llvm {
class Function;
class Module;
} // namespace llvm

namespace adapx {

llvm::Expected<bool>
legalizeFPEnvironment(llvm::Module &M,
                      llvm::StringMap<llvm::Function *> &Routines);

} // namespace adapx
#endif
