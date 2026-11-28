--  SPDX-License-Identifier: Apache-2.0

with GDP.Context_Execution;
with GDP.Control_Operators;
with GDP_Operators; use GDP_Operators;
with Interfaces;

procedure GDP.Control_Tests is
   RAM    : Byte_Array (0 .. 4095) := [others => 0];
   CPU    : Machine;
   Result : Step_Result;
   procedure Put (P, N, Value : Natural);

   procedure Put (P, N, Value : Natural) is
   begin
      for I in 0 .. N - 1 loop
         RAM (P + I) := Byte'Mod (Value / 256**I);
      end loop;
   end Put;

   procedure Object_At (Slot, Fence, DP, AP, Kind : Natural);

   procedure Object_At (Slot, Fence, DP, AP, Kind : Natural) is
   begin
      Put (Slot, 4, Fence * 256 + 16#DF#);
      Put (Slot + 4, 2, DP - 1);
      Put (Slot + 6, 2, Natural'Max (1, AP) - 1);
      Put (Slot + 8, 1, Kind);
   end Object_At;

   function AD (Index : Natural) return Natural
   is (16#003C_000F# + Index * 16);

   procedure Install (P : Natural; Name : Operator_Id);

   procedure Install (P : Natural; Name : Operator_Id) is
   begin
      for Class in Class_Encoding loop
         declare
            Info : constant Class_Info := Decode_Class (Class, 6);
            F    : constant Natural :=
              (case Info.Order is
                 when 0 => 0,
                 when 1 => 1,
                 when 2 => 7,
                 when 3 => 11);
            W    : constant Natural :=
              (case Info.Order is
                 when 0 | 1  => Info.Order,
                 when others => Info.Order + 1);
         begin
            for Opcode in 0 .. 31 loop
               if Decode_Opcode (Info.Encoding, Opcode, 5).Operator = Name then
                  Put
                    (P,
                     3,
                     Info.Encoding
                     + F * 2**Info.Length
                     + Opcode * 2**(Info.Length + W));
                  return;
               end if;
            end loop;
         end;
      end loop;
      raise Program_Error;
   end Install;

   procedure Run (P, Fence : Natural);

   procedure Run (P, Fence : Natural) is
   begin
      Context_Execution.Step
        (RAM,
         P,
         32,
         (Fence, 128, 80),
         CPU,
         Result,
         Processor => (1_728, 64, 80));
      pragma Assert (Result = Executed);
   end Run;
begin
   Object_At (40, 8, 64, 0, 1);
   Object_At (56, 128, 192, 0, 1);
   Object_At (144, 512, 128, 80, 4);
   Object_At (160, 768, 128, 80, 4);
   Object_At (176, 1_000, 2, 32, 2);
   Object_At (192, 1_120, 32, 0, 3);
   Object_At (208, 1_184, 32, 0, 3);
   Object_At (224, 1_400, 96, 52, 5);
   Object_At (240, 1_560, 24, 32, 8);
   Put (1_724, 4, AD (7));
   Put (1_528, 4, AD (6));
   Put (1_384, 4, AD (1));
   Put (1_404, 2, 127);
   Put (1_406, 2, 79);
   Put (508, 4, AD (1));
   Put (496, 4, AD (3));
   Put (472, 4, AD (2));
   Put (732, 4, AD (1));
   Put (764, 4, AD (2));
   Put (988, 4, AD (4));
   Put (984, 4, AD (5));
   for J in 0 .. 1 loop
      declare
         Base : constant Natural := 1_120 + J * 64;
      begin
         Put (Base, 2, 127);
         Put (Base + 2, 2, 79);
         Put (Base + 4, 2, 16);
      end;
   end loop;
   Put (516, 2, 8);

   Install (1_128, Set_Context_Mode);
   Put (514, 2, 18);
   Put (528, 2, 16#0840#);
   Reset (CPU, 64);
   Run (1_120, 512);
   pragma Assert (RAM (512) = 16#40# and RAM (513) = 8);
   pragma Assert (RAM (514) = 16);

   Install (1_128, Call);
   Put (514, 2, 22);
   Put (528, 4, 12 * 65_536 + 12);
   Put (532, 2, 4);
   Reset (CPU, 64);
   Run (1_120, 512);
   pragma Assert (RAM (1_384) = Byte'Mod (AD (2)));
   pragma Assert (RAM (1_402) = 1 and RAM (770) = 16);
   pragma Assert (RAM (774) = 64 and RAM (518) > 64);
   Install (1_192, Return_Op);
   Run (1_184, 768);
   pragma Assert (RAM (1_384) = Byte'Mod (AD (1)) and RAM (1_402) = 0);
   pragma Assert (CPU.IP = Natural (RAM (518)));

   --  BR ISEG LINK saves the address after the branch. Its callee may
   --  contain instructions only, without a callable-object header.
   Install (1_128, Branch_Intersegment_And_Link);
   Put (514, 2, 20);
   Put (528, 4, 64 * 65_536 + 15);
   Put (1_188, 2, 0);
   Reset (CPU, 64);
   Run (1_120, 512);
   pragma Assert (CPU.IP = 64 and RAM (516) = 12);
   pragma Assert (RAM (528) = 8 and RAM (530) > 64);
   Install (1_192, Branch_Intersegment_Without_Trace);
   Run (1_184, 512);
   pragma Assert (CPU.IP = Natural (RAM (530)) and RAM (516) = 8);

   --  ADJ SP computes the old pointer after its source is popped.
   Install (1_128, Adjust_Stack_Pointer);
   Put (514, 2, 18);
   Put (528, 2, 4);
   Reset (CPU, 64);
   Run (1_120, 512);
   pragma Assert (RAM (514) = 22 and RAM (532) = 16);
   --  Environment selectors can come from the context data stack.
   for Env in 0 .. 2 loop
      Install
        (1_128, Operator_Id'Val (Operator_Id'Pos (Enter_Environment_1) + Env));
      Put (514, 2, 18);
      Put (528, 2, 12);
      Put (512 - 4 * (6 + Env), 4, 0);
      Reset (CPU, 64);
      Run (1_120, 512);
      pragma Assert (RAM (512 - 4 * (6 + Env)) = Byte'Mod (AD (3)));
   end loop;
   Install (1_128, Copy_Process_Globals);
   Put (1_380, 4, AD (3));
   Put (514, 2, 18);
   Put (528, 2, 60);
   Reset (CPU, 64);
   Run (1_120, 512);
   pragma Assert (RAM (448) = Byte'Mod (AD (3)) and RAM (450) mod 2 = 1);

   --  Store AD checks the source level before destination delete rights.
   Put (448, 4, AD (3));
   Put (186, 2, 3);
   RAM (185) := 0;
   declare
      Ignored : Interfaces.Unsigned_32;
      Code : Natural;
   begin
      Control_Operators.Execute
        (RAM, (512, 128, 80), (1_400, 96, 52),
         Copy_Process_Globals, 60, 0, 16, False, CPU, Ignored, Result, Code);
      pragma Assert (Result = Object_Fault and Code = 16#0204#);
      pragma Assert (RAM (185) = 1 and RAM (450) mod 2 = 0);
      Put (186, 2, 0);

      --  Context Call marks the domain even if the instruction denies it.
      Put (984, 4, AD (5) - 2);
      RAM (185) := 0;
      Control_Operators.Execute
        (RAM, (512, 128, 80), (1_400, 96, 52),
         Call, 4, 16#000C_000C#, 16, False, CPU, Ignored, Result, Code);
      pragma Assert (Result = Object_Fault and Code = 16#0205#,
                     Result'Image & Code'Image);
      pragma Assert (RAM (185) = 1 and RAM (1_402) = 0);
      Put (984, 4, AD (5));
   end;

   Install (1_128, Branch_Intersegment);
   Put (514, 2, 20);
   Put (528, 4, 72 * 65_536 + 12);
   Reset (CPU, 64);
   Run (1_120, 512);
   pragma Assert (CPU.IP = 72 and RAM (516) = 12);

   Install (1_128, Call_Through_Domain);
   Put (1_188, 2, 16);
   Put (996, 4, AD (4)); --  Domain slot 0 is the fault handler.
   Put (980, 4, AD (3)); --  Domain slot 4 refers back to the domain.
   Put (516, 2, 8);
   Put (514, 2, 22);
   Put (528, 4, 12 * 65_536 + 17);
   Put (532, 2, 4);
   Reset (CPU, 64);
   Run (1_120, 512);
   pragma Assert (RAM (1_384) = Byte'Mod (AD (2)) and CPU.IP = 64);
   Install (1_192, Return_And_Fault);
   Run (1_184, 768);
   pragma Assert (RAM (1_384) = Byte'Mod (AD (1)) and CPU.IP = 64);
   pragma Assert (RAM (516) = 0 and RAM (1_466) = 4);
   pragma Assert (RAM (1_448) = 8 and RAM (1_454) = 16);
   pragma Assert (RAM (1_464) = 206 and RAM (1_463) = 0);
end GDP.Control_Tests;
