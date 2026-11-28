--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;         use AdaPX_RT;
with AdaPX_RT.Console; use AdaPX_RT.Console;

package body Sample_App with SPARK_Mode is
   procedure Run (Count : Sample_Count) is
      Data : constant Port_Id := Port_Id'First;
      Started_At : constant Word := Clock;
      Producer : Task_Ref;
      Consumer : Task_Ref;
      Running : Task_Ref;
      Sample : Sample_Count := 1;
      Object : Object_Handle;
      Value : Word;
      Sent : Boolean;
   begin
      Consumer := Create_Task;
      if Consumer = Idle then
         Put_Line ("No task slots");
         return;
      end if;

      Producer := Create_Task;
      if Producer = Idle then
         Finish (Consumer);
         Put_Line ("No task slots");
         return;
      end if;

      loop
         pragma Loop_Invariant (Sample <= Count);
         Running := Dispatch;
         if Running = Idle then
            Tick;
         elsif Running = Consumer then
            Object := Receive_Object (Running, Data);
            if Object = No_Object then
               Wait (Running, Data);
            else
               Value := Load (Running, Object);
               Release (Running, Object);
               if Value in Sample_Count then
                  Put ("sample ");
                  Put (Character'Val (Character'Pos ('0') + Value));
                  Put (" at ");
                  Put_Hex (Clock - Started_At);
                  Put (ASCII.LF);
                  exit when Value = Count;
               end if;
            end if;
         elsif Running = Producer then
            Object := Allocate (Running, Sample);
            if Object = No_Object then
               Put_Line ("No object slots");
               exit;
            end if;

            Sent := Send_Object (Running, Consumer, Data, Object);
            if Sent then
               if Sample = Count then
                  Finish (Running);
               else
                  Sample := Sample + 1;
                  Delay_Task (Running, 2);
               end if;
            else
               Release (Running, Object);
            end if;
         end if;
      end loop;
      Finish (Producer);
      Finish (Consumer);
   end Run;
end Sample_App;
