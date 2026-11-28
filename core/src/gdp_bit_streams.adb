--  SPDX-License-Identifier: Apache-2.0

package body GDP_Bit_Streams
  with SPARK_Mode
is
   function Extract
     (Code : GDP.Byte_Array; Cursor : GDP.Bit_Address; Width : Field_Width)
      return Natural
   is
      First  : constant Natural := Cursor / 8;
      Window : Natural;
   begin
      if Width = 0 then
         return 0;
      end if;

      Window := Natural (Code (Code'First + First));
      if Cursor mod 8 + Width > 8 then
         Window := Window + 256 * Natural (Code (Code'First + First + 1));
      end if;
      if Cursor mod 8 + Width > 16 then
         Window := Window + 65_536 * Natural (Code (Code'First + First + 2));
      end if;
      return (Window / Modulus (Cursor mod 8)) mod Modulus (Width);
   end Extract;
end GDP_Bit_Streams;
