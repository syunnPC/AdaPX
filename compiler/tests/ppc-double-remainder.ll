; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32-i64:64-i128:128"
target triple = "powerpc64le-unknown-linux-gnu"

@value = global ppc_fp128 0xM40080000000000003AF0000000000000
@one = global ppc_fp128 0xM3FF00000000000000000000000000000

define i32 @main() {
  %left = load volatile ppc_fp128, ptr @value
  %right = load volatile ppc_fp128, ptr @one
  %remainder = frem ppc_fp128 %left, %right
  %residual = fptrunc ppc_fp128 %remainder to double
  %bits = bitcast double %residual to i64
  %ok = icmp eq i64 %bits, 4246894448610377728
  %result = zext i1 %ok to i32
  ret i32 %result
}
