--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;         use AdaPX_RT;
with AdaPX_RT.Console; use AdaPX_RT.Console;
with AdaPX_RT.Storage; use AdaPX_RT.Storage;

package body Storage_App with SPARK_Mode is
   procedure Run is
      Client, Other : Owner;
      First, Middle, Last, Spare : Buffer;
      Small : array (1 .. 8) of Buffer := [others => No_Buffer];
      Value : Word;
      OK, Passed : Boolean;
   begin
      Client := Open_Owner;
      Other := Open_Owner;
      First := Allocate (Client, 1_200);
      Middle := Allocate (Client, 800);
      Last := Allocate (Other, 1_800);
      Passed := First /= No_Buffer and Middle /= No_Buffer
        and Last /= No_Buffer;

      OK := Write (Client, First, 0, 16#A5A5_1234#);
      Passed := Passed and OK;
      OK := Write (Client, Middle, 796, 16#1234_9876#);
      Passed := Passed and OK;
      OK := Write (Other, Last, 0, 16#FFFF_4567#);
      Passed := Passed and OK;
      OK := Release (Other, First);
      Passed := Passed and not OK;
      OK := Release (Client, First);
      Passed := Passed and OK;

      Spare := Allocate (Client, 1_300);
      if Spare = No_Buffer and then Available >= 1_312 then
         Put_Line ("storage fragmented");
      else
         Passed := False;
         if Spare /= No_Buffer then
            OK := Release (Client, Spare);
            if not OK then
               Put_Line ("storage cleanup failed");
            end if;
         end if;
      end if;

      Spare := Allocate (Client, 1_100);
      Passed := Passed and Spare /= No_Buffer and Spare /= First;
      OK := Release (Client, First);
      Passed := Passed and not OK;
      Read (Client, First, 0, Value, OK);
      Passed := Passed and not OK and Value = 0;
      Read (Client, Spare, 0, Value, OK);
      Passed := Passed and OK and Value = 0;
      Read (Client, Middle, 796, Value, OK);
      Passed := Passed and OK and Value = 16#1234_9876#;

      OK := Release (Client, Middle);
      Passed := Passed and OK;
      OK := Release (Client, Spare);
      Passed := Passed and OK;
      Spare := Allocate (Other, 1_600);
      Passed := Passed and Spare /= No_Buffer;
      Read (Other, Last, 0, Value, OK);
      Passed := Passed and OK and Value = 16#FFFF_4567#;
      OK := Release (Other, Last);
      Passed := Passed and OK;
      OK := Release (Other, Spare);
      Passed := Passed and OK and Available = Capacity'Last;

      for Index in Small'Range loop
         Small (Index) := Allocate (Client, Size (Index));
         Passed := Passed and Small (Index) /= No_Buffer;
      end loop;
      Spare := Allocate (Client, 1);
      if Spare = No_Buffer and then Available > 16 then
         Put_Line ("storage descriptors exhausted");
      else
         Passed := False;
         if Spare /= No_Buffer then
            OK := Release (Client, Spare);
            if not OK then
               Put_Line ("storage cleanup failed");
            end if;
         end if;
      end if;
      for Index in Small'Range loop
         OK := Release (Client, Small (Index));
         Passed := Passed and OK;
      end loop;
      Passed := Passed and Available = Capacity'Last;

      if Passed then
         Put_Line ("storage reclaimed and reused");
      else
         Put_Line ("storage check failed");
      end if;
   end Run;
end Storage_App;
