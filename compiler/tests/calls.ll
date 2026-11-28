; SPDX-License-Identifier: Apache-2.0

define internal i32 @even(i32 %n) noinline {
entry:
  %base = icmp eq i32 %n, 0
  br i1 %base, label %exit, label %recurse
exit:
  ret i32 1
recurse:
  %next = sub i32 %n, 1
  %result = call i32 @odd(i32 %next)
  ret i32 %result
}

define internal i32 @odd(i32 %n) noinline {
entry:
  %base = icmp eq i32 %n, 0
  br i1 %base, label %exit, label %recurse
exit:
  ret i32 0
recurse:
  %next = sub i32 %n, 1
  %result = call i32 @even(i32 %next)
  ret i32 %result
}

define internal i32 @triangular(i32 %n) noinline {
entry:
  %save = alloca i32
  store i32 %n, ptr %save
  %base = icmp eq i32 %n, 0
  br i1 %base, label %exit, label %recurse
exit:
  ret i32 0
recurse:
  %next = sub i32 %n, 1
  %partial = call i32 @triangular(i32 %next)
  %original = load i32, ptr %save
  %result = add i32 %partial, %original
  ret i32 %result
}

define i32 @main() {
entry:
  %a = call i32 @triangular(i32 6)
  %b = call i32 @triangular(i32 10)
  %c = call i32 @even(i32 8)
  %d = call i32 @odd(i32 9)
  %e = add i32 %a, %b
  %f = add i32 %c, %d
  %g = add i32 %e, %f
  ret i32 %g
}
