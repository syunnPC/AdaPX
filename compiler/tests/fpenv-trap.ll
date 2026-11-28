; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"
declare void @llvm.set.fpmode.i32(i32)
declare void @llvm.set.rounding(i32)
declare float @llvm.experimental.constrained.sqrt.f32(float, metadata, metadata)

define i32 @main() {
  call void @llvm.set.fpmode.i32(i32 9)
  call void @llvm.set.rounding(i32 2)
  %strict = call float @llvm.experimental.constrained.sqrt.f32(float -1.0, metadata !"round.dynamic", metadata !"fpexcept.strict")
  ret i32 0
}
