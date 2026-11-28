/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_BANKLEGALIZATION_H
#define ADAPX_COMPILER_BANKLEGALIZATION_H

#include "llvm/Support/Error.h"
#include <optional>

namespace llvm {
class GlobalVariable;
class Module;
} // namespace llvm
namespace adapx {
constexpr unsigned BankBase = 0x100000;
constexpr unsigned BankSlot = 52;
constexpr unsigned BankBytes = 65536;
llvm::Error placeBankedGlobals(llvm::Module &M);
std::optional<unsigned> bankedAddress(const llvm::GlobalVariable &G);
unsigned farHeapBase(const llvm::Module &M);
unsigned bankedSize(const llvm::Module &M);
unsigned sharedBankedSize(const llvm::Module &M);
llvm::Error legalizeBankAccesses(llvm::Module &M);
} // namespace adapx
#endif
