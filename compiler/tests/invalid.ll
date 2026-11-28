; SPDX-License-Identifier: Apache-2.0

define i32 @main() {
entry:
  br i1 true, label %left, label %right

left:
  %value = add i32 1, 2
  br label %right

right:
  ret i32 %value
}
