--  SPDX-License-Identifier: Apache-2.0

package GDP_Operators
  with SPARK_Mode
is
   subtype Class_Encoding is Natural range 0 .. 63;
   subtype Class_Bit_Length is Natural range 0 .. 6;
   subtype Opcode_Bit_Length is Natural range 0 .. 5;
   subtype Operand_Order is Natural range 0 .. 3;
   type Operand_Lengths is array (Positive range 1 .. 3) of Natural;

   type Class_Info is record
      Encoding             : Class_Encoding;
      Length               : Class_Bit_Length;
      Order                : Operand_Order;
      Operand_Bits         : Operand_Lengths;
      Has_Branch_Reference : Boolean;
   end record;

   type Operator_Id is
     (No_Operator,
      Return_Op,
      Return_And_Fault,
      Branch_Op,
      Breakpoint,
      Branch_True,
      Branch_False,
      Zero_Character,
      One_Character,
      Save_Character,
      Zero_Short_Ordinal,
      One_Short_Ordinal,
      Save_Short_Ordinal,
      Branch_Indirect,
      Null_Access_Descriptor,
      Enter_Environment_1,
      Enter_Environment_2,
      Enter_Environment_3,
      Copy_Process_Globals,
      Set_Context_Mode,
      Receive,
      Delay_Process,
      Send_Process,
      Zero_Ordinal,
      One_Ordinal,
      Save_Ordinal,
      Branch_Intersegment,
      Branch_Intersegment_Without_Trace,
      Read_Process_Clock,
      Read_Processor_Status,
      Zero_Real,
      Save_Real,
      Zero_Temporary_Real,
      Save_Temporary_Real,
      Move_Character,
      Not_Character,
      Increment_Character,
      Decrement_Character,
      Equal_Zero_Character,
      Not_Equal_Zero_Character,
      Convert_Character_To_Short_Ordinal,
      Convert_Character_To_Integer,
      Equal_Zero_Short_Ordinal,
      Not_Equal_Zero_Short_Ordinal,
      Positive_Short_Integer,
      Negative_Short_Integer,
      Conditional_Receive,
      Move_Short_Ordinal,
      Not_Short_Ordinal,
      Significant_Bit_Short_Ordinal,
      Increment_Short_Ordinal,
      Decrement_Short_Ordinal,
      Increment_Short_Integer,
      Decrement_Short_Integer,
      Negate_Short_Integer,
      Copy_Access_Descriptor,
      Amplify_Rights,
      Retrieve_Type_Definition,
      Unlock_Object,
      Indivisibly_Add_Short_Ordinal,
      Adjust_Stack_Pointer,
      Send,
      Set_Process_Mode,
      Convert_Short_Ordinal_To_Integer,
      Convert_Short_Integer_To_Integer,
      Inspect_Access_Descriptor,
      Inspect_Object,
      Call,
      Call_Through_Domain,
      Surrogate_Receive,
      Equal_Zero_Ordinal,
      Not_Equal_Zero_Ordinal,
      Positive_Integer,
      Negative_Integer,
      Convert_Integer_To_Character,
      Equal_Zero_Short_Real,
      Positive_Short_Real,
      Negative_Short_Real,
      Significant_Bit_Ordinal,
      Convert_Integer_To_Short_Ordinal,
      Convert_Integer_To_Short_Integer,
      Restrict_Rights,
      Move_To_Embedded_Data_Value,
      Move_Ordinal,
      Not_Ordinal,
      Increment_Ordinal,
      Decrement_Ordinal,
      Convert_Ordinal_To_Integer,
      Increment_Integer,
      Decrement_Integer,
      Negate_Integer,
      Negate_Short_Real,
      Absolute_Value_Short_Real,
      Branch_Intersegment_And_Link,
      Indivisibly_Add_Ordinal,
      Convert_Ordinal_To_Temporary_Real,
      Convert_Integer_To_Temporary_Real,
      Convert_Short_Real_To_Temporary_Real,
      Equal_Zero_Real,
      Positive_Real,
      Negative_Real,
      Move_Real,
      Negate_Real,
      Absolute_Value_Real,
      Create_Typed_Refinement,
      Convert_Real_To_Temporary_Real,
      Equal_Zero_Temporary_Real,
      Positive_Temporary_Real,
      Negative_Temporary_Real,
      Convert_Temporary_Real_To_Ordinal,
      Convert_Temporary_Real_To_Integer,
      Convert_Temporary_Real_To_Short_Real,
      Convert_Temporary_Real_To_Real,
      Move_Temporary_Real,
      Negate_Temporary_Real,
      Square_Root_Temporary_Real,
      Absolute_Value_Temporary_Real,
      And_Character,
      Inclusive_Or_Character,
      Exclusive_Or_Character,
      Equivalence_Character,
      Add_Character,
      Subtract_Character,
      Equal_Character,
      Not_Equal_Character,
      Less_Than_Character,
      Less_Than_Or_Equal_Character,
      Equal_Short_Ordinal,
      Not_Equal_Short_Ordinal,
      Less_Than_Short_Ordinal,
      Less_Than_Or_Equal_Short_Ordinal,
      Less_Than_Short_Integer,
      Less_Than_Or_Equal_Short_Integer,
      Equal_Access,
      Lock_Object,
      Conditional_Send,
      Send_To_Processor,
      And_Short_Ordinal,
      Inclusive_Or_Short_Ordinal,
      Exclusive_Or_Short_Ordinal,
      Equivalence_Short_Ordinal,
      Extract_Short_Ordinal,
      Insert_Short_Ordinal,
      Add_Short_Ordinal,
      Subtract_Short_Ordinal,
      Multiply_Short_Ordinal,
      Divide_Short_Ordinal,
      Remainder_Short_Ordinal,
      Add_Short_Integer,
      Subtract_Short_Integer,
      Multiply_Short_Integer,
      Divide_Short_Integer,
      Remainder_Short_Integer,
      Indivisibly_Insert_Short_Ordinal,
      Move_To_Interconnect,
      Move_From_Interconnect,
      Create_Object,
      Surrogate_Send,
      Extract_Ordinal,
      Insert_Ordinal,
      Create_Typed_Object,
      Indivisibly_Insert_Ordinal,
      Create_Refinement,
      Move_In_Range_Short_Integer,
      Equal_Ordinal,
      Not_Equal_Ordinal,
      Less_Than_Ordinal,
      Less_Than_Or_Equal_Ordinal,
      Less_Than_Integer,
      Less_Than_Or_Equal_Integer,
      Equal_Short_Real,
      Less_Than_Short_Real,
      Less_Than_Or_Equal_Short_Real,
      Block_Move,
      And_Ordinal,
      Inclusive_Or_Ordinal,
      Exclusive_Or_Ordinal,
      Equivalence_Ordinal,
      Add_Ordinal,
      Subtract_Ordinal,
      Multiply_Ordinal,
      Divide_Ordinal,
      Remainder_Ordinal,
      Index_Ordinal,
      Add_Integer,
      Subtract_Integer,
      Multiply_Integer,
      Divide_Integer,
      Remainder_Integer,
      Add_Short_Real,
      Subtract_Short_Real,
      Multiply_Short_Real,
      Divide_Short_Real,
      Add_Short_Real_To_Temporary_Real,
      Subtract_Short_Real_From_Temporary_Real,
      Multiply_Short_Real_By_Temporary_Real,
      Divide_Short_Real_Into_Temporary_Real,
      Move_In_Range_Integer,
      Equal_Real,
      Less_Than_Real,
      Less_Than_Or_Equal_Real,
      Add_Real,
      Subtract_Real,
      Multiply_Real,
      Divide_Real,
      Add_Real_To_Temporary_Real,
      Subtract_Real_From_Temporary_Real,
      Multiply_Real_By_Temporary_Real,
      Divide_Real_Into_Temporary_Real,
      Add_Temporary_Real_To_Short_Real,
      Subtract_Temporary_Real_From_Short_Real,
      Multiply_Temporary_Real_By_Short_Real,
      Divide_Temporary_Real_Into_Short_Real,
      Add_Temporary_Real_To_Real,
      Subtract_Temporary_Real_From_Real,
      Multiply_Temporary_Real_By_Real,
      Divide_Temporary_Real_Into_Real,
      Equal_Temporary_Real,
      Less_Than_Temporary_Real,
      Less_Than_Or_Equal_Temporary_Real,
      Add_Temporary_Real,
      Subtract_Temporary_Real,
      Multiply_Temporary_Real,
      Divide_Temporary_Real,
      Remainder_Temporary_Real);

   --  Alternate operator names for the same encoding.
   Move_Short_Integer            : constant Operator_Id := Move_Short_Ordinal;
   Zero_Short_Integer            : constant Operator_Id := Zero_Short_Ordinal;
   One_Short_Integer             : constant Operator_Id := One_Short_Ordinal;
   Save_Short_Integer            : constant Operator_Id := Save_Short_Ordinal;
   Equal_Short_Integer           : constant Operator_Id := Equal_Short_Ordinal;
   Not_Equal_Short_Integer       : constant Operator_Id :=
     Not_Equal_Short_Ordinal;
   Equal_Zero_Short_Integer      : constant Operator_Id :=
     Equal_Zero_Short_Ordinal;
   Not_Equal_Zero_Short_Integer  : constant Operator_Id :=
     Not_Equal_Zero_Short_Ordinal;
   Move_From_Embedded_Data_Value : constant Operator_Id :=
     Inspect_Access_Descriptor;
   Move_Integer                  : constant Operator_Id := Move_Ordinal;
   Convert_Integer_To_Ordinal    : constant Operator_Id :=
     Convert_Ordinal_To_Integer;
   Move_Short_Real               : constant Operator_Id := Move_Ordinal;
   Zero_Integer                  : constant Operator_Id := Zero_Ordinal;
   One_Integer                   : constant Operator_Id := One_Ordinal;
   Save_Integer                  : constant Operator_Id := Save_Ordinal;
   Zero_Short_Real               : constant Operator_Id := Zero_Ordinal;
   Save_Short_Real               : constant Operator_Id := Save_Ordinal;
   Equal_Integer                 : constant Operator_Id := Equal_Ordinal;
   Not_Equal_Integer             : constant Operator_Id := Not_Equal_Ordinal;
   Equal_Zero_Integer            : constant Operator_Id := Equal_Zero_Ordinal;
   Not_Equal_Zero_Integer        : constant Operator_Id :=
     Not_Equal_Zero_Ordinal;

   type Opcode_Info is record
      Operator       : Operator_Id;
      Length         : Opcode_Bit_Length;
      Need_More_Bits : Boolean;
   end record;

   --  Bit zero is the first bit in the stream. Only Available bits are valid.
   --  A class length of zero indicates an incomplete class.
   function Decode_Class (Bits, Available : Natural) return Class_Info
   with
     Post =>
       Decode_Class'Result.Length in 0 | 4 | 6
       and then (for all I in 1 .. Decode_Class'Result.Order =>
                   Decode_Class'Result.Operand_Bits (I)
                   in 8 | 16 | 32 | 64 | 80);

   --  Length zero is valid when the class has no opcode field.
   --  No_Operator indicates an incomplete or reserved encoding.
   function Decode_Opcode
     (Class : Class_Encoding; Bits, Available : Natural) return Opcode_Info;

   function Mnemonic (Operator : Operator_Id) return String;
end GDP_Operators;
