-- SPDX-License-Identifier: Apache-2.0

import Std

set_option warningAsError true
set_option linter.all true

namespace GDP

/-- Raw instruction bytes in increasing address order. -/
abbrev InstructionStream := Array UInt8

/-- Exclusive upper bound on instruction bit offsets. -/
def bitLength (stream : InstructionStream) : Nat :=
  stream.size * 8

/-- Read a bit by its offset, with bit zero at the low end of each byte. -/
def bitAt (stream : InstructionStream) (offset : Nat) : Option Bool :=
  (stream[offset / 8]?).map fun byte => byte.toNat.testBit (offset % 8)

/-- A field is returned in scan order, beginning at its lowest bit address. -/
def extract (stream : InstructionStream) (start width : Nat) : Option (List Bool) :=
  if start + width ≤ bitLength stream then
    some ((List.range width).map fun index => (bitAt stream (start + index)).getD false)
  else
    none

theorem bitAt_isSome_iff (stream : InstructionStream) (offset : Nat) :
    (bitAt stream offset).isSome ↔ offset < bitLength stream := by
  simp [bitAt, bitLength, Nat.div_lt_iff_lt_mul, show 0 < 8 by decide]

theorem extract_isSome_iff (stream : InstructionStream) (start width : Nat) :
    (extract stream start width).isSome ↔ start + width ≤ bitLength stream := by
  simp [extract]

theorem extract_length (stream : InstructionStream) (start width : Nat) (bits : List Bool)
    (found : extract stream start width = some bits) : bits.length = width := by
  unfold extract at found
  split at found
  · simp only [Option.some.injEq] at found
    rw [← found]
    simp
  · contradiction

theorem extract_getElem? (stream : InstructionStream) (start width : Nat) (bits : List Bool)
    (found : extract stream start width = some bits) (index : Nat) (inRange : index < width) :
    bits[index]? = bitAt stream (start + index) := by
  unfold extract at found
  split at found
  · rename_i fits
    simp only [Option.some.injEq] at found
    rw [← found]
    simp only [List.getElem?_map, List.getElem?_range inRange, Option.map_some]
    have available : (bitAt stream (start + index)).isSome :=
      (bitAt_isSome_iff stream (start + index)).2 (by omega)
    cases h : bitAt stream (start + index) <;> simp_all
  · contradiction

theorem bitAt_byte_offset (stream : InstructionStream) (byteIndex bitIndex : Nat)
    (inByte : bitIndex < 8) :
    bitAt stream (byteIndex * 8 + bitIndex) =
      (stream[byteIndex]?).map (fun byte => byte.toNat.testBit bitIndex) := by
  have byteOffset : (byteIndex * 8 + bitIndex) / 8 = byteIndex := by omega
  have bitOffset : (byteIndex * 8 + bitIndex) % 8 = bitIndex := by omega
  simp [bitAt, byteOffset, bitOffset]

end GDP
