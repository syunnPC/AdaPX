--  SPDX-License-Identifier: Apache-2.0

with GDP_Objects;
with Interfaces;

package GDP.Context_Execution
  with SPARK_Mode
is
   --  The diagnostic host pauses the context after each retired instruction.
   procedure Step
     (RAM                    : in out Byte_Array;
      Code_Base, Code_Length : Natural;
      Ctx                    : GDP_Objects.Segment;
      State                  : in out Machine;
      Result                 : out Step_Result;
      Processor              : GDP_Objects.Segment := (others => 0))
   with
     Pre =>
       RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Code_Length in 9 .. Max_Code_Bytes
       and then Code_Base <= RAM'Length - Code_Length
       and then Ctx.Length >= 16
       and then Ctx.Base <= RAM'Length - Ctx.Length
       and then Ctx.AP_Length <= Ctx.Base
       and then Processor.Base <= RAM'Length
       and then Processor.Length <= RAM'Length - Processor.Base
       and then Processor.AP_Length <= Processor.Base;

   procedure Machine_Step
     (RAM, Interconnect      : in out Byte_Array;
      Code_Base, Code_Length : Natural;
      Ctx                    : GDP_Objects.Segment;
      State                  : in out Machine;
      Result                 : out Step_Result;
      Processor              : GDP_Objects.Segment := (others => 0))
   with
     Pre =>
       Interconnect'First = 0
       and then Interconnect'Length <= GDP_Objects.Max_RAM
       and then RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Code_Length in 9 .. Max_Code_Bytes
       and then Code_Base <= RAM'Length - Code_Length
       and then Ctx.Length >= 16
       and then Ctx.Base <= RAM'Length - Ctx.Length
       and then Ctx.AP_Length <= Ctx.Base
       and then Processor.Base <= RAM'Length
       and then Processor.Length <= RAM'Length - Processor.Base
       and then Processor.AP_Length <= Processor.Base;

   procedure Set_External_RMW (State : in out Machine; Busy : Boolean);

   function Port_Clock (State : Machine) return Interfaces.Unsigned_16;

   procedure Exchange_External_IPC
     (Interconnect    : in out Byte_Array;
      State           : in out Machine;
      External_ID     : Positive;
      Incoming        : Natural;
      Outgoing        : out Natural;
      Incoming_Posted : out Boolean)
   with
     Pre =>
       Interconnect'First = 0
       and then External_ID <= 255
       and then Incoming <= 65_536,
     Post => Outgoing <= 65_536;

   procedure Resume
     (RAM, Interconnect : in out Byte_Array;
      Processor         : GDP_Objects.Segment;
      State             : in out Machine;
      Result            : out Step_Result)
   with
     Pre =>
       Interconnect'First = 0
       and then Interconnect'Length <= GDP_Objects.Max_RAM
       and then RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Processor.Base <= RAM'Length
       and then Processor.Length <= RAM'Length - Processor.Base
       and then Processor.AP_Length <= Processor.Base;

   procedure Start_Processor
     (RAM, Interconnect                             : in out Byte_Array;
      Processor_ID                                  : Positive;
      Entry_AD, Context_AD                          : Interfaces.Unsigned_32;
      IP                                            : Bit_Address;
      Override_Entry, Override_Context, Override_IP : Boolean;
      State                                         : in out Machine;
      Result                                        : out Step_Result)
   with
     Pre =>
       Interconnect'First = 0
       and then Interconnect'Length in 4 .. GDP_Objects.Max_RAM
       and then RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Processor_ID <= 255;
end GDP.Context_Execution;
