; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

@input = internal global [2 x i32] [i32 18, i32 24]
@count = internal global i32 2
@wrap = internal global i32 -2
@records = internal global [16 x i32] [i32 6, i32 0, i32 -1, i32 0, i32 14, i32 0, i32 18, i32 0, i32 22, i32 0, i32 -13, i32 0, i32 38, i32 0, i32 91, i32 0]
@output = internal global <8 x i32> splat (i32 -9)
@total = internal global i32 7

declare i32 @llvm.vscale.i32()
declare <vscale x 4 x i32> @llvm.stepvector.nxv4i32()
declare <vscale x 2 x i1> @llvm.get.active.lane.mask.nxv2i1.i32(i32, i32)
declare <vscale x 2 x i32> @llvm.vp.load.nxv2i32.p0(ptr, <vscale x 2 x i1>, i32)
declare <4 x i32> @llvm.experimental.vp.strided.load.v4i32.p0.i32(ptr, i32, <4 x i1>, i32)
declare void @llvm.vp.store.v4i32.p0(<4 x i32>, ptr, <4 x i1>, i32)
declare <4 x i1> @llvm.vp.icmp.v4i32(<4 x i32>, <4 x i32>, metadata, <4 x i1>, i32)
declare <4 x i32> @llvm.vp.add.v4i32(<4 x i32>, <4 x i32>, <4 x i1>, i32)
declare <4 x i32> @llvm.vp.merge.v4i32(<4 x i1>, <4 x i32>, <4 x i32>, i32)
declare i1 @llvm.vector.reduce.and.v8i1(<8 x i1>)
declare <vscale x 2 x i32> @llvm.vp.udiv.nxv2i32(<vscale x 2 x i32>, <vscale x 2 x i32>, <vscale x 2 x i1>, i32)
declare i32 @llvm.vp.reduce.add.nxv2i32(i32, <vscale x 2 x i32>, <vscale x 2 x i1>, i32)
declare i32 @llvm.vector.reduce.add.nxv2i32(<vscale x 2 x i32>)
declare <vscale x 2 x i32> @llvm.vector.extract.nxv2i32.nxv4i32(<vscale x 4 x i32>, i64 immarg)
declare i32 @llvm.experimental.get.vector.length.i32(i32, i32 immarg, i1 immarg)

define internal <vscale x 2 x i32> @subvector(<vscale x 4 x i32> %vector) #0 {
entry:
  %slice = call <vscale x 2 x i32> @llvm.vector.extract.nxv2i32.nxv4i32(<vscale x 4 x i32> %vector, i64 2)
  ret <vscale x 2 x i32> %slice
}

; Process positive values in a sequence of two-field records, with a short
; tail and holes in the mask. Negative records and padding must stay untouched.
define internal i1 @process_records() {
entry:
  %count = load volatile i32, ptr @total
  br label %body
body:
  %start = phi i32 [ 0, %entry ], [ %next, %body ]
  %remaining = sub i32 %count, %start
  %tail = icmp ult i32 %remaining, 4
  %length = select i1 %tail, i32 %remaining, i32 4
  %field_index = shl i32 %start, 1
  %input = getelementptr i32, ptr @records, i32 %field_index
  %source = call <4 x i32> @llvm.experimental.vp.strided.load.v4i32.p0.i32(ptr align 4 %input, i32 8, <4 x i1> splat (i1 true), i32 %length)
  %positive = call <4 x i1> @llvm.vp.icmp.v4i32(<4 x i32> %source, <4 x i32> zeroinitializer, metadata !"sgt", <4 x i1> splat (i1 true), i32 %length)
  %added = call <4 x i32> @llvm.vp.add.v4i32(<4 x i32> %source, <4 x i32> splat (i32 2), <4 x i1> %positive, i32 %length)
  %merged = call <4 x i32> @llvm.vp.merge.v4i32(<4 x i1> %positive, <4 x i32> %added, <4 x i32> splat (i32 -99), i32 %length)
  %out = getelementptr i32, ptr @output, i32 %start
  call void @llvm.vp.store.v4i32.p0(<4 x i32> %merged, ptr align 4 %out, <4 x i1> %positive, i32 %length)
  %next = add i32 %start, %length
  br i1 %tail, label %done, label %body
done:
  %result = load volatile <8 x i32>, ptr @output
  %matches = icmp eq <8 x i32> %result, <i32 8, i32 -9, i32 16, i32 20, i32 24, i32 -9, i32 40, i32 -9>
  %valid = call i1 @llvm.vector.reduce.and.v8i1(<8 x i1> %matches)
  ret i1 %valid
}

define i32 @main() #0 {
entry:
  %stack = alloca <vscale x 2 x i32>
  %scale = call i32 @llvm.vscale.i32()
  %indices = call <vscale x 4 x i32> @llvm.stepvector.nxv4i32()
  %subvector = call <vscale x 2 x i32> @subvector(<vscale x 4 x i32> %indices)
  store <vscale x 2 x i32> %subvector, ptr %stack
  %stored = load volatile <vscale x 2 x i32>, ptr %stack
  %sum = call i32 @llvm.vector.reduce.add.nxv2i32(<vscale x 2 x i32> %stored)
  %plus = add <vscale x 2 x i32> %stored, splat (i32 1)
  %splat = shufflevector <vscale x 2 x i32> %plus, <vscale x 2 x i32> poison, <vscale x 2 x i32> zeroinitializer
  %splat_sum = call i32 @llvm.vector.reduce.add.nxv2i32(<vscale x 2 x i32> %splat)

  %count = load volatile i32, ptr @count
  %vl = call i32 @llvm.experimental.get.vector.length.i32(i32 %count, i32 2, i1 true)
  %mask = call <vscale x 2 x i1> @llvm.get.active.lane.mask.nxv2i1.i32(i32 0, i32 %count)
  %loaded = call <vscale x 2 x i32> @llvm.vp.load.nxv2i32.p0(ptr align 4 @input, <vscale x 2 x i1> %mask, i32 %vl)
  %divided = call <vscale x 2 x i32> @llvm.vp.udiv.nxv2i32(<vscale x 2 x i32> %loaded, <vscale x 2 x i32> %loaded, <vscale x 2 x i1> %mask, i32 %vl)
  %divided_sum = call i32 @llvm.vp.reduce.add.nxv2i32(i32 0, <vscale x 2 x i32> %divided, <vscale x 2 x i1> %mask, i32 %vl)

  %wrap = load volatile i32, ptr @wrap
  %wrapping_mask = call <vscale x 2 x i1> @llvm.get.active.lane.mask.nxv2i1.i32(i32 %wrap, i32 1)
  %wrapped = extractelement <vscale x 2 x i1> %wrapping_mask, i32 2
  %a = add i32 %sum, %splat_sum
  %b = add i32 %divided_sum, %scale
  %c = add i32 %a, %b
  %d = add i32 %c, ptrtoint (ptr getelementptr (<vscale x 2 x i32>, ptr null, i32 1) to i32)
  %batch_valid = call i1 @process_records()
  %unwrapped = xor i1 %wrapped, true
  %valid = and i1 %unwrapped, %batch_valid
  %result = select i1 %valid, i32 %d, i32 0
  ret i32 %result
}

attributes #0 = { vscale_range(2,4) }
