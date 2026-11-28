--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;         use AdaPX_RT;
with AdaPX_RT.Console; use AdaPX_RT.Console;
with AdaPX_RT.Storage; use AdaPX_RT.Storage;
with Application_State;

procedure Application_Main is
   Client : Owner;
   Sample : Buffer;
   Result : Word;
   Success : Boolean;
begin
   Client := Open_Owner;
   Sample := Allocate (Client, 20);
   Success := Write (Client, Sample, 16, Application_State.Value);
   if Success then
      Read (Client, Sample, 16, Result, Success);
   end if;
   if Success and then Result = 17 then
      Put_Line ("application data verified");
   end if;
   Success := Release (Client, Sample);
   if Success then
      Put_Line ("application storage reclaimed");
   end if;
end Application_Main;
