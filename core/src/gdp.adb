--  SPDX-License-Identifier: Apache-2.0

with GDP_Bit_Streams;
with GDP.Integer_Stack;
with GDP.Wide_Stack;
with GDP_Operators;

package body GDP
  with SPARK_Mode
is
   use type GDP_Operators.Operator_Id;
   type Operation is
     (Unsupported,
      Zero,
      One,
      Save,
      Move,
      Convert,
      Increment,
      Decrement,
      Negate,
      Significant_Bit,
      Complement,
      Bit_And,
      Bit_Or,
      Bit_Xor,
      Equivalent,
      Add,
      Subtract,
      Multiply,
      Divide,
      Remainder_Of,
      Equal,
      Not_Equal,
      Less,
      Less_Or_Equal,
      Equal_Zero,
      Not_Equal_Zero,
      Positive_Value,
      Negative_Value,
      Branch,
      Branch_True,
      Branch_False,
      Branch_Indirect);

   type Operand_Kind is
     (Character_Data,
      Short_Ordinal,
      Short_Integer_Data,
      Ordinal,
      Integer_Data);

   type Instruction is record
      Op             : Operation := Unsupported;
      Source         : Operand_Kind := Character_Data;
      Target         : Operand_Kind := Character_Data;
      Reversed       : Boolean := False;
      Stack_Operator : GDP_Operators.Operator_Id := GDP_Operators.No_Operator;
   end record;

   --  Fields are scanned least significant bit first.
   Missing : constant := 2**16;
   subtype Field is Natural range 0 .. Missing;
   subtype Field_Width is Positive range 1 .. 16;

   procedure Read
     (Code   : Byte_Array;
      Cursor : in out Bit_Address;
      Width  : Field_Width;
      Value  : out Field)
   with
     Pre  => Code'Length <= Max_Code_Bytes,
     Post =>
       (if Value /= Missing
        then
          Value < GDP_Bit_Streams.Modulus (Width)
          and Cursor = Cursor'Old + Width);

   procedure Decode
     (Code        : Byte_Array;
      IP          : Bit_Address;
      Next_IP     : out Bit_Address;
      Inst        : out Instruction;
      Destination : out Integer;
      Result      : out Step_Result)
   with Pre => Code'Length <= Max_Code_Bytes;

   procedure Read
     (Code   : Byte_Array;
      Cursor : in out Bit_Address;
      Width  : Field_Width;
      Value  : out Field) is
   begin
      if Cursor + Width > Code'Length * 8 then
         Value := Missing;
         return;
      end if;

      Value := GDP_Bit_Streams.Extract (Code, Cursor, Width);
      Cursor := Cursor + Width;
   end Read;

   function Active_Context (State : Machine) return Interfaces.Unsigned_32
   is (State.Context_AD);
   function Active_Program (State : Machine) return Interfaces.Unsigned_32
   is (State.Program_AD);

   procedure Reset (State : out Machine; IP : Bit_Address) is
   begin
      State := (IP => IP, others => <>);
   end Reset;

   procedure Decode_Stack
     (Code   : Byte_Array;
      Cursor : in out Bit_Address;
      Class  : Natural;
      Inst   : out Instruction;
      Result : out Step_Result)
   with Pre => Code'Length <= Max_Code_Bytes;

   procedure Decode_Stack
     (Code   : Byte_Array;
      Cursor : in out Bit_Address;
      Class  : Natural;
      Inst   : out Instruction;
      Result : out Step_Result)
   is
      Part   : Field;
      Prefix : Field;
      Order  : Field_Width;
      Kind   : Operand_Kind;
      Op     : Operation := Unsupported;
      Swap   : Boolean := False;
   begin
      Inst := (others => <>);
      Result := Unsupported_Instruction;
      case Class is
         when 22          =>
            Kind := Character_Data;
            Order := 1;

         when 0           =>
            Kind := Short_Ordinal;
            Order := 1;

         when 54          =>
            Kind := Ordinal;
            Order := 1;

         when 1 | 30 | 62 =>
            Kind := Character_Data;
            Order := 2;

         when 4 | 17 | 33 =>
            Kind := Short_Ordinal;
            Order := 2;

         when 9 | 12 | 41 =>
            Kind := Ordinal;
            Order := 2;

         when 29          =>
            Kind := Character_Data;
            Order := 3;

         when 2 | 61      =>
            Kind := Short_Ordinal;
            Order := 3;

         when 10 | 11     =>
            Kind := Ordinal;
            Order := 3;

         when others      =>
            return;
      end case;
      Result := Truncated_Instruction;

      Read
        (Code,
         Cursor,
         (case Order is
            when 1      => 1,
            when 2      => 3,
            when others => 4),
         Part);
      if Part = Missing then
         return;
      end if;
      case Order is
         when 1      =>
            if Part /= 1 then
               Result := Unsupported_Instruction;
               return;
            end if;

         when 2      =>
            if Part /= 7 then
               Result := Unsupported_Instruction;
               return;
            end if;

         when 3      =>
            if Part not in 11 | 13 then
               Result := Unsupported_Instruction;
               return;
            end if;
            Swap := Part = 13;

         when others =>
            return;
      end case;

      case Class is
         when 0 | 22 | 54 =>
            Read
              (Code,
               Cursor,
               (case Class is
                  when 0      => 3,
                  when 22     => 1,
                  when others => 2),
               Part);
            case Part is
               when Missing =>
                  return;

               when 0       =>
                  Op := Zero;

               when others  =>
                  if Class = 0 and then Part = 2 then
                     Read (Code, Cursor, 1, Part);
                     if Part = Missing then
                        return;
                     elsif Part = 0 then
                        Op := Branch_Indirect;
                     end if;
                  elsif Part
                    = (case Class is
                         when 0      => 4,
                         when 22     => 1,
                         when others => 2)
                  then
                     Read (Code, Cursor, 1, Part);
                     case Part is
                        when Missing =>
                           return;

                        when 0       =>
                           Op := One;

                        when 1       =>
                           Op := Save;

                        when others  =>
                           null;
                     end case;
                  end if;
            end case;

         when 1 | 62      =>
            Op := Convert;

         when 4           =>
            Read (Code, Cursor, 4, Part);
            case Part is
               when Missing =>
                  return;

               when 0       =>
                  Op := Move;

               when 8       =>
                  Op := Complement;

               when 4       =>
                  Op := Significant_Bit;

               when 12      =>
                  Op := Increment;

               when 2       =>
                  Op := Decrement;

               when 10      =>
                  Op := Increment;
                  Kind := Short_Integer_Data;

               when 6       =>
                  Op := Decrement;
                  Kind := Short_Integer_Data;

               when 14      =>
                  Op := Negate;
                  Kind := Short_Integer_Data;

               when others  =>
                  null;
            end case;

         when 12          =>
            Read (Code, Cursor, 3, Part);
            case Part is
               when Missing   =>
                  return;

               when 0         =>
                  Op := Move;

               when 4         =>
                  Op := Complement;

               when 2         =>
                  Op := Increment;

               when 1 | 5 | 6 =>
                  Prefix := Part;
                  Read (Code, Cursor, 1, Part);
                  if Part = Missing then
                     return;
                  elsif Prefix = 1 then
                     Kind := Integer_Data;
                     Op := (if Part = 0 then Increment else Decrement);
                  elsif Prefix = 6 then
                     Op := (if Part = 0 then Decrement else Convert);
                  elsif Part = 0 then
                     Kind := Integer_Data;
                     Op := Negate;
                  end if;

               when others    =>
                  null;
            end case;

         when 30          =>
            Read (Code, Cursor, 2, Part);
            case Part is
               when Missing =>
                  return;

               when 0       =>
                  Op := Move;

               when 2       =>
                  Op := Complement;

               when 1 | 3   =>
                  Prefix := Part;
                  Read (Code, Cursor, 1, Part);
                  if Part = Missing then
                     return;
                  elsif Prefix = 1 then
                     Op := (if Part = 0 then Increment else Decrement);
                  else
                     Op := (if Part = 0 then Equal_Zero else Not_Equal_Zero);
                  end if;

               when others  =>
                  null;
            end case;

         when 9 | 33      =>
            Read (Code, Cursor, (if Class = 9 then 3 else 2), Part);
            if Part = Missing then
               return;
            elsif Class = 9 then
               case Part is
                  when 0      =>
                     Op := Equal_Zero;

                  when 4      =>
                     Op := Not_Equal_Zero;

                  when 1      =>
                     Op := Convert;
                     Kind := Integer_Data;

                  when 2      =>
                     Op := Positive_Value;
                     Kind := Integer_Data;

                  when 6      =>
                     Op := Negative_Value;
                     Kind := Integer_Data;

                  when others =>
                     null;
               end case;
            else
               case Part is
                  when 0      =>
                     Op := Equal_Zero;

                  when 2      =>
                     Op := Not_Equal_Zero;

                  when 1      =>
                     Op := Positive_Value;
                     Kind := Short_Integer_Data;

                  when 3      =>
                     Read (Code, Cursor, 1, Part);
                     if Part = Missing then
                        return;
                     elsif Part = 0 then
                        Op := Negative_Value;
                        Kind := Short_Integer_Data;
                     end if;

                  when others =>
                     null;
               end case;
            end if;

         when 17 | 41     =>
            Read (Code, Cursor, 2, Part);
            if Part = Missing then
               return;
            elsif Class = 41 then
               case Part is
                  when 0      =>
                     Op := Significant_Bit;

                  when 1 | 2  =>
                     Op := Convert;
                     Kind := Integer_Data;

                  when others =>
                     null;
               end case;
            elsif Part = 0 then
               Op := Convert;
            elsif Part = 2 then
               Read (Code, Cursor, 1, Part);
               if Part = Missing then
                  return;
               elsif Part = 0 then
                  Op := Convert;
                  Kind := Short_Integer_Data;
               end if;
            end if;

         when 29          =>
            Read (Code, Cursor, 3, Part);
            case Part is
               when Missing =>
                  return;

               when 0       =>
                  Op := Bit_And;

               when 4       =>
                  Op := Bit_Or;

               when 2       =>
                  Op := Bit_Xor;

               when 6       =>
                  Op := Equivalent;

               when 1       =>
                  Op := Add;

               when 5       =>
                  Op := Subtract;

               when 3 | 7   =>
                  Prefix := Part;
                  Read (Code, Cursor, 1, Part);
                  if Part = Missing then
                     return;
                  elsif Prefix = 3 then
                     Op := (if Part = 0 then Equal else Not_Equal);
                  else
                     Op := (if Part = 0 then Less else Less_Or_Equal);
                  end if;

               when others  =>
                  null;
            end case;

         when 11 | 61     =>
            Read (Code, Cursor, 3, Part);
            case Part is
               when Missing =>
                  return;

               when 0       =>
                  Op := Equal;

               when 4       =>
                  Op := Not_Equal;

               when 2       =>
                  Op := Less;

               when 6       =>
                  Op := Less_Or_Equal;

               when 1 | 5   =>
                  Kind :=
                    (if Class = 11 then Integer_Data else Short_Integer_Data);
                  Op := (if Part = 1 then Less else Less_Or_Equal);

               when others  =>
                  null;
            end case;

         when 2           =>
            Read (Code, Cursor, 4, Part);
            case Part is
               when Missing =>
                  return;

               when 0       =>
                  Op := Bit_And;

               when 8       =>
                  Op := Bit_Or;

               when 4       =>
                  Op := Bit_Xor;

               when 12      =>
                  Op := Equivalent;

               when 6       =>
                  Op := Add;

               when 14      =>
                  Op := Subtract;

               when 1       =>
                  Op := Multiply;

               when 9       =>
                  Op := Divide;

               when 5       =>
                  Op := Remainder_Of;

               when 13      =>
                  Op := Add;
                  Kind := Short_Integer_Data;

               when 3       =>
                  Op := Subtract;
                  Kind := Short_Integer_Data;

               when 11 | 7  =>
                  Prefix := Part;
                  Read (Code, Cursor, 1, Part);
                  if Part = Missing then
                     return;
                  elsif Prefix = 11 then
                     Op := (if Part = 0 then Multiply else Divide);
                     Kind := Short_Integer_Data;
                  elsif Part = 0 then
                     Op := Remainder_Of;
                     Kind := Short_Integer_Data;
                  end if;

               when others  =>
                  null;
            end case;

         when 10          =>
            Read (Code, Cursor, 3, Part);
            if Part = Missing then
               return;
            elsif Part = 0 then
               Op := Bit_And;
            else
               Prefix := Part;
               Read (Code, Cursor, 1, Part);
               if Part = Missing then
                  return;
               end if;
               Part := Prefix + Part * 8;
               case Part is
                  when 4      =>
                     Op := Bit_Or;

                  when 12     =>
                     Op := Bit_Xor;

                  when 2      =>
                     Op := Equivalent;

                  when 10     =>
                     Op := Add;

                  when 6      =>
                     Op := Subtract;

                  when 14     =>
                     Op := Multiply;

                  when 1      =>
                     Op := Divide;

                  when 9      =>
                     Op := Remainder_Of;

                  when 13     =>
                     Op := Add;
                     Kind := Integer_Data;

                  when 3      =>
                     Op := Subtract;
                     Kind := Integer_Data;

                  when 11     =>
                     Op := Multiply;
                     Kind := Integer_Data;

                  when 7      =>
                     Op := Divide;
                     Kind := Integer_Data;

                  when 15     =>
                     Op := Remainder_Of;
                     Kind := Integer_Data;

                  when others =>
                     null;
               end case;
            end if;

         when others      =>
            null;
      end case;

      if Op = Unsupported then
         Result := Unsupported_Instruction;
         return;
      end if;

      Inst :=
        (Op             => Op,
         Source         => Kind,
         Target         => Kind,
         Reversed       => Swap,
         Stack_Operator => GDP_Operators.No_Operator);
      case Op is
         when Equal
            | Not_Equal
            | Less
            | Less_Or_Equal
            | Equal_Zero
            | Not_Equal_Zero
            | Positive_Value
            | Negative_Value  =>
            Inst.Target := Character_Data;

         when Significant_Bit =>
            Inst.Target := Short_Ordinal;

         when Convert         =>
            Inst.Target :=
              (case Class is
                 when 1 | 17 => Integer_Data,
                 when 9      => Character_Data,
                 when 12     => Integer_Data,
                 when 41     =>
                   (if Part = 2 then Short_Ordinal else Short_Integer_Data),
                 when others => Short_Ordinal);

         when others          =>
            null;
      end case;
      Result := Executed;
   end Decode_Stack;

   procedure Decode_Extended_Stack
     (Code   : Byte_Array;
      Cursor : in out Bit_Address;
      Class  : GDP_Operators.Class_Info;
      Inst   : in out Instruction;
      Result : out Step_Result)
   with Pre => Code'Length <= Max_Code_Bytes;

   procedure Decode_Extended_Stack
     (Code   : Byte_Array;
      Cursor : in out Bit_Address;
      Class  : GDP_Operators.Class_Info;
      Inst   : in out Instruction;
      Result : out Step_Result)
   is
      Part         : Field;
      Opcode_Start : Bit_Address;
      Opcode       : GDP_Operators.Opcode_Info;
   begin
      if Class.Order = 0 then
         Result := Unsupported_Instruction;
         return;
      end if;
      Read
        (Code, Cursor, (if Class.Order = 1 then 1 else Class.Order + 1), Part);
      Result := Truncated_Instruction;
      if Part = Missing then
         return;
      elsif not (case Class.Order is
                   when 1 => Part = 1,
                   when 2 => Part = 2#111#,
                   when 3 => Part in 2#1011# | 2#1101#,
                   when 0 => False)
      then
         Result := Unsupported_Instruction;
         return;
      end if;
      Inst.Reversed := Class.Order = 3 and then Part = 2#1101#;

      Opcode_Start := Cursor;
      for Length in GDP_Operators.Opcode_Bit_Length loop
         if Opcode_Start + Length > Code'Length * 8 then
            return;
         end if;
         Cursor := Opcode_Start + Length;
         Opcode :=
           GDP_Operators.Decode_Opcode
             (Class.Encoding,
              GDP_Bit_Streams.Extract (Code, Opcode_Start, Length),
              Length);
         if Wide_Stack.Supports (Opcode.Operator)
           or else Integer_Stack.Supports (Opcode.Operator)
         then
            Inst.Stack_Operator := Opcode.Operator;
            Result := Executed;
            return;
         elsif not Opcode.Need_More_Bits then
            exit;
         end if;
      end loop;
      Result := Unsupported_Instruction;
   end Decode_Extended_Stack;

   procedure Decode
     (Code        : Byte_Array;
      IP          : Bit_Address;
      Next_IP     : out Bit_Address;
      Inst        : out Instruction;
      Destination : out Integer;
      Result      : out Step_Result)
   is
      Class     : Natural range 0 .. 63;
      Part      : Field;
      Mode      : Field;
      Offset    : Field;
      Class_End : Bit_Address;
   begin
      Next_IP := IP;
      Inst := (others => <>);
      Destination := 0;
      Result := Truncated_Instruction;

      Read (Code, Next_IP, 4, Part);
      if Part = Missing then
         return;
      end if;
      Class := Part;
      case Class is
         when 0 | 2 | 4 | 8 | 10 | 12 =>
            null;

         when others                  =>
            Read (Code, Next_IP, 2, Part);
            if Part = Missing then
               return;
            end if;
            Class := Class + Part * 16;
      end case;

      case Class is
         when 63     =>
            Result := Breakpoint;
            return;

         when 8 | 38 =>
            if Class = 8 then
               Read (Code, Next_IP, 1, Part);
               if Part = Missing then
                  return;
               elsif Part /= 1 then
                  Result := Unsupported_Instruction;
                  return;
               end if;
            end if;

            Read (Code, Next_IP, 1, Mode);
            case Mode is
               when Missing =>
                  return;

               when 0       =>
                  Read (Code, Next_IP, 10, Offset);
                  if Offset = Missing then
                     return;
                  end if;
                  Destination :=
                    IP + (if Offset >= 512 then Offset - 1_024 else Offset);

               when others  =>
                  Read (Code, Next_IP, 16, Offset);
                  if Offset = Missing then
                     return;
                  end if;
                  Destination := Offset;
            end case;

            if Class = 38 then
               Inst.Op := Branch;
            else
               Read (Code, Next_IP, 1, Part);
               if Part = Missing then
                  return;
               end if;
               Inst.Op := (if Part = 0 then Branch_True else Branch_False);
            end if;

         when others =>
            Class_End := Next_IP;
            Decode_Stack (Code, Next_IP, Class, Inst, Result);
            if Result = Unsupported_Instruction
              and then Class
                       in 2#000101#
                        | 2#000111#
                        | 2#001001#
                        | 2#001011#
                        | 2#1100#
                        | 2#001110#
                        | 2#010101#
                        | 2#101101#
                        | 2#101110#
                        | 2#101111#
                        | 2#111001#
                        | 2#0010#
                        | 2#1010#
                        | 2#100011#
                        | 2#110011#
                        | 2#111011#
                        | 2#011001#
                        | 2#100101#
                        | 2#101011#
                        | 2#011011#
                        | 2#110111#
                        | 2#100111#
                        | 2#010111#
                        | 2#001111#
                        | 2#011111#
                        | 2#110101#
                        | 2#001101#
            then
               Next_IP := Class_End;
               Decode_Extended_Stack
                 (Code,
                  Next_IP,
                  GDP_Operators.Decode_Class (Class, 6),
                  Inst,
                  Result);
            end if;
            return;
      end case;
      Result := Executed;
   end Decode;

   type Raw_Operand is mod 2**32;
   subtype Operand_Value is Long_Long_Integer range -(2**31) .. 2**32 - 1;
   subtype Word_Count is Positive range 1 .. 2;

   function Words (Kind : Operand_Kind) return Word_Count
   is (if Kind in Ordinal | Integer_Data then 2 else 1);

   function Minimum (Kind : Operand_Kind) return Operand_Value
   is (case Kind is
         when Short_Integer_Data                       => -(2**15),
         when Integer_Data                             => -(2**31),
         when Character_Data | Short_Ordinal | Ordinal => 0);

   function Maximum (Kind : Operand_Kind) return Operand_Value
   is (case Kind is
         when Character_Data     => 2**8 - 1,
         when Short_Integer_Data => 2**15 - 1,
         when Short_Ordinal      => 2**16 - 1,
         when Integer_Data       => 2**31 - 1,
         when Ordinal            => 2**32 - 1);

   function Mask (Kind : Operand_Kind) return Raw_Operand
   is (Raw_Operand (Maximum (Kind) - Minimum (Kind)));

   function Read_Operand
     (Stack : Stack_Array; Top : Natural; Kind : Operand_Kind)
      return Operand_Value
   with Pre => Top in Words (Kind) .. Stack_Capacity;

   function Read_Operand
     (Stack : Stack_Array; Top : Natural; Kind : Operand_Kind)
      return Operand_Value
   is
      Value : Operand_Value;
   begin
      if Words (Kind) = 2 then
         Value :=
           Operand_Value (Stack (Top))
           * 2**16
           + Operand_Value (Stack (Top - 1));
      elsif Kind = Character_Data then
         Value := Operand_Value (Stack (Top) mod 256);
      else
         Value := Operand_Value (Stack (Top));
      end if;
      if Kind in Short_Integer_Data | Integer_Data
        and then Value > Maximum (Kind)
      then
         return Value - (Maximum (Kind) - Minimum (Kind) + 1);
      end if;
      return Value;
   end Read_Operand;

   function Overflow (Kind : Operand_Kind) return Step_Result
   is (case Kind is
         when Character_Data                    => Character_Overflow,
         when Ordinal | Short_Ordinal           => Ordinal_Overflow,
         when Integer_Data | Short_Integer_Data => Integer_Overflow);

   procedure Compute
     (Inst   : Instruction;
      A, B   : Operand_Value;
      Value  : out Operand_Value;
      Result : out Step_Result);

   procedure Compute
     (Inst   : Instruction;
      A, B   : Operand_Value;
      Value  : out Operand_Value;
      Result : out Step_Result)
   is
      Wide : Long_Long_Integer;
      Bits : Raw_Operand;
      X    : constant Raw_Operand := Raw_Operand'Mod (A);
      Y    : constant Raw_Operand := Raw_Operand'Mod (B);
   begin
      Value := 0;
      Result := Executed;
      case Inst.Op is
         when Zero                                                 =>
            Wide := 0;

         when One                                                  =>
            Wide := 1;

         when Save | Move | Convert                                =>
            Wide := A;

         when Increment                                            =>
            Wide := A + 1;

         when Decrement                                            =>
            Wide := A - 1;

         when Negate                                               =>
            Wide := -A;

         when Add                                                  =>
            Wide := B + A;

         when Subtract                                             =>
            Wide := B - A;

         when Multiply                                             =>
            if A > 0 and then B > Maximum (Inst.Target) / A then
               Result := Overflow (Inst.Target);
               return;
            end if;
            Wide := B * A;

         when Divide | Remainder_Of                                =>
            if A = 0 then
               Result := Division_By_Zero;
               return;
            end if;
            Wide := (if Inst.Op = Divide then B / A else B rem A);

         when Equal                                                =>
            Wide := Boolean'Pos (A = B);

         when Not_Equal                                            =>
            Wide := Boolean'Pos (A /= B);

         when Less                                                 =>
            Wide := Boolean'Pos (A < B);

         when Less_Or_Equal                                        =>
            Wide := Boolean'Pos (A <= B);

         when Equal_Zero                                           =>
            Wide := Boolean'Pos (A = 0);

         when Not_Equal_Zero                                       =>
            Wide := Boolean'Pos (A /= 0);

         when Positive_Value                                       =>
            Wide := Boolean'Pos (A > 0);

         when Negative_Value                                       =>
            Wide := Boolean'Pos (A < 0);

         when Significant_Bit                                      =>
            Bits := X;
            Wide := 0;
            if Bits = 0 then
               Wide := Operand_Value (Words (Inst.Source)) * 16;
            else
               for N in 1 .. 31 loop
                  pragma Loop_Invariant (Wide = Operand_Value (N) - 1);
                  exit when Bits = 1;
                  Bits := Bits / 2;
                  Wide := Wide + 1;
               end loop;
            end if;

         when Complement | Bit_And | Bit_Or | Bit_Xor | Equivalent =>
            Bits :=
              (case Inst.Op is
                 when Complement => not X,
                 when Bit_And    => X and Y,
                 when Bit_Or     => X or Y,
                 when Bit_Xor    => X xor Y,
                 when others     => not (X xor Y));
            Wide := Operand_Value (Bits and Mask (Inst.Target));

         when Unsupported
            | Branch
            | Branch_True
            | Branch_False
            | Branch_Indirect                                      =>
            Result := Unsupported_Instruction;
            return;
      end case;
      if Wide not in Minimum (Inst.Target) .. Maximum (Inst.Target) then
         Result := Overflow (Inst.Target);
         return;
      end if;
      Value := Wide;
   end Compute;

   function Fault_Bytes
     (Value : Operand_Value; Count : Word_Count) return Fault_Item;

   function Fault_Bytes
     (Value : Operand_Value; Count : Word_Count) return Fault_Item
   is
      Bytes   : Fault_Item := [others => 0];
      Encoded : constant Raw_Operand := Raw_Operand'Mod (Value);
   begin
      for Index in 0 .. 2 * Count - 1 loop
         Bytes (Index) :=
           Byte'Mod
             (Interfaces.Shift_Right
                (Interfaces.Unsigned_32 (Encoded), 8 * Index));
      end loop;
      return Bytes;
   end Fault_Bytes;

   procedure Step
     (Code   : Byte_Array;
      State  : in out Machine;
      Result : out Step_Result;
      Fault  : out Instruction_Fault)
   is
      Inst          : Instruction;
      Next_IP       : Bit_Address;
      Destination   : Integer;
      Branch_Target : Operand_Value;
      Depth         : constant Natural := State.Depth;
      Pop_Words     : Natural range 0 .. 4;
      Push_Words    : Natural range 0 .. 2;
      Source_Size   : Word_Count;
      Take_Branch   : Boolean := False;
      A, B          : Operand_Value := 0;
      Value         : Operand_Value;
      Encoded       : Raw_Operand;
      Base          : Natural;
   begin
      Fault := (others => <>);
      Decode (Code, State.IP, Next_IP, Inst, Destination, Result);
      if Result /= Executed then
         return;
      end if;

      if Inst.Stack_Operator /= GDP_Operators.No_Operator then
         if Next_IP = Bit_Address'Last then
            Result := Instruction_Pointer_Overflow;
         else
            if Integer_Stack.Supports (Inst.Stack_Operator) then
               Integer_Stack.Execute
                 (Inst.Stack_Operator, Inst.Reversed, State, Result);
               if Result in Integer_Overflow | Integer_Underflow then
                  Fault.Consumed_Words :=
                    (if Inst.Stack_Operator
                       = GDP_Operators.Move_In_Range_Short_Integer
                     then 3
                     else 6);
               end if;
            else
               Wide_Stack.Execute
                 (Inst.Stack_Operator, Inst.Reversed, State, Result, Fault);
            end if;
            if Result = Executed then
               State.IP := Next_IP;
            end if;
         end if;
         return;
      end if;

      Source_Size := Words (Inst.Source);
      case Inst.Op is
         when Unsupported         =>
            Result := Unsupported_Instruction;
            return;

         when Zero | One | Branch =>
            Pop_Words := 0;

         when Bit_And
            | Bit_Or
            | Bit_Xor
            | Equivalent
            | Add
            | Subtract
            | Multiply
            | Divide
            | Remainder_Of
            | Equal
            | Not_Equal
            | Less
            | Less_Or_Equal       =>
            Pop_Words := Source_Size * 2;

         when Save
            | Move
            | Convert
            | Increment
            | Decrement
            | Negate
            | Significant_Bit
            | Complement
            | Equal_Zero
            | Not_Equal_Zero
            | Positive_Value
            | Negative_Value
            | Branch_True
            | Branch_False
            | Branch_Indirect     =>
            Pop_Words := Source_Size;
      end case;
      Push_Words :=
        (if Inst.Op in Branch .. Branch_Indirect
         then 0
         else Words (Inst.Target));

      if Depth < Pop_Words then
         Result := Stack_Underflow;
         return;
      end if;
      Base := (if Inst.Op = Save then Depth else Depth - Pop_Words);
      if Base + Push_Words > State.Limit then
         Result := Stack_Overflow;
         return;
      end if;

      if Pop_Words > 0 then
         A := Read_Operand (State.Stack, Depth, Inst.Source);
         if Pop_Words = Source_Size * 2 then
            B := Read_Operand (State.Stack, Depth - Source_Size, Inst.Source);
            if Inst.Reversed then
               Value := A;
               A := B;
               B := Value;
            end if;
         end if;
      end if;

      Branch_Target := Operand_Value (Destination);
      if Inst.Op = Branch then
         Take_Branch := True;
      elsif Inst.Op = Branch_Indirect then
         Take_Branch := True;
         Branch_Target := A;
      elsif Inst.Op in Branch_True | Branch_False then
         Take_Branch := (A mod 2 = 1) = (Inst.Op = Branch_True);
      end if;

      if Take_Branch then
         if Branch_Target not in 0 .. Operand_Value (Bit_Address'Last - 1) then
            Fault.Consumed_Words := Pop_Words;
            Result := Instruction_Pointer_Overflow;
            return;
         elsif Branch_Target >= Operand_Value (Code'Length * 8) then
            Fault.Consumed_Words := Pop_Words;
            Result := Branch_Out_Of_Range;
            return;
         end if;
         Next_IP := Bit_Address (Branch_Target);
      elsif Next_IP = Bit_Address'Last then
         Result := Instruction_Pointer_Overflow;
         return;
      end if;

      if Push_Words > 0 then
         Compute (Inst, A, B, Value, Result);
         if Result /= Executed then
            if Result = Division_By_Zero then
               Fault.Second := Fault_Bytes (A, Source_Size);
               Fault.First := Fault_Bytes (B, Source_Size);
            elsif Result
                  in Integer_Overflow
                   | Ordinal_Overflow
                   | Integer_Underflow
                   | Character_Overflow
            then
               Fault.Consumed_Words := Pop_Words;
               if Inst.Op = Convert then
                  Fault.First := Fault_Bytes (A, Source_Size);
               end if;
            end if;
            return;
         end if;
         Encoded := Raw_Operand'Mod (Value);
         State.Stack (Base + 1) := Stack_Word'Mod (Encoded);
         if Push_Words = 2 then
            State.Stack (Base + 2) := Stack_Word (Encoded / 2**16);
         end if;
      end if;
      State.Depth := Base + Push_Words;
      State.IP := Next_IP;
   end Step;
   procedure Step
     (Code : Byte_Array; State : in out Machine; Result : out Step_Result)
   is
      Unused_Fault : Instruction_Fault;
   begin
      Step (Code, State, Result, Unused_Fault);
   end Step;
end GDP;
