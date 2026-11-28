--  SPDX-License-Identifier: Apache-2.0

with GDP_Bit_Streams;
with GDP;           use GDP;
with GDP_Operators; use GDP_Operators;

package body GDP_Disassembly
  with SPARK_Mode
is
   subtype Short_Width is Natural range 0 .. 6;
   subtype Format_Value is Natural range 0 .. 15;

   Order_3_References : constant array (Format_Value) of Operand_Order :=
     [0 | 3                    => 3,
      2 | 4 | 8 | 12 | 14 | 15 => 2,
      1 | 5 | 6 | 7 | 9 | 10   => 1,
      11 | 13                  => 0];

   procedure Inspect
     (Code    : Byte_Array;
      IP      : Bit_Address;
      Next_IP : out Bit_Address;
      Name    : out Operator_Id;
      Status  : out Inspect_Status)
   is
      Cursor : Bit_Address := IP;
      Limit  : constant Bit_Address := Code'Length * 8;
      Valid  : Boolean := True;

      function Available (Width : Short_Width) return Short_Width
      is (if Cursor > Limit then 0 else Natural'Min (Width, Limit - Cursor));

      function Peek (Width : Short_Width) return Natural
      with
        Pre  => Width = 0 or else Cursor + Width <= Limit,
        Post => Peek'Result < GDP_Bit_Streams.Modulus (Width);

      function Peek (Width : Short_Width) return Natural
      is (GDP_Bit_Streams.Extract (Code, Cursor, Width));

      procedure Skip (Width : Natural)
      with Post => Cursor >= Cursor'Old;

      procedure Skip (Width : Natural) is
      begin
         if Cursor <= Limit and then Width <= Limit - Cursor then
            Cursor := Cursor + Width;
         else
            Valid := False;
         end if;
      end Skip;

      procedure Read (Width : Short_Width; Value : out Natural)
      with Post => Value < GDP_Bit_Streams.Modulus (Width);

      procedure Read (Width : Short_Width; Value : out Natural) is
      begin
         if Available (Width) = Width then
            Value := Peek (Width);
            Skip (Width);
         else
            Value := 0;
            Valid := False;
         end if;
      end Read;

      function Displacement_Bits (Control : Natural) return Natural
      is (if Control = 0 then 7 else 16);

      procedure Skip_General_Indirect;

      procedure Skip_General_Indirect is
         Selector_Length, Displacement_Length : Natural;
      begin
         Read (1, Selector_Length);
         Read (1, Displacement_Length);
         Skip
           ((if Selector_Length = 0 then 4 else 8)
            + Displacement_Bits (Displacement_Length));
      end Skip_General_Indirect;

      procedure Skip_Indirect_Reference;

      procedure Skip_Indirect_Reference is
         Mode, Control : Natural;
      begin
         Read (1, Mode);
         if Mode = 0 then
            Read (1, Mode);
            if Mode = 0 then
               Skip_General_Indirect;
            else
               Read (1, Control);
               Skip (Displacement_Bits (Control));
            end if;
         end if;
      end Skip_Indirect_Reference;

      procedure Skip_Data_Reference;

      procedure Skip_Data_Reference is
         Mode, Selection_Mode : Natural;
         Length_Control       : Natural := 0;
      begin
         Read (2, Mode);
         Read (2, Selection_Mode);

         --  Dynamic arrays omit the length control.
         if Mode /= 3 then
            Read (1, Length_Control);
         end if;

         case Selection_Mode is
            when 0      =>
               Skip (4);

            when 1      =>
               null;

            when 2      =>
               Skip (8);

            when others =>
               Skip_General_Indirect;
         end case;

         case Mode is
            when 0 | 1  =>
               --  Scalar or record item.
               Skip (Displacement_Bits (Length_Control));
               if Mode = 1 then
                  Skip_Indirect_Reference;
               end if;

            when 2      =>
               --  Static array.
               if Length_Control /= 0 then
                  Skip (16);
               end if;
               Skip_Indirect_Reference;

            when others =>
               --  Dynamic array.
               Skip_Indirect_Reference;
               Skip_Indirect_Reference;
         end case;
      end Skip_Data_Reference;

      Available_Bits : Short_Width;
      Class          : Class_Info;
      Opcode         : Opcode_Info;
      Format         : Natural;
      References     : Operand_Order := 0;
   begin
      Next_IP := IP;
      Name := No_Operator;
      Status := Truncated_Instruction;

      Available_Bits := Available (Class_Bit_Length'Last);
      Class := Decode_Class (Peek (Available_Bits), Available_Bits);
      if Class.Length = 0 then
         if Available_Bits = Class_Bit_Length'Last then
            Status := Reserved_Encoding;
         end if;
         return;
      end if;
      Skip (Class.Length);

      case Class.Order is
         when 0 =>
            null;

         when 1 =>
            Read (1, Format);
            References := 1 - Format;

         when 2 =>
            Read (2, Format);
            case Format is
               when 0      =>
                  References := 2;

               when 1 | 2  =>
                  References := 1;

               when others =>
                  Read (1, Format);
                  References := 1 - Format;
            end case;

         when 3 =>
            Read (4, Format);
            References := Order_3_References (Format);
      end case;

      for Reference in 1 .. References loop
         Skip_Data_Reference;
      end loop;

      if Class.Has_Branch_Reference then
         Read (1, Format);
         Skip (if Format = 0 then 10 else 16);
      end if;

      if not Valid then
         return;
      end if;

      Available_Bits := Available (Opcode_Bit_Length'Last);
      Opcode :=
        Decode_Opcode (Class.Encoding, Peek (Available_Bits), Available_Bits);
      if Opcode.Operator = No_Operator then
         if not Opcode.Need_More_Bits then
            Status := Reserved_Encoding;
         end if;
         return;
      end if;

      Skip (Opcode.Length);
      if Valid then
         Next_IP := Cursor;
         Name := Opcode.Operator;
         Status := Decoded;
      end if;
   end Inspect;
end GDP_Disassembly;
