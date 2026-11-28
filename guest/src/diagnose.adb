--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;           use AdaPX_RT;
with AdaPX_RT.Console;   use AdaPX_RT.Console;
with AdaPX_RT.Processes; use AdaPX_RT.Processes;

procedure Diagnose with SPARK_Mode is
   Report_Slot : constant Selector := 20;
   Fault_Status : constant Selector := 6;
   Fault_Code : constant Selector := 10;

   function Fault_Record (Slot, Offset : Selector) return Word
     with Import, Convention => C, Global => null, Volatile_Function,
          External_Name => "adapx_sto_load";

   function Resume_Normal return Status
     with Import, Convention => C, Global => null, Side_Effects,
          Always_Terminates => True,
          External_Name => "adapx_resume_normal_dispatch";

   Hex : constant array (Word range 0 .. 15) of Character :=
     "0123456789abcdef";
   Message : constant String :=
     "GDP 00 fault 0000" & ASCII.LF & "r to resume" & ASCII.LF;
   Input, Identity, Code, Digits_Word : Word;
   Item : Character;
   Sent : Status;
begin
   loop
      Identity := Fault_Record (Report_Slot, Fault_Status);
      Code := Fault_Record (Report_Slot, Fault_Code);
      Digits_Word := ((Identity / 256) mod 256) * 65_536 + Code mod 65_536;
      for Symbol of Message loop
         pragma Loop_Invariant (Digits_Word < 2 ** 24);
         Item := Symbol;
         if Symbol = '0' then
            Item := Hex (Digits_Word / 2 ** 20);
            Digits_Word := Digits_Word * 16 mod 2 ** 24;
         end if;
         Put (Item);
      end loop;
      loop
         Input := Try_Read;
         if Input = Character'Pos ('r') then
            Sent := Resume_Normal;
            exit when Sent /= 0;
         end if;
      end loop;
   end loop;
end Diagnose;
