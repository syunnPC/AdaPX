; SPDX-License-Identifier: Apache-2.0

define i16 @main() {
entry:
  br label %loop

loop:
  %i = phi i16 [ 0, %entry ], [ %next, %loop ]
  %left = phi i16 [ 8, %entry ], [ %right, %loop ]
  %right = phi i16 [ 3, %entry ], [ %left, %loop ]
  %next = add i16 %i, 1
  %again = icmp ult i16 %next, 2
  br i1 %again, label %loop, label %done

done:
  %difference = sub i16 %left, %right
  ret i16 %difference
}
