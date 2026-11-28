; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

@values = internal global [3 x i16] [i16 5, i16 73, i16 101]
@selected = internal global ptr getelementptr ([3 x i16], ptr @values, i32 0, i32 2)

define internal i16 @apply(ptr %where, i16 %addend) {
entry:
  %value = load i16, ptr %where
  %result = add i16 %value, %addend
  store i16 %result, ptr %where
  ret i16 %result
}

define i16 @main() {
entry:
  %slot = alloca i16
  %index = load volatile i16, ptr @values
  %next = add i16 %index, -4
  %where = getelementptr [3 x i16], ptr @values, i32 0, i16 %next
  %pointer = load ptr, ptr @selected
  %value = load i16, ptr %pointer
  store i16 %value, ptr %slot
  %addend = load i16, ptr %slot
  %updated = call i16 @apply(ptr %where, i16 %addend)
  ret i16 %updated
}
