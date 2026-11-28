; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"
@one = global double 1.0
@large_negative = global double -1074.0
declare double @llvm.exp.f64(double)
declare double @llvm.exp2.f64(double)

define i32 @main() {
  %x = load volatile double, ptr @one
  %tiny = load volatile double, ptr @large_negative
  %e = call double @llvm.exp.f64(double %x)
  %underflow = call double @llvm.exp2.f64(double %tiny)
  %under.bits = bitcast double %underflow to i64
  %lower = fcmp oge double %e, 2.7182818284590446
  %upper = fcmp ole double %e, 2.718281828459046
  %exp.ok = and i1 %lower, %upper
  %under.ok = icmp eq i64 %under.bits, 1
  %ok = and i1 %exp.ok, %under.ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
