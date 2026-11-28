--  SPDX-License-Identifier: Apache-2.0

with GDP_Objects;

package GDP.Memory_Execution
  with SPARK_Mode
is
   procedure Step
     (RAM                                                      :
        in out Byte_Array;
      Code_Base, Code_Length, Context_Fence, Context_AP_Length : Natural;
      State                                                    :
        in out Machine;
      Result                                                   :
        out Step_Result)
   with
     Pre  =>
       RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Code_Length in 1 .. Max_Code_Bytes
       and then Code_Base <= RAM'Length
       and then Code_Length <= RAM'Length - Code_Base
       and then Context_Fence <= RAM'Length
       and then Context_AP_Length <= Context_Fence,
     Post =>
       (if Result /= Executed
        then State = State'Old
        else Position (State) < Bit_Address'Last)
       and then Stack_Limit (State) = Stack_Limit (State'Old)
       and then (if Stack_Depth (State'Old) <= Stack_Limit (State'Old)
                 then Stack_Depth (State) <= Stack_Limit (State));
   procedure Machine_Step
     (RAM, Interconnect                                        :
        in out Byte_Array;
      Ctx, Processor, Current_Process                          :
        GDP_Objects.Segment;
      Code_Base, Code_Length, Context_Fence, Context_AP_Length : Natural;
      State                                                    :
        in out Machine;
      Result                                                   :
        out Step_Result)
   with
     Pre  =>
       RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Code_Length in 1 .. Max_Code_Bytes
       and then Code_Base <= RAM'Length
       and then Code_Length <= RAM'Length - Code_Base
       and then Context_Fence <= RAM'Length
       and then Context_AP_Length <= Context_Fence,
     Post =>
       (if Result /= Executed
        then State = State'Old
        else Position (State) < Bit_Address'Last)
       and then Stack_Limit (State) = Stack_Limit (State'Old)
       and then (if Stack_Depth (State'Old) <= Stack_Limit (State'Old)
                 then Stack_Depth (State) <= Stack_Limit (State));
   procedure Machine_Step
     (RAM, Interconnect                                        :
        in out Byte_Array;
      Ctx, Processor, Current_Process                          :
        GDP_Objects.Segment;
      Code_Base, Code_Length, Context_Fence, Context_AP_Length : Natural;
      State                                                    :
        in out Machine;
      Result                                                   :
        out Step_Result;
      Fault                                                    :
        out Instruction_Fault)
   with
     Pre  =>
       RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Code_Length in 1 .. Max_Code_Bytes
       and then Code_Base <= RAM'Length
       and then Code_Length <= RAM'Length - Code_Base
       and then Context_Fence <= RAM'Length
       and then Context_AP_Length <= Context_Fence,
     Post =>
       (if Result /= Executed
        then State = State'Old
        else Position (State) < Bit_Address'Last)
       and then Stack_Limit (State) = Stack_Limit (State'Old)
       and then (if Stack_Depth (State'Old) <= Stack_Limit (State'Old)
                 then Stack_Depth (State) <= Stack_Limit (State));
end GDP.Memory_Execution;
