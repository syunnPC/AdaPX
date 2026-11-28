--  SPDX-License-Identifier: Apache-2.0

with GDP_Objects;
with GDP_Operators;
with Interfaces;

package GDP.Storage_Operators
  with SPARK_Mode
is
   use GDP_Operators;

   function Handles (Op : Operator_Id) return Boolean
   is (Op
       in Move_To_Interconnect
        | Move_From_Interconnect
        | Indivisibly_Insert_Short_Ordinal
        | Indivisibly_Insert_Ordinal
        | Indivisibly_Add_Short_Ordinal
        | Indivisibly_Add_Ordinal
        | Create_Object
        | Create_Typed_Object
        | Create_Refinement
        | Create_Typed_Refinement
        | Null_Access_Descriptor
        | Copy_Access_Descriptor
        | Retrieve_Type_Definition
        | Amplify_Rights
        | Inspect_Object
        | Move_To_Embedded_Data_Value
        | Lock_Object
        | Unlock_Object
        | Block_Move);

   procedure Reclaim_Stack
     (RAM                          : in out Byte_Array;
      Ctx, Caller, Current_Process : GDP_Objects.Segment;
      Success                      : out Boolean)
   with Pre => RAM'First = 0 and then RAM'Length <= GDP_Objects.Max_RAM;

   procedure Execute
     (RAM, Interconnect               : in out Byte_Array;
      Ctx, Processor, Current_Process : GDP_Objects.Segment;
      Name                            : GDP_Operators.Operator_Id;
      A, B, C                         : Interfaces.Unsigned_64;
      Value                           : out Interfaces.Unsigned_64;
      Result                          : out Step_Result)
   with
     Pre =>
       RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Interconnect'First = 0
       and then Interconnect'Length <= GDP_Objects.Max_RAM
       and then Ctx.Base <= RAM'Length
       and then Ctx.AP_Length <= Ctx.Base;
   procedure Execute
     (RAM, Interconnect               : in out Byte_Array;
      Ctx, Processor, Current_Process : GDP_Objects.Segment;
      Name                            : GDP_Operators.Operator_Id;
      A, B, C                         : Interfaces.Unsigned_64;
      Value                           : out Interfaces.Unsigned_64;
      Result                          : out Step_Result;
      Fault                           : out Instruction_Fault)
   with
     Pre =>
       RAM'First = 0
       and then RAM'Length <= GDP_Objects.Max_RAM
       and then Interconnect'First = 0
       and then Interconnect'Length <= GDP_Objects.Max_RAM
       and then Ctx.Base <= RAM'Length
       and then Ctx.AP_Length <= Ctx.Base;
end GDP.Storage_Operators;
