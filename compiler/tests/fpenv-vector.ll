; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"
declare <2 x double> @llvm.experimental.constrained.sqrt.v2f64(<2 x double>, metadata, metadata)
define i32 @main() {
  %v = call <2 x double> @llvm.experimental.constrained.sqrt.v2f64(<2 x double> <double 1.0, double 4.0>, metadata !"round.upward", metadata !"fpexcept.strict")
  %l = extractelement <2 x double> %v, i32 1
  %s = bitcast double %l to i64
  %t = icmp eq i64 %s, 4611686018427387904
  %r = zext i1 %t to i32
  ret i32 %r
}
