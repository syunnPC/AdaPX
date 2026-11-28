; SPDX-License-Identifier: Apache-2.0

target datalayout = "E-p:32:32-i64:64-i128:128"
target triple = "powerpc64-unknown-linux-gnu"

@integer = global i64 1152921504606846977
@below_two = global ppc_fp128 0xM4000000000000000BAF0000000000000
@above_midpoint = global ppc_fp128 0xM3FF00000100000003AF0000000000000

define i32 @main() {
  %input = load volatile i64, ptr @integer
  %converted = uitofp i64 %input to ppc_fp128
  %converted.back = fptoui ppc_fp128 %converted to i64
  %roundtrip.ok = icmp eq i64 %converted.back, %input
  %near = load volatile ppc_fp128, ptr @below_two
  %truncated = fptosi ppc_fp128 %near to i32
  %truncation.ok = icmp eq i32 %truncated, 1
  %midpoint = load volatile ppc_fp128, ptr @above_midpoint
  %single = fptrunc ppc_fp128 %midpoint to float
  %bits = bitcast float %single to i32
  %midpoint.ok = icmp eq i32 %bits, 1065353217
  %narrow.ok = and i1 %truncation.ok, %midpoint.ok
  %ok = and i1 %roundtrip.ok, %narrow.ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
