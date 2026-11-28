; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"
@value = global double 1.0e+100
declare double @llvm.sin.f64(double)
declare double @llvm.cos.f64(double)

define i32 @main() {
  %x = load volatile double, ptr @value
  %sin = call double @llvm.sin.f64(double %x)
  %cos = call double @llvm.cos.f64(double %x)
  %sin.lower = fcmp oge double %sin, -0.380637731005029
  %sin.upper = fcmp ole double %sin, -0.380637731005028
  %cos.lower = fcmp oge double %cos, 0.924724238751933
  %cos.upper = fcmp ole double %cos, 0.924724238751934
  %sin.ok = and i1 %sin.lower, %sin.upper
  %cos.ok = and i1 %cos.lower, %cos.upper
  %ok = and i1 %sin.ok, %cos.ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
