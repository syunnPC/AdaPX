/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_LEGALIZATION_H
#define ADAPX_COMPILER_LEGALIZATION_H

#include "llvm/Support/Error.h"

namespace llvm {
class Module;
class Function;
} // namespace llvm

namespace adapx {
llvm::Error legalizeAggregates(llvm::Module &M);
llvm::Error legalizeByteOrder(llvm::Module &M);
llvm::Error lowerInlineAssembly(llvm::Module &M);
llvm::Error legalizeDispatch(llvm::Module &M);
void preparePreallocatedArguments(llvm::Module &M);
void prepareMemoryArguments(llvm::Module &M);
void lowerTailCalls(llvm::Module &M);
void prepareCalls(llvm::Module &M);
void prepareFrontendIR(llvm::Module &M);
llvm::Error lowerExceptions(llvm::Module &M);
llvm::Error lowerWindowsExceptions(llvm::Module &M);
void setRuntimeTarget(llvm::Module &Runtime, const llvm::Module &Guest);
llvm::Error linkGuestRuntime(llvm::Module &M);
llvm::Error linkFormatRuntime(llvm::Module &M);
llvm::Error linkCxxRuntime(llvm::Module &M);
void legalizeValueArguments(llvm::Module &M);
void legalizeVectors(llvm::Function &F);
void legalizeArguments(llvm::Module &M);
void lowerHeapAllocas(llvm::Module &M);
void legalizeStack(llvm::Module &M);
void legalizeCalls(llvm::Module &M);
void legalizeModule(llvm::Module &M);
} // namespace adapx

#endif
