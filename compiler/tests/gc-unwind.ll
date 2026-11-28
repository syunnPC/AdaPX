; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32-p1:32:32"
@__adapx_gc_root_chain = external global ptr
@source = addrspace(1) global i32 1
@moved = addrspace(1) global i32 42
@seen = global i32 0
@_ZTIi = external constant i8
@_ZTIf = external constant i8
declare i32 @__gxx_personality_v0(...)
declare ptr @__cxa_allocate_exception(i32)
declare void @__cxa_throw(ptr, ptr, ptr) noreturn
declare ptr @__cxa_begin_catch(ptr) nounwind
declare void @__cxa_end_catch()
declare token @llvm.experimental.gc.statepoint.p0(i64 immarg, i32 immarg, ptr, i32 immarg, i32 immarg, ...)
declare ptr addrspace(1) @llvm.experimental.gc.relocate.p1(token, i32 immarg, i32 immarg)

%statepoint.frame = type { ptr, i32, i64, [1 x { ptr addrspace(1), i32 }] }

define internal void @thrower() {
  %head = load ptr, ptr @__adapx_gc_root_chain
  %root = getelementptr %statepoint.frame, ptr %head, i32 0, i32 3, i32 0, i32 0
  store ptr addrspace(1) @moved, ptr %root
  %payload = call ptr @__cxa_allocate_exception(i32 4)
  store i32 5, ptr %payload
  call void @__cxa_throw(ptr %payload, ptr @_ZTIi, ptr null)
  unreachable
}

define internal void @managed() gc "statepoint-example" personality ptr @__gxx_personality_v0 {
  %token = invoke token (i64, i32, ptr, i32, i32, ...) @llvm.experimental.gc.statepoint.p0(
    i64 7, i32 0, ptr elementtype(void ()) @thrower, i32 0, i32 0, i32 0, i32 0)
    ["gc-live"(ptr addrspace(1) @source)]
  to label %normal unwind label %exceptional
normal:
  ret void
exceptional:
  %pad = landingpad token cleanup
  %relocated = call ptr addrspace(1) @llvm.experimental.gc.relocate.p1(token %pad, i32 0, i32 0)
  %value = load i32, ptr addrspace(1) %relocated
  store i32 %value, ptr @seen
  resume token %pad
}

define internal void @managed.miss() gc "statepoint-example" personality ptr @__gxx_personality_v0 {
  %token = invoke token (i64, i32, ptr, i32, i32, ...) @llvm.experimental.gc.statepoint.p0(
    i64 8, i32 0, ptr elementtype(void ()) @thrower, i32 0, i32 0, i32 0, i32 0)
  ["gc-live"(ptr addrspace(1) @source)]
  to label %normal unwind label %exceptional
normal:
  ret void
exceptional:
  %pad = landingpad token catch ptr @_ZTIf
  store i32 99, ptr @seen
  resume token %pad
}

define internal i1 @check(i1 %match) personality ptr @__gxx_personality_v0 {
  br i1 %match, label %first, label %second
first:
  invoke void @managed() to label %wrong unwind label %caught
second:
  invoke void @managed.miss() to label %wrong unwind label %caught
wrong:
  ret i1 false
caught:
  %exception = landingpad {ptr, i32} catch ptr null
  %raw = extractvalue {ptr, i32} %exception, 0
  %object = call ptr @__cxa_begin_catch(ptr %raw)
  %value = load i32, ptr %object
  call void @__cxa_end_catch()
  %head = load ptr, ptr @__adapx_gc_root_chain
  %cleared = icmp eq ptr %head, null
  %good = icmp eq i32 %value, 5
  %exception.ok = and i1 %cleared, %good
  ret i1 %exception.ok
}

define i32 @main() {
  %first = call i1 @check(i1 true)
  %relocated = load i32, ptr @seen
  %relocation.ok = icmp eq i32 %relocated, 42
  store i32 0, ptr @seen
  %second = call i1 @check(i1 false)
  %unmatched = load i32, ptr @seen
  %unmatched.ok = icmp eq i32 %unmatched, 0
  %exceptions.ok = and i1 %first, %second
  %handlers.ok = and i1 %relocation.ok, %unmatched.ok
  %ok = and i1 %exceptions.ok, %handlers.ok
  %result = zext i1 %ok to i32
  ret i32 %result
}
