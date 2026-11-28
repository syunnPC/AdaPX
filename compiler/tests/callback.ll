; SPDX-License-Identifier: Apache-2.0

@transform = internal global [2 x ptr] [ptr @scale, ptr @bias]
@index = internal global i32 1
@increase = internal alias i32 (i32), ptr @bias
declare i1 @llvm.type.test(ptr, metadata)

define internal i32 @scale(i32 %v) !type !1 {
  %result = add i32 %v, %v
  ret i32 %result
}

define internal i32 @bias(i32 %v) !type !0 {
  %result = add i32 %v, 3
  ret i32 %result
}

define i32 @main() {
  %i = load volatile i32, ptr @index
  %slot = getelementptr [2 x ptr], ptr @transform, i32 0, i32 %i
  %f = load ptr, ptr %slot
  %allowed = call i1 @llvm.type.test(ptr %f, metadata !"transform")
  %foreign = call i1 @llvm.type.test(ptr %f, metadata !"report")
  %not_foreign = xor i1 %foreign, true
  %valid = and i1 %allowed, %not_foreign
  br i1 %valid, label %invoke, label %reject
invoke:
  %value = call i32 %f(i32 36)
  %result = call i32 @increase(i32 %value)
  ret i32 %result
reject:
  ret i32 -1
}

!0 = !{i64 0, !"transform"}
!1 = !{i64 0, !"report"}
