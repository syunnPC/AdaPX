--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;         use AdaPX_RT;
with AdaPX_RT.Console; use AdaPX_RT.Console;
with AdaPX_RT.Machine; use AdaPX_RT.Machine;
with Module_Data;

procedure Module_Main is
   subtype Valid_Reading is Word range 0 .. 16;
   Started : constant Word := Read_Process_Clock;
   Reading : Valid_Reading;
begin
   if Started /= 0 and then Module_Data.Value = 17 then
      Put_Line ("Ada module ran");
   end if;

   begin
      Reading := Valid_Reading (Module_Data.Value);
      Put ("Accepted reading ");
      Put_Hex (Reading);
      Put (ASCII.LF);
   exception
      when Constraint_Error =>
         Put_Line ("Out-of-range reading rejected");
   end;
   Module_Data.Value := 99;
end Module_Main;
