; SPDX-License-Identifier: Apache-2.0

define i8 @main() {
entry:
  store volatile i8 33, ptr inttoptr (i32 261633 to ptr)
  %sent = call i8 @roundtrip(ptr inttoptr (i32 261633 to ptr))
  %direct = load volatile i8, ptr inttoptr (i32 261633 to ptr)
  %matched = icmp eq i8 %direct, %sent
  %result = select i1 %matched, i8 %sent, i8 0
  ret i8 %result
}

define internal i8 @roundtrip(ptr %reg) noinline {
entry:
  store volatile i8 90, ptr %reg
  %sent = load volatile i8, ptr %reg
  ret i8 %sent
}
