--  SPDX-License-Identifier: Apache-2.0

with GDP_Objects;
with GDP_Operators;

package GDP.Fault_Handling
  with SPARK_Mode
is
   subtype Fault_Information is Instruction_Fault;

   procedure Before_Instruction
     (RAM         : in out Byte_Array;
      Ctx, Proc   : GDP_Objects.Segment;
      Name        : GDP_Operators.Operator_Id;
      State       : in out Machine;
      Transferred : out Boolean)
   with
     Pre  => RAM'First = 0 and RAM'Length <= GDP_Objects.Max_RAM,
     Post =>
       Stack_Depth (State) = Stack_Depth (State'Old)
       and then Stack_Limit (State) = Stack_Limit (State'Old);

   procedure After_Instruction
     (RAM                  : in out Byte_Array;
      Ctx, Proc            : GDP_Objects.Segment;
      Name                 : GDP_Operators.Operator_Id;
      Pre_DAI              : Natural;
      Pre_IP, Following_IP : Bit_Address;
      Pre_SP, Post_SP      : Natural;
      State                : in out Machine;
      Result               : in out Step_Result;
      Information          : Fault_Information := (others => <>);
      Processor            : GDP_Objects.Segment := (others => 0))
   with Pre => RAM'First = 0 and RAM'Length <= GDP_Objects.Max_RAM;
end GDP.Fault_Handling;
