--  SPDX-License-Identifier: Apache-2.0

with GDP;

package GDP_Bit_Streams
  with SPARK_Mode
is
   subtype Field_Width is Natural range 0 .. 16;
   subtype Field_Modulus is Positive range 1 .. 65_536;
   function Modulus (Width : Field_Width) return Field_Modulus
   is (2**Width);

   function Extract
     (Code : GDP.Byte_Array; Cursor : GDP.Bit_Address; Width : Field_Width)
      return Natural
   with
     Pre  =>
       Code'Length <= GDP.Max_Code_Bytes
       and then (Width = 0 or else Cursor + Width <= Code'Length * 8),
     Post => Extract'Result < Modulus (Width);
end GDP_Bit_Streams;
