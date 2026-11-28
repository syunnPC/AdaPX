; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32-f80:32"

@three = internal global x86_fp80 0xK4000C000000000000000
@tiny = internal global x86_fp80 0xK00000000000000000001
@largest = internal global x86_fp80 0xK7FFEFFFFFFFFFFFFFFFF
@zero = internal global x86_fp80 0xK00000000000000000000

define i32 @main() {
entry:
  %x = load volatile x86_fp80, ptr @three
  %tiny = load volatile x86_fp80, ptr @tiny
  %largest = load volatile x86_fp80, ptr @largest
  %zero = load volatile x86_fp80, ptr @zero
  %sum = fadd x86_fp80 %x, 0xK3FFF8000000000000000
  %sum_ok = fcmp oeq x86_fp80 %sum, 0xK40018000000000000000
  %difference = fsub x86_fp80 %sum, %x
  %difference_ok = fcmp oeq x86_fp80 %difference, 0xK3FFF8000000000000000
  %product = fmul x86_fp80 %x, %difference
  %product_ok = fcmp oeq x86_fp80 %product, %x
  %divided = fdiv x86_fp80 %x, %sum
  %divided_ok = fcmp oeq x86_fp80 %divided, 0xK3FFEC000000000000000
  %remainder = frem x86_fp80 %x, 0xK40008000000000000000
  %remainder_ok = fcmp oeq x86_fp80 %remainder, 0xK3FFF8000000000000000
  %underflow = fmul x86_fp80 %tiny, 0xK3FFE8000000000000000
  %underflow_ok = fcmp oeq x86_fp80 %underflow, %zero
  %overflow = fadd x86_fp80 %largest, %largest
  %overflow_ok = fcmp oeq x86_fp80 %overflow, 0xK7FFF8000000000000000
  %by_zero = fdiv x86_fp80 %x, %zero
  %by_zero_ok = fcmp oeq x86_fp80 %by_zero, %overflow
  %nan = fdiv x86_fp80 %zero, %zero
  %nan_ok = fcmp uno x86_fp80 %nan, %nan
  %a = and i1 %sum_ok, %difference_ok
  %b = and i1 %product_ok, %divided_ok
  %c = and i1 %remainder_ok, %underflow_ok
  %d = and i1 %overflow_ok, %by_zero_ok
  %e = and i1 %a, %b
  %f = and i1 %c, %d
  %g = and i1 %e, %f
  %h = and i1 %g, %nan_ok
  %result = zext i1 %h to i32
  ret i32 %result
}
