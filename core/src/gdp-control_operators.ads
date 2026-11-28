--  SPDX-License-Identifier: Apache-2.0

with GDP_Objects;
with GDP_Operators;
with Interfaces;

package GDP.Control_Operators
  with SPARK_Mode
is
   use GDP_Operators;

   function Handles (Name : Operator_Id) return Boolean
   is (Name
       in Return_Op
        | Return_And_Fault
        | Enter_Environment_1
        | Enter_Environment_2
        | Enter_Environment_3
        | Copy_Process_Globals
        | Set_Context_Mode
        | Adjust_Stack_Pointer
        | Call
        | Call_Through_Domain
        | Branch_Intersegment
        | Branch_Intersegment_Without_Trace
        | Branch_Intersegment_And_Link
        | Equal_Access
        | Inspect_Access_Descriptor
        | Restrict_Rights);

   procedure Execute
     (RAM               : in out Byte_Array;
      Ctx, Proc         : GDP_Objects.Segment;
      Name              : Operator_Id;
      A, B              : Interfaces.Unsigned_32;
      Bottom            : Natural;
      Stack_Destination : Boolean;
      State             : in out Machine;
      Value             : out Interfaces.Unsigned_32;
      Result            : out Step_Result;
      Code              : out Natural)
   with
     Pre  => RAM'First = 0 and RAM'Length <= GDP_Objects.Max_RAM,
     Post =>
       Code <= 65_536
       and then Stack_Limit (State) = Stack_Limit (State'Old)
       and then (if Result = Executed
                 then
                   (if Position (State'Old) < Bit_Address'Last
                    then Position (State) < Bit_Address'Last)
                   and then (if Name = Adjust_Stack_Pointer
                             then
                               Stack_Depth (State) <= Stack_Limit (State)
                               and then (if Stack_Destination
                                         then
                                           Stack_Depth (State)
                                           < Stack_Limit (State))
                             else
                               Stack_Depth (State) = Stack_Depth (State'Old)));

   procedure Execute
     (RAM               : in out Byte_Array;
      Ctx, Proc         : GDP_Objects.Segment;
      Name              : Operator_Id;
      A, B              : Interfaces.Unsigned_32;
      Bottom            : Natural;
      Stack_Destination : Boolean;
      State             : in out Machine;
      Value             : out Interfaces.Unsigned_32;
      Result            : out Step_Result)
   with
     Pre  => RAM'First = 0 and RAM'Length <= GDP_Objects.Max_RAM,
     Post =>
       Stack_Limit (State) = Stack_Limit (State'Old)
       and then (if Result = Executed
                 then
                   (if Position (State'Old) < Bit_Address'Last
                    then Position (State) < Bit_Address'Last)
                   and then (if Name = Adjust_Stack_Pointer
                             then
                               Stack_Depth (State) <= Stack_Limit (State)
                               and then (if Stack_Destination
                                         then
                                           Stack_Depth (State)
                                           < Stack_Limit (State))
                             else
                               Stack_Depth (State) = Stack_Depth (State'Old)));
end GDP.Control_Operators;
