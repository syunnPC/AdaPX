--  SPDX-License-Identifier: Apache-2.0

with GDP_Operators; use GDP_Operators;

procedure GDP_Operators_Tests is
   C            : Class_Info;
   O            : Opcode_Info;
   Seen         : array (Operator_Id) of Boolean := [others => False];
   Seen_Classes : array (Class_Encoding) of Boolean := [others => False];
   Class_Count  : Natural := 0;
begin
   --  Printed fields are read from their least significant end.
   C := Decode_Class (2#111000#, 6);
   pragma Assert (C.Encoding = 2#1000# and C.Length = 4);
   pragma Assert (C.Order = 1 and C.Has_Branch_Reference);
   pragma Assert (C.Operand_Bits = [8, 0, 0]);
   O := Decode_Opcode (C.Encoding, 2#101#, 3);
   pragma Assert (O.Operator = Branch_False and O.Length = 1);
   pragma Assert (Mnemonic (O.Operator) = "BR_F");

   C := Decode_Class (2#110100#, 6);
   pragma Assert (C.Encoding = 2#0100# and C.Length = 4);
   pragma Assert (C.Operand_Bits = [16, 16, 0]);
   O := Decode_Opcode (C.Encoding, 2#111111#, 6);
   pragma Assert (O.Operator = Set_Process_Mode and O.Length = 5);
   pragma
     Assert (Decode_Opcode (C.Encoding, 2#1111#, 4).Operator = No_Operator);
   pragma Assert (Decode_Class (2#100#, 3).Length = 0);

   C := Decode_Class (2#100110#, 6);
   pragma Assert (C.Order = 0 and C.Has_Branch_Reference);
   O := Decode_Opcode (C.Encoding, 0, 0);
   pragma Assert (O.Operator = Branch_Op and O.Length = 0);
   pragma Assert (Decode_Opcode (2#100001#, 0, 1).Operator = No_Operator);

   O := Decode_Opcode (2#1100#, 2#0110#, 4);
   pragma Assert (O.Operator = Decrement_Ordinal and O.Length = 4);
   O := Decode_Opcode (2#1100#, 2#1110#, 4);
   pragma Assert (O.Operator = Convert_Ordinal_To_Integer and O.Length = 4);

   O := Decode_Opcode (2#1100#, 2#0101#, 4);
   pragma Assert (O.Operator = Negate_Integer and O.Length = 4);
   O := Decode_Opcode (2#1100#, 2#1101#, 4);
   pragma Assert (O.Operator = Negate_Short_Real and O.Length = 4);

   O := Decode_Opcode (2#0000#, 2#1000#, 4);
   pragma Assert (O.Operator = Zero_Short_Ordinal and O.Length = 3);
   pragma Assert (Decode_Opcode (2#0000#, 0, 2).Need_More_Bits);
   pragma Assert (not Decode_Opcode (2#0000#, 2#0011#, 4).Need_More_Bits);

   O := Decode_Opcode (2#001111#, 2#11#, 2);
   pragma
     Assert (O.Operator = Divide_Temporary_Real_Into_Real and O.Length = 2);
   O := Decode_Opcode (2#010001#, 2#110#, 3);
   pragma Assert (O.Operator = Inspect_Access_Descriptor);

   C := Decode_Class (2#110001#, 6);
   pragma Assert (C.Order = 3 and C.Operand_Bits = [32, 32, 16]);
   O := Decode_Opcode (C.Encoding, 0, 0);
   pragma Assert (O.Operator = Block_Move and O.Length = 0);
   --  Every six-bit window starts with one of the 46 classes.
   for Bits in Class_Encoding loop
      C := Decode_Class (Bits, 6);
      pragma Assert (C.Length in 4 | 6);
      if not Seen_Classes (C.Encoding) then
         Seen_Classes (C.Encoding) := True;
         Class_Count := Class_Count + 1;

         for Window in 0 .. 31 loop
            O := Decode_Opcode (C.Encoding, Window, 5);
            pragma Assert (not O.Need_More_Bits);
            if O.Operator /= No_Operator then
               Seen (O.Operator) := True;
               pragma
                 Assert (Decode_Opcode (C.Encoding, Window, O.Length) = O);
            end if;
         end loop;
      end if;
   end loop;
   pragma Assert (Class_Count = 46);
   pragma
     Assert
       (for all Operator in Operator_Id =>
          Seen (Operator) = (Operator /= No_Operator));
end GDP_Operators_Tests;
