; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32-p1:32:32"

%root = type { ptr addrspace(1), i32 }
%statepoint.frame = type { ptr, i32, i64, [2 x %root] }
%shadow.frame = type { ptr, ptr, ptr, ptr }
%shadow.map = type { i32, i32, ptr }

@__adapx_gc_root_chain = external global ptr
@llvm_gc_root_chain = external global ptr
@old = addrspace(1) global [2 x i32] [i32 1, i32 2]
@moved = addrspace(1) global [2 x i32] [i32 41, i32 42]
@legacy.old = global i32 5
@legacy.moved = global i32 8
@metadata = constant i8 99
@automatic.root = global ptr addrspace(1) @old

declare token @llvm.experimental.gc.statepoint.p0(i64 immarg, i32 immarg, ptr, i32 immarg, i32 immarg, ...)
declare ptr addrspace(1) @llvm.experimental.gc.relocate.p1(token, i32 immarg, i32 immarg)
declare i32 @llvm.experimental.gc.result.i32(token)
declare i1 @llvm.experimental.gc.result.i1(token)
declare void @llvm.gcroot(ptr, ptr)
declare i32 @__gxx_personality_v0(...)

define internal i1 @nested.collect() nounwind {
  %head = load ptr, ptr @__adapx_gc_root_chain
  %parent = load ptr, ptr %head
  %id.addr = getelementptr %statepoint.frame, ptr %head, i32 0, i32 2
  %parent.id.addr = getelementptr %statepoint.frame, ptr %parent, i32 0, i32 2
  %id = load i64, ptr %id.addr
  %parent.id = load i64, ptr %parent.id.addr
  %id.ok = icmp eq i64 %id, 11
  %parent.ok = icmp eq i64 %parent.id, 7
  %ok = and i1 %id.ok, %parent.ok
  ret i1 %ok
}

define internal i32 @collect() nounwind gc "statepoint-example" {
  %token = call token (i64, i32, ptr, i32, i32, ...) @llvm.experimental.gc.statepoint.p0(
    i64 11, i32 0, ptr elementtype(i1 ()) @nested.collect, i32 0, i32 0, i32 0, i32 0)
  %stack.ok = call i1 @llvm.experimental.gc.result.i1(token %token)
  %frame = load ptr, ptr @__adapx_gc_root_chain
  %count.addr = getelementptr %statepoint.frame, ptr %frame, i32 0, i32 1
  %base.addr = getelementptr %statepoint.frame, ptr %frame, i32 0, i32 3, i32 0, i32 1
  %derived.addr = getelementptr %statepoint.frame, ptr %frame, i32 0, i32 3, i32 1, i32 1
  %id.addr = getelementptr %statepoint.frame, ptr %frame, i32 0, i32 2
  %id = load i64, ptr %id.addr
  %id.ok = icmp eq i64 %id, 7
  %count = load i32, ptr %count.addr
  %base = load i32, ptr %base.addr
  %derived = load i32, ptr %derived.addr
  %slots.ok = icmp eq i32 %count, 2
  %base.ok = icmp eq i32 %base, 0
  %derived.ok = icmp eq i32 %derived, 0
  %phases.ok = and i1 %base.ok, %derived.ok
  %indices.ok = and i1 %slots.ok, %phases.ok
  %header.ok = and i1 %indices.ok, %id.ok
  %ok = and i1 %header.ok, %stack.ok
  %left = getelementptr %statepoint.frame, ptr %frame, i32 0, i32 3, i32 0, i32 0
  %right = getelementptr %statepoint.frame, ptr %frame, i32 0, i32 3, i32 1, i32 0
  %old.left = load ptr addrspace(1), ptr %left
  %old.right = load ptr addrspace(1), ptr %right
  %old.a = load i32, ptr addrspace(1) %old.left
  %old.b = load i32, ptr addrspace(1) %old.right
  %a = add i32 %old.a, 40
  %b = add i32 %old.b, 40
  store i32 %a, ptr addrspace(1) @moved
  store i32 %b, ptr addrspace(1) getelementptr ([2 x i32], ptr addrspace(1) @moved, i32 0, i32 1)
  store i32 0, ptr addrspace(1) %old.left
  store i32 0, ptr addrspace(1) %old.right
  store ptr addrspace(1) @moved, ptr %left
  store ptr addrspace(1) getelementptr ([2 x i32], ptr addrspace(1) @moved, i32 0, i32 1), ptr %right
  %result = select i1 %ok, i32 4, i32 0
  ret i32 %result
}

