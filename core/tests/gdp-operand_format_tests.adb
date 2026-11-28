--  SPDX-License-Identifier: Apache-2.0

with GDP.Context_Execution;
with GDP_RAM;       use GDP_RAM;
with GDP_Operators; use GDP_Operators;
with Interfaces;    use Interfaces;

procedure GDP.Operand_Format_Tests is
   Program      : constant := 1_024;
   RAM          : Byte_Array (0 .. 1151) := [others => 0];
   CPU          : Machine;
   Result       : Step_Result;

   procedure Install_OD (P, Fence, Length : Natural; Kind : Byte);

   procedure Install_OD (P, Fence, Length : Natural; Kind : Byte) is
   begin
      Set_Dword (RAM, P, Unsigned_32 (Fence * 256 + 16#DF#));
      Set_Word (RAM, P + 4, Length - 1);
      RAM (P + 8) := Kind;
   end Install_OD;

   procedure Check
     (C : Class_Info; Op : Opcode_Info; Bits, F : Natural;
      Short_Branch_Reference : Boolean := False);

   procedure Check
     (C : Class_Info; Op : Opcode_Info; Bits, F : Natural;
      Short_Branch_Reference : Boolean := False)
   is
      Cursor            : Natural := 64;
      References, Width : Natural := 0;
      type Ref_Table is array (Natural range 0 .. 15) of Natural;
      Three             : constant Ref_Table :=
        [3, 1, 2, 3, 2, 1, 1, 1, 2, 1, 1, 0, 2, 0, 2, 2];
      procedure Field (Value, Size : Natural);

      procedure Field (Value, Size : Natural) is
      begin
         for I in 1 .. Size loop
            if (Value / 2**(I - 1)) mod 2 = 1 then
               RAM (Program + Cursor / 8) :=
                 RAM (Program + Cursor / 8) or 2**(Cursor mod 8);
            end if;
            Cursor := Cursor + 1;
         end loop;
      end Field;
   begin
      case C.Order is
         when 0 =>
            if F /= 0 then
               return;
            end if;

         when 1 =>
            if F > 1 then
               return;
            end if;
            Width := 1;
            References := 1 - F;

         when 2 =>
            case F is
               when 0      =>
                  Width := 2;
                  References := 2;

               when 1 | 2  =>
                  Width := 2;
                  References := 1;

               when 3      =>
                  Width := 3;
                  References := 1;

               when 7      =>
                  Width := 3;

               when others =>
                  return;
            end case;

         when 3 =>
            Width := 4;
            References := Three (F);
      end case;
      RAM (Program + 8 .. Program + 31) := [others => 0];
      Field (C.Encoding, C.Length);
      Field (F, Width);
      for N in 1 .. References loop
         Field (0, 9);  --  scalar, short displacement, selector 0
         Field (16 * N, 7);
      end loop;
      if C.Has_Branch_Reference then
         if Short_Branch_Reference then
            Field (0, 1);
            Field (0, 10);
         else
            Field (1, 1);
            Field (64, 16);
         end if;
      end if;
      Field (Bits, Op.Length);
      RAM (512 .. 639) := [others => 0];
      RAM (768 .. 895) := [others => 0];
      Set_Dword (RAM, 508, 16#001C_0011#);
      Set_Word (RAM, 514, 64);
      Reset (CPU, 64);
      Context_Execution.Step (RAM, Program, 32, (512, 128, 64), CPU, Result);
      pragma
        Assert
          (Result not in Unsupported_Instruction | Truncated_Instruction,
           Mnemonic (Op.Operator) & " format" & F'Image
           & (if Short_Branch_Reference then " short reference" else "")
           & " " & Result'Image);
   end Check;
begin
   Install_OD (40, 8, 64, 1);
   Install_OD (24, 128, 32, 1);
   Install_OD (144, 768, 128, 0);
   Set_Word (RAM, Program + 4, 16);
   for Prefix in Class_Encoding loop
      declare
         C : constant Class_Info := Decode_Class (Prefix, 6);
      begin
         if C.Length /= 0 and then C.Encoding = Prefix then
            for B in 0 .. 31 loop
               declare
                  Op : constant Opcode_Info := Decode_Opcode (Prefix, B, 5);
               begin
                  if Op.Operator /= No_Operator and then B < 2**Op.Length then
                     for F in 0 .. 15 loop
                        Check (C, Op, B, F);
                        if C.Has_Branch_Reference then
                           Check (C, Op, B, F, Short_Branch_Reference => True);
                        end if;
                     end loop;
                  end if;
               end;
            end loop;
         end if;
      end;
   end loop;
end GDP.Operand_Format_Tests;
