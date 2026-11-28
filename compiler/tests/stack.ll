; SPDX-License-Identifier: Apache-2.0

@size = global i32 7
declare ptr @llvm.stacksave.p0()
declare void @llvm.stackrestore.p0(ptr)

define internal i8 @use_buffer(i32 %count, ptr %keep) {
  %old = call ptr @llvm.stacksave.p0()
  %block = alloca i8, i32 %count, align 16
  %last = sub i32 %count, 1
  %byte = getelementptr i8, ptr %block, i32 %last
  store volatile i8 23, ptr %byte
  %x = load volatile i8, ptr %keep
  %y = load volatile i8, ptr %byte
  call void @llvm.stackrestore.p0(ptr %old)
  %sum = add i8 %x, %y
  ret i8 %sum
}
define i8 @main() {
  %n = load volatile i32, ptr @size
  %space = alloca i8, i32 %n, align 8
  store volatile i8 19, ptr %space
  %answer = call i8 @use_buffer(i32 %n, ptr %space)
  ret i8 %answer
}
