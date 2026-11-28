; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

declare ptr @malloc(i32)
declare void @free(ptr)
declare token @llvm.coro.id(i32, ptr, ptr, ptr)
declare i32 @llvm.coro.size.i32()
declare ptr @llvm.coro.begin(token, ptr)
declare i8 @llvm.coro.suspend(token, i1)
declare ptr @llvm.coro.free(token, ptr)
declare i1 @llvm.coro.end(ptr, i1, token)
declare void @llvm.coro.resume(ptr)
declare void @llvm.coro.destroy(ptr)

define ptr @counter(ptr %value, i32 %start) presplitcoroutine {
entry:
  %id = call token @llvm.coro.id(i32 0, ptr null, ptr null, ptr null)
  %size = call i32 @llvm.coro.size.i32()
  %storage = call ptr @malloc(i32 %size)
  %handle = call ptr @llvm.coro.begin(token %id, ptr %storage)
  store i32 %start, ptr %value
  %action = call i8 @llvm.coro.suspend(token none, i1 false)
  switch i8 %action, label %return [i8 0, label %resume
                                    i8 1, label %destroy]
resume:
  %next = add i32 %start, 2
  store i32 %next, ptr %value
  %final = call i8 @llvm.coro.suspend(token none, i1 true)
  switch i8 %final, label %return [i8 0, label %invalid
                                   i8 1, label %destroy]
invalid:
  unreachable
destroy:
  %address = call ptr @llvm.coro.free(token %id, ptr %handle)
  call void @free(ptr %address)
  br label %return
return:
  call i1 @llvm.coro.end(ptr %handle, i1 false, token none)
  ret ptr %handle
}

define i32 @main() {
  %value = alloca i32
  %handle = call ptr @counter(ptr %value, i32 20)
  %first = load i32, ptr %value
  call void @llvm.coro.resume(ptr %handle)
  %second = load i32, ptr %value
  call void @llvm.coro.destroy(ptr %handle)
  %total = add i32 %first, %second
  ret i32 %total
}
