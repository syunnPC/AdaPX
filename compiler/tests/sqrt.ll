; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

declare double @llvm.sqrt.f64(double)
declare float @llvm.sqrt.f32(float)

@least_double = internal global i64 1
@negative = internal global float -4.000000e+00
@negative_zero = internal global i32 -2147483648

define i32 @main() {
entry:
  %tiny_raw = load volatile i64, ptr @least_double
  %tiny = bitcast i64 %tiny_raw to double
  %root = call double @llvm.sqrt.f64(double %tiny)
  %root_raw = bitcast double %root to i64
  %subnormal_ok = icmp eq i64 %root_raw, 2188749418902061056

  %negative = load volatile float, ptr @negative
  %nan = call float @llvm.sqrt.f32(float %negative)
  %negative_ok = fcmp uno float %nan, %nan

  %zero_raw = load volatile i32, ptr @negative_zero
  %zero = bitcast i32 %zero_raw to float
  %root_zero = call float @llvm.sqrt.f32(float %zero)
  %root_zero_raw = bitcast float %root_zero to i32
  %zero_ok = icmp eq i32 %root_zero_raw, -2147483648

  %ok = and i1 %subnormal_ok, %negative_ok
  %all_ok = and i1 %ok, %zero_ok
  %result = zext i1 %all_ok to i32
  ret i32 %result
}
