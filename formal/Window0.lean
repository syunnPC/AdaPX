-- SPDX-License-Identifier: Apache-2.0

import Std

set_option warningAsError true
set_option linter.all true

namespace Window0

/-- Size of the physical-mode reset transfer in bytes. -/
def transferSize : Nat := 65536

/-- Bytes already visible to the GDP after the AP has written n bytes. -/
def posted (n : Nat) : Nat :=
  if n = transferSize then n else ((n - 1) / 8) * 8

theorem posted_bounds {n : Nat} (withinLimit : n ≤ transferSize) :
    posted n ≤ n ∧ n - posted n ≤ 8 ∧ posted n % 8 = 0 := by
  by_cases full : n = transferSize
  · subst n
    decide
  · simp only [posted, full, ↓reduceIte]
    omega

theorem posted_at_next_byte {blocks : Nat} (fits : blocks * 8 + 1 < transferSize) :
    posted (blocks * 8 + 1) = blocks * 8 := by
  simp only [posted, Nat.ne_of_lt fits, ↓reduceIte]
  omega

theorem posted_after_write {n : Nat} (fits : n < transferSize) :
    posted (n + 1) =
      if n + 1 = transferSize then n + 1
      else if n - posted n = 8 then posted n + 8 else posted n := by
  by_cases last : n + 1 = transferSize
  · simp [posted, last]
  · simp only [posted, last, Nat.ne_of_lt fits, ↓reduceIte]
    split <;> omega

end Window0
