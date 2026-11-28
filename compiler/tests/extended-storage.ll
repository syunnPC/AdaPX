; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32-f80:32"

@input = internal global x86_fp80 0xK3FFF8000000000000000

define internal x86_fp80 @negate(ptr %address) noinline {
entry:
  %read = load volatile x86_fp80, ptr %address, align 4
  %negative = fneg x86_fp80 %read
  ret x86_fp80 %negative
}

define i32 @main() {
entry:
  %negative = call x86_fp80 @negate(ptr @input)
  %raw = bitcast x86_fp80 %negative to i80
  %sign_and_exponent = lshr i80 %raw, 64
  %sign_head = trunc i80 %sign_and_exponent to i32
  %tiny = load volatile i64, ptr @small_double
  %tiny_double = bitcast i64 %tiny to double
  %wide = fpext double %tiny_double to x86_fp80
  %narrow = fptrunc x86_fp80 %wide to double
  %narrow_bits = bitcast double %narrow to i64
  %tiny_ok = icmp eq i64 %narrow_bits, 1

  %integer = load volatile i64, ptr @large_unsigned
  %as_real = uitofp i64 %integer to x86_fp80
  %roundtrip = fptoui x86_fp80 %as_real to i64
  %integer_ok = icmp eq i64 %roundtrip, -9223372036854775807
  %before_zero = fcmp olt x86_fp80 %negative, 0xK00000000000000000000
  %casts_ok = and i1 %tiny_ok, %integer_ok
  %ok = and i1 %casts_ok, %before_zero
  %result = select i1 %ok, i32 %sign_head, i32 0
  ret i32 %result
}

@small_double = internal global i64 1
@large_unsigned = internal global i64 -9223372036854775807
