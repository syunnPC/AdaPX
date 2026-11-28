--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;           use AdaPX_RT;
with AdaPX_RT.Console;   use AdaPX_RT.Console;
with AdaPX_RT.Machine;   use AdaPX_RT.Machine;
with AdaPX_RT.Processes; use AdaPX_RT.Processes;
with Module_Loader;
with Native_IPC;
with Sample_App;
with Storage_App;

function Boot return Word with SPARK_Mode is
   Worker : constant Word := Role;
   Command, Process_Time : Word;
   Stopped : Boolean;

   procedure Install_Diagnostic
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_install_diagnostic";

begin
   Install_Diagnostic;
   if Worker /= 0 then
      Native_IPC.Serve (Worker);
   end if;

   Initialize;
   Put_Line ("AdaPX-RT");
   Native_IPC.Start;
   Native_IPC.Exchange (37);
   Put_Line ("Type ? and press Enter to see commands.");
   loop
      Command := Try_Read;
      case Command is
         when Character'Pos ('?') =>
            Put_Line ("1-5 run the sample with that count");
            Put_Line ("s checks storage, t reads the GDP clock");
            Put_Line ("l loads a native module over serial");
            Put_Line ("r restarts workers, f tests a worker fault, q quits");
         when Character'Pos ('1') .. Character'Pos ('5') =>
            Native_IPC.Exchange (Command - Character'Pos ('0'));
            Sample_App.Run (Command - Character'Pos ('0'));
         when Character'Pos ('l') =>
            Module_Loader.Run;
         when Character'Pos ('s') =>
            Storage_App.Run;
         when Character'Pos ('t') =>
            Process_Time := Read_Process_Clock;
            Put ("clock ");
            Put_Hex (Process_Time);
            Put (ASCII.LF);
         when Character'Pos ('r') =>
            Native_IPC.Restart;
         when Character'Pos ('f') =>
            Native_IPC.Test_Fault;
         when Character'Pos ('q') =>
            Stopped := Native_IPC.Stop;
            if Stopped then
               Native_IPC.Retire_Workers;
               exit;
            end if;
         when others =>
            null;
      end case;
   end loop;
   Put_Line ("done");
   return 0;
end Boot;
