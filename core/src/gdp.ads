--  SPDX-License-Identifier: Apache-2.0

with Interfaces;

package GDP
  with SPARK_Mode
is
   type Byte is mod 2**8 with Size => 8;
   type Byte_Array is array (Natural range <>) of Byte
   with Component_Size => 8;

   Max_Code_Bytes : constant := 8_192;
   subtype Bit_Address is Natural range 0 .. Max_Code_Bytes * 8;

   Raw_Stack_Limit : constant := 256;
   type Machine is private;
   type Step_Result is
     (Executed,
      Breakpoint,
      Truncated_Instruction,
      Unsupported_Instruction,
      Branch_Out_Of_Range,
      Stack_Underflow,
      Stack_Overflow,
      Ordinal_Overflow,
      Instruction_Pointer_Overflow,
      Integer_Overflow,
      Division_By_Zero,
      Character_Overflow,
      Floating_Point_Domain_Error,
      Object_Fault,
      Integer_Underflow,
      Floating_Point_Overflow,
      Floating_Point_Underflow,
      Floating_Point_Inexact,
      Processor_Idle);

   subtype Fault_Item is Byte_Array (0 .. 9);

   type Instruction_Fault is record
      Has_Code                      : Boolean := False;
      Code                          : Natural range 0 .. 65_535 := 0;
      Allocation                    : Boolean := False;
      Allocation_SRO                : Interfaces.Unsigned_32 := 0;
      Allocation_Destination        : Natural range 0 .. 65_535 := 0;
      IPC_Destination               : Natural range 0 .. 65_536 := 65_536;
      Processor_Status              : Natural range 0 .. 65_535 := 0;
      Fault_Carrier, Fault_Port     : Interfaces.Unsigned_32 := 0;
      Memory_Destination            : Boolean := False;
      Access_Selector, Displacement : Natural range 0 .. 65_535 := 0;
      First, Second                 : Fault_Item := [others => 0];
      Consumed_Words                : Natural range 0 .. 256 := 0;
      Inexact                       : Boolean := False;
   end record;

   function Active_Context (State : Machine) return Interfaces.Unsigned_32;
   function Active_Program (State : Machine) return Interfaces.Unsigned_32;

   function Stack_Depth (State : Machine) return Natural
   with Ghost;
   function Stack_Limit (State : Machine) return Natural
   with Ghost;
   function Position (State : Machine) return Bit_Address;

   procedure Reset (State : out Machine; IP : Bit_Address)
   with
     Post =>
       Position (State) = IP
       and then Stack_Depth (State) = 0
       and then Stack_Limit (State) = Raw_Stack_Limit;

   procedure Step
     (Code : Byte_Array; State : in out Machine; Result : out Step_Result)
   with
     Pre  => Code'Length <= Max_Code_Bytes,
     Post =>
       Stack_Limit (State) = Stack_Limit (State'Old)
       and then (if Stack_Depth (State'Old) <= Stack_Limit (State'Old)
                 then Stack_Depth (State) <= Stack_Limit (State))
       and then (if Result = Executed
                 then Position (State) < Bit_Address'Last
                 else State = State'Old);

   procedure Step
     (Code   : Byte_Array;
      State  : in out Machine;
      Result : out Step_Result;
      Fault  : out Instruction_Fault)
   with
     Pre  => Code'Length <= Max_Code_Bytes,
     Post =>
       Stack_Limit (State) = Stack_Limit (State'Old)
       and then (if Stack_Depth (State'Old) <= Stack_Limit (State'Old)
                 then Stack_Depth (State) <= Stack_Limit (State))
       and then (if Result = Executed
                 then Position (State) < Bit_Address'Last
                 else State = State'Old);

private
   Stack_Capacity : constant := 65_536 / 2;
   type Stack_Word is mod 2**16;
   type Stack_Array is
     array (Positive range 1 .. Stack_Capacity) of Stack_Word;

   type Machine is record
      Context_Mode              : Stack_Word := 0;
      Inexact_Fault_Enabled     : Boolean := False;
      Context_AD, Program_AD    : Interfaces.Unsigned_32 := 0;
      Clock                     : Interfaces.Unsigned_16 := 0;
      Service_Time              : Interfaces.Unsigned_32 := 0;
      Suspended                 : Boolean := False;
      External_RMW_Busy         : Boolean := False;
      Signal, Pending_IPC       : Natural range 0 .. 65_536 := 65_536;
      Context_Switch            : Boolean := False;
      Trace_Handler             : Boolean := False;
      Skip_Pre_Trace            : Boolean := False;
      Stack_Context, Stack_Base : Natural := 0;
      IP                        : Bit_Address := 0;
      Limit                     : Natural range 0 .. Stack_Capacity :=
        Raw_Stack_Limit;
      Depth                     : Natural range 0 .. Stack_Capacity := 0;
      Stack                     : Stack_Array := [others => 0];
   end record;

   function Stack_Depth (State : Machine) return Natural
   is (State.Depth);
   function Stack_Limit (State : Machine) return Natural
   is (State.Limit);
   function Position (State : Machine) return Bit_Address
   is (State.IP);
end GDP;
