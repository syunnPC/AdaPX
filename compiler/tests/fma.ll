; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

declare double @llvm.fma.f64(double, double, double)
declare float @llvm.fma.f32(float, float, float)
declare half @llvm.fma.f16(half, half, half)

@double_x = internal global i64 4607182418833571840
@float_x = internal global i32 1065354240
@half_x = internal global i16 15376

define i32 @main() {
entry:
  %left_d = load volatile i64, ptr @double_x
  %d = bitcast i64 %left_d to double
  %db = bitcast i64 4607182418732908544 to double
  %dfused = call double @llvm.fma.f64(double %d, double %db, double -1.000000e+00)
  %dfused_bits = bitcast double %dfused to i64
  %double_ok = icmp eq i64 %dfused_bits, -4859383997932765184

  %left_f = load volatile i32, ptr @float_x
  %f = bitcast i32 %left_f to float
  %fb = bitcast i32 1065351168 to float
  %ffused = call float @llvm.fma.f32(float %f, float %fb, float -1.000000e+00)
  %ffused_bits = bitcast float %ffused to i32
  %float_ok = icmp eq i32 %ffused_bits, -1300234240

  %left_h = load volatile i16, ptr @half_x
  %h = bitcast i16 %left_h to half
  %hfused = call half @llvm.fma.f16(half %h, half 0xH3BE0, half 0xHBC00)
  %hfused_bits = bitcast half %hfused to i16
  %half_ok = icmp eq i16 %hfused_bits, -29696

  %ok = and i1 %double_ok, %float_ok
  %all_ok = and i1 %ok, %half_ok
  %result = zext i1 %all_ok to i32
  ret i32 %result
}
