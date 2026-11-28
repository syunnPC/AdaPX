; SPDX-License-Identifier: Apache-2.0

target datalayout = "E-p:32:32-i64:64-i128:128"
target triple = "powerpc64-unknown-linux-gnu"

@initial = global ppc_fp128 0xM3FF00000000000003AF0000000000000
@unit = global ppc_fp128 0xM3FF00000000000000000000000000000
@dest = global ppc_fp128 zeroinitializer
@near_overflow = global ppc_fp128 0xM7FEFFFFFFFFFFFFFFC80000000000000
@half_ulp = global ppc_fp128 0xM7C900000000000000000000000000000

declare ppc_fp128 @llvm.experimental.constrained.fadd.ppcf128(ppc_fp128, ppc_fp128, metadata, metadata)

define i32 @main() {
  %value = load volatile ppc_fp128, ptr @initial
  %one = load volatile ppc_fp128, ptr @unit
  %residual = fsub ppc_fp128 %value, %one
  %narrow = fptrunc ppc_fp128 %residual to double
  %narrow.bits = bitcast double %narrow to i64
  %residual.ok = icmp eq i64 %narrow.bits, 4246894448610377728
  %order.ok = fcmp ogt ppc_fp128 %value, %one
  %duplicated = fadd ppc_fp128 %value, %value
  store volatile ppc_fp128 %duplicated, ptr @dest
  %upper = load volatile i64, ptr @dest
  %lower.ptr = getelementptr i8, ptr @dest, i32 8
  %lower = load volatile i64, ptr %lower.ptr
  %upper.ok = icmp eq i64 %upper, 4611686018427387904
  %lower.ok = icmp eq i64 %lower, 4251398048237748224
  %near = load volatile ppc_fp128, ptr @near_overflow
  %half = load volatile ppc_fp128, ptr @half_ulp
  %overflow = call ppc_fp128 @llvm.experimental.constrained.fadd.ppcf128(ppc_fp128 %near, ppc_fp128 %half, metadata !"round.tonearest", metadata !"fpexcept.ignore")
  %overflow.high = fptrunc ppc_fp128 %overflow to double
  %overflow.bits = bitcast double %overflow.high to i64
  %overflow.ok = icmp eq i64 %overflow.bits, 9218868437227405311
  %reversed = fadd ppc_fp128 %half, %near
  %reversed.ok = fcmp oeq ppc_fp128 %overflow, %reversed
  %a = and i1 %residual.ok, %order.ok
  %b = and i1 %upper.ok, %lower.ok
  %c = and i1 %a, %b
  %boundary.ok = and i1 %overflow.ok, %reversed.ok
  %ok = and i1 %c, %boundary.ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
