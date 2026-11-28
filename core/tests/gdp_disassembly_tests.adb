--  SPDX-License-Identifier: Apache-2.0

with GDP;             use GDP;
with GDP_Disassembly; use GDP_Disassembly;
with GDP_Operators;   use GDP_Operators;

procedure GDP_Disassembly_Tests is
   Code     : Byte_Array (17 .. 63) := [others => 0];
   Next_Bit : Bit_Address := 0;

   procedure Put (Bits : Natural; Width : Positive);

   procedure Put (Bits : Natural; Width : Positive) is
   begin
      for Index in 0 .. Width - 1 loop
         Code (Code'First + Next_Bit / 8) :=
           Code (Code'First + Next_Bit / 8)
           + Byte (Bits / 2**Index mod 2 * 2**(Next_Bit mod 8));
         Next_Bit := Next_Bit + 1;
      end loop;
   end Put;

   procedure Begin_Instruction (Start : Bit_Address := 0);

   procedure Begin_Instruction (Start : Bit_Address := 0) is
   begin
      Code := [others => 0];
      Next_Bit := Start;
   end Begin_Instruction;

   procedure Check
     (Start           : Bit_Address;
      Expected        : Operator_Id;
      Expected_Status : Inspect_Status := Decoded);

   procedure Check
     (Start           : Bit_Address;
      Expected        : Operator_Id;
      Expected_Status : Inspect_Status := Decoded)
   is
      Name          : Operator_Id;
      Following_Bit : Bit_Address;
      Status        : Inspect_Status;
   begin
      Inspect
        (Code (Code'First .. Code'First + (Next_Bit - 1) / 8),
         Start,
         Following_Bit,
         Name,
         Status);
      pragma Assert (Status = Expected_Status);
      pragma Assert (Name = Expected);
      pragma
        Assert
          (Following_Bit
             = (if Expected_Status = Decoded then Next_Bit else Start));
   end Check;

   procedure Scalar_Short;

   procedure Scalar_Short is
   begin
      Put (2#00#, 2); -- Scalar.
      Put (2#00#, 2); -- Short direct selector.
      Put (0, 1);     -- Seven-bit displacement.
      Put (10, 4);
      Put (42, 7);
   end Scalar_Short;
begin
   Begin_Instruction (3);
   Put (2#1000#, 4); -- BR_F.
   Put (0, 1);       -- Explicit Boolean operand.
   Scalar_Short;
   Put (1, 1);       -- Absolute target.
   Put (16#80A5#, 16);
   Put (1, 1);       -- False.
   Check (3, Branch_False);

   Begin_Instruction;
   Put (2#100110#, 6); -- Unconditional BR has no opcode.
   Put (0, 1);         -- Relative target.
   Put (2**10 - 2, 10);
   Check (0, Branch_Op);

   Begin_Instruction (4);
   Put (2#0100#, 4); -- SET PRCS MODE.
   Put (2#011#, 3);  -- Stack, explicit.
   Put (2#01#, 2);   -- Record item.
   Put (2#10#, 2);   -- Long direct selector.
   Put (1, 1);       -- Long index.
   Put (16#C3#, 8);
   Put (16#ABC#, 16);
   Put (2#10#, 2);   -- Intrasegment indirect base.
   Put (0, 1);
   Put (37, 7);
   Put (2#11111#, 5);
   Check (4, Set_Process_Mode);

   Begin_Instruction;
   Put (2#110001#, 6); -- BLK MOV has no opcode.
   Put (2#0011#, 4);   -- Three explicit references, first two swapped.
   Scalar_Short;
   Put (2#10#, 2); -- Static array.
   Put (2#01#, 2); -- Stack indirect access selection.
   Put (1, 1);     -- 16-bit base.
   Put (25, 16);
   Put (1, 1);     -- Stack indirect index.
   Put (2#11#, 2); -- Dynamic array.
   Put (2#11#, 2); -- General indirect access selection.
   Put (1, 1);     -- Eight-bit selector.
   Put (0, 1);     -- Seven-bit displacement.
   Put (125, 8);
   Put (63, 7);
   Put (2#00#, 2); -- General indirect base.
   Put (0, 1);     -- Four-bit selector.
   Put (1, 1);     -- 16-bit displacement.
   Put (13, 4);
   Put (42, 16);
   Put (1, 1);     -- Stack indirect index.
   Check (0, Block_Move);

   Begin_Instruction (2);
   Put (2#111111#, 6);
   Check (2, Breakpoint);

   Begin_Instruction;
   Put (2#111110#, 6); -- C_C_SO is the sole operator and has no opcode.
   Put (2#11#, 2);    -- The format's third bit is outside the first byte.
   Check (0, No_Operator, Truncated_Instruction);

   Begin_Instruction;
   Put (2#0000#, 4); -- One short integer/ordinal operand.
   Put (0, 1);       -- Explicit reference.
   Put (2#11#, 2);   -- Dynamic array.
   Put (2#11#, 2);   -- General access selection, cut off in its payload.
   Check (0, No_Operator, Truncated_Instruction);

   Begin_Instruction (5);
   Put (2#110#, 3); -- A six-bit class cut off at the byte boundary.
   Check (5, No_Operator, Truncated_Instruction);

   Begin_Instruction (1);
   Put (2#0100#, 4); -- A five-bit SET PRCS MODE opcode cut off.
   Put (2#111#, 3);
   Check (1, No_Operator, Truncated_Instruction);

   Begin_Instruction;
   Put (2#0000#, 4);
   Put (1, 1);       -- Stack-only format.
   Put (2#0011#, 4); -- Unassigned opcode.
   Check (0, No_Operator, Reserved_Encoding);
end GDP_Disassembly_Tests;
