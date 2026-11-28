; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

@words = internal global [2 x i32] zeroinitializer, align 8

define internal i64 @write(ptr %where, i64 %bits) noinline {
entry:
  store i64 %bits, ptr %where, align 8
  %read = load volatile i64, ptr %where, align 8
  ret i64 %read
}

define i32 @main() {
entry:
  %written = call i64 @write(ptr @words, i64 30064771114)
  %low = trunc i64 %written to i32
  %next = getelementptr [2 x i32], ptr @words, i32 0, i32 1
  %high = load volatile i32, ptr %next
  %high_word_preserved = icmp eq i32 %high, 7
  %result = select i1 %high_word_preserved, i32 %low, i32 0
  ret i32 %result
}