define internal i1 @collect.legacy() nounwind {
  %head = load ptr, ptr @llvm_gc_root_chain
  %map.addr = getelementptr %shadow.frame, ptr %head, i32 0, i32 1
  %map = load ptr, ptr %map.addr
  %count = load i32, ptr %map
  %meta.addr = getelementptr %shadow.map, ptr %map, i32 0, i32 2
  %meta = load ptr, ptr %meta.addr
  %root = getelementptr %shadow.frame, ptr %head, i32 0, i32 2
  %unused.addr = getelementptr %shadow.frame, ptr %head, i32 0, i32 3
  %unused = load ptr, ptr %unused.addr
  store ptr @legacy.moved, ptr %root
  %count.ok = icmp eq i32 %count, 2
  %meta.ok = icmp eq ptr %meta, @metadata
  %unused.ok = icmp eq ptr %unused, null
  %map.ok = and i1 %count.ok, %meta.ok
  %ok = and i1 %map.ok, %unused.ok
  ret i1 %ok
}

define internal i1 @legacy() gc "shadow-stack" {
  %root = alloca ptr
  %unused = alloca ptr
  call void @llvm.gcroot(ptr %root, ptr @metadata)
  call void @llvm.gcroot(ptr %unused, ptr null)
  store ptr @legacy.old, ptr %root
  %metadata.ok = call i1 @collect.legacy()
  %new = load ptr, ptr %root
  %value = load i32, ptr %new
  %value.ok = icmp eq i32 %value, 8
  %ok = and i1 %metadata.ok, %value.ok
  ret i1 %ok
}

define internal void @automatic.collect() nounwind {
  %frame = load ptr, ptr @__adapx_gc_root_chain
  %slot = getelementptr %statepoint.frame, ptr %frame, i32 0, i32 3, i32 0, i32 0
  store ptr addrspace(1) @moved, ptr %slot
  ret void
}

define internal i1 @automatic() nounwind gc "statepoint-example" {
  %root = load volatile ptr addrspace(1), ptr @automatic.root
  call void @automatic.collect()
  %result = load i32, ptr addrspace(1) %root
  %ok = icmp eq i32 %result, 41
  ret i1 %ok
}

define i32 @main() gc "statepoint-example" personality ptr @__gxx_personality_v0 {
  %left = getelementptr [2 x i32], ptr addrspace(1) @old, i32 0, i32 0
  %right = getelementptr [2 x i32], ptr addrspace(1) @old, i32 0, i32 1
  %token = invoke token (i64, i32, ptr, i32, i32, ...) @llvm.experimental.gc.statepoint.p0(
    i64 7, i32 0, ptr elementtype(i32 ()) @collect, i32 0, i32 0, i32 0, i32 0)
    ["gc-live"(ptr addrspace(1) %left, ptr addrspace(1) %right)]
    to label %collected unwind label %unexpected
collected:
  %collection = call i32 @llvm.experimental.gc.result.i32(token %token)
  %new.left = call ptr addrspace(1) @llvm.experimental.gc.relocate.p1(token %token, i32 0, i32 0)
  %new.right = call ptr addrspace(1) @llvm.experimental.gc.relocate.p1(token %token, i32 0, i32 1)
  %a = load i32, ptr addrspace(1) %new.left
  %b = load i32, ptr addrspace(1) %new.right
  %pair = add i32 %a, %b
  %total = add i32 %pair, %collection
  %statepoint.ok = icmp eq i32 %total, 87
  %legacy.ok = call i1 @legacy() #0
  %automatic.ok = call i1 @automatic() #0
  %statepoint.head = load ptr, ptr @__adapx_gc_root_chain
  %legacy.head = load ptr, ptr @llvm_gc_root_chain
  %statepoint.empty = icmp eq ptr %statepoint.head, null
  %legacy.empty = icmp eq ptr %legacy.head, null
  %heads.ok = and i1 %statepoint.empty, %legacy.empty
  %values.ok = and i1 %statepoint.ok, %legacy.ok
  %all.values.ok = and i1 %values.ok, %automatic.ok
  %ok = and i1 %all.values.ok, %heads.ok
  %result = zext i1 %ok to i32
  ret i32 %result
unexpected:
  %pad = landingpad token cleanup
  resume token %pad
}

attributes #0 = { "gc-leaf-function" }
