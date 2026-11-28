; SPDX-License-Identifier: Apache-2.0

target datalayout = "e-p:32:32"

@counter = internal global i32 42, align 4
@flags = internal global i16 16387, align 2
@wide = internal global i64 0, align 8

define internal i32 @increment(ptr %counter, i32 %amount) noinline {
entry:
  %prior = atomicrmw add ptr %counter, i32 %amount acq_rel
  ret i32 %prior
}

define i32 @main() {
entry:
  %before_add = call i32 @increment(ptr @counter, i32 7)
  %add_ok = icmp eq i32 %before_add, 42
  %before_sub = atomicrmw sub ptr @counter, i32 6 monotonic
  %sub_ok = icmp eq i32 %before_sub, 49
  %before_exchange = atomicrmw xchg ptr @counter, i32 100 seq_cst
  %exchange_ok = icmp eq i32 %before_exchange, 43
  %prior_flags = atomicrmw or ptr @flags, i16 3840 seq_cst
  %flags_or_ok = icmp eq i16 %prior_flags, 16387
  %set_flags = atomicrmw and ptr @flags, i16 -3841 seq_cst
  %flags_and_ok = icmp eq i16 %set_flags, 20227
  %cleared_flags = load atomic i16, ptr @flags acquire, align 2
  %flags_cleared_ok = icmp eq i16 %cleared_flags, 16387
  %flags_previous_ok = and i1 %flags_or_ok, %flags_and_ok
  %flags_ok = and i1 %flags_previous_ok, %flags_cleared_ok
  fence seq_cst
  %current = load atomic i32, ptr @counter seq_cst, align 4
  %current_ok = icmp eq i32 %current, 100
  store atomic i64 12345678910, ptr @wide release, align 8
  %wide = load atomic i64, ptr @wide acquire, align 8
  %wide_ok = icmp eq i64 %wide, 12345678910
  %no_change = cmpxchg ptr @wide, i64 17, i64 11 acquire monotonic
  %failed_old = extractvalue { i64, i1 } %no_change, 0
  %failed = extractvalue { i64, i1 } %no_change, 1
  %keeps_value = icmp eq i64 %failed_old, 12345678910
  %failed_ok = xor i1 %failed, true
  %no_change_ok = and i1 %keeps_value, %failed_ok
  %update = cmpxchg weak ptr @wide, i64 12345678910, i64 1099511627776 acq_rel acquire
  %updated = extractvalue { i64, i1 } %update, 1
  %old_value = atomicrmw xor ptr @wide, i64 255 monotonic
  %old_ok = icmp eq i64 %old_value, 1099511627776
  %updated_and_old_ok = and i1 %updated, %old_ok
  %post_cas = load atomic i64, ptr @wide seq_cst, align 8
  %post_cas_ok = icmp eq i64 %post_cas, 1099511628031
  %both_cas = and i1 %no_change_ok, %updated_and_old_ok
  %generic_atomic_ok = and i1 %both_cas, %post_cas_ok
  %first = and i1 %add_ok, %sub_ok
  %second = and i1 %exchange_ok, %current_ok
  %part = and i1 %first, %second
  %ok = and i1 %part, %wide_ok
  %all_ok = and i1 %ok, %flags_ok
  %atomic_ok = and i1 %all_ok, %generic_atomic_ok
  %result = zext i1 %atomic_ok to i32
  ret i32 %result
}
