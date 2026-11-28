; SPDX-License-Identifier: Apache-2.0

%record = type { i8, [2 x i16], i32 }
@start = global %record { i8 7, [2 x i16] [i16 13, i16 31], i32 8 }

define internal %record @update(%record %old, i16 %value) {
  %n = extractvalue %record %old, 1, 1
  %sum = add i16 %n, %value
  %new = insertvalue %record %old, i16 %sum, 1, 0
  ret %record %new
}

define i16 @main() {
  %r = load %record, ptr @start
  %s = call %record @update(%record %r, i16 11)
  store %record %s, ptr @start
  %ptr = getelementptr %record, ptr @start, i32 0, i32 1, i32 0
  %v = load volatile i16, ptr %ptr
  ret i16 %v
}
