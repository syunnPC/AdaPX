--  SPDX-License-Identifier: Apache-2.0

with GDP;
with Interfaces;

package GDP_RAM
  with SPARK_Mode
is
   function Word (RAM : GDP.Byte_Array; P : Natural) return Natural
   with
     Pre  => P in RAM'Range and then P < RAM'Last,
     Post => Word'Result <= 65_535;
   function Dword
     (RAM : GDP.Byte_Array; P : Natural) return Interfaces.Unsigned_32
   with Pre => P in RAM'Range and then RAM'Last - P >= 3;
   procedure Set_Word (RAM : in out GDP.Byte_Array; P, V : Natural)
   with Pre => P in RAM'Range and then P < RAM'Last and then V <= 65_535;
   procedure Set_Dword
     (RAM : in out GDP.Byte_Array; P : Natural; V : Interfaces.Unsigned_32)
   with Pre => P in RAM'Range and then RAM'Last - P >= 3;
end GDP_RAM;
