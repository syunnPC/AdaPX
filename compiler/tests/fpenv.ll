; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

@value = internal global float 1.000000e+00
@quiet_nan = internal global i32 2143289344

declare void @llvm.set.rounding(i32)
declare i32 @llvm.get.rounding()
declare i32 @llvm.get.fpenv.i32()
declare void @llvm.set.fpenv.i32(i32)
declare void @llvm.reset.fpenv()
declare i64 @llvm.get.fpmode.i64()
declare void @llvm.set.fpmode.i64(i64)
declare float @llvm.experimental.constrained.fadd.f32(float, float, metadata, metadata)
declare float @llvm.experimental.constrained.fsub.f32(float, float, metadata, metadata)
declare float @llvm.experimental.constrained.fdiv.f32(float, float, metadata, metadata)
declare i1 @llvm.experimental.constrained.fcmps.f32(float, float, metadata, metadata)

define i32 @main() strictfp {
entry:
  %start = call i32 @llvm.get.fpenv.i32()
  %default = icmp eq i32 %start, 1
  %one = load volatile float, ptr @value
  %half_ulp = bitcast i32 864026624 to float
  call void @llvm.set.rounding(i32 2)
  %upward = call float @llvm.experimental.constrained.fadd.f32(float %one, float %half_ulp, metadata !"round.dynamic", metadata !"fpexcept.strict")
  %upward_bits = bitcast float %upward to i32
  %upward_ok = icmp eq i32 %upward_bits, 1065353217
  %saved = call i32 @llvm.get.fpenv.i32()
  %inexact = icmp eq i32 %saved, 4098

  call void @llvm.set.rounding(i32 3)
  %zero = call float @llvm.experimental.constrained.fsub.f32(float %one, float %one, metadata !"round.dynamic", metadata !"fpexcept.strict")
  %zero_bits = bitcast float %zero to i32
  %negative_zero = icmp eq i32 %zero_bits, -2147483648
  %inf = call float @llvm.experimental.constrained.fdiv.f32(float %one, float 0.0, metadata !"round.dynamic", metadata !"fpexcept.strict")
  %inf_bits = bitcast float %inf to i32
  %inf_ok = icmp eq i32 %inf_bits, 2139095040
  %division_env = call i32 @llvm.get.fpenv.i32()
  %division_flags = icmp eq i32 %division_env, 4611

  call void @llvm.set.fpenv.i32(i32 %saved)
  %rounding = call i32 @llvm.get.rounding()
  %old_direction = icmp eq i32 %rounding, 2
  %mode = call i64 @llvm.get.fpmode.i64()
  call void @llvm.reset.fpenv()
  call void @llvm.set.fpmode.i64(i64 %mode)
  %clean = call i32 @llvm.get.fpenv.i32()
  %restored = icmp eq i32 %clean, 2

  %nan_bits = load volatile i32, ptr @quiet_nan
  %nan = bitcast i32 %nan_bits to float
  %unordered = call i1 @llvm.experimental.constrained.fcmps.f32(float %nan, float %one, metadata !"uno", metadata !"fpexcept.strict")
  %raised = call i32 @llvm.get.fpenv.i32()
  %invalid = icmp eq i32 %raised, 258
  %away = call float @llvm.experimental.constrained.fadd.f32(float %one, float %half_ulp, metadata !"round.tonearestaway", metadata !"fpexcept.ignore")
  %away_bits = bitcast float %away to i32
  %away_ok = icmp eq i32 %away_bits, 1065353217

  %p = and i1 %default, %upward_ok
  %q = and i1 %inexact, %negative_zero
  %r = and i1 %inf_ok, %division_flags
  %s = and i1 %old_direction, %restored
  %t = and i1 %unordered, %invalid
  %a = and i1 %p, %q
  %b = and i1 %r, %s
  %c = and i1 %t, %away_ok
  %d = and i1 %a, %b
  %ok = and i1 %d, %c
  %result = zext i1 %ok to i32
  ret i32 %result
}
