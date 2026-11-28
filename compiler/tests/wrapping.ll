; SPDX-License-Identifier: Apache-2.0

@input = internal global i8 -1

define i8 @main() {
entry:
  %input = load volatile i8, ptr @input
  %a = add i8 %input, 3
  %negative = icmp slt i8 %input, %a
  %result = select i1 %negative, i8 %a, i8 7
  ret i8 %result
}
