; SPDX-License-Identifier: Apache-2.0

declare void @collector()
declare token @llvm.experimental.gc.statepoint.p0(i64 immarg, i32 immarg, ptr, i32 immarg, i32 immarg, ...)

define i32 @main() gc "statepoint-example" {
  %token = call token (i64, i32, ptr, i32, i32, ...) @llvm.experimental.gc.statepoint.p0(
    i64 7, i32 0, ptr elementtype(void ()) @collector, i32 0, i32 0, i32 0, i32 0)
  ret i32 0
}
