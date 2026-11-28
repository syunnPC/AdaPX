--  SPDX-License-Identifier: Apache-2.0

with GDP_Operators;  use GDP_Operators;
with GDP.Wide_Stack; use GDP.Wide_Stack;

procedure GDP.Floating_Arithmetic_Tests is
   type Input_Words is array (Positive range <>) of Stack_Word;
   State, Before : Machine;
   Result        : Step_Result;
   Information   : Instruction_Fault;

   procedure Load
     (Words : Input_Words; Mode : Stack_Word := 0; Inexact : Boolean := False);

   procedure Load
     (Words : Input_Words; Mode : Stack_Word := 0; Inexact : Boolean := False)
   is
   begin
      Reset (State, 0);
      for Index in Words'Range loop
         State.Stack (Index - Words'First + 1) := Words (Index);
      end loop;
      State.Depth := Words'Length;
      State.Context_Mode := Mode;
      State.Inexact_Fault_Enabled := Inexact;
   end Load;

   procedure Check (Expected : Input_Words);

   procedure Check (Expected : Input_Words) is
   begin
      pragma Assert (Result = Executed and State.Depth = Expected'Length);
      for Index in Expected'Range loop
         pragma
           Assert
             (State.Stack (Index - Expected'First + 1) = Expected (Index));
      end loop;
   end Check;

   procedure Fault (Operator : Operator_Id; Expected : Step_Result);

   procedure Fault (Operator : Operator_Id; Expected : Step_Result) is
   begin
      Before := State;
      Execute (Operator, False, State, Result);
      pragma Assert (Result = Expected and State = Before);
   end Fault;

   Plus_Zero  : constant Input_Words := [0, 0, 0, 0, 0];
   Minus_Zero : constant Input_Words := [0, 0, 0, 0, 16#8000#];
   One        : constant Input_Words := [0, 0, 0, 16#8000#, 16#3FFF#];
   Two        : constant Input_Words := [0, 0, 0, 16#8000#, 16#4000#];
   Three      : constant Input_Words := [0, 0, 0, 16#C000#, 16#4000#];
   Four       : constant Input_Words := [0, 0, 0, 16#8000#, 16#4001#];
   Minus_One  : constant Input_Words := [0, 0, 0, 16#8000#, 16#BFFF#];
   Half       : constant Input_Words := [0, 0, 0, 16#8000#, 16#3FFE#];
   Tiny       : constant Input_Words := [0, 0, 0, 16#8000#, 1];
   Largest    : constant Input_Words :=
     [16#FFFF#, 16#FFFF#, 16#FFFF#, 16#FFFF#, 16#7FFE#];
   Short_Two  : constant Input_Words := [0, 16#4000#];
   Real_Two   : constant Input_Words := [0, 0, 0, 16#4000#];
   type Binary_Class is record
      Encoding             : Natural;
      Operand_1, Operand_2 : Natural;
   end record;
   Classes    : constant array (Positive range <>) of Binary_Class :=
     [(2#101011#, 2, 2),
      (2#011011#, 2, 5),
      (2#110111#, 5, 2),
      (2#100111#, 4, 4),
      (2#010111#, 4, 5),
      (2#001111#, 5, 4),
      (2#011111#, 5, 5)];
   Opcodes    : constant array (Positive range 1 .. 4) of Natural :=
     [0, 2, 1, 3];

   function Two_At_Width (Width : Natural) return Input_Words
   is (case Width is
         when 2      => Short_Two,
         when 4      => Real_Two,
         when others => Two);
begin
   for Class of Classes loop
      for Math in Opcodes'Range loop
         for Format of Input_Words'(11, 13) loop
            declare
               Bits : constant Natural :=
                 Class.Encoding
                 + Natural (Format) * 64
                 + Opcodes (Math) * 1_024;
               A    : constant Input_Words := Two_At_Width (Class.Operand_1);
               B    : constant Input_Words := Two_At_Width (Class.Operand_2);
            begin
               Load (if Format = 11 then B & A else A & B);
               Step ([Byte'Mod (Bits), Byte (Bits / 256)], State, Result);
               Check
                 (case Math is
                    when 1 | 3  => Four,
                    when 2      => Plus_Zero,
                    when others => One);
               pragma
                 Assert
                   (Position (State)
                      = (if Class.Encoding = 2#011111# and Math = 4
                         then 13
                         else 12));
            end;
         end loop;
      end loop;
   end loop;

   --  Stack formats 1011 and 1101 use opposite operand orders.
   Load (Short_Two & One);
   Step ([16#F7#, 16#0A#], State, Result); -- SUB_TR_SR
   Check (One);
   pragma Assert (Position (State) = 12);
   Load (One & Short_Two);
   Step ([16#77#, 16#0B#], State, Result); -- SUB_TR_SR, reversed
   Check (One);
   Load (One & Real_Two);
   Execute (Divide_Real_Into_Temporary_Real, False, State, Result);
   Check (Half);
   Load (Short_Two & Short_Two);
   Execute (Multiply_Short_Real, False, State, Result);
   Check (Four);
   Load (Real_Two & Real_Two);
   Execute (Add_Real, False, State, Result);
   Check (Four);

   Load (Minus_One & One, 16#8000#);
   Execute (Add_Temporary_Real, False, State, Result);
   Check (Minus_Zero);
   Load (Plus_Zero & One);
   Execute (Divide_Temporary_Real, False, State, Result);
   Check (Plus_Zero);
   Load (One & Plus_Zero);
   Fault (Divide_Temporary_Real, Floating_Point_Domain_Error);
   Load (One & Minus_Zero);
   Fault (Remainder_Temporary_Real, Floating_Point_Domain_Error);
   Load (Minus_One);
   Fault (Square_Root_Temporary_Real, Floating_Point_Domain_Error);
   Load (Minus_Zero);
   Execute (Square_Root_Temporary_Real, False, State, Result);
   Check (Minus_Zero);

   --  Nearest even at a half ULP in 24-bit mode, then round up.
   Load (One & Input_Words'(0, 0, 0, 16#8000#, 16#3FE7#), 16#2000#);
   Execute (Add_Temporary_Real, False, State, Result);
   Check (One);
   Load (One & Input_Words'(0, 0, 0, 16#8000#, 16#3FE7#), 16#6000#);
   Execute (Add_Temporary_Real, False, State, Result);
   Check ([0, 0, 16#0100#, 16#8000#, 16#3FFF#]);
   Load (One & Tiny, 16#8000#);
   Execute (Subtract_Temporary_Real, False, State, Result);
   Check ([16#FFFF#, 16#FFFF#, 16#FFFF#, 16#FFFF#, 16#3FFE#]);
   Load (One & Three);
   Execute (Divide_Temporary_Real, False, State, Result);
   Check ([16#AAAB#, 16#AAAA#, 16#AAAA#, 16#AAAA#, 16#3FFD#]);
   Load (One & Three, Inexact => True);
   Fault (Divide_Temporary_Real, Floating_Point_Inexact);
   Load (Largest & Two);
   Fault (Multiply_Temporary_Real, Floating_Point_Overflow);
   Load (Tiny & Two);
   Fault (Divide_Temporary_Real, Floating_Point_Underflow);

   Load (Four, Inexact => True);
   Step ([16#ED#, 16#03#], State, Result); -- SQT_TR
   Check (Two);
   Load (Two);
   Execute (Square_Root_Temporary_Real, False, State, Result);
   Check ([16#6484#, 16#F9DE#, 16#F333#, 16#B504#, 16#3FFF#]);
   Load (Two, Inexact => True);
   Fault (Square_Root_Temporary_Real, Floating_Point_Inexact);

   Load
     (Input_Words'(0, 0, 0, 16#E000#, 16#C001#) & Three,
      16#A000#,
      True); -- -7 rem 3
   Execute (Remainder_Temporary_Real, False, State, Result);
   Check (Minus_One);
   Load (Input_Words'(0, 0, 0, 16#8000#, 16#4063#) & Three); -- 2**100 rem 3
   Execute (Remainder_Temporary_Real, False, State, Result);
   Check ([0, 0, 0, 16#8000#, 16#4023#]); -- partial remainder 2**36
   State.Stack (6 .. 10) := [0, 0, 0, 16#C000#, 16#4000#];
   State.Depth := 10;
   Execute (Remainder_Temporary_Real, False, State, Result);
   Check (One);

   Load (Half, 16#4000#);
   Execute (Convert_Temporary_Real_To_Integer, False, State, Result);
   Check ([1, 0]);
   Load (Half, Inexact => True);
   Fault (Convert_Temporary_Real_To_Integer, Floating_Point_Inexact);
   Load (Minus_One);
   Fault (Convert_Temporary_Real_To_Ordinal, Floating_Point_Domain_Error);
   Load ([0, 0, 0, 16#8000#, 16#C01E#]);
   Execute (Convert_Temporary_Real_To_Integer, False, State, Result);
   Check ([0, 16#8000#]);
   Load ([0, 0, 0, 16#8000#, 16#401E#]);
   Fault (Convert_Temporary_Real_To_Integer, Integer_Overflow);
   Load ([0, 0, 0, 16#8000#, 16#401F#]);
   Fault (Convert_Temporary_Real_To_Ordinal, Ordinal_Overflow);
   Load (Minus_Zero);
   Execute (Convert_Temporary_Real_To_Short_Real, False, State, Result);
   Check ([0, 16#8000#]);
   Load (Two, 16#2000#);
   Step ([16#CD#, 16#01#], State, Result); -- CVT_TR_R
   Check (Real_Two);
   --  Narrowing to real rounds at 53 bits regardless of context precision.
   Load ([16#0400#, 0, 0, 16#8000#, 16#3FFF#], 16#2000#);
   Execute (Convert_Temporary_Real_To_Real, False, State, Result);
   Check ([0, 0, 0, 16#3FF0#]);
   Load ([16#0400#, 0, 0, 16#8000#, 16#3FFF#], 16#6000#);
   Execute (Convert_Temporary_Real_To_Real, False, State, Result);
   Check ([1, 0, 0, 16#3FF0#]);
   Load ([0, 0, 16#FFFF#, 16#FFFF#, 16#401E#]);
   Execute (Convert_Temporary_Real_To_Ordinal, False, State, Result);
   Check ([16#FFFF#, 16#FFFF#]);
   Load (Largest);
   Fault (Convert_Temporary_Real_To_Short_Real, Floating_Point_Overflow);
   Load (Tiny);
   Fault (Convert_Temporary_Real_To_Real, Floating_Point_Underflow);

   --  Machine-mode diagnostics preserve the architectural fault payload
   --  while the scalar stepping API leaves the stack unchanged.
   Load (One & Three, Inexact => True);
   Step ([16#DF#, 16#0E#], State, Result, Information); -- DIV_TR
   pragma
     Assert
       (Result = Floating_Point_Inexact
          and State.Depth = 10
          and Information.Consumed_Words = 10
          and Information.Inexact);
   pragma
     Assert (Information.First = [0 .. 7 => 16#AA#, 8 => 16#FD#, 9 => 16#3F#]);

   Load (Largest & Two);
   Step ([16#DF#, 16#06#], State, Result, Information); -- MUL_TR
   pragma
     Assert
       (Result = Floating_Point_Overflow
          and State.Depth = 10
          and Information.Consumed_Words = 10
          and not Information.Inexact);
   pragma Assert (Information.First = [0 .. 7 => 16#FF#, 8 .. 9 => 0]);

   Load (Tiny & Two);
   Step ([16#DF#, 16#0E#], State, Result, Information);
   pragma
     Assert
       (Result = Floating_Point_Underflow
          and Information.First
              = [0 .. 6 => 0, 7 => 16#80#, 8 => 16#FF#, 9 => 16#7F#]);

   Load (One & Input_Words'(1, 0, 0, 16#8000#, 16#7FFF#));
   Step ([16#DF#, 16#0E#], State, Result, Information);
   pragma
     Assert
       (Result = Floating_Point_Domain_Error
          and Information.Consumed_Words = 0);
   pragma
     Assert
       (Information.Second
          = [0 => 1, 1 .. 6 => 0, 7 => 16#80#, 8 => 16#FF#, 9 => 16#7F#]);
   pragma
     Assert
       (Information.First
          = [0 .. 6 => 0, 7 => 16#80#, 8 => 16#FF#, 9 => 16#3F#]);

   --  Arithmetic accepts unnormalized temporaries except as divisors.
   Load (Input_Words'(0, 0, 0, 16#4000#, 16#4000#) & One);
   Execute (Add_Temporary_Real, False, State, Result);
   Check (Two);
   Load (One & Input_Words'(0, 0, 0, 16#4000#, 16#4000#));
   Fault (Divide_Temporary_Real, Floating_Point_Domain_Error);
end GDP.Floating_Arithmetic_Tests;
