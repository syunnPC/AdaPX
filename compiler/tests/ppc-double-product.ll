; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32-i64:64-i128:128"
target triple = "powerpc64le-unknown-linux-gnu"

@value = global ppc_fp128 0xM3FF00000000000003AF0000000000000
@two = global ppc_fp128 0xM40000000000000000000000000000000
@dest = global ppc_fp128 zeroinitializer
@subnormal_one = global ppc_fp128 0xM00000000000000010000000000000000
@subnormal_three = global ppc_fp128 0xM00000000000000030000000000000000

define i32 @main() {
  %left = load volatile ppc_fp128, ptr @value
  %right = load volatile ppc_fp128, ptr @two
  %squared = fmul ppc_fp128 %left, %left
  %quotient = fdiv ppc_fp128 %squared, %right
  store volatile ppc_fp128 %quotient, ptr @dest
  %high = load volatile i64, ptr @dest
  %lower = getelementptr i8, ptr @dest, i32 8
  %low = load volatile i64, ptr %lower
  %high.ok = icmp eq i64 %high, 4602678819172646912
  %low.ok = icmp eq i64 %low, 4246894448610377728
  %a = load volatile ppc_fp128, ptr @subnormal_one
  %b = load volatile ppc_fp128, ptr @subnormal_three
  %third = fdiv ppc_fp128 %a, %b
  store volatile ppc_fp128 %third, ptr @dest
  %third.high = load volatile i64, ptr @dest
  %third.low = load volatile i64, ptr %lower
  %third.high.ok = icmp eq i64 %third.high, 4599676419421066581
  %third.low.ok = icmp eq i64 %third.low, 4356482039543059797
  %quotient.ok = and i1 %third.high.ok, %third.low.ok
  %product.ok = and i1 %high.ok, %low.ok
  %ok = and i1 %product.ok, %quotient.ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
