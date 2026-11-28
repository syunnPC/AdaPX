; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

@integer = internal global i32 16777217
@tie = internal global i64 4607182419068452864
@fraction = internal global double -3.500000e+00
@negative_zero = internal global double -0.000000e+00

declare void @llvm.set.rounding(i32)
declare i32 @llvm.get.fpenv.i32()
declare void @llvm.reset.fpenv()
declare float @llvm.experimental.constrained.uitofp.f32.i32(i32, metadata, metadata)
declare float @llvm.experimental.constrained.fptrunc.f32.f64(double, metadata, metadata)
declare double @llvm.experimental.constrained.fpext.f64.f32(float, metadata)
declare i32 @llvm.experimental.constrained.fptosi.i32.f64(double, metadata)

define i32 @main() strictfp {
entry:
  %integer = load volatile i32, ptr @integer
  call void @llvm.set.rounding(i32 2)
  %float = call float @llvm.experimental.constrained.uitofp.f32.i32(i32 %integer, metadata !"round.dynamic", metadata !"fpexcept.strict")
  %float_bits = bitcast float %float to i32
  %rounds_up = icmp eq i32 %float_bits, 1266679809
  %current = call i32 @llvm.get.fpenv.i32()
  %inexact = icmp eq i32 %current, 4098

  %raw = load volatile i64, ptr @tie
  %tie = bitcast i64 %raw to double
  %narrow = call float @llvm.experimental.constrained.fptrunc.f32.f64(double %tie, metadata !"round.downward", metadata !"fpexcept.ignore")
  %narrow_bits = bitcast float %narrow to i32
  %rounds_down = icmp eq i32 %narrow_bits, 1065353216
  %extended = call double @llvm.experimental.constrained.fpext.f64.f32(float %narrow, metadata !"fpexcept.strict")
  %wide = bitcast double %extended to i64
  %extension_ok = icmp eq i64 %wide, 4607182418800017408

  call void @llvm.reset.fpenv()
  %fraction = load volatile double, ptr @fraction
  %integer_result = call i32 @llvm.experimental.constrained.fptosi.i32.f64(double %fraction, metadata !"fpexcept.strict")
  %truncates = icmp eq i32 %integer_result, -3
  %flags = call i32 @llvm.get.fpenv.i32()
  %fractional_flag = icmp eq i32 %flags, 4097

  %zero = load volatile double, ptr @negative_zero
  %small_zero = call float @llvm.experimental.constrained.fptrunc.f32.f64(double %zero, metadata !"round.dynamic", metadata !"fpexcept.strict")
  %zero_bits = bitcast float %small_zero to i32
  %zero_ok = icmp eq i32 %zero_bits, -2147483648

  %a = and i1 %rounds_up, %inexact
  %b = and i1 %rounds_down, %extension_ok
  %c = and i1 %truncates, %fractional_flag
  %d = and i1 %a, %b
  %e = and i1 %c, %zero_ok
  %ok = and i1 %d, %e
  %result = zext i1 %ok to i32
  ret i32 %result
}
