--  SPDX-License-Identifier: Apache-2.0

with GDP_Operators;

package GDP.Wide_Stack
  with SPARK_Mode
is
   function Supports (Operator : GDP_Operators.Operator_Id) return Boolean;

   procedure Execute
     (Operator : GDP_Operators.Operator_Id;
      Reversed : Boolean;
      State    : in out Machine;
      Result   : out Step_Result)
   with
     Post =>
       Position (State) = Position (State'Old)
       and then Stack_Limit (State) = Stack_Limit (State'Old)
       and then (if Stack_Depth (State'Old) <= Stack_Limit (State'Old)
                 then Stack_Depth (State) <= Stack_Limit (State))
       and then (if Result /= Executed then State = State'Old);
   procedure Execute
     (Operator : GDP_Operators.Operator_Id;
      Reversed : Boolean;
      State    : in out Machine;
      Result   : out Step_Result;
      Fault    : out Instruction_Fault)
   with
     Post =>
       Position (State) = Position (State'Old)
       and then Stack_Limit (State) = Stack_Limit (State'Old)
       and then (if Stack_Depth (State'Old) <= Stack_Limit (State'Old)
                 then Stack_Depth (State) <= Stack_Limit (State))
       and then (if Result /= Executed then State = State'Old);
end GDP.Wide_Stack;
