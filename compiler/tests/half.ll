; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

@tiny = internal global i16 1
@bf_value = internal global i16 49028

define i32 @main() {
entry:
  %raw = load volatile i16, ptr @tiny
  %smallest = bitcast i16 %raw to half
  %three = fadd half %smallest, 0xH0002
  %tie = fmul half %three, 0xH3800
  %bits = bitcast half %tie to i16
  %rounds_even = icmp eq i16 %bits, 2
  %negative = fneg half %tie
  %negative_bits = bitcast half %negative to i16
  %negative_ok = icmp eq i16 %negative_bits, -32766

  %bf_raw = load volatile i16, ptr @bf_value
  %bf = bitcast i16 %bf_raw to bfloat
  %bf_wide = fpext bfloat %bf to float
  %bf_back = fptrunc float %bf_wide to bfloat
  %bf_back_raw = bitcast bfloat %bf_back to i16
  %bfloat_ok = icmp eq i16 %bf_back_raw, -16508
  %ok = and i1 %rounds_even, %negative_ok
  %all_ok = and i1 %ok, %bfloat_ok
  %result = zext i1 %all_ok to i32
  ret i32 %result
}
