--  SPDX-License-Identifier: Apache-2.0

package body GDP_Operators
  with SPARK_Mode
is
   type Class_Row is record
      Info        : Class_Info;
      First, Last : Operator_Id;
   end record;

   Unknown_Class : constant Class_Row :=
     ((0, 0, 0, [0, 0, 0], False), No_Operator, No_Operator);

   Classes : constant array (Class_Encoding) of Class_Row :=
     [2#000110# =>
        ((2#000110#, 6, 0, [0, 0, 0], False), Return_Op, Return_And_Fault),
      2#100110# => ((2#100110#, 6, 0, [0, 0, 0], True), Branch_Op, Branch_Op),
      2#111111# =>
        ((2#111111#, 6, 0, [0, 0, 0], False), Breakpoint, Breakpoint),
      2#1000#   =>
        ((2#1000#, 4, 1, [8, 0, 0], True), Branch_True, Branch_False),
      2#010110# =>
        ((2#010110#, 6, 1, [8, 0, 0], False), Zero_Character, Save_Character),
      2#0000#   =>
        ((2#0000#, 4, 1, [16, 0, 0], False), Zero_Short_Ordinal, Send_Process),
      2#110110# =>
        ((2#110110#, 6, 1, [32, 0, 0], False),
         Zero_Ordinal,
         Read_Processor_Status),
      2#001110# =>
        ((2#001110#, 6, 1, [64, 0, 0], False), Zero_Real, Save_Real),
      2#101110# =>
        ((2#101110#, 6, 1, [80, 0, 0], False),
         Zero_Temporary_Real,
         Save_Temporary_Real),
      2#011110# =>
        ((2#011110#, 6, 2, [8, 8, 0], False),
         Move_Character,
         Not_Equal_Zero_Character),
      2#111110# =>
        ((2#111110#, 6, 2, [8, 16, 0], False),
         Convert_Character_To_Short_Ordinal,
         Convert_Character_To_Short_Ordinal),
      2#000001# =>
        ((2#000001#, 6, 2, [8, 32, 0], False),
         Convert_Character_To_Integer,
         Convert_Character_To_Integer),
      2#100001# =>
        ((2#100001#, 6, 2, [16, 8, 0], False),
         Equal_Zero_Short_Ordinal,
         Conditional_Receive),
      2#0100#   =>
        ((2#0100#, 4, 2, [16, 16, 0], False),
         Move_Short_Ordinal,
         Set_Process_Mode),
      2#010001# =>
        ((2#010001#, 6, 2, [16, 32, 0], False),
         Convert_Short_Ordinal_To_Integer,
         Surrogate_Receive),
      2#001001# =>
        ((2#001001#, 6, 2, [32, 8, 0], False),
         Equal_Zero_Ordinal,
         Negative_Short_Real),
      2#101001# =>
        ((2#101001#, 6, 2, [32, 16, 0], False),
         Significant_Bit_Ordinal,
         Move_To_Embedded_Data_Value),
      2#1100#   =>
        ((2#1100#, 4, 2, [32, 32, 0], False),
         Move_Ordinal,
         Indivisibly_Add_Ordinal),
      2#011001# =>
        ((2#011001#, 6, 2, [32, 80, 0], False),
         Convert_Ordinal_To_Temporary_Real,
         Convert_Short_Real_To_Temporary_Real),
      2#111001# =>
        ((2#111001#, 6, 2, [64, 8, 0], False), Equal_Zero_Real, Negative_Real),
      2#000101# =>
        ((2#000101#, 6, 2, [64, 64, 0], False),
         Move_Real,
         Create_Typed_Refinement),
      2#100101# =>
        ((2#100101#, 6, 2, [64, 80, 0], False),
         Convert_Real_To_Temporary_Real,
         Convert_Real_To_Temporary_Real),
      2#010101# =>
        ((2#010101#, 6, 2, [80, 8, 0], False),
         Equal_Zero_Temporary_Real,
         Negative_Temporary_Real),
      2#110101# =>
        ((2#110101#, 6, 2, [80, 32, 0], False),
         Convert_Temporary_Real_To_Ordinal,
         Convert_Temporary_Real_To_Short_Real),
      2#001101# =>
        ((2#001101#, 6, 2, [80, 64, 0], False),
         Convert_Temporary_Real_To_Real,
         Convert_Temporary_Real_To_Real),
      2#101101# =>
        ((2#101101#, 6, 2, [80, 80, 0], False),
         Move_Temporary_Real,
         Absolute_Value_Temporary_Real),
      2#011101# =>
        ((2#011101#, 6, 3, [8, 8, 8], False),
         And_Character,
         Less_Than_Or_Equal_Character),
      2#111101# =>
        ((2#111101#, 6, 3, [16, 16, 8], False),
         Equal_Short_Ordinal,
         Send_To_Processor),
      2#0010#   =>
        ((2#0010#, 4, 3, [16, 16, 16], False),
         And_Short_Ordinal,
         Move_From_Interconnect),
      2#000011# =>
        ((2#000011#, 6, 3, [16, 16, 32], False),
         Create_Object,
         Surrogate_Send),
      2#100011# =>
        ((2#100011#, 6, 3, [16, 32, 32], False),
         Extract_Ordinal,
         Indivisibly_Insert_Ordinal),
      2#010011# =>
        ((2#010011#, 6, 3, [16, 32, 64], False),
         Create_Refinement,
         Create_Refinement),
      2#110011# =>
        ((2#110011#, 6, 3, [32, 16, 16], False),
         Move_In_Range_Short_Integer,
         Move_In_Range_Short_Integer),
      2#001011# =>
        ((2#001011#, 6, 3, [32, 32, 8], False),
         Equal_Ordinal,
         Less_Than_Or_Equal_Short_Real),
      2#110001# =>
        ((2#110001#, 6, 3, [32, 32, 16], False), Block_Move, Block_Move),
      2#1010#   =>
        ((2#1010#, 4, 3, [32, 32, 32], False), And_Ordinal, Remainder_Integer),
      2#101011# =>
        ((2#101011#, 6, 3, [32, 32, 80], False),
         Add_Short_Real,
         Divide_Short_Real),
      2#011011# =>
        ((2#011011#, 6, 3, [32, 80, 80], False),
         Add_Short_Real_To_Temporary_Real,
         Divide_Short_Real_Into_Temporary_Real),
      2#111011# =>
        ((2#111011#, 6, 3, [64, 32, 32], False),
         Move_In_Range_Integer,
         Move_In_Range_Integer),
      2#000111# =>
        ((2#000111#, 6, 3, [64, 64, 8], False),
         Equal_Real,
         Less_Than_Or_Equal_Real),
      2#100111# =>
        ((2#100111#, 6, 3, [64, 64, 80], False), Add_Real, Divide_Real),
      2#010111# =>
        ((2#010111#, 6, 3, [64, 80, 80], False),
         Add_Real_To_Temporary_Real,
         Divide_Real_Into_Temporary_Real),
      2#110111# =>
        ((2#110111#, 6, 3, [80, 32, 80], False),
         Add_Temporary_Real_To_Short_Real,
         Divide_Temporary_Real_Into_Short_Real),
      2#001111# =>
        ((2#001111#, 6, 3, [80, 64, 80], False),
         Add_Temporary_Real_To_Real,
         Divide_Temporary_Real_Into_Real),
      2#101111# =>
        ((2#101111#, 6, 3, [80, 80, 8], False),
         Equal_Temporary_Real,
         Less_Than_Or_Equal_Temporary_Real),
      2#011111# =>
        ((2#011111#, 6, 3, [80, 80, 80], False),
         Add_Temporary_Real,
         Remainder_Temporary_Real),
      others    => Unknown_Class];

   type Opcode_Row is record
      Bits   : Natural range 0 .. 31;
      Length : Opcode_Bit_Length;
   end record;

   Opcodes : constant array (Operator_Id) of Opcode_Row :=
     [No_Operator                             => (0, 0),
      Return_Op                               => (2#0#, 1),
      Return_And_Fault                        => (2#1#, 1),
      Branch_Op                               => (0, 0),
      Breakpoint                              => (0, 0),
      Branch_True                             => (2#0#, 1),
      Branch_False                            => (2#1#, 1),
      Zero_Character                          => (2#0#, 1),
      One_Character                           => (2#01#, 2),
      Save_Character                          => (2#11#, 2),
      Zero_Short_Ordinal                      => (2#000#, 3),
      One_Short_Ordinal                       => (2#0100#, 4),
      Save_Short_Ordinal                      => (2#1100#, 4),
      Branch_Indirect                         => (2#0010#, 4),
      Null_Access_Descriptor                  => (2#1010#, 4),
      Enter_Environment_1                     => (2#0110#, 4),
      Enter_Environment_2                     => (2#1110#, 4),
      Enter_Environment_3                     => (2#0001#, 4),
      Copy_Process_Globals                    => (2#1001#, 4),
      Set_Context_Mode                        => (2#0101#, 4),
      Receive                                 => (2#1011#, 4),
      Delay_Process                           => (2#0111#, 4),
      Send_Process                            => (2#1111#, 4),
      Zero_Ordinal                            => (2#00#, 2),
      One_Ordinal                             => (2#010#, 3),
      Save_Ordinal                            => (2#110#, 3),
      Branch_Intersegment                     => (2#001#, 3),
      Branch_Intersegment_Without_Trace       => (2#101#, 3),
      Read_Process_Clock                      => (2#011#, 3),
      Read_Processor_Status                   => (2#111#, 3),
      Zero_Real                               => (2#0#, 1),
      Save_Real                               => (2#1#, 1),
      Zero_Temporary_Real                     => (2#0#, 1),
      Save_Temporary_Real                     => (2#1#, 1),
      Move_Character                          => (2#00#, 2),
      Not_Character                           => (2#10#, 2),
      Increment_Character                     => (2#001#, 3),
      Decrement_Character                     => (2#101#, 3),
      Equal_Zero_Character                    => (2#011#, 3),
      Not_Equal_Zero_Character                => (2#111#, 3),
      Convert_Character_To_Short_Ordinal      => (0, 0),
      Convert_Character_To_Integer            => (0, 0),
      Equal_Zero_Short_Ordinal                => (2#00#, 2),
      Not_Equal_Zero_Short_Ordinal            => (2#10#, 2),
      Positive_Short_Integer                  => (2#01#, 2),
      Negative_Short_Integer                  => (2#011#, 3),
      Conditional_Receive                     => (2#111#, 3),
      Move_Short_Ordinal                      => (2#0000#, 4),
      Not_Short_Ordinal                       => (2#1000#, 4),
      Significant_Bit_Short_Ordinal           => (2#0100#, 4),
      Increment_Short_Ordinal                 => (2#1100#, 4),
      Decrement_Short_Ordinal                 => (2#0010#, 4),
      Increment_Short_Integer                 => (2#1010#, 4),
      Decrement_Short_Integer                 => (2#0110#, 4),
      Negate_Short_Integer                    => (2#1110#, 4),
      Copy_Access_Descriptor                  => (2#0001#, 4),
      Amplify_Rights                          => (2#1001#, 4),
      Retrieve_Type_Definition                => (2#0101#, 4),
      Unlock_Object                           => (2#1101#, 4),
      Indivisibly_Add_Short_Ordinal           => (2#0011#, 4),
      Adjust_Stack_Pointer                    => (2#01011#, 5),
      Send                                    => (2#01111#, 5),
      Set_Process_Mode                        => (2#11111#, 5),
      Convert_Short_Ordinal_To_Integer        => (2#00#, 2),
      Convert_Short_Integer_To_Integer        => (2#010#, 3),
      Inspect_Access_Descriptor               => (2#110#, 3),
      Inspect_Object                          => (2#001#, 3),
      Call                                    => (2#101#, 3),
      Call_Through_Domain                     => (2#011#, 3),
      Surrogate_Receive                       => (2#111#, 3),
      Equal_Zero_Ordinal                      => (2#000#, 3),
      Not_Equal_Zero_Ordinal                  => (2#100#, 3),
      Positive_Integer                        => (2#010#, 3),
      Negative_Integer                        => (2#110#, 3),
      Convert_Integer_To_Character            => (2#001#, 3),
      Equal_Zero_Short_Real                   => (2#101#, 3),
      Positive_Short_Real                     => (2#011#, 3),
      Negative_Short_Real                     => (2#111#, 3),
      Significant_Bit_Ordinal                 => (2#00#, 2),
      Convert_Integer_To_Short_Ordinal        => (2#10#, 2),
      Convert_Integer_To_Short_Integer        => (2#01#, 2),
      Restrict_Rights                         => (2#011#, 3),
      Move_To_Embedded_Data_Value             => (2#111#, 3),
      Move_Ordinal                            => (2#000#, 3),
      Not_Ordinal                             => (2#100#, 3),
      Increment_Ordinal                       => (2#010#, 3),
      Decrement_Ordinal                       => (2#0110#, 4),
      Convert_Ordinal_To_Integer              => (2#1110#, 4),
      Increment_Integer                       => (2#0001#, 4),
      Decrement_Integer                       => (2#1001#, 4),
      Negate_Integer                          => (2#0101#, 4),
      Negate_Short_Real                       => (2#1101#, 4),
      Absolute_Value_Short_Real               => (2#0011#, 4),
      Branch_Intersegment_And_Link            => (2#1011#, 4),
      Indivisibly_Add_Ordinal                 => (2#0111#, 4),
      Convert_Ordinal_To_Temporary_Real       => (2#0#, 1),
      Convert_Integer_To_Temporary_Real       => (2#01#, 2),
      Convert_Short_Real_To_Temporary_Real    => (2#11#, 2),
      Equal_Zero_Real                         => (2#0#, 1),
      Positive_Real                           => (2#01#, 2),
      Negative_Real                           => (2#11#, 2),
      Move_Real                               => (2#00#, 2),
      Negate_Real                             => (2#10#, 2),
      Absolute_Value_Real                     => (2#01#, 2),
      Create_Typed_Refinement                 => (2#11#, 2),
      Convert_Real_To_Temporary_Real          => (0, 0),
      Equal_Zero_Temporary_Real               => (2#0#, 1),
      Positive_Temporary_Real                 => (2#01#, 2),
      Negative_Temporary_Real                 => (2#11#, 2),
      Convert_Temporary_Real_To_Ordinal       => (2#0#, 1),
      Convert_Temporary_Real_To_Integer       => (2#01#, 2),
      Convert_Temporary_Real_To_Short_Real    => (2#11#, 2),
      Convert_Temporary_Real_To_Real          => (0, 0),
      Move_Temporary_Real                     => (2#00#, 2),
      Negate_Temporary_Real                   => (2#10#, 2),
      Square_Root_Temporary_Real              => (2#01#, 2),
      Absolute_Value_Temporary_Real           => (2#11#, 2),
      And_Character                           => (2#000#, 3),
      Inclusive_Or_Character                  => (2#100#, 3),
      Exclusive_Or_Character                  => (2#010#, 3),
      Equivalence_Character                   => (2#110#, 3),
      Add_Character                           => (2#001#, 3),
      Subtract_Character                      => (2#101#, 3),
      Equal_Character                         => (2#0011#, 4),
      Not_Equal_Character                     => (2#1011#, 4),
      Less_Than_Character                     => (2#0111#, 4),
      Less_Than_Or_Equal_Character            => (2#1111#, 4),
      Equal_Short_Ordinal                     => (2#000#, 3),
      Not_Equal_Short_Ordinal                 => (2#100#, 3),
      Less_Than_Short_Ordinal                 => (2#010#, 3),
      Less_Than_Or_Equal_Short_Ordinal        => (2#110#, 3),
      Less_Than_Short_Integer                 => (2#001#, 3),
      Less_Than_Or_Equal_Short_Integer        => (2#101#, 3),
      Equal_Access                            => (2#0011#, 4),
      Lock_Object                             => (2#1011#, 4),
      Conditional_Send                        => (2#0111#, 4),
      Send_To_Processor                       => (2#1111#, 4),
      And_Short_Ordinal                       => (2#0000#, 4),
      Inclusive_Or_Short_Ordinal              => (2#1000#, 4),
      Exclusive_Or_Short_Ordinal              => (2#0100#, 4),
      Equivalence_Short_Ordinal               => (2#1100#, 4),
      Extract_Short_Ordinal                   => (2#0010#, 4),
      Insert_Short_Ordinal                    => (2#1010#, 4),
      Add_Short_Ordinal                       => (2#0110#, 4),
      Subtract_Short_Ordinal                  => (2#1110#, 4),
      Multiply_Short_Ordinal                  => (2#0001#, 4),
      Divide_Short_Ordinal                    => (2#1001#, 4),
      Remainder_Short_Ordinal                 => (2#0101#, 4),
      Add_Short_Integer                       => (2#1101#, 4),
      Subtract_Short_Integer                  => (2#0011#, 4),
      Multiply_Short_Integer                  => (2#01011#, 5),
      Divide_Short_Integer                    => (2#11011#, 5),
      Remainder_Short_Integer                 => (2#00111#, 5),
      Indivisibly_Insert_Short_Ordinal        => (2#10111#, 5),
      Move_To_Interconnect                    => (2#01111#, 5),
      Move_From_Interconnect                  => (2#11111#, 5),
      Create_Object                           => (2#0#, 1),
      Surrogate_Send                          => (2#1#, 1),
      Extract_Ordinal                         => (2#00#, 2),
      Insert_Ordinal                          => (2#10#, 2),
      Create_Typed_Object                     => (2#01#, 2),
      Indivisibly_Insert_Ordinal              => (2#011#, 3),
      Create_Refinement                       => (0, 0),
      Move_In_Range_Short_Integer             => (0, 0),
      Equal_Ordinal                           => (2#000#, 3),
      Not_Equal_Ordinal                       => (2#100#, 3),
      Less_Than_Ordinal                       => (2#010#, 3),
      Less_Than_Or_Equal_Ordinal              => (2#110#, 3),
      Less_Than_Integer                       => (2#001#, 3),
      Less_Than_Or_Equal_Integer              => (2#101#, 3),
      Equal_Short_Real                        => (2#011#, 3),
      Less_Than_Short_Real                    => (2#0111#, 4),
      Less_Than_Or_Equal_Short_Real           => (2#1111#, 4),
      Block_Move                              => (0, 0),
      And_Ordinal                             => (2#000#, 3),
      Inclusive_Or_Ordinal                    => (2#0100#, 4),
      Exclusive_Or_Ordinal                    => (2#1100#, 4),
      Equivalence_Ordinal                     => (2#0010#, 4),
      Add_Ordinal                             => (2#1010#, 4),
      Subtract_Ordinal                        => (2#0110#, 4),
      Multiply_Ordinal                        => (2#1110#, 4),
      Divide_Ordinal                          => (2#0001#, 4),
      Remainder_Ordinal                       => (2#1001#, 4),
      Index_Ordinal                           => (2#0101#, 4),
      Add_Integer                             => (2#1101#, 4),
      Subtract_Integer                        => (2#0011#, 4),
      Multiply_Integer                        => (2#1011#, 4),
      Divide_Integer                          => (2#0111#, 4),
      Remainder_Integer                       => (2#1111#, 4),
      Add_Short_Real                          => (2#00#, 2),
      Subtract_Short_Real                     => (2#10#, 2),
      Multiply_Short_Real                     => (2#01#, 2),
      Divide_Short_Real                       => (2#11#, 2),
      Add_Short_Real_To_Temporary_Real        => (2#00#, 2),
      Subtract_Short_Real_From_Temporary_Real => (2#10#, 2),
      Multiply_Short_Real_By_Temporary_Real   => (2#01#, 2),
      Divide_Short_Real_Into_Temporary_Real   => (2#11#, 2),
      Move_In_Range_Integer                   => (0, 0),
      Equal_Real                              => (2#0#, 1),
      Less_Than_Real                          => (2#01#, 2),
      Less_Than_Or_Equal_Real                 => (2#11#, 2),
      Add_Real                                => (2#00#, 2),
      Subtract_Real                           => (2#10#, 2),
      Multiply_Real                           => (2#01#, 2),
      Divide_Real                             => (2#11#, 2),
      Add_Real_To_Temporary_Real              => (2#00#, 2),
      Subtract_Real_From_Temporary_Real       => (2#10#, 2),
      Multiply_Real_By_Temporary_Real         => (2#01#, 2),
      Divide_Real_Into_Temporary_Real         => (2#11#, 2),
      Add_Temporary_Real_To_Short_Real        => (2#00#, 2),
      Subtract_Temporary_Real_From_Short_Real => (2#10#, 2),
      Multiply_Temporary_Real_By_Short_Real   => (2#01#, 2),
      Divide_Temporary_Real_Into_Short_Real   => (2#11#, 2),
      Add_Temporary_Real_To_Real              => (2#00#, 2),
      Subtract_Temporary_Real_From_Real       => (2#10#, 2),
      Multiply_Temporary_Real_By_Real         => (2#01#, 2),
      Divide_Temporary_Real_Into_Real         => (2#11#, 2),
      Equal_Temporary_Real                    => (2#0#, 1),
      Less_Than_Temporary_Real                => (2#01#, 2),
      Less_Than_Or_Equal_Temporary_Real       => (2#11#, 2),
      Add_Temporary_Real                      => (2#00#, 2),
      Subtract_Temporary_Real                 => (2#10#, 2),
      Multiply_Temporary_Real                 => (2#01#, 2),
      Divide_Temporary_Real                   => (2#011#, 3),
      Remainder_Temporary_Real                => (2#111#, 3)];

   function Decode_Class (Bits, Available : Natural) return Class_Info is
      Short : constant Class_Info := Classes (Bits mod 16).Info;
   begin
      if Available >= 4 and then Short.Length = 4 then
         return Short;
      elsif Available >= 6 then
         return Classes (Bits mod 64).Info;
      end if;

      return Unknown_Class.Info;
   end Decode_Class;

   Opcode_Moduli : constant array (Opcode_Bit_Length) of Positive :=
     [1, 2, 4, 8, 16, 32];

   function Decode_Opcode
     (Class : Class_Encoding; Bits, Available : Natural) return Opcode_Info
   is
      Row            : constant Class_Row := Classes (Class);
      Need_More_Bits : Boolean := False;
   begin
      if Row.First /= No_Operator then
         for Operator in Row.First .. Row.Last loop
            declare
               Opcode  : constant Opcode_Row := Opcodes (Operator);
               Length  : constant Opcode_Bit_Length :=
                 Natural'Min (Opcode.Length, Available);
               Modulus : constant Positive := Opcode_Moduli (Length);
            begin
               if Bits mod Modulus = Opcode.Bits mod Modulus then
                  if Length = Opcode.Length then
                     return (Operator, Length, False);
                  end if;

                  Need_More_Bits := True;
               end if;
            end;
         end loop;
      end if;

      return (No_Operator, 0, Need_More_Bits);
   end Decode_Opcode;

   function Mnemonic (Operator : Operator_Id) return String is
   begin
      case Operator is
         when No_Operator                             =>
            return "";

         when Return_Op                               =>
            return "RET";

         when Return_And_Fault                        =>
            return "RET_FAULT";

         when Branch_Op                               =>
            return "BR";

         when Breakpoint                              =>
            return "BREAKPOINT";

         when Branch_True                             =>
            return "BR_T";

         when Branch_False                            =>
            return "BR_F";

         when Zero_Character                          =>
            return "ZRO_C";

         when One_Character                           =>
            return "ONE_C";

         when Save_Character                          =>
            return "SAV_C";

         when Zero_Short_Ordinal                      =>
            return "ZRO_SO";

         when One_Short_Ordinal                       =>
            return "ONE_SO";

         when Save_Short_Ordinal                      =>
            return "SAV_SO";

         when Branch_Indirect                         =>
            return "BR_INDIRECT";

         when Null_Access_Descriptor                  =>
            return "NULL_AD";

         when Enter_Environment_1                     =>
            return "ENTER_ENV_1";

         when Enter_Environment_2                     =>
            return "ENTER_ENV_2";

         when Enter_Environment_3                     =>
            return "ENTER_ENV_3";

         when Copy_Process_Globals                    =>
            return "COPY_PRCS_GLOBALS";

         when Set_Context_Mode                        =>
            return "SET_CTXT_MODE";

         when Receive                                 =>
            return "RECEIVE";

         when Delay_Process                           =>
            return "DELAY_PRCS";

         when Send_Process                            =>
            return "SEND_PRCS";

         when Zero_Ordinal                            =>
            return "ZRO_O";

         when One_Ordinal                             =>
            return "ONE_O";

         when Save_Ordinal                            =>
            return "SAV_O";

         when Branch_Intersegment                     =>
            return "BR_ISEG";

         when Branch_Intersegment_Without_Trace       =>
            return "BR_ISEG_WO_TRACE";

         when Read_Process_Clock                      =>
            return "READ_PRCS_CLOCK";

         when Read_Processor_Status                   =>
            return "READ_PSOR_STATUS";

         when Zero_Real                               =>
            return "ZRO_R";

         when Save_Real                               =>
            return "SAV_R";

         when Zero_Temporary_Real                     =>
            return "ZRO_TR";

         when Save_Temporary_Real                     =>
            return "SAV_TR";

         when Move_Character                          =>
            return "MOV_C";

         when Not_Character                           =>
            return "NOT_C";

         when Increment_Character                     =>
            return "INC_C";

         when Decrement_Character                     =>
            return "DEC_C";

         when Equal_Zero_Character                    =>
            return "EQZ_C";

         when Not_Equal_Zero_Character                =>
            return "NEZ_C";

         when Convert_Character_To_Short_Ordinal      =>
            return "CVT_C_SO";

         when Convert_Character_To_Integer            =>
            return "CVT_C_I";

         when Equal_Zero_Short_Ordinal                =>
            return "EQZ_SO";

         when Not_Equal_Zero_Short_Ordinal            =>
            return "NEZ_SO";

         when Positive_Short_Integer                  =>
            return "PTV_SI";

         when Negative_Short_Integer                  =>
            return "NTV_SI";

         when Conditional_Receive                     =>
            return "COND_RECEIVE";

         when Move_Short_Ordinal                      =>
            return "MOV_SO";

         when Not_Short_Ordinal                       =>
            return "NOT_SO";

         when Significant_Bit_Short_Ordinal           =>
            return "SIG_SO";

         when Increment_Short_Ordinal                 =>
            return "INC_SO";

         when Decrement_Short_Ordinal                 =>
            return "DEC_SO";

         when Increment_Short_Integer                 =>
            return "INC_SI";

         when Decrement_Short_Integer                 =>
            return "DEC_SI";

         when Negate_Short_Integer                    =>
            return "NEG_SI";

         when Copy_Access_Descriptor                  =>
            return "COPY_AD";

         when Amplify_Rights                          =>
            return "AMPLIFY_RIGHTS";

         when Retrieve_Type_Definition                =>
            return "RETRIEVE_TYPE_DEF";

         when Unlock_Object                           =>
            return "UNLOCK_OBJ";

         when Indivisibly_Add_Short_Ordinal           =>
            return "INDIV_ADD_SO";

         when Adjust_Stack_Pointer                    =>
            return "ADJ_SP";

         when Send                                    =>
            return "SEND";

         when Set_Process_Mode                        =>
            return "SET_PRCS_MODE";

         when Convert_Short_Ordinal_To_Integer        =>
            return "CVT_SO_I";

         when Convert_Short_Integer_To_Integer        =>
            return "CVT_SI_I";

         when Inspect_Access_Descriptor               =>
            return "INSPECT_AD";

         when Inspect_Object                          =>
            return "INSPECT_OBJ";

         when Call                                    =>
            return "CALL";

         when Call_Through_Domain                     =>
            return "CALL_THRU_DOMAIN";

         when Surrogate_Receive                       =>
            return "SUR_RECEIVE";

         when Equal_Zero_Ordinal                      =>
            return "EQZ_O";

         when Not_Equal_Zero_Ordinal                  =>
            return "NEZ_O";

         when Positive_Integer                        =>
            return "PTV_I";

         when Negative_Integer                        =>
            return "NTV_I";

         when Convert_Integer_To_Character            =>
            return "CVT_I_C";

         when Equal_Zero_Short_Real                   =>
            return "EQZ_SR";

         when Positive_Short_Real                     =>
            return "PTV_SR";

         when Negative_Short_Real                     =>
            return "NTV_SR";

         when Significant_Bit_Ordinal                 =>
            return "SIG_O";

         when Convert_Integer_To_Short_Ordinal        =>
            return "CVT_I_SO";

         when Convert_Integer_To_Short_Integer        =>
            return "CVT_I_SI";

         when Restrict_Rights                         =>
            return "RESTRICT_RIGHTS";

         when Move_To_Embedded_Data_Value             =>
            return "MOV_TO_EDV";

         when Move_Ordinal                            =>
            return "MOV_O";

         when Not_Ordinal                             =>
            return "NOT_O";

         when Increment_Ordinal                       =>
            return "INC_O";

         when Decrement_Ordinal                       =>
            return "DEC_O";

         when Convert_Ordinal_To_Integer              =>
            return "CVT_O_I";

         when Increment_Integer                       =>
            return "INC_I";

         when Decrement_Integer                       =>
            return "DEC_I";

         when Negate_Integer                          =>
            return "NEG_I";

         when Negate_Short_Real                       =>
            return "NEG_SR";

         when Absolute_Value_Short_Real               =>
            return "ABS_SR";

         when Branch_Intersegment_And_Link            =>
            return "BR_ISEG_LINK";

         when Indivisibly_Add_Ordinal                 =>
            return "INDIV_ADD_O";

         when Convert_Ordinal_To_Temporary_Real       =>
            return "CVT_O_TR";

         when Convert_Integer_To_Temporary_Real       =>
            return "CVT_I_TR";

         when Convert_Short_Real_To_Temporary_Real    =>
            return "CVT_SR_TR";

         when Equal_Zero_Real                         =>
            return "EQZ_R";

         when Positive_Real                           =>
            return "PTV_R";

         when Negative_Real                           =>
            return "NTV_R";

         when Move_Real                               =>
            return "MOV_R";

         when Negate_Real                             =>
            return "NEG_R";

         when Absolute_Value_Real                     =>
            return "ABS_R";

         when Create_Typed_Refinement                 =>
            return "CREATE_TYPED_RFN";

         when Convert_Real_To_Temporary_Real          =>
            return "CVT_R_TR";

         when Equal_Zero_Temporary_Real               =>
            return "EQZ_TR";

         when Positive_Temporary_Real                 =>
            return "PTV_TR";

         when Negative_Temporary_Real                 =>
            return "NTV_TR";

         when Convert_Temporary_Real_To_Ordinal       =>
            return "CVT_TR_O";

         when Convert_Temporary_Real_To_Integer       =>
            return "CVT_TR_I";

         when Convert_Temporary_Real_To_Short_Real    =>
            return "CVT_TR_SR";

         when Convert_Temporary_Real_To_Real          =>
            return "CVT_TR_R";

         when Move_Temporary_Real                     =>
            return "MOV_TR";

         when Negate_Temporary_Real                   =>
            return "NEG_TR";

         when Square_Root_Temporary_Real              =>
            return "SQT_TR";

         when Absolute_Value_Temporary_Real           =>
            return "ABS_TR";

         when And_Character                           =>
            return "AND_C";

         when Inclusive_Or_Character                  =>
            return "IOR_C";

         when Exclusive_Or_Character                  =>
            return "XOR_C";

         when Equivalence_Character                   =>
            return "EQV_C";

         when Add_Character                           =>
            return "ADD_C";

         when Subtract_Character                      =>
            return "SUB_C";

         when Equal_Character                         =>
            return "EQL_C";

         when Not_Equal_Character                     =>
            return "NEQ_C";

         when Less_Than_Character                     =>
            return "LSS_C";

         when Less_Than_Or_Equal_Character            =>
            return "LEQ_C";

         when Equal_Short_Ordinal                     =>
            return "EQL_SO";

         when Not_Equal_Short_Ordinal                 =>
            return "NEQ_SO";

         when Less_Than_Short_Ordinal                 =>
            return "LSS_SO";

         when Less_Than_Or_Equal_Short_Ordinal        =>
            return "LEQ_SO";

         when Less_Than_Short_Integer                 =>
            return "LSS_SI";

         when Less_Than_Or_Equal_Short_Integer        =>
            return "LEQ_SI";

         when Equal_Access                            =>
            return "EQL_ACCESS";

         when Lock_Object                             =>
            return "LOCK_OBJ";

         when Conditional_Send                        =>
            return "COND_SEND";

         when Send_To_Processor                       =>
            return "SEND_PSOR";

         when And_Short_Ordinal                       =>
            return "AND_SO";

         when Inclusive_Or_Short_Ordinal              =>
            return "IOR_SO";

         when Exclusive_Or_Short_Ordinal              =>
            return "XOR_SO";

         when Equivalence_Short_Ordinal               =>
            return "EQV_SO";

         when Extract_Short_Ordinal                   =>
            return "EXT_SO";

         when Insert_Short_Ordinal                    =>
            return "INS_SO";

         when Add_Short_Ordinal                       =>
            return "ADD_SO";

         when Subtract_Short_Ordinal                  =>
            return "SUB_SO";

         when Multiply_Short_Ordinal                  =>
            return "MUL_SO";

         when Divide_Short_Ordinal                    =>
            return "DIV_SO";

         when Remainder_Short_Ordinal                 =>
            return "REM_SO";

         when Add_Short_Integer                       =>
            return "ADD_SI";

         when Subtract_Short_Integer                  =>
            return "SUB_SI";

         when Multiply_Short_Integer                  =>
            return "MUL_SI";

         when Divide_Short_Integer                    =>
            return "DIV_SI";

         when Remainder_Short_Integer                 =>
            return "REM_SI";

         when Indivisibly_Insert_Short_Ordinal        =>
            return "INDIV_INS_SO";

         when Move_To_Interconnect                    =>
            return "MOV_TO_ICT";

         when Move_From_Interconnect                  =>
            return "MOV_FM_ICT";

         when Create_Object                           =>
            return "CREATE_OBJ";

         when Surrogate_Send                          =>
            return "SUR_SEND";

         when Extract_Ordinal                         =>
            return "EXT_O";

         when Insert_Ordinal                          =>
            return "INS_O";

         when Create_Typed_Object                     =>
            return "CREATE_TYPED_OBJ";

         when Indivisibly_Insert_Ordinal              =>
            return "INDIV_INS_O";

         when Create_Refinement                       =>
            return "CREATE_RFN";

         when Move_In_Range_Short_Integer             =>
            return "MIR_SI";

         when Equal_Ordinal                           =>
            return "EQL_O";

         when Not_Equal_Ordinal                       =>
            return "NEQ_O";

         when Less_Than_Ordinal                       =>
            return "LSS_O";

         when Less_Than_Or_Equal_Ordinal              =>
            return "LEQ_O";

         when Less_Than_Integer                       =>
            return "LSS_I";

         when Less_Than_Or_Equal_Integer              =>
            return "LEQ_I";

         when Equal_Short_Real                        =>
            return "EQL_SR";

         when Less_Than_Short_Real                    =>
            return "LSS_SR";

         when Less_Than_Or_Equal_Short_Real           =>
            return "LEQ_SR";

         when Block_Move                              =>
            return "BLK_MOV";

         when And_Ordinal                             =>
            return "AND_O";

         when Inclusive_Or_Ordinal                    =>
            return "IOR_O";

         when Exclusive_Or_Ordinal                    =>
            return "XOR_O";

         when Equivalence_Ordinal                     =>
            return "EQV_O";

         when Add_Ordinal                             =>
            return "ADD_O";

         when Subtract_Ordinal                        =>
            return "SUB_O";

         when Multiply_Ordinal                        =>
            return "MUL_O";

         when Divide_Ordinal                          =>
            return "DIV_O";

         when Remainder_Ordinal                       =>
            return "REM_O";

         when Index_Ordinal                           =>
            return "IDX_O";

         when Add_Integer                             =>
            return "ADD_I";

         when Subtract_Integer                        =>
            return "SUB_I";

         when Multiply_Integer                        =>
            return "MUL_I";

         when Divide_Integer                          =>
            return "DIV_I";

         when Remainder_Integer                       =>
            return "REM_I";

         when Add_Short_Real                          =>
            return "ADD_SR";

         when Subtract_Short_Real                     =>
            return "SUB_SR";

         when Multiply_Short_Real                     =>
            return "MUL_SR";

         when Divide_Short_Real                       =>
            return "DIV_SR";

         when Add_Short_Real_To_Temporary_Real        =>
            return "ADD_SR_TR";

         when Subtract_Short_Real_From_Temporary_Real =>
            return "SUB_SR_TR";

         when Multiply_Short_Real_By_Temporary_Real   =>
            return "MUL_SR_TR";

         when Divide_Short_Real_Into_Temporary_Real   =>
            return "DIV_SR_TR";

         when Move_In_Range_Integer                   =>
            return "MIR_I";

         when Equal_Real                              =>
            return "EQL_R";

         when Less_Than_Real                          =>
            return "LSS_R";

         when Less_Than_Or_Equal_Real                 =>
            return "LEQ_R";

         when Add_Real                                =>
            return "ADD_R";

         when Subtract_Real                           =>
            return "SUB_R";

         when Multiply_Real                           =>
            return "MUL_R";

         when Divide_Real                             =>
            return "DIV_R";

         when Add_Real_To_Temporary_Real              =>
            return "ADD_R_TR";

         when Subtract_Real_From_Temporary_Real       =>
            return "SUB_R_TR";

         when Multiply_Real_By_Temporary_Real         =>
            return "MUL_R_TR";

         when Divide_Real_Into_Temporary_Real         =>
            return "DIV_R_TR";

         when Add_Temporary_Real_To_Short_Real        =>
            return "ADD_TR_SR";

         when Subtract_Temporary_Real_From_Short_Real =>
            return "SUB_TR_SR";

         when Multiply_Temporary_Real_By_Short_Real   =>
            return "MUL_TR_SR";

         when Divide_Temporary_Real_Into_Short_Real   =>
            return "DIV_TR_SR";

         when Add_Temporary_Real_To_Real              =>
            return "ADD_TR_R";

         when Subtract_Temporary_Real_From_Real       =>
            return "SUB_TR_R";

         when Multiply_Temporary_Real_By_Real         =>
            return "MUL_TR_R";

         when Divide_Temporary_Real_Into_Real         =>
            return "DIV_TR_R";

         when Equal_Temporary_Real                    =>
            return "EQL_TR";

         when Less_Than_Temporary_Real                =>
            return "LSS_TR";

         when Less_Than_Or_Equal_Temporary_Real       =>
            return "LEQ_TR";

         when Add_Temporary_Real                      =>
            return "ADD_TR";

         when Subtract_Temporary_Real                 =>
            return "SUB_TR";

         when Multiply_Temporary_Real                 =>
            return "MUL_TR";

         when Divide_Temporary_Real                   =>
            return "DIV_TR";

         when Remainder_Temporary_Real                =>
            return "REM_TR";
      end case;
   end Mnemonic;
end GDP_Operators;
