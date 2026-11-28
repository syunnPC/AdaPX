--  SPDX-License-Identifier: Apache-2.0

with Interfaces; use Interfaces;

package body GDP_RAM
  with SPARK_Mode
is
   function Word (RAM : GDP.Byte_Array; P : Natural) return Natural
   is (Natural (RAM (P)) + 256 * Natural (RAM (P + 1)));
   function Dword (RAM : GDP.Byte_Array; P : Natural) return Unsigned_32
   is (Unsigned_32 (Word (RAM, P))
       or Shift_Left (Unsigned_32 (Word (RAM, P + 2)), 16));
   procedure Set_Word (RAM : in out GDP.Byte_Array; P, V : Natural) is
   begin
      RAM (P) := GDP.Byte'Mod (V);
      RAM (P + 1) := GDP.Byte (V / 256);
   end Set_Word;
   procedure Set_Dword
     (RAM : in out GDP.Byte_Array; P : Natural; V : Unsigned_32) is
   begin
      Set_Word (RAM, P, Natural (V mod 65_536));
      Set_Word (RAM, P + 2, Natural (Shift_Right (V, 16)));
   end Set_Dword;
end GDP_RAM;
