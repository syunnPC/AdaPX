; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32-f128:32-f80:32"

@double_minimum = internal global i64 1
@near_integer = internal global i128 10384593717069655257060992658440193

define i32 @main() {
entry:
  %raw = load volatile i64, ptr @double_minimum
  %double = bitcast i64 %raw to double
  %quad = fpext double %double to fp128
  %extended = fptrunc fp128 %quad to x86_fp80
  %widened = fpext x86_fp80 %extended to fp128
  %extended_ok = fcmp oeq fp128 %widened, %quad
  %back = fptrunc fp128 %widened to double
  %bits = bitcast double %back to i64
  %tiny_ok = icmp eq i64 %bits, 1
  %rounded = fptrunc fp128 %quad to float
  %as_integer = bitcast float %rounded to i32
  %round_ok = icmp eq i32 %as_integer, 0

  ; 2**113 + 1 is exactly halfway between two binary128 values.
  %high = load volatile i128, ptr @near_integer
  %measure = uitofp i128 %high to fp128
  %whole = fptoui fp128 %measure to i128
  %ties_even = icmp eq i128 %whole, 10384593717069655257060992658440192
  %fused0 = and i1 %tiny_ok, %round_ok
  %fused1 = and i1 %ties_even, %extended_ok
  %all = and i1 %fused0, %fused1
  %result = zext i1 %all to i32
  ret i32 %result
}
