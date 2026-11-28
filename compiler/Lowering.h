/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_LOWERING_H
#define ADAPX_COMPILER_LOWERING_H

#include "llvm/Support/Error.h"
#include <cstdint>
#include <vector>

namespace llvm {
class Module;
class raw_ostream;
} // namespace llvm

namespace adapx {

llvm::Expected<std::vector<uint8_t>>
compileModule(const llvm::Module &M, llvm::raw_ostream *Listing = nullptr);

} // namespace adapx

#endif
