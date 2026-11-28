--  SPDX-License-Identifier: Apache-2.0

with GDP_Operators;  use GDP_Operators;
with GDP.Wide_Stack; use GDP.Wide_Stack;

procedure GDP.Wide_Stack_Tests is
   State, Before : Machine;
   Result        : Step_Result;

   procedure Load (Words : Stack_Array; Depth : Natural);

   procedure Load (Words : Stack_Array; Depth : Natural) is
   begin
      Reset (State, 0);
      State.Stack := Words;
      State.Depth := Depth;
   end Load;

   procedure Fault (Operator : Operator_Id; Expected : Step_Result);

   procedure Fault (Operator : Operator_Id; Expected : Step_Result) is
   begin
      Before := State;
      Execute (Operator, False, State, Result);
      pragma Assert (Result = Expected and State = Before);
   end Fault;
   type Extended_Words is array (Positive range 1 .. 5) of Stack_Word;

   procedure Widen
     (Code          : Byte_Array;
      Source        : Stack_Array;
      Depth, End_IP : Natural;
      Expected      : Extended_Words);

   procedure Widen
     (Code          : Byte_Array;
      Source        : Stack_Array;
      Depth, End_IP : Natural;
      Expected      : Extended_Words) is
   begin
      Load (Source, Depth);
      Step (Code, State, Result);
      pragma
        Assert
          (Result = Executed
             and Position (State) = End_IP
             and State.Depth = 5
             and (for all I in Expected'Range =>
                    State.Stack (I) = Expected (I)));
   end Widen;

   --  Widening encodings with stack format 111.
   Ordinal_To_TR    : constant Byte_Array := [16#D9#, 16#01#];
   Integer_To_TR    : constant Byte_Array := [16#D9#, 16#03#];
   Short_Real_To_TR : constant Byte_Array := [16#D9#, 16#07#];
   Real_To_TR       : constant Byte_Array := [16#E5#, 16#01#];
begin
   Reset (State, 0);
   Fault (Move_Real, Stack_Underflow);
   Fault (Save_Temporary_Real, Stack_Underflow);

   --  ZRO_TR, class 101110 + stack format 1 + opcode 0.
   Step ([0 => 16#6E#], State, Result);
   pragma
     Assert
       (Result = Executed
          and Position (State) = 8
          and State.Depth = 5
          and State.Stack (1 .. 5) = [0, 0, 0, 0, 0]);

   --  SAV_R duplicates the raw operand even when it represents a NaN.
   declare
      Saved_Words : constant array (1 .. 8) of Stack_Word :=
        [9, 0, 0, 16#7FF8#, 9, 0, 0, 16#7FF8#];
   begin
      Load ([1 => 9, 4 => 16#7FF8#, others => 0], 4);
      Execute (Save_Real, False, State, Result);
      pragma
        Assert
          (Result = Executed
             and State.Depth = 8
             and (for all I in Saved_Words'Range =>
                    State.Stack (I) = Saved_Words (I)));
      Execute (Move_Real, False, State, Result);
      pragma
        Assert
          (Result = Executed
             and State.Depth = 8
             and (for all I in Saved_Words'Range =>
                    State.Stack (I) = Saved_Words (I)));
   end;
   Fault (Negate_Real, Floating_Point_Domain_Error);
   Fault (Equal_Real, Floating_Point_Domain_Error);

   --  NEG_R flips the sign of zero, and ABS_R clears it.
   Load ([others => 0], 4);
   Execute (Negate_Real, False, State, Result);
   pragma
     Assert
       (Result = Executed and State.Depth = 4 and State.Stack (4) = 16#8000#);
   Execute (Absolute_Value_Real, False, State, Result);
   pragma Assert (Result = Executed and State.Stack (4) = 0);

   --  NEG_TR accepts unnormal temporaries, while comparisons fault on them.
   Load ([1 => 1, 5 => 16#3FFF#, others => 0], 5);
   Fault (Equal_Zero_Temporary_Real, Floating_Point_Domain_Error);
   Execute (Negate_Temporary_Real, False, State, Result);
   pragma
     Assert
       (Result = Executed and State.Stack (1 .. 5) = [1, 0, 0, 0, 16#BFFF#]);

   --  Magnitude ordering reverses among two negative normal values.
   Load
     ([4      => 16#8000#,
       5      => 16#C000#,
       9      => 16#8000#,
       10     => 16#BFFF#,
       others => 0],
      10);
   Execute (Less_Than_Temporary_Real, True, State, Result);
   pragma
     Assert (Result = Executed and State.Depth = 1 and State.Stack (1) = 1);

   --  Pseudo-denormal temporary reals are invalid sign operands.
   Load ([4 => 16#8000#, others => 0], 5);
   Fault (Absolute_Value_Temporary_Real, Floating_Point_Domain_Error);

   --  Opposite signed zeros compare equal and neither is negative.
   Load ([5 => 16#8000#, others => 0], 10);
   Execute (Equal_Temporary_Real, False, State, Result);
   pragma
     Assert (Result = Executed and State.Depth = 1 and State.Stack (1) = 1);
   Load ([2 => 16#8000#, others => 0], 2);
   Execute (Negative_Short_Real, False, State, Result);
   pragma
     Assert (Result = Executed and State.Depth = 1 and State.Stack (1) = 0);

   --  LSS_SR reads operand 1 from below the top in format 1101.
   Load ([2 => 16#BF80#, 4 => 16#3F80#, others => 0], 4);
   Step ([16#4B#, 16#1F#], State, Result);
   pragma
     Assert
       (Result = Executed
          and Position (State) = 14
          and State.Depth = 1
          and State.Stack (1) = 1);

   Load ([2 => 16#7F80#, others => 0], 2);
   Fault (Positive_Short_Real, Floating_Point_Domain_Error);
   Load ([1 => 1, others => 0], 2);
   Fault (Absolute_Value_Short_Real, Floating_Point_Domain_Error);
   Before := State;
   --  ABS_SR, class 1100, format 111 and opcode 0011.
   Step ([16#FC#, 16#01#], State, Result);
   pragma Assert (Result = Floating_Point_Domain_Error and State = Before);
   Load ([others => 0], Stack_Capacity);
   Fault (Zero_Real, Stack_Overflow);
   Fault (Save_Temporary_Real, Stack_Overflow);

   Widen (Ordinal_To_TR, [others => 0], 2, 10, [0, 0, 0, 0, 0]);
   Widen
     (Ordinal_To_TR,
      [1 .. 2 => 16#FFFF#, others => 0],
      2,
      10,
      [0, 0, 16#FFFF#, 16#FFFF#, 16#401E#]);
   Widen
     (Integer_To_TR,
      [1 => 16#FFFD#, 2 => 16#FFFF#, others => 0],
      2,
      11,
      [0, 0, 0, 16#C000#, 16#C000#]);
   Widen
     (Integer_To_TR,
      [2 => 16#8000#, others => 0],
      2,
      11,
      [0, 0, 0, 16#8000#, 16#C01E#]);
   Widen
     (Short_Real_To_TR,
      [2 => 16#8000#, others => 0],
      2,
      11,
      [0, 0, 0, 0, 16#8000#]);
   Widen
     (Short_Real_To_TR,
      [1 => 16#FFFF#, 2 => 16#7F7F#, others => 0],
      2,
      11,
      [0, 0, 16#FF00#, 16#FFFF#, 16#407E#]);
   Widen
     (Real_To_TR, [4 => 16#8000#, others => 0], 4, 9, [0, 0, 0, 0, 16#8000#]);
   Widen
     (Real_To_TR,
      [4 => 16#0010#, others => 0],
      4,
      9,
      [0, 0, 0, 16#8000#, 16#3C01#]);
   Widen
     (Real_To_TR,
      [1 .. 3 => 16#FFFF#, 4 => 16#FFEF#, others => 0],
      4,
      9,
      [16#F800#, 16#FFFF#, 16#FFFF#, 16#FFFF#, 16#C3FE#]);

   Load ([1 => 1, others => 0], 2);
   Fault (Convert_Short_Real_To_Temporary_Real, Floating_Point_Domain_Error);
   Load ([4 => 16#7FF8#, others => 0], 4);
   Fault (Convert_Real_To_Temporary_Real, Floating_Point_Domain_Error);
   Load ([4 => 16#7FF0#, others => 0], 4);
   Fault (Convert_Real_To_Temporary_Real, Floating_Point_Domain_Error);
   Load ([others => 0], Stack_Capacity - 2);
   Fault (Convert_Integer_To_Temporary_Real, Stack_Overflow);
end GDP.Wide_Stack_Tests;
