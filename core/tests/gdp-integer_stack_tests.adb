--  SPDX-License-Identifier: Apache-2.0

procedure GDP.Integer_Stack_Tests is
   State  : Machine;
   Result : Step_Result;

   function Instruction
     (Class, Class_Width, Format, Format_Width, Opcode : Natural)
      return Byte_Array;

   function Instruction
     (Class, Class_Width, Format, Format_Width, Opcode : Natural)
      return Byte_Array
   is
      Bits : constant Natural :=
        Class
        + Format * 2**Class_Width
        + Opcode * 2**(Class_Width + Format_Width);
   begin
      return [0 => Byte'Mod (Bits), 1 => Byte'Mod (Bits / 256)];
   end Instruction;

   procedure Load (Words : Stack_Array; Depth : Natural);

   procedure Load (Words : Stack_Array; Depth : Natural) is
   begin
      Reset (State, 0);
      State.Stack := Words;
      State.Depth := Depth;
   end Load;

   procedure Check_Fault (Code : Byte_Array; Expected : Step_Result);

   procedure Check_Fault (Code : Byte_Array; Expected : Step_Result) is
      Before : constant Machine := State;
   begin
      Step (Code, State, Result);
      pragma Assert (Result = Expected and State = Before);
   end Check_Fault;

   Extract_S : constant Byte_Array := Instruction (2, 4, 11, 4, 2);
   Insert_S  : constant Byte_Array := Instruction (2, 4, 11, 4, 10);
   Extract_W : constant Byte_Array := Instruction (35, 6, 13, 4, 0);
   Insert_W  : constant Byte_Array := Instruction (35, 6, 11, 4, 2);
   Index_W   : constant Byte_Array := Instruction (10, 4, 11, 4, 5);
   Range_S   : constant Byte_Array := Instruction (51, 6, 11, 4, 0);
   Range_W   : constant Byte_Array := Instruction (59, 6, 13, 4, 0);
   Indirect  : constant Byte_Array := Instruction (0, 4, 1, 1, 2);
begin
   --  The field begins at bit 14 and spans bits 14, 15, 0, 1.
   Load ([1 => 16#8003#, 2 => 16#D37E#, others => 0], 2);
   Step (Extract_S, State, Result);
   pragma
     Assert (Result = Executed and State.Depth = 1 and State.Stack (1) = 14);

   --  Inserting the field preserves every unselected destination bit.
   Load ([1 => 16#FFFF#, 2 => 5, 3 => 16#030E#, others => 0], 3);
   Step (Insert_S, State, Result);
   pragma
     Assert
       (Result = Executed and State.Depth = 1 and State.Stack (1) = 16#7FFD#);

   --  With format 1101 the 16-bit specifier is below the 32-bit source.
   Load ([1 => 16#031E#, 2 => 2, 3 => 16#C000#, others => 0], 3);
   Step (Extract_W, State, Result);
   pragma
     Assert
       (Result = Executed
          and State.Depth = 2
          and State.Stack (1 .. 2) = [11, 0]);

   --  A full-width field starting at bit 31 wraps through every bit.
   Load
     ([1 => 16#FFFF#, 2 => 16#FFFF#, 3 => 1, 5 => 16#1F1F#, others => 0], 5);
   Step (Insert_W, State, Result);
   pragma
     Assert
       (Result = Executed
          and State.Depth = 2
          and State.Stack (1 .. 2) = [0, 16#8000#]);

   --  Scale 2 multiplies index 513 by four, selecting the second
   --  segment at displacement 4 and retaining environment 3.
   Load ([1 => 513, 3 => 16#FFF2#, 4 => 16#FFFF#, others => 0], 4);
   Step (Index_W, State, Result);
   pragma
     Assert
       (Result = Executed
          and State.Depth = 2
          and State.Stack (1 .. 2) = [4, 3]);

   --  Scaled bits above the displacement and access index are ignored.
   Load ([1 => 2_048, 2 => 16#0200#, 4 => 1, others => 0], 4);
   Step (Index_W, State, Result);
   pragma
     Assert
       (Result = Executed
          and State.Depth = 2
          and State.Stack (1 .. 2) = [0, 5]);

   --  A bound is inclusive, with separate signed underflow and overflow.
   Load ([1 => 16#8000#, 2 => 16#8000#, 3 => 0, others => 0], 3);
   Step (Range_S, State, Result);
   pragma
     Assert
       (Result = Executed and State.Depth = 1 and State.Stack (1) = 16#8000#);
   Load ([1 => 16#FFFE#, 2 => 16#FFFF#, 3 => 0, others => 0], 3);
   Check_Fault (Range_S, Integer_Underflow);
   Load ([1 => 1, 2 => 16#FFFF#, 3 => 0, others => 0], 3);
   Check_Fault (Range_S, Integer_Overflow);

   Load
     ([2      => 16#8000#,
       3      => 16#FFFF#,
       4      => 16#7FFF#,
       5      => 16#FFFF#,
       6      => 16#7FFF#,
       others => 0],
      6);
   Step (Range_W, State, Result);
   pragma
     Assert
       (Result = Executed
          and State.Depth = 2
          and State.Stack (1 .. 2) = [16#FFFF#, 16#7FFF#]);
   Load
     ([1      => 1,
       2      => 16#8000#,
       3      => 16#FFFF#,
       4      => 16#7FFF#,
       6      => 16#8000#,
       others => 0],
      6);
   Check_Fault (Range_W, Integer_Underflow);

   Load ([1 => 4, others => 0], 1);
   Step (Indirect, State, Result);
   pragma
     Assert (Result = Executed and State.Depth = 0 and Position (State) = 4);
   Load ([1 => 16, others => 0], 1);
   Check_Fault (Indirect, Branch_Out_Of_Range);
   Check_Fault (Indirect (0 .. 0), Truncated_Instruction);
   Load ([others => 0], 0);
   Check_Fault (Indirect, Stack_Underflow);
end GDP.Integer_Stack_Tests;
