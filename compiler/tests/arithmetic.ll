; SPDX-License-Identifier: Apache-2.0

define i32 @main() {
entry:
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi i32 [ 65535, %entry ], [ %updated, %loop ]
  %next = add i32 %i, 1
  %updated = add i32 %sum, 3
  %again = icmp slt i32 %next, 2
  br i1 %again, label %loop, label %done

done:
  ret i32 %updated
}
