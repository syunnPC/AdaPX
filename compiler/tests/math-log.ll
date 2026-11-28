; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"
@values = global [3 x float] [float 2.0, float 8.0, float 100.0]
@negative = global float -1.0
@negative_zero = global float -0.0
declare float @llvm.log.f32(float)
declare float @llvm.log2.f32(float)
declare float @llvm.log10.f32(float)

define i32 @main() {
  %x = load volatile float, ptr @values
  %y.p = getelementptr float, ptr @values, i32 1
  %z.p = getelementptr float, ptr @values, i32 2
  %y = load volatile float, ptr %y.p
  %z = load volatile float, ptr %z.p
  %e = call float @llvm.log.f32(float %x)
  %two = call float @llvm.log2.f32(float %y)
  %ten = call float @llvm.log10.f32(float %z)
  %negative = load volatile float, ptr @negative
  %negative.zero = load volatile float, ptr @negative_zero
  %invalid = call float @llvm.log.f32(float %negative)
  %zero = call float @llvm.log.f32(float %negative.zero)
  %log = fpext float %e to double
  %lower = fcmp oge double %log, 0.6931471
  %upper = fcmp ole double %log, 0.6931473
  %log.ok = and i1 %lower, %upper
  %two.ok = fcmp oeq float %two, 3.0
  %ten.ok = fcmp oeq float %ten, 2.0
  %invalid.ok = fcmp uno float %invalid, %invalid
  %zero.bits = bitcast float %zero to i32
  %zero.ok = icmp eq i32 %zero.bits, -8388608
  %special.ok = and i1 %invalid.ok, %zero.ok
  %b = and i1 %two.ok, %ten.ok
  %values.ok = and i1 %log.ok, %b
  %ok = and i1 %values.ok, %special.ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
