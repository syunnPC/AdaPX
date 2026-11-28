; SPDX-License-Identifier: Apache-2.0

@sample = internal global i32 -201
@divisor = internal global i32 7
@order_left = internal global <3 x i64> <i64 -1, i64 2, i64 3>
@order_right = internal global <3 x i64> <i64 2, i64 -1, i64 3>

declare i128 @llvm.scmp.i128.i64(i64, i64)
declare <3 x i2> @llvm.ucmp.v3i2.v3i64(<3 x i64>, <3 x i64>)

define i32 @main() {
  %x = load volatile i32, ptr @sample
  %d = load volatile i32, ptr @divisor
  %quotient = sdiv i32 %x, %d
  %remainder = srem i32 %x, %d
  %q = icmp eq i32 %quotient, -28
  %r = icmp eq i32 %remainder, -5
  %signed_ok = and i1 %q, %r
  br i1 %signed_ok, label %unsigned, label %signed_error
signed_error:
  ret i32 1
unsigned:
  ; The high bit of %x distinguishes signed from unsigned division.
  %uq = udiv i32 %x, %d
  %ur = urem i32 %x, %d
  %uq_ok = icmp eq i32 %uq, 613566727
  %ur_ok = icmp eq i32 %ur, 6
  %unsigned_ok = and i1 %uq_ok, %ur_ok
  br i1 %unsigned_ok, label %shift, label %unsigned_error
unsigned_error:
  ret i32 2
shift:
  %left = shl i32 %x, %d
  %right = ashr i32 %left, %d
  %logical = lshr i32 %left, %d
  %sign_extended = icmp eq i32 %right, -201
  %zero_extended = icmp eq i32 %logical, 33554231
  %shift_ok = and i1 %sign_extended, %zero_extended
  br i1 %shift_ok, label %ordering, label %shift_error
shift_error:
  ret i32 3
ordering:
  %lhs = load volatile <3 x i64>, ptr @order_left
  %rhs = load volatile <3 x i64>, ptr @order_right
  %negative = extractelement <3 x i64> %lhs, i32 0
  %positive = extractelement <3 x i64> %rhs, i32 0
  %signed_order = call i128 @llvm.scmp.i128.i64(i64 %negative, i64 %positive)
  %signed_correct = icmp eq i128 %signed_order, -1
  %unsigned_order = call <3 x i2> @llvm.ucmp.v3i2.v3i64(<3 x i64> %lhs, <3 x i64> %rhs)
  %larger = extractelement <3 x i2> %unsigned_order, i32 0
  %smaller = extractelement <3 x i2> %unsigned_order, i32 1
  %equal = extractelement <3 x i2> %unsigned_order, i32 2
  %is_greater = icmp eq i2 %larger, 1
  %is_less = icmp eq i2 %smaller, -1
  %is_equal = icmp eq i2 %equal, 0
  %first_two = and i1 %is_greater, %is_less
  %unsigned_correct = and i1 %first_two, %is_equal
  %correct = and i1 %signed_correct, %unsigned_correct
  %status = select i1 %correct, i32 0, i32 4
  ret i32 %status
}
