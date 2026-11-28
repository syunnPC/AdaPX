; SPDX-License-Identifier: Apache-2.0

@text = internal global [6 x i8] c"abcd.."
@length = internal global i32 4

declare void @llvm.memmove.p0.p0.i32(ptr, ptr, i32, i1 immarg)

define i8 @main() {
  %size = load volatile i32, ptr @length
  %next = getelementptr [6 x i8], ptr @text, i32 0, i32 1
  call void @llvm.memmove.p0.p0.i32(ptr %next, ptr @text, i32 %size, i1 false)
  %tag = load i8, ptr %next
  switch i8 %tag, label %fail [i8 97, label %check i8 98, label %other]
check:
  %last = getelementptr [6 x i8], ptr @text, i32 0, i32 4
  %byte = load i8, ptr %last
  ret i8 %byte
other:
  ret i8 1
fail:
  ret i8 0
}
