; SPDX-License-Identifier: Apache-2.0

@next = internal global ptr @odd
@count = internal global i32 6001

define internal i32 @even(i32 %n, i32 %first, i32 %second) {
  %done = icmp eq i32 %n, 0
  br i1 %done, label %finish, label %step
finish:
  ret i32 %first
step:
  %decr = sub i32 %n, 1
  %f = load volatile ptr, ptr @next
  %r = musttail call i32 %f(i32 %decr, i32 %second, i32 %first)
  ret i32 %r
}
define internal i32 @odd(i32 %n, i32 %first, i32 %second) {
  %done = icmp eq i32 %n, 0
  br i1 %done, label %finish, label %step
finish:
  ret i32 %first
step:
  %decr = sub i32 %n, 1
  %r = musttail call i32 @even(i32 %decr, i32 %second, i32 %first)
  ret i32 %r
}
define i32 @main() {
  %n = load volatile i32, ptr @count
  %r = call i32 @even(i32 %n, i32 17, i32 42)
  ret i32 %r
}
