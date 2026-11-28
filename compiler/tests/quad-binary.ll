; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32-f128:32"

@three = internal global i128 85073187878663883279657917106106662912
@largest = internal global i128 170135991163610696904058773219554885631
@tiny = internal global i128 1

define i32 @main() {
entry:
  %raw = load volatile i128, ptr @three
  %three = bitcast i128 %raw to fp128
  %one = bitcast i128 85065399433376081038215121361612832768 to fp128
  %two = bitcast i128 85070591730234615865843651857942052864 to fp128
  %four = fadd fp128 %three, %one
  %diff = fsub fp128 %four, %two
  %quotient = fdiv fp128 %three, %four
  %product = fmul fp128 %diff, %two
  %residue = frem fp128 %three, %two
  %quad_quotient = bitcast fp128 %quotient to i128
  %quad_product = bitcast fp128 %product to i128
  %quad_remainder = bitcast fp128 %residue to i128
  %quotient_ok = icmp eq i128 %quad_quotient, 85062803284946813624400856113448222720
  %product_ok = icmp eq i128 %quad_product, 85075784027093150693472182354271272960
  %remainder_ok = icmp eq i128 %quad_remainder, 85065399433376081038215121361612832768

  %largest = load volatile i128, ptr @largest
  %large = bitcast i128 %largest to fp128
  %overflow = fmul fp128 %large, %two
  %bits = bitcast fp128 %overflow to i128
  %inf_ok = icmp eq i128 %bits, 170135991163610696904058773219554885632

  %least = load volatile i128, ptr @tiny
  %subnormal = bitcast i128 %least to fp128
  %ties_to_zero = fdiv fp128 %subnormal, %two
  %round_bits = bitcast fp128 %ties_to_zero to i128
  %ties_ok = icmp eq i128 %round_bits, 0
  %first = and i1 %quotient_ok, %product_ok
  %second = and i1 %remainder_ok, %inf_ok
  %combined = and i1 %first, %second
  %ok = and i1 %combined, %ties_ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
