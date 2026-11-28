--  SPDX-License-Identifier: Apache-2.0

with GDP_Objects;
with GDP_Operators; use GDP_Operators;
with GDP.Context_Execution;
with GDP.Process_Operators;
with GDP.Fault_Handling;
with GDP_RAM;       use GDP_RAM;
with Interfaces;    use Interfaces;

procedure GDP.Process_Operators_Tests is
   RAM                    : Byte_Array (0 .. 4_095) := [others => 0];
   Ctx                    : constant GDP_Objects.Segment := (800, 64, 64);
   CPU                    : constant GDP_Objects.Segment := (1_000, 64, 80);
   Process_Base           : constant := 1_160;
   Carrier_Base           : constant := 1_300;
   Port_Base              : constant := 1_430;
   PCO_Base               : constant := 1_480;
   Dispatch_Base          : constant := 1_560;
   Delay_Base             : constant := 1_610;
   Processor_Carrier_Base : constant := 1_680;
   Surrogate_Base         : constant := 1_740;
   Signal, Record_Base    : Natural;
   Action                 : Process_Operators.IPC_Action;
   use type Process_Operators.IPC_Action;
   Suspended              : Boolean;
   Active                 : Machine;
   Result                 : Step_Result;
   Fault                  : Instruction_Fault;
   Value                  : Unsigned_32;

   function AD (Index : Natural; Right : Unsigned_32 := 0) return Unsigned_32
   is (16#0030_0001# + Unsigned_32 (16 * Index) + Right);

   procedure Put (Address : Natural; Data : Unsigned_32; Size : Positive := 4);

   procedure Put (Address : Natural; Data : Unsigned_32; Size : Positive := 4)
   is
   begin
      for I in 0 .. Size - 1 loop
         RAM (Address + I) := Byte'Mod (Shift_Right (Data, 8 * I));
      end loop;
   end Put;

   procedure Desc (P, Base, DP, AP, Kind : Natural);

   procedure Desc (P, Base, DP, AP, Kind : Natural) is
   begin
      RAM (P) := 16#1F#;
      Put (P + 1, Unsigned_32 (Base), 3);
      Put (P + 4, Unsigned_32 (DP - 1), 2);
      Put (P + 6, Unsigned_32 (Natural'Max (AP, 1) - 1), 2);
      RAM (P + 8) := Byte (Kind);
   end Desc;

   procedure Run (Name : Operator_Id; A, B, C : Unsigned_32 := 0);

   procedure Run (Name : Operator_Id; A, B, C : Unsigned_32 := 0) is
   begin
      Process_Operators.Execute
        (RAM,
         CPU,
         Ctx,
         Name,
         A,
         B,
         C,
         12,
         3,
         Value,
         Suspended,
         Signal,
         Result,
         Fault);
   end Run;
begin
   Desc (40, 8, 64, 0, 1);
   Desc (56, 200, 288, 0, 1);
   Desc (216, Process_Base, 96, 52, 5);
   Desc (232, Carrier_Base, 72, 36, 8);
   Desc (248, Port_Base, 28, 16, 7);
   Desc (264, PCO_Base, 10, 0, 16);
   Desc (280, 1_530, 4, 0, 0);
   Desc (296, Ctx.Base, Ctx.Length, Ctx.AP_Length, 4);
   Desc (312, Dispatch_Base, 22, 12, 7);
   Desc (328, Delay_Base, 22, 12, 7);
   Desc (344, Processor_Carrier_Base, 12, 36, 8);
   Desc (360, Surrogate_Base, 12, 32, 8);
   Put (Dispatch_Base + 4, 16, 2);
   Put (Delay_Base + 4, 16, 2);
   Put (Delay_Base + 2, 3, 2);
   Put (CPU.Base - 20, AD (9));
   Put (CPU.Base - 24, AD (7));
   Put (CPU.Base - 32, AD (8));
   Put (Process_Base - 16, AD (6));
   Put (Process_Base - 28, AD (7));
   Put (Carrier_Base - 12, AD (7));
   Put (Carrier_Base - 20, AD (2));
   Put (Surrogate_Base + 2, 10, 2);
   Put (Surrogate_Base - 20, AD (10));
   Put (CPU.Base - 4, AD (2));
   Put (CPU.Base - 8, AD (4));
   Put (CPU.Base - 52, AD (9));
   Put (CPU.Base - 56, AD (7));
   Put (Carrier_Base - 32, AD (1));
   Put (Carrier_Base + 2, 9, 2);
   Put (Ctx.Base - 4, AD (3, 16#E#));
   Put (Ctx.Base - 8, AD (5));
   Put (Ctx.Base - 12, AD (1, 2));
   Put (Ctx.Base - 16, AD (4, 2));
   Put (Ctx.Base - 20, AD (7, 16#A#));
   Put (Ctx.Base - 24, AD (10, 2));
   Put (Ctx.Base - 28, 0);
   Put (Port_Base + 4, 16, 2);
   Put (Port_Base + 16, 22, 2);

   Run (Conditional_Receive);
   pragma Assert (Result = Executed and Value = 0 and not Suspended);
   Run (Conditional_Send, 0, 4);
   pragma Assert (Result = Executed and Value = 1);
   pragma Assert (RAM (Port_Base + 4) = 22 and RAM (Port_Base + 6) = 16);
   pragma Assert (RAM (Port_Base - 12) = 16#51#);
   Run (Receive);
   pragma Assert (Result = Executed and not Suspended);
   pragma Assert (RAM (Ctx.Base - 56) = 16#51#);
   pragma Assert (RAM (Port_Base + 4) = 16 and RAM (Port_Base + 6) = 0);

   Put (Process_Base + 20, 16#42#, 2);
   Run (Set_Process_Mode, 8, 16#89#);
   pragma Assert (Result = Executed and RAM (Process_Base + 20) = 16#CA#);
   Put (Process_Base + 20, 0, 2);
   Put (Process_Base + 22, 91);
   Run (Read_Process_Clock);
   pragma Assert (Result = Executed and Value = 94);
   Put (CPU.Base + 2, 16#0204#, 2);
   Run (Read_Processor_Status);
   pragma Assert (Result = Executed and Value = 16#000C_0204#);
   Put (PCO_Base + 6, 1, 2);
   Put (PCO_Base + 8, 2, 2);
   Run (Send_To_Processor, 12, 13);
   pragma Assert (Result = Executed and Value = 1 and Signal = 2);
   pragma Assert (RAM (PCO_Base + 2) = 13 and RAM (PCO_Base + 4) = 1);
   Run (Send_To_Processor, 12, 9);
   pragma Assert (Result = Executed and Value = 0 and RAM (PCO_Base + 2) = 13);

   Process_Operators.Accept_IPC (RAM, CPU, 3, 0, Action, Result, Fault);
   pragma Assert (not Fault.Has_Code);
   pragma
     Assert
       (Result = Executed
          and Action = Process_Operators.Keep_Running
          and RAM (PCO_Base + 4) = 1);
   Process_Operators.Accept_IPC (RAM, CPU, 2, 0, Action, Result, Fault);
   pragma Assert (not Fault.Has_Code);
   pragma Assert (Result = Executed and RAM (PCO_Base + 4) = 0);
   pragma Assert (Action = Process_Operators.Enter_Dispatch);
   pragma Assert ((RAM (CPU.Base + 2) and 16#30#) = 16#20#);
   Run (Send_To_Processor, 12, 11);
   Process_Operators.Accept_IPC (RAM, CPU, 2, 0, Action, Result, Fault);
   pragma Assert (not Fault.Has_Code);
   pragma
     Assert (Result = Executed and Action = Process_Operators.Enter_Dispatch);
   Process_Operators.Dispatch (RAM, CPU, 12, Value, Signal, Result, Fault);
   pragma Assert (Result = Executed and Value = AD (6));

   Run (Send_To_Processor, 12, 2);
   Process_Operators.Accept_IPC (RAM, CPU, 2, 0, Action, Result, Fault);
   pragma Assert (not Fault.Has_Code);
   pragma
     Assert (Result = Executed and Action = Process_Operators.Halt_Processor);
   pragma Assert ((RAM (CPU.Base + 2) and 16#40#) /= 0);
   Run (Send_To_Processor, 12, 1);
   Process_Operators.Accept_IPC (RAM, CPU, 2, 0, Action, Result, Fault);
   pragma Assert (not Fault.Has_Code);
   pragma
     Assert (Result = Executed and Action = Process_Operators.Refresh_Context);
   pragma Assert ((RAM (CPU.Base + 2) and 16#40#) = 0);

   Run (Surrogate_Send, 0, 4, 16#0014_0018#);
   pragma Assert (Result = Executed and not Suspended);
   pragma Assert (RAM (Port_Base - 12) = 16#51#);
   pragma Assert (RAM (Surrogate_Base) = 0 and RAM (Surrogate_Base - 12) = 0);
   Run (Surrogate_Receive, 0, 16#0014_0018#);
   pragma Assert (Result = Executed and not Suspended);
   pragma Assert (RAM (Surrogate_Base - 28) = 16#51#);

   Put (Port_Base, 2, 2);
   declare
      Before : constant Byte_Array := RAM;
   begin
      Run (Send, 0, 4);
      pragma Assert (Result = Object_Fault and RAM = Before);
      pragma Assert (Fault.Has_Code and Fault.Code = 16#020A#);
   end;
   Put (Port_Base, 0, 2);

   Run (Send, 4, 4);
   pragma
     Assert
       (Result = Object_Fault and Fault.Has_Code and Fault.Code = 16#0206#);
   Run (Send, 12, 4);
   pragma
     Assert
       (Result = Object_Fault and Fault.Has_Code and Fault.Code = 16#8047#);
   Put (Surrogate_Base, 2, 2);
   Run (Surrogate_Send, 0, 4, 16#0014_0018#);
   pragma
     Assert
       (Result = Object_Fault and Fault.Has_Code and Fault.Code = 16#0209#);
   Put (Surrogate_Base, 0, 2);
   Run (Send, 0, 4);
   pragma Assert (Result = Executed and not Suspended);
   Run (Receive);
   pragma Assert (Result = Executed and not Suspended);

   Run (Delay_Process, 4);
   pragma Assert (Result = Executed and Suspended);
   pragma Assert (RAM (Delay_Base - 12) = 16#21#);
   Process_Operators.Dispatch (RAM, CPU, 15, Value, Signal, Result, Fault);
   pragma Assert (Result = Executed and Value = 0);
   Put (Processor_Carrier_Base - 36, AD (4));
   Put (PCO_Base + 4, 0, 2);
   Process_Operators.Dispatch (RAM, CPU, 16, Value, Signal, Result, Fault);
   pragma Assert (Result = Executed and Value = AD (6));
   pragma Assert (RAM (Delay_Base + 6) = 0 and RAM (CPU.Base - 4) = 16#21#);

   Run (Send_Process, 16);
   pragma Assert (Result = Executed and Suspended);
   Process_Operators.Dispatch (RAM, CPU, 17, Value, Signal, Result, Fault);
   pragma Assert (Result = Executed and Value = AD (6));

   Put (Process_Base - 52, AD (3));
   Put (Process_Base + 20, 8, 2);
   Put (Carrier_Base - 12, AD (8));
   Put (Port_Base, 2, 2);
   declare
      Before : constant Byte_Array := RAM;
   begin
      Process_Operators.Deliver_Process_Fault
        (RAM, CPU, 18, 3, Record_Base, Signal, Result);
      pragma Assert (Result = Object_Fault and RAM = Before);
   end;
   Put (Port_Base, 0, 2);
   Reset (Active, 64);
   Active.Clock := 18;
   Active.Service_Time := 3;
   Result := Object_Fault;
   Fault_Handling.After_Instruction
     (RAM,
      Ctx,
      (Process_Base, 96, 52),
      Null_Access_Descriptor,
      3,
      64,
      73,
      22,
      20,
      Active,
      Result,
      (Has_Code => True, Code => 16#0203#, others => <>),
      CPU);
   Record_Base := Carrier_Base + 24;
   pragma
     Assert
       (Result = Executed and Active.Suspended and Active.Service_Time = 0);
   pragma
     Assert
       (Word (RAM, Record_Base) = 3
          and Word (RAM, Record_Base + 2) = 73
          and Word (RAM, Record_Base + 4) = 64
          and Word (RAM, Record_Base + 12) = 8
          and Word (RAM, Record_Base + 16) = 179
          and Word (RAM, Record_Base + 18) = 16#0203#);
   pragma Assert (RAM (Port_Base - 12) = 16#21#);
   pragma Assert (RAM (CPU.Base - 4) = 0 and RAM (Process_Base + 20) = 11);
   pragma
     Assert (RAM (Carrier_Base - 12) = 0 and RAM (Carrier_Base - 16) = 16#81#);

   --  A fault handler removes the carrier and submits it for dispatch.
   Put (Port_Base - 12, 0);
   Put (Port_Base + 4, 16, 2);
   Put (Port_Base + 6, 0, 2);
   Put (Port_Base + 8, 0, 2);
   Put (Port_Base + 16, 22, 2);
   Put (Dispatch_Base - 12, AD (2));
   Put (Dispatch_Base + 4, 0, 2);
   Put (Dispatch_Base + 6, 16, 2);
   Put (Dispatch_Base + 8, 16, 2);
   Put (Carrier_Base + 16, 16#11#, 2);
   Put (Carrier_Base + 18, 18, 2);
   Put (Carrier_Base + 20, 4, 2);
   Put (Carrier_Base + 22, 73, 2);
   Process_Operators.Dispatch (RAM, CPU, 19, Value, Signal, Result, Fault);
   pragma Assert (Result = Executed and Value = AD (6));
   pragma Assert (RAM (Carrier_Base + 16) = 16#10#);
   pragma Assert (RAM (Process_Base + 20) = 16#10#);
   pragma
     Assert
       (RAM (Ctx.Base + 2) = 18
          and RAM (Ctx.Base + 4) = 4
          and RAM (Ctx.Base + 6) = 73);
   pragma
     Assert (RAM (Carrier_Base - 12) = 16#81# and RAM (Carrier_Base - 16) = 0);

   --  An IPC with no response outstanding enters diagnostic dispatch.
   declare
      Before        : constant Byte_Array := RAM;
      Diagnostic_Port : constant := 1_840;
      Diagnostic_Carrier : constant := 1_936;
      Handler_Process : constant := 2_048;
      Handler_Carrier : constant := 2_208;
      Handler_Context : constant := 2_368;
      Handler_Domain  : constant := 2_464;
      Handler_Code    : constant := 2_528;
      Bus : Byte_Array (0 .. 0) := [others => 0];
   begin
      Desc (376, Diagnostic_Port, 22, 12, 7);
      Desc (392, Diagnostic_Carrier, 12, 36, 8);
      Desc (408, Handler_Process, 96, 52, 5);
      Desc (424, Handler_Carrier, 72, 36, 8);
      Desc (440, Handler_Context, 64, 64, 4);
      Desc (456, Handler_Domain, 1, 12, 2);
      Desc (472, Handler_Code, 9, 0, 3);
      RAM (Handler_Code + 8) := 16#3F#;
      Put (Handler_Context + 2, 16, 2);
      Put (Handler_Context + 4, 8, 2);
      Put (Handler_Context + 6, 64, 2);
      Put (Handler_Context - 16, AD (16));
      Put (Handler_Domain - 12, AD (17));
      Put (Handler_Process + 20, 1, 2);
      Put (Handler_Process - 16, AD (15));
      Put (Handler_Carrier + 2, 9, 2);
      Put (Handler_Carrier - 32, AD (13));
      Put (Diagnostic_Port + 6, 16, 2);
      Put (Diagnostic_Port + 8, 16, 2);
      Put (Diagnostic_Port - 12, AD (14));
      Put (CPU.Base - 76, AD (12));
      Put (CPU.Base - 80, AD (11));
      Put (Carrier_Base - 12, AD (7));
      Put (PCO_Base + 4, 0, 2);

      declare
         Ready : constant Byte_Array := RAM;
      begin
         Put (CPU.Base - 4, 0);
         Put (CPU.Base + 2, 16#0202#, 2);
         Put (Process_Base, 16#0301#, 2);
         Put (Dispatch_Base + 4, 22, 2);
         Put (Dispatch_Base + 6, 16, 2);
         Put (Dispatch_Base + 8, 16, 2);
         Put (Dispatch_Base + 16, 0, 2);
         Put (Dispatch_Base - 12, AD (2));
         Reset (Active, 73);
         Active.Suspended := True;
         Context_Execution.Resume (RAM, Bus, CPU, Active, Result);
         pragma Assert (Result = Executed and Active.Context_AD = AD (15));
         pragma Assert (Word (RAM, CPU.Base + 34) = 16#0601#);
         pragma Assert (Word (RAM, Process_Base) = 16#0301#);
         pragma Assert (Dword (RAM, CPU.Base - 36) = AD (2));
         pragma Assert (Dword (RAM, CPU.Base - 40) = AD (7));
         RAM := Ready;
      end;

      Reset (Active, 73);
      Active.Context_AD := AD (6);
      Active.Service_Time := 3;
      Active.Pending_IPC := 2;
      Put (CPU.Base + 2, 16#0204#, 2);
      Context_Execution.Resume (RAM, Bus, CPU, Active, Result);
      pragma Assert (Result = Executed and Active.Context_AD = AD (15));
      pragma Assert (Word (RAM, CPU.Base + 2) = 16#0234#);
      pragma Assert (Dword (RAM, CPU.Base - 20) = AD (12));
      pragma Assert (Dword (RAM, CPU.Base - 24) = AD (11));
      pragma Assert (Dword (RAM, Dispatch_Base - 12) = AD (2, 2**16));
      pragma Assert (Word (RAM, Process_Base + 20) mod 2 = 1);
      Record_Base := CPU.Base + 16;
      pragma
        Assert
          (Word (RAM, Record_Base) = 4
             and Word (RAM, Record_Base + 4) = 73
             and Word (RAM, Record_Base + 8) = 18
             and Word (RAM, Record_Base + 12) = 16#10#
             and Word (RAM, Record_Base + 14) = 16#0204#
             and Word (RAM, Record_Base + 16) = 0
             and Word (RAM, Record_Base + 18) = 16#0602#);
      Context_Execution.Machine_Step
        (RAM, Bus, Handler_Code, 9, (Handler_Context, 64, 64),
         Active, Result, CPU);
      pragma Assert
        (Result = Breakpoint and then Bus (0) = 0
         and then Word (RAM, Record_Base + 18) = 16#0602#);
      RAM := Before;
   end;

   Run (Receive);
   pragma Assert (Result = Executed and Suspended);
   pragma Assert (RAM (Port_Base - 4) = 16#21#);
   pragma Assert ((RAM (Process_Base + 20) and 16#81#) = 16#81#);
end GDP.Process_Operators_Tests;
