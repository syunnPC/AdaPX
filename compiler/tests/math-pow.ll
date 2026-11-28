; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"
@negative = global double -2.0
@base = global double 2.0
@exponent = global i32 -1074
declare double @pow(double, double)
declare double @llvm.powi.f64.i32(double, i32)

define i32 @main() {
  %negative = load volatile double, ptr @negative
  %base = load volatile double, ptr @base
  %exponent = load volatile i32, ptr @exponent
  %real = call double @pow(double %negative, double 3.0)
  %reciprocal = call double @pow(double %negative, double -3.0)
  %integer = call double @llvm.powi.f64.i32(double %base, i32 %exponent)
  %tiny = bitcast double %integer to i64
  %real.ok = fcmp oeq double %real, -8.0
  %reciprocal.ok = fcmp oeq double %reciprocal, -0.125
  %integer.ok = icmp eq i64 %tiny, 1
  %powers.ok = and i1 %real.ok, %reciprocal.ok
  %ok = and i1 %powers.ok, %integer.ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
