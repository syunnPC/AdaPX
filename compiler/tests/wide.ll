; SPDX-License-Identifier: Apache-2.0

@input = internal global i64 8589934591
@result = internal global i72 0

define i32 @main() {
  %x = load volatile i64, ptr @input
  %inc = add i64 %x, 2
  %w = zext i64 %inc to i72
  %product = mul i72 %w, 4294967297
  store i72 %product, ptr @result
  %top = lshr i72 %product, 32
  %out = trunc i72 %top to i32
  ret i32 %out
}
