--  SPDX-License-Identifier: Apache-2.0

with GDP_Objects;
with GDP_Operators;
with Interfaces;

package GDP.Process_Operators
  with SPARK_Mode
is
   No_Signal : constant := 65_536;

   function Handles (Name : GDP_Operators.Operator_Id) return Boolean
   is (Name
       in GDP_Operators.Delay_Process
        | GDP_Operators.Send_Process
        | GDP_Operators.Receive
        | GDP_Operators.Send
        | GDP_Operators.Surrogate_Send
        | GDP_Operators.Surrogate_Receive
        | GDP_Operators.Conditional_Send
        | GDP_Operators.Conditional_Receive
        | GDP_Operators.Set_Process_Mode
        | GDP_Operators.Read_Process_Clock
        | GDP_Operators.Send_To_Processor
        | GDP_Operators.Read_Processor_Status);

   procedure Execute
     (RAM            : in out Byte_Array;
      Processor, Ctx : GDP_Objects.Segment;
      Name           : GDP_Operators.Operator_Id;
      A, B, C        : Interfaces.Unsigned_32;
      Clock          : Interfaces.Unsigned_16;
      Service_Time   : Interfaces.Unsigned_32;
      Value          : out Interfaces.Unsigned_32;
      Suspended      : out Boolean;
      Signal         : out Natural;
      Result         : out Step_Result)
   with
     Pre  => RAM'First = 0 and then RAM'Length <= GDP_Objects.Max_RAM,
     Post => Signal <= No_Signal;

   procedure Execute
     (RAM            : in out Byte_Array;
      Processor, Ctx : GDP_Objects.Segment;
      Name           : GDP_Operators.Operator_Id;
      A, B, C        : Interfaces.Unsigned_32;
      Clock          : Interfaces.Unsigned_16;
      Service_Time   : Interfaces.Unsigned_32;
      Value          : out Interfaces.Unsigned_32;
      Suspended      : out Boolean;
      Signal         : out Natural;
      Result         : out Step_Result;
      Fault          : out Instruction_Fault)
   with
     Pre  => RAM'First = 0 and then RAM'Length <= GDP_Objects.Max_RAM,
     Post => Signal <= No_Signal;

   procedure Execute_IP_Port
     (RAM                   : in out Byte_Array;
      Processor             : GDP_Objects.Segment;
      Name                  : GDP_Operators.Operator_Id;
      Port, Message, Carrier, Destination : Interfaces.Unsigned_32;
      Clock                 : Interfaces.Unsigned_16;
      Cancel                : Boolean;
      Received_AD              : out Interfaces.Unsigned_32;
      Incomplete            : out Boolean;
      Signal                : out Natural;
      Result                : out Step_Result;
      Fault                 : out Instruction_Fault)
   with
     Pre =>
       RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Name
                in GDP_Operators.Send | GDP_Operators.Receive
                 | GDP_Operators.Conditional_Send
                 | GDP_Operators.Conditional_Receive
                 | GDP_Operators.Surrogate_Send
                 | GDP_Operators.Surrogate_Receive,
     Post => Signal <= No_Signal;

   type IPC_Action is
     (Keep_Running, Refresh_Context, Enter_Dispatch, Halt_Processor);

   procedure Accept_IPC
     (RAM          : in out Byte_Array;
      Processor    : GDP_Objects.Segment;
      Destination  : Natural;
      Service_Time : Interfaces.Unsigned_32;
      Action       : out IPC_Action;
      Result       : out Step_Result;
      Fault        : out Instruction_Fault)
   with Pre => RAM'First = 0 and then RAM'Length <= GDP_Objects.Max_RAM;

   procedure Deliver_Process_Fault
     (RAM          : in out Byte_Array;
      Processor    : GDP_Objects.Segment;
      Clock        : Interfaces.Unsigned_16;
      Service_Time : Interfaces.Unsigned_32;
      Record_Base  : out Natural;
      Signal       : out Natural;
      Result       : out Step_Result)
   with
     Pre  => RAM'First = 0 and then RAM'Length <= GDP_Objects.Max_RAM,
     Post =>
       Signal <= No_Signal
       and then (if Result = Executed
                 then
                   Record_Base <= GDP_Objects.Max_RAM
                   and then Record_Base + 48 <= RAM'Length
                 else RAM = RAM'Old);

   procedure Dispatch
     (RAM        : in out Byte_Array;
      Processor  : GDP_Objects.Segment;
      Clock      : Interfaces.Unsigned_16;
      Context_AD : out Interfaces.Unsigned_32;
      Signal     : out Natural;
      Result     : out Step_Result;
      Fault      : out Instruction_Fault)
   with
     Pre  => RAM'First = 0 and then RAM'Length <= GDP_Objects.Max_RAM,
     Post => Signal <= No_Signal;

   procedure Deliver_Processor_Fault
     (RAM                 : in out Byte_Array;
      Processor           : GDP_Objects.Segment;
      Carrier_AD, Port_AD : Interfaces.Unsigned_32;
      Clock               : Interfaces.Unsigned_16;
      Service_Time        : Interfaces.Unsigned_32;
      Signal              : out Natural;
      Result              : out Step_Result)
   with
     Pre  => RAM'First = 0 and then RAM'Length <= GDP_Objects.Max_RAM,
     Post => Signal <= No_Signal;
end GDP.Process_Operators;
