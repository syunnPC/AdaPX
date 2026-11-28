; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

@tiny = internal global i64 3
@maximum = internal global i64 9218868437227405311
@negative_zero = internal global i64 -9223372036854775808
@tiny_float = internal global i32 1
@wide_integer = internal global i64 9007199254740993

define internal double @multiply(double %a, double %b) noinline {
entry:
  %r = fmul double %a, %b
  ret double %r
}

define i32 @main() {
entry:
  %tiny_bits = load volatile i64, ptr @tiny
  %tiny = bitcast i64 %tiny_bits to double
  %tie = call double @multiply(double %tiny, double 5.000000e-01)
  %tie_bits = bitcast double %tie to i64
  %tie_rounds_even = icmp eq i64 %tie_bits, 2

  %max_bits = load volatile i64, ptr @maximum
  %max = bitcast i64 %max_bits to double
  %overflow = call double @multiply(double %max, double 2.000000e+00)
  %overflow_bits = bitcast double %overflow to i64
  %overflow_gives_inf = icmp eq i64 %overflow_bits, 9218868437227405312

  %zero_bits = load volatile i64, ptr @negative_zero
  %negative_zero = bitcast i64 %zero_bits to double
  %zero = call double @multiply(double %negative_zero, double 2.000000e+00)
  %result_zero_bits = bitcast double %zero to i64
  %keeps_negative_zero = icmp eq i64 %result_zero_bits, -9223372036854775808

  %nan = call double @multiply(double %zero, double %overflow)
  %nan_unordered = fcmp uno double %nan, %nan

  %small = load volatile i32, ptr @tiny_float
  %small_f = bitcast i32 %small to float
  %extended = fpext float %small_f to double
  %extended_bits = bitcast double %extended to i64
  %preserves_subnormal = icmp eq i64 %extended_bits, 3936146074321813504
  %narrow = fptrunc double %extended to float
  %narrow_bits = bitcast float %narrow to i32
  %restored_subnormal = icmp eq i32 %narrow_bits, 1
  %small_int = fptosi double %tiny to i32
  %truncates_to_zero = icmp eq i32 %small_int, 0

  %minimum_subnormal_pair = bitcast i64 2 to double
  %residue = frem double %tiny, %minimum_subnormal_pair
  %residue_bits = bitcast double %residue to i64
  %retains_subnormal_residue = icmp eq i64 %residue_bits, 1

  %integer = load volatile i64, ptr @wide_integer
  %integer_real = uitofp i64 %integer to double
  %integer_roundtrip = fptoui double %integer_real to i64
  %wide_cast_rounds_even = icmp eq i64 %integer_roundtrip, 9007199254740992
  %ok0 = and i1 %retains_subnormal_residue, %wide_cast_rounds_even

  %ok1 = and i1 %tie_rounds_even, %overflow_gives_inf
  %ok2 = and i1 %keeps_negative_zero, %nan_unordered
  %ok3 = and i1 %preserves_subnormal, %restored_subnormal
  %ok4 = and i1 %ok1, %ok2
  %ok5 = and i1 %ok3, %truncates_to_zero
  %ok = and i1 %ok4, %ok5
  %all = and i1 %ok, %ok0
  %result = zext i1 %all to i32
  ret i32 %result
}
