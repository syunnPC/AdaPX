--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;         use AdaPX_RT;
with AdaPX_RT.Console; use AdaPX_RT.Console;
with AdaPX_RT.Machine; use AdaPX_RT.Machine;

package body Application_State is
   Initial : Word := 0;

   function Value return Word is (Initial);
begin
   if Read_Process_Clock /= 0 then
      Initial := 17;
   end if;
   Put_Line ("application elaborated");
end Application_State;
