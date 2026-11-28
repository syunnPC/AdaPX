/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_COMPILER_EXTENDED_FLOAT_LEGALIZATION_H
#define ADAPX_COMPILER_EXTENDED_FLOAT_LEGALIZATION_H

namespace llvm {
class Module;
}

namespace adapx {

bool legalizeExtendedFloatCasts(llvm::Module &M);

} // namespace adapx

#endif
