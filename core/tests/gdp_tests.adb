--  SPDX-License-Identifier: Apache-2.0

with GDP_Operators_Tests;
with GDP_Disassembly_Tests;
with GDP.Integer_Stack_Tests;
with GDP.Wide_Stack_Tests;
with GDP.Memory_Execution_Tests;
with GDP.Operand_Format_Tests;
with GDP.Control_Tests;
with GDP.Fault_Handling_Tests;
with GDP.Floating_Arithmetic_Tests;
with GDP.Process_Operators_Tests;
with GDP.Storage_Operators_Tests;
with GDP; use GDP;

procedure GDP_Tests is
   function Pack (Bits : String) return Byte_Array;

   procedure Check
     (Code : Byte_Array; Expected : Step_Result; IP : Bit_Address);

   --  Pack table values in field order, least significant bit first.
   function Pack (Bits : String) return Byte_Array is
      Code : Byte_Array (1 .. (Bits'Length + 7) / 8) := [others => 0];
   begin
      for Index in Bits'Range loop
         if Bits (Index) = '1' then
            declare
               Offset : constant Natural := Index - Bits'First;
            begin
               Code (1 + Offset / 8) :=
                 Code (1 + Offset / 8) + 2**(Offset mod 8);
            end;
         end if;
      end loop;
      return Code;
   end Pack;

   Zro  : constant String := "011011" & "1" & "00";
   One  : constant String := "011011" & "1" & "010";
   Inc  : constant String := "0011" & "111" & "010";
   Eqz  : constant String := "100100" & "111" & "000";
   Nez  : constant String := "100100" & "111" & "001";
   Brk  : constant String := "111111";
   Br   : constant String := "011001";
   Br_T : constant String := "0001" & "1";

   Zro_C : constant String := "011010" & "1" & "0";
   One_C : constant String := "011010" & "1" & "10";
   Pop12 : constant String := "1101"; --  Operand 1 is the top of stack.
   Pop21 : constant String := "1011";
   Zro_S : constant String := "0000" & "1" & "000";
   One_S : constant String := "0000" & "1" & "0010";

   State : Machine;

   procedure Check
     (Code : Byte_Array; Expected : Step_Result; IP : Bit_Address)
   is
      Result : Step_Result;
      Before : constant Machine := State;
      Start  : constant Bit_Address := Position (Before);
      End_IP : Bit_Address;
   begin
      Step (Code, State, Result);
      End_IP := Position (State);
      pragma Assert (Result = Expected, Result'Image & " at" & Start'Image);
      pragma
        Assert
          (End_IP = IP,
           End_IP'Image & " expected" & IP'Image & " at" & Start'Image);
      if Result /= Executed then
         pragma Assert (State = Before);
      end if;
   end Check;

   type Positive_Array is array (Positive range <>) of Positive;

   procedure Check_True
     (Program_Text : String; Instruction_Lengths : Positive_Array);

   procedure Check_True
     (Program_Text : String; Instruction_Lengths : Positive_Array)
   is
      Code : constant Byte_Array :=
        Pack (Program_Text & Br_T & "0" & "0000000000" & "0" & Brk);
      IP   : Bit_Address := 0;
   begin
      Reset (State, 0);
      for Length of Instruction_Lengths loop
         IP := IP + Length;
         Check (Code, Executed, IP);
      end loop;
      Check (Code, Executed, Program_Text'Length);
   end Check_True;

   procedure Check_Fault
     (Program_Text        : String;
      Instruction_Lengths : Positive_Array;
      Expected            : Step_Result);

   procedure Check_Fault
     (Program_Text        : String;
      Instruction_Lengths : Positive_Array;
      Expected            : Step_Result)
   is
      Code : constant Byte_Array := Pack (Program_Text);
      IP   : Bit_Address := 0;
   begin
      Reset (State, 0);
      for Length of Instruction_Lengths loop
         IP := IP + Length;
         Check (Code, Executed, IP);
      end loop;
      Check (Code, Expected, IP);
   end Check_Fault;

   Flow        : constant Byte_Array :=
     Pack (Zro & Inc & Nez & Br_T & "0" & "1000100000" & "0" & Brk);
   Taken_False : constant Byte_Array :=
     Pack (One & Eqz & Br_T & "1" & "0000000000000000" & "1");
   Untaken     : constant Byte_Array :=
     Pack (Zro & Eqz & Br_T & "1" & "1111111111111111" & "1" & Brk);
begin
   Reset (State, 0);
   Check (Flow, Executed, 9);
   Check (Flow, Executed, 19);
   Check (Flow, Executed, 31);
   Check (Flow, Executed, 48);
   Check (Flow, Breakpoint, 48);
   Check (Pack (Br_T & "0" & "0000000000" & "0"), Truncated_Instruction, 48);

   Reset (State, 0);
   Check (Taken_False, Executed, 10);
   Check (Taken_False, Executed, 22);
   Check (Taken_False, Executed, 0);

   Reset (State, 0);
   Check (Untaken, Executed, 9);
   Check (Untaken, Executed, 21);
   Check (Untaken, Executed, 44);
   Check (Untaken, Breakpoint, 44);

   Reset (State, 6);
   Check (Pack (Brk & Br & "0" & "0101111111"), Executed, 0);
   Check (Pack (Brk & Br & "0" & "0101111111"), Breakpoint, 0);
   Check (Pack (Br & "0" & "1111111111"), Instruction_Pointer_Overflow, 0);
   Check (Pack (Br & "1" & "0001100000000000"), Branch_Out_Of_Range, 0);
   Check (Pack (Br & "1" & "0000000000000000"), Executed, 0);
   Check (Pack (Inc), Stack_Underflow, 0);
   Check (Pack ("011011" & "0"), Unsupported_Instruction, 0);
   Check (Pack ("0011" & "111" & "110"), Stack_Underflow, 0);
   Check (Pack ("11111111"), Breakpoint, 0);
   Check ([1 .. 0 => 0], Truncated_Instruction, 0);

   Check_True (One_C & Zro_C & "101110" & Pop12 & "1110", [9, 8, 14]);
   Check_True (Zro_C & One_C & "101110" & Pop21 & "1110", [8, 9, 14]);
   Check_True
     (One_C & One_C & "101110" & Pop12 & "101" & "011110" & "111" & "110",
      [9, 9, 13, 12]);

   Check_True
     (One
      & "0011"
      & "111"
      & "1010"
      & "011011"
      & "1"
      & "011"
      & "0101"
      & Pop12
      & "1110"
      & "100100"
      & "111"
      & "010",
      [10, 11, 10, 12, 12]);

   --  The five-bit signed short opcodes share a four-bit prefix.
   Check_True
     (One_S & One_S & "0100" & Pop12 & "11010" & "100001" & "111" & "10",
      [9, 9, 13, 11]);
   Check_True
     (One_S
      & "0010"
      & "111"
      & "0111"
      & "100010"
      & "111"
      & "010"
      & "100100"
      & "111"
      & "011",
      [9, 11, 12, 12]);

   Check_True
     (One_C
      & "100000"
      & "111"
      & "100101"
      & "111"
      & "10"
      & Zro_S
      & "101111"
      & Pop12
      & "010",
      [9, 9, 11, 8, 13]);

   Check_Fault
     (Zro & One & "0101" & Pop12 & "0110", [9, 10], Ordinal_Overflow);
   Check_Fault
     (Zro_C & "011110" & "111" & "101", [1 => 8], Character_Overflow);
   Check_Fault
     (One_S & Zro_S & "0100" & Pop12 & "11011", [9, 8], Division_By_Zero);
   Check_Fault
     (Zro
      & "0011"
      & "111"
      & "001"
      & "011011"
      & "1"
      & "011"
      & "0101"
      & Pop12
      & "0111",
      [9, 10, 10],
      Ordinal_Overflow);

   --  The wide format consumes a complete operand even when its value is zero.
   Check_Fault (One & "0101" & Pop12 & "000", [1 => 10], Stack_Underflow);

   --  A five-bit short opcode with its final bit absent is truncated.
   Reset (State, 4);
   Check (Pack ("0000" & "0100" & Pop12 & "1101"), Truncated_Instruction, 4);

   declare
      Negate_I     : constant String := "0011" & "111" & "1010";
      Save_W       : constant String := "011011" & "1" & "011";
      Add_I        : constant String := "0101" & Pop12 & "1011";
      Double_I     : constant String := Save_W & Add_I;
      Program_Text :
        String (1 .. One'Length + Negate_I'Length * 2 + 31 * Double_I'Length);
      Lengths      : Positive_Array (1 .. 64);
      Offset       : Natural := One'Length + Negate_I'Length;
   begin
      Program_Text (1 .. Offset) := One & Negate_I;
      Lengths (1 .. 2) := [One'Length, Negate_I'Length];
      for Index in 1 .. 31 loop
         Program_Text (Offset + 1 .. Offset + Double_I'Length) := Double_I;
         Lengths (Index * 2 + 1 .. Index * 2 + 2) :=
           [Save_W'Length, Add_I'Length];
         Offset := Offset + Double_I'Length;
      end loop;
      Program_Text (Offset + 1 .. Program_Text'Last) := Negate_I;
      Check_Fault (Program_Text, Lengths, Integer_Overflow);
   end;

   declare
      Full_Code : Byte_Array (0 .. 8191) := [others => 0];
   begin
      Full_Code (8190) := 16#EC#;
      Full_Code (8191) := 16#00#;
      Reset (State, 65_521);
      Check (Full_Code, Executed, 65_530);
      Full_Code (8191) := 16#FC#;
      Check (Full_Code, Breakpoint, 65_530);

      Full_Code (8190) := 0;
      Full_Code (8191) := 16#3B#;
      Reset (State, 65_527);
      Check (Full_Code, Instruction_Pointer_Overflow, 65_527);

      Reset (State, Bit_Address'Last);
      Check (Full_Code, Truncated_Instruction, Bit_Address'Last);
   end;

   declare
      Fill : String (1 .. Zro'Length * 129);
   begin
      for Index in 0 .. 128 loop
         Fill (Index * Zro'Length + 1 .. (Index + 1) * Zro'Length) := Zro;
      end loop;
      declare
         Code : constant Byte_Array := Pack (Fill);
      begin
         Reset (State, 0);
         for Index in 1 .. 128 loop
            Check (Code, Executed, Index * Zro'Length);
         end loop;
         Check (Code, Stack_Overflow, 128 * Zro'Length);
      end;
   end;

   GDP_Operators_Tests;
   GDP_Disassembly_Tests;
   GDP.Integer_Stack_Tests;
   GDP.Wide_Stack_Tests;
   GDP.Memory_Execution_Tests;
   GDP.Operand_Format_Tests;
   GDP.Control_Tests;
   GDP.Fault_Handling_Tests;
   GDP.Floating_Arithmetic_Tests;
   GDP.Process_Operators_Tests;
   GDP.Storage_Operators_Tests;
end GDP_Tests;
