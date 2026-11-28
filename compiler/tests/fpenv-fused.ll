; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"
@one = global double 1.0

declare double @llvm.experimental.constrained.sqrt.f64(double, metadata, metadata)
declare double @llvm.experimental.constrained.fma.f64(double, double, double, metadata, metadata)
declare double @llvm.experimental.constrained.fmuladd.f64(double, double, double, metadata, metadata)
declare i32 @llvm.get.fpenv.i32()
declare void @llvm.reset.fpenv()
declare void @llvm.set.fpmode.i32(i32)

define i32 @main() {
  %one = load volatile double, ptr @one
  %up = call double @llvm.experimental.constrained.sqrt.f64(double 2.0, metadata !"round.upward", metadata !"fpexcept.strict")
  %down = call double @llvm.experimental.constrained.sqrt.f64(double 2.0, metadata !"round.downward", metadata !"fpexcept.strict")
  %up.bits = bitcast double %up to i64
  %down.bits = bitcast double %down to i64
  %up.ok = icmp eq i64 %up.bits, 4609047870845172685
  %down.ok = icmp eq i64 %down.bits, 4609047870845172684
  %flags1 = call i32 @llvm.get.fpenv.i32()
  %flags1.ok = icmp eq i32 %flags1, 4097
  call void @llvm.reset.fpenv()
  %fma = call double @llvm.experimental.constrained.fma.f64(double %one, double 1.0, double 0x3CA0000000000000, metadata !"round.upward", metadata !"fpexcept.strict")
  %fma.bits = bitcast double %fma to i64
  %fma.ok = icmp eq i64 %fma.bits, 4607182418800017409
  %zero = call double @llvm.experimental.constrained.fmuladd.f64(double %one, double 1.0, double -1.0, metadata !"round.downward", metadata !"fpexcept.strict")
  %zero.bits = bitcast double %zero to i64
  %zero.ok = icmp eq i64 %zero.bits, -9223372036854775808
  %residual = call double @llvm.experimental.constrained.fma.f64(double 0x3FF0000002000000, double 0x3FEFFFFFFC000000, double -1.0, metadata !"round.tonearest", metadata !"fpexcept.strict")
  %residual.bits = bitcast double %residual to i64
  %residual.ok = icmp eq i64 %residual.bits, -4859383997932765184
  %separate = call double @llvm.experimental.constrained.fmuladd.f64(double 0x3FF0000002000000, double 0x3FEFFFFFFC000000, double -1.0, metadata !"round.tonearest", metadata !"fpexcept.strict")
  %separate.bits = bitcast double %separate to i64
  %separate.ok = icmp eq i64 %separate.bits, 0
  %bad = call double @llvm.experimental.constrained.sqrt.f64(double -1.0, metadata !"round.tonearest", metadata !"fpexcept.strict")
  %bad.ok = fcmp uno double %bad, %bad
  %flags2 = call i32 @llvm.get.fpenv.i32()
  %flags2.ok = icmp eq i32 %flags2, 4353
  call void @llvm.reset.fpenv()
  call void @llvm.set.fpmode.i32(i32 9)
  %ignored = call double @llvm.experimental.constrained.sqrt.f64(double -1.0, metadata !"round.dynamic", metadata !"fpexcept.ignore")
  %flags3 = call i32 @llvm.get.fpenv.i32()
  %flags3.ok = icmp eq i32 %flags3, 9
  %sqrt.ok = and i1 %up.ok, %down.ok
  %fused.ok = and i1 %fma.ok, %zero.ok
  %classes.ok = and i1 %sqrt.ok, %fused.ok
  %cancellation.ok = and i1 %residual.ok, %separate.ok
  %flag.ok = and i1 %flags1.ok, %flags2.ok
  %number.ok = and i1 %classes.ok, %bad.ok
  %strict.ok = and i1 %number.ok, %flag.ok
  %masked.ok = and i1 %strict.ok, %flags3.ok
  %ok = and i1 %masked.ok, %cancellation.ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
