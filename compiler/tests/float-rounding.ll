; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

declare double @llvm.roundeven.f64(double)
declare double @llvm.rint.f64(double)
declare double @llvm.nearbyint.f64(double)
declare float @llvm.ceil.f32(float)
declare float @llvm.floor.f32(float)
declare half @llvm.copysign.f16(half, half)
declare double @llvm.maximum.f64(double, double)
declare double @llvm.minimum.f64(double, double)
declare double @llvm.minnum.f64(double, double)
declare double @llvm.minimumnum.f64(double, double)
declare x86_fp80 @llvm.roundeven.f80(x86_fp80)
declare fp128 @llvm.round.f128(fp128)
declare void @llvm.set.rounding(i32)
declare i32 @llvm.get.fpenv.i32()
declare void @llvm.reset.fpenv()
declare double @llvm.experimental.constrained.nearbyint.f64(double, metadata, metadata)
declare double @llvm.experimental.constrained.rint.f64(double, metadata, metadata)
declare double @llvm.experimental.constrained.minimum.f64(double, double, metadata)

@tie = internal global double -5.000000e-01
@negative = internal global float -1.750000e+00
@nan = internal global i64 9221120237041090561
@positive = internal global i16 15360
@signaling_nan = internal global i64 9218868437227405378
@extended_tie = internal global x86_fp80 0xK3FFFC000000000000000
@quad_tie = internal global fp128 0xL0000000000000000BFFE000000000000

define internal i1 @check_environment(double %half, double %signaling) strictfp {
  call void @llvm.set.rounding(i32 3)
  %nearby = call double @llvm.experimental.constrained.nearbyint.f64(double %half, metadata !"round.dynamic", metadata !"fpexcept.strict")
  %after_nearby = call i32 @llvm.get.fpenv.i32()
  %nearby_value = bitcast double %nearby to i64
  %nearby_ok = icmp eq i64 %nearby_value, -4616189618054758400
  %clear = icmp eq i32 %after_nearby, 3
  %round = call double @llvm.experimental.constrained.rint.f64(double %half, metadata !"round.dynamic", metadata !"fpexcept.strict")
  %round_value = bitcast double %round to i64
  %round_ok = icmp eq i64 %round_value, -4616189618054758400
  %after_round = call i32 @llvm.get.fpenv.i32()
  %inexact = icmp eq i32 %after_round, 4099
  call void @llvm.reset.fpenv()
  %minimum = call double @llvm.experimental.constrained.minimum.f64(double %half, double %signaling, metadata !"fpexcept.strict")
  %minimum_value = bitcast double %minimum to i64
  %minimum_ok = icmp eq i64 %minimum_value, 9221120237041090626
  %after_minimum = call i32 @llvm.get.fpenv.i32()
  %invalid = icmp eq i32 %after_minimum, 257
  %a = and i1 %nearby_ok, %clear
  %b = and i1 %round_ok, %inexact
  %c = and i1 %minimum_ok, %invalid
  %rounding_ok = and i1 %a, %b
  %ok = and i1 %rounding_ok, %c
  ret i1 %ok
}

define i32 @main() {
entry:
  %above_zero = load volatile double, ptr @tie
  %near = call double @llvm.roundeven.f64(double %above_zero)
  %near_bits = bitcast double %near to i64
  %preserves_negative_zero = icmp eq i64 %near_bits, -9223372036854775808
  %ordinary_rint = call double @llvm.rint.f64(double %above_zero)
  %ordinary_nearby = call double @llvm.nearbyint.f64(double %above_zero)
  %ordinary_rint_bits = bitcast double %ordinary_rint to i64
  %ordinary_nearby_bits = bitcast double %ordinary_nearby to i64
  %ordinary_rint_ok = icmp eq i64 %ordinary_rint_bits, -9223372036854775808
  %ordinary_nearby_ok = icmp eq i64 %ordinary_nearby_bits, -9223372036854775808
  %lesser_zero = call double @llvm.minimum.f64(double 0.0, double %near)
  %greater_zero = call double @llvm.maximum.f64(double %near, double 0.0)
  %lesser_zero_bits = bitcast double %lesser_zero to i64
  %greater_zero_bits = bitcast double %greater_zero to i64
  %lesser_zero_ok = icmp eq i64 %lesser_zero_bits, -9223372036854775808
  %greater_zero_ok = icmp eq i64 %greater_zero_bits, 0

  %negative = load volatile float, ptr @negative
  %upper = call float @llvm.ceil.f32(float %negative)
  %lower = call float @llvm.floor.f32(float %negative)
  %ceil_ok = fcmp oeq float %upper, -1.000000e+00
  %floor_ok = fcmp oeq float %lower, -2.000000e+00

  %positive = load volatile i16, ptr @positive
  %value = bitcast i16 %positive to half
  %copied = call half @llvm.copysign.f16(half %value, half 0xH8000)
  %copied_bits = bitcast half %copied to i16
  %copysign_ok = icmp eq i16 %copied_bits, -17408

  %nan_bits = load volatile i64, ptr @nan
  %nan = bitcast i64 %nan_bits to double
  %maximum = call double @llvm.maximum.f64(double %nan, double %above_zero)
  %maximum_nan = fcmp uno double %maximum, %maximum
  %signaling_bits = load volatile i64, ptr @signaling_nan
  %signaling = bitcast i64 %signaling_bits to double
  %legacy = call double @llvm.minnum.f64(double %signaling, double %above_zero)
  %number = call double @llvm.minimumnum.f64(double %signaling, double %above_zero)
  %legacy_bits = bitcast double %legacy to i64
  %legacy_ok = icmp eq i64 %legacy_bits, 9221120237041090626
  %number_ok = fcmp oeq double %number, %above_zero
  %extended = load volatile x86_fp80, ptr @extended_tie
  %extended_round = call x86_fp80 @llvm.roundeven.f80(x86_fp80 %extended)
  %extended_ok = fcmp oeq x86_fp80 %extended_round, 0xK40008000000000000000
  %quad = load volatile fp128, ptr @quad_tie
  %quad_round = call fp128 @llvm.round.f128(fp128 %quad)
  %quad_ok = fcmp oeq fp128 %quad_round, 0xL0000000000000000BFFF000000000000
  %environment_ok = call i1 @check_environment(double %above_zero, double %signaling) strictfp

  %p = and i1 %preserves_negative_zero, %ceil_ok
  %q = and i1 %floor_ok, %copysign_ok
  %r = and i1 %p, %q
  %s = and i1 %r, %maximum_nan
  %numbers = and i1 %legacy_ok, %number_ok
  %wide = and i1 %extended_ok, %quad_ok
  %new_modes = and i1 %ordinary_rint_ok, %ordinary_nearby_ok
  %zero_order = and i1 %lesser_zero_ok, %greater_zero_ok
  %modes_and_zeros = and i1 %new_modes, %zero_order
  %new_wide = and i1 %modes_and_zeros, %wide
  %new = and i1 %new_wide, %numbers
  %all_rounding = and i1 %s, %new
  %all_ok = and i1 %all_rounding, %environment_ok
  %result = zext i1 %all_ok to i32
  ret i32 %result
}
