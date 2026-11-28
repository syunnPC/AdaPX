--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;           use AdaPX_RT;
with AdaPX_RT.Console;   use AdaPX_RT.Console;
with AdaPX_RT.Launch;
with AdaPX_RT.Processes; use AdaPX_RT.Processes;
with AdaPX_RT.Shared;    use AdaPX_RT.Shared;

package body Native_IPC with SPARK_Mode is
   Delivered : constant Selector := 4 * 13;
   Request : constant Selector := 4 * 20;
   Reply : constant Selector := 4 * 21;
   Message : constant Selector := 4 * 22;
   Parked : constant Selector := 4 * 23;
   Dispatch_Port : constant Selector := 4 * 24;
   Fault_Port : constant Selector := 4 * 25;

   Stop_Request : constant Word := Word'Last;
   Fault_Request : constant Word := Word'Last - 1;
   Stop_Reply : constant Word := Word'Last - 1;

   subtype Count is Natural range 0 .. 2;
   Active_Workers : Count := 1;
   Parked_Workers : Count := 0;

   procedure Write_Probe (Offset : Selector; Value : Word)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_shared_store";

   function Call_Worker (Data : Word) return Word
     with Side_Effects, Always_Terminates => False,
          Post => Active_Workers <= Active_Workers'Old;

   function Call_Worker (Data : Word) return Word is
      Done : Status;
      Result : Word;
      Published : Boolean;
   begin
      if Active_Workers = 0 then
         Put_Line ("no active worker");
         return No_Message;
      end if;

      Published := Publish (0, Data);
      if not Published then
         Put_Line ("native shared data is read-only");
         return No_Message;
      end if;
      Write_Message (Data);
      Done := Try_Send (Request, Message);
      if Done = 0 then
         Put_Line ("native request busy");
         return No_Message;
      end if;

      loop
         pragma Loop_Invariant (Active_Workers = Active_Workers'Loop_Entry);
         Done := Try_Receive (Fault_Port);
         if Done /= 0 then
            Active_Workers := Active_Workers - 1;
            Put_Line ("native worker fault");
            return No_Message;
         end if;
         Done := Try_Receive (Reply);
         if Done /= 0 then
            Result := Received_Word;
            return Result;
         end if;
         Delay_Process (8_192);
      end loop;
   end Call_Worker;

   procedure Start is
      Started : Boolean;
   begin
      Started := AdaPX_RT.Launch.Activate;
      if Started then
         Active_Workers := Count'Last;
         Put_Line ("worker context activated");
      else
         Put_Line ("worker context unavailable");
      end if;
   end Start;

   procedure Exchange (Data : Word) is
      Result : Word;
   begin
      Result := Call_Worker (Data);
      if Result /= No_Message then
         Put ("native reply ");
         Put_Hex (Result);
         Put (ASCII.LF);
      end if;
   end Exchange;

   procedure Test_Fault is
      Workers_Before : constant Count := Active_Workers;
      Result, Protected_Value : Word;
   begin
      Result := Call_Worker (Fault_Request);
      if Result /= No_Message then
         Put_Line ("native fault response invalid");
      elsif Active_Workers < Workers_Before then
         Protected_Value := Read (0);
         if Protected_Value /= Fault_Request then
            Put_Line ("native protected data changed");
         end if;
      end if;
   end Test_Fault;

   function Stop return Boolean is
      Targets : constant Count := Active_Workers;
      Result : Word;
   begin
      for Attempt in 1 .. Targets loop
         pragma Loop_Invariant (Active_Workers <= Targets);
         Result := Call_Worker (Stop_Request);
         if Result = Stop_Reply
           and then Active_Workers > 0
           and then Parked_Workers < Count'Last
         then
            Active_Workers := Active_Workers - 1;
            Parked_Workers := Parked_Workers + 1;
         end if;
      end loop;
      if Active_Workers = 0 then
         Put_Line ("workers stopped");
         return True;
      end if;
      Put_Line ("workers still running");
      return False;
   end Stop;

   procedure Restart is
      Done : Status;
      Stopped : Boolean;
   begin
      Stopped := Stop;
      if not Stopped then
         return;
      end if;

      if Parked_Workers = 0 then
         Put_Line ("no worker to restart");
         return;
      end if;

      while Parked_Workers > 0 and Active_Workers < Count'Last loop
         Receive (Parked);
         loop
            Done := Try_Send (Dispatch_Port, Delivered);
            exit when Done /= 0;
            Delay_Process (1);
         end loop;
         Parked_Workers := Parked_Workers - 1;
         Active_Workers := Active_Workers + 1;
      end loop;
      Put_Line ("workers restarted");
   end Restart;

   procedure Retire_Workers is
      Released : Boolean;
   begin
      if Active_Workers /= 0 then
         return;
      end if;
      for Worker in 1 .. Parked_Workers loop
         Receive (Parked);
      end loop;
      Parked_Workers := 0;
      Released := AdaPX_RT.Launch.Reclaim_Stopped;
      if Released then
         Put_Line ("worker context reclaimed");
      end if;
   end Retire_Workers;

   procedure Serve (Worker : Word) is
      Done : Status;
      Value, Shared_Value : Word;
   begin
      loop
         Receive (Request);
         Value := Received_Word;
         if Value = Stop_Request then
            Write_Message (Stop_Reply);
            Done := Try_Send (Reply, Message);
            if Done /= 0 then
               Suspend_On (Parked);
            end if;
         elsif Value = Fault_Request then
            Write_Probe (0, 0);
         else
            Delay_Process (2_048);
            Shared_Value := Read (0);
            if Shared_Value /= Value then
               Put_Line ("native shared data mismatch");
            end if;
            Put ("native worker ");
            Put (if Worker = 1 then '1' else '2');
            Put (' ');
            Put_Hex (Value);
            Put (ASCII.LF);
            Write_Message (Shared_Value * 2);
            Done := Try_Send (Reply, Message);
            if Done = 0 then
               Put_Line ("native reply busy");
            end if;
         end if;
      end loop;
   end Serve;
end Native_IPC;
