--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;         use AdaPX_RT;
with AdaPX_RT.Console; use AdaPX_RT.Console;
with Pipeline;

procedure Tasking_Main is
   Value : constant Word := Pipeline.Output;
begin
   if Value = 43 then
      Put_Line ("task pipeline completed");
   else
      Put ("unexpected pipeline value ");
      Put_Hex (Value);
      Put (ASCII.LF);
   end if;
   Pipeline.Release_Auditor;
end Tasking_Main;
