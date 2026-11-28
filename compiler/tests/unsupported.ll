; SPDX-License-Identifier: Apache-2.0

declare i32 @foreign_unresolved()

define i32 @main() {
  %result = call i32 @foreign_unresolved()
  ret i32 %result
}
