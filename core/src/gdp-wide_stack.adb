--  SPDX-License-Identifier: Apache-2.0

with Interfaces; use Interfaces;
with GDP.Floating_Point;

package body GDP.Wide_Stack
  with SPARK_Mode
is
   use GDP_Operators;
   use type Floating_Point.Encoding;

   subtype Word_Count is Positive range 2 .. 5
   with Static_Predicate => Word_Count in 2 | 4 | 5;
   type Float_Words is array (Positive range 1 .. 5) of Stack_Word;
   Zero          : constant Float_Words := [others => 0];
   Sign_Bit      : constant Stack_Word := 16#8000#;
   Extended_Bias : constant := 16_383;

   type Action is
     (Unsupported,
      Move,
      Clear,
      Save,
      Negate,
      Magnitude,
      Equal,
      Less,
      Less_Or_Equal,
      Equal_Zero,
      Positive_Value,
      Negative_Value,
      Widen_Ordinal,
      Widen_Integer,
      Widen_Real,
      Add,
      Subtract,
      Multiply,
      Divide,
      Remainder,
      Square_Root,
      Narrow_Ordinal,
      Narrow_Integer,
      Narrow_Short_Real,
      Narrow_Real);

   type Stack_Operation is record
      Kind         : Action;
      Width        : Word_Count;
      Second_Width : Word_Count := 2;
   end record;

   function Describe (Operator : Operator_Id) return Stack_Operation
   is (case Operator is
         when Move_Real                               =>
           (Move, 4, Second_Width => <>),
         when Move_Temporary_Real                     =>
           (Move, 5, Second_Width => <>),
         when Zero_Real                               =>
           (Clear, 4, Second_Width => <>),
         when Zero_Temporary_Real                     =>
           (Clear, 5, Second_Width => <>),
         when Save_Real                               =>
           (Save, 4, Second_Width => <>),
         when Save_Temporary_Real                     =>
           (Save, 5, Second_Width => <>),
         when Negate_Short_Real                       =>
           (Negate, 2, Second_Width => <>),
         when Negate_Real                             =>
           (Negate, 4, Second_Width => <>),
         when Negate_Temporary_Real                   =>
           (Negate, 5, Second_Width => <>),
         when Absolute_Value_Short_Real               =>
           (Magnitude, 2, Second_Width => <>),
         when Absolute_Value_Real                     =>
           (Magnitude, 4, Second_Width => <>),
         when Absolute_Value_Temporary_Real           =>
           (Magnitude, 5, Second_Width => <>),
         when Equal_Short_Real                        =>
           (Equal, 2, Second_Width => <>),
         when Equal_Real                              =>
           (Equal, 4, Second_Width => <>),
         when Equal_Temporary_Real                    =>
           (Equal, 5, Second_Width => <>),
         when Less_Than_Short_Real                    =>
           (Less, 2, Second_Width => <>),
         when Less_Than_Real                          =>
           (Less, 4, Second_Width => <>),
         when Less_Than_Temporary_Real                =>
           (Less, 5, Second_Width => <>),
         when Less_Than_Or_Equal_Short_Real           =>
           (Less_Or_Equal, 2, Second_Width => <>),
         when Less_Than_Or_Equal_Real                 =>
           (Less_Or_Equal, 4, Second_Width => <>),
         when Less_Than_Or_Equal_Temporary_Real       =>
           (Less_Or_Equal, 5, Second_Width => <>),
         when Equal_Zero_Short_Real                   =>
           (Equal_Zero, 2, Second_Width => <>),
         when Equal_Zero_Real                         =>
           (Equal_Zero, 4, Second_Width => <>),
         when Equal_Zero_Temporary_Real               =>
           (Equal_Zero, 5, Second_Width => <>),
         when Positive_Short_Real                     =>
           (Positive_Value, 2, Second_Width => <>),
         when Positive_Real                           =>
           (Positive_Value, 4, Second_Width => <>),
         when Positive_Temporary_Real                 =>
           (Positive_Value, 5, Second_Width => <>),
         when Negative_Short_Real                     =>
           (Negative_Value, 2, Second_Width => <>),
         when Negative_Real                           =>
           (Negative_Value, 4, Second_Width => <>),
         when Negative_Temporary_Real                 =>
           (Negative_Value, 5, Second_Width => <>),
         when Convert_Ordinal_To_Temporary_Real       =>
           (Widen_Ordinal, 2, Second_Width => <>),
         when Convert_Integer_To_Temporary_Real       =>
           (Widen_Integer, 2, Second_Width => <>),
         when Convert_Short_Real_To_Temporary_Real    =>
           (Widen_Real, 2, Second_Width => <>),
         when Convert_Real_To_Temporary_Real          =>
           (Widen_Real, 4, Second_Width => <>),
         when Add_Short_Real                          => (Add, 2, 2),
         when Subtract_Short_Real                     => (Subtract, 2, 2),
         when Multiply_Short_Real                     => (Multiply, 2, 2),
         when Divide_Short_Real                       => (Divide, 2, 2),
         when Add_Short_Real_To_Temporary_Real        => (Add, 2, 5),
         when Subtract_Short_Real_From_Temporary_Real => (Subtract, 2, 5),
         when Multiply_Short_Real_By_Temporary_Real   => (Multiply, 2, 5),
         when Divide_Short_Real_Into_Temporary_Real   => (Divide, 2, 5),
         when Add_Temporary_Real_To_Short_Real        => (Add, 5, 2),
         when Subtract_Temporary_Real_From_Short_Real => (Subtract, 5, 2),
         when Multiply_Temporary_Real_By_Short_Real   => (Multiply, 5, 2),
         when Divide_Temporary_Real_Into_Short_Real   => (Divide, 5, 2),
         when Add_Real                                => (Add, 4, 4),
         when Subtract_Real                           => (Subtract, 4, 4),
         when Multiply_Real                           => (Multiply, 4, 4),
         when Divide_Real                             => (Divide, 4, 4),
         when Add_Real_To_Temporary_Real              => (Add, 4, 5),
         when Subtract_Real_From_Temporary_Real       => (Subtract, 4, 5),
         when Multiply_Real_By_Temporary_Real         => (Multiply, 4, 5),
         when Divide_Real_Into_Temporary_Real         => (Divide, 4, 5),
         when Add_Temporary_Real_To_Real              => (Add, 5, 4),
         when Subtract_Temporary_Real_From_Real       => (Subtract, 5, 4),
         when Multiply_Temporary_Real_By_Real         => (Multiply, 5, 4),
         when Divide_Temporary_Real_Into_Real         => (Divide, 5, 4),
         when Add_Temporary_Real                      => (Add, 5, 5),
         when Subtract_Temporary_Real                 => (Subtract, 5, 5),
         when Multiply_Temporary_Real                 => (Multiply, 5, 5),
         when Divide_Temporary_Real                   => (Divide, 5, 5),
         when Remainder_Temporary_Real                => (Remainder, 5, 5),
         when Square_Root_Temporary_Real              =>
           (Square_Root, 5, Second_Width => <>),
         when Convert_Temporary_Real_To_Ordinal       =>
           (Narrow_Ordinal, 5, Second_Width => <>),
         when Convert_Temporary_Real_To_Integer       =>
           (Narrow_Integer, 5, Second_Width => <>),
         when Convert_Temporary_Real_To_Short_Real    =>
           (Narrow_Short_Real, 5, Second_Width => <>),
         when Convert_Temporary_Real_To_Real          =>
           (Narrow_Real, 5, Second_Width => <>),
         when others                                  =>
           (Unsupported, 2, Second_Width => <>));

   function Supports (Operator : Operator_Id) return Boolean
   is (Describe (Operator).Kind /= Unsupported);

   function Read_Operand
     (Stack : Stack_Array; Depth : Natural; Width : Word_Count)
      return Float_Words
   with Pre => Depth in Width .. Stack_Capacity;

   function Read_Operand
     (Stack : Stack_Array; Depth : Natural; Width : Word_Count)
      return Float_Words
   is
      Value : Float_Words := Zero;
   begin
      for Index in 1 .. Width loop
         Value (Index) := Stack (Depth - Width + Index);
      end loop;
      return Value;
   end Read_Operand;

   function Is_Zero (Value : Float_Words; Width : Word_Count) return Boolean
   is ((Value (Width) and not Sign_Bit) = 0
       and then (for all Index in 1 .. Width - 1 => Value (Index) = 0));

   function Encoded_Exponent
     (Value : Float_Words; Width : Word_Count) return Stack_Word
   is ((Value (Width) and not Sign_Bit)
       / (case Width is
            when 2 => 128,
            when 4 => 16,
            when 5 => 1));

   function Valid
     (Value : Float_Words; Width : Word_Count; Require_Normalized : Boolean)
      return Boolean
   with
     Post =>
       (if Valid'Result and Width = 5
        then (Value (5) and not Sign_Bit) < 16#7FFF#);

   function Valid
     (Value : Float_Words; Width : Word_Count; Require_Normalized : Boolean)
      return Boolean
   is
      Exponent_Max : constant Stack_Word :=
        (case Width is
           when 2 => 16#FF#,
           when 4 => 16#7FF#,
           when 5 => 16#7FFF#);
      Exponent     : constant Stack_Word := Encoded_Exponent (Value, Width);
   begin
      --  NaN, infinity, denormal and pseudo-denormal operands fault.
      if Exponent = 0 then
         return Is_Zero (Value, Width);
      end if;

      return
        Exponent /= Exponent_Max
        and then (not Require_Normalized
                  or else Width /= 5
                  or else (Value (4) and Sign_Bit) /= 0);
   end Valid;

   function Pack_Extended
     (Significand : Unsigned_64; Sign_And_Exponent : Stack_Word)
      return Float_Words
   is [Stack_Word'Mod (Significand),
       Stack_Word'Mod (Shift_Right (Significand, 16)),
       Stack_Word'Mod (Shift_Right (Significand, 32)),
       Stack_Word'Mod (Shift_Right (Significand, 48)),
       Sign_And_Exponent];

   function Widen_Discrete
     (Value : Float_Words; Signed_Input : Boolean) return Float_Words;

   function Widen_Discrete
     (Value : Float_Words; Signed_Input : Boolean) return Float_Words
   is
      Raw            : constant Unsigned_32 :=
        Shift_Left (Unsigned_32 (Value (2)), 16) or Unsigned_32 (Value (1));
      Sign           : constant Stack_Word :=
        (if Signed_Input then Value (2) and Sign_Bit else 0);
      Absolute_Value : constant Unsigned_32 :=
        (if Sign = 0 then Raw else -Raw);
   begin
      if Absolute_Value = 0 then
         return Zero;
      end if;

      for Bit in reverse 0 .. 31 loop
         if Shift_Right (Absolute_Value, Bit) /= 0 then
            return
              Pack_Extended
                (Shift_Left (Unsigned_64 (Absolute_Value), 63 - Bit),
                 Sign or Stack_Word (Extended_Bias + Bit));
         end if;
      end loop;
      return Zero;
   end Widen_Discrete;

   function Widen_Floating
     (Value : Float_Words; Width : Word_Count) return Float_Words
   with
     Pre  => Width in 2 | 4,
     Post => (Widen_Floating'Result (5) and not Sign_Bit) < 16#7FFF#;

   function Widen_Floating
     (Value : Float_Words; Width : Word_Count) return Float_Words
   is
      Sign           : constant Stack_Word := Value (Width) and Sign_Bit;
      Exponent       : constant Stack_Word := Encoded_Exponent (Value, Width);
      Fraction_Width : constant Natural := (if Width = 2 then 23 else 52);
      Source_Bias    : constant Stack_Word :=
        (if Width = 2 then 127 else 1_023);
      Integer_Bit    : constant Unsigned_64 := Shift_Left (1, Fraction_Width);
      Raw            : Unsigned_64 := 0;
      Significand    : Unsigned_64;
   begin
      if Exponent = 0 then
         return Pack_Extended (0, Sign);
      end if;

      for Index in 1 .. Width loop
         Raw :=
           Raw or Shift_Left (Unsigned_64 (Value (Index)), 16 * (Index - 1));
      end loop;

      --  Extended format stores the explicit integer bit at position 63.
      Significand :=
        Shift_Left
          ((Raw and (Integer_Bit - 1)) or Integer_Bit, 63 - Fraction_Width);
      return
        Pack_Extended
          (Significand, Sign or (Exponent + Extended_Bias - Source_Bias));
   end Widen_Floating;

   type Ordering is (Smaller, Same, Greater);
   function Compare (A, B : Float_Words; Width : Word_Count) return Ordering;

   function Compare (A, B : Float_Words; Width : Word_Count) return Ordering is
      A_Negative : constant Boolean := (A (Width) and Sign_Bit) /= 0;
      B_Negative : constant Boolean := (B (Width) and Sign_Bit) /= 0;
   begin
      if Is_Zero (A, Width) and then Is_Zero (B, Width) then
         return Same;
      elsif A_Negative /= B_Negative then
         return (if A_Negative then Smaller else Greater);
      end if;

      for Index in reverse 1 .. Width loop
         if A (Index) /= B (Index) then
            return
              (if (A (Index) < B (Index)) /= A_Negative
               then Smaller
               else Greater);
         end if;
      end loop;
      return Same;
   end Compare;

   function Unpack
     (Words : Float_Words; Width : Word_Count) return Floating_Point.Number
   with
     Pre  => Width /= 5 or else (Words (5) and not Sign_Bit) < 16#7FFF#,
     Post =>
       Unpack'Result.Significand = 0
       or else Unpack'Result.Significand >= 2**63;

   function Unpack
     (Words : Float_Words; Width : Word_Count) return Floating_Point.Number
   is
      Raw         : constant Float_Words :=
        (if Width = 5 then Words else Widen_Floating (Words, Width));
      Significand : Unsigned_64 := 0;
      Exponent    : constant Integer :=
        Integer (Raw (5) and not Sign_Bit) - Extended_Bias;
   begin
      for Index in 1 .. 4 loop
         Significand :=
           Significand
           or Shift_Left (Unsigned_64 (Raw (Index)), 16 * (Index - 1));
      end loop;

      if Significand /= 0 then
         for Adjustment in 0 .. 63 loop
            if Significand >= 2**63 then
               return
                 ((Raw (5) and Sign_Bit) /= 0,
                  Exponent - Adjustment,
                  Significand);
            end if;
            Significand := Shift_Left (Significand, 1);
         end loop;
      end if;
      return (Negative => (Raw (5) and Sign_Bit) /= 0, others => <>);
   end Unpack;

   function Pack
     (Value : Floating_Point.Number; Format : Floating_Point.Encoding)
      return Float_Words
   with
     Pre =>
       (if Format = Floating_Point.Temporary_Real and Value.Significand /= 0
        then Value.Exponent >= -Extended_Bias);

   function Pack
     (Value : Floating_Point.Number; Format : Floating_Point.Encoding)
      return Float_Words
   is
      use Floating_Point;
      Sign : constant Stack_Word := (if Value.Negative then Sign_Bit else 0);
      Bits : constant Unsigned_64 := Value.Significand;
      Top  : Stack_Word;
   begin
      case Format is
         when Temporary_Real           =>
            return
              Pack_Extended
                (Bits,
                 Sign
                 or (if Bits = 0
                     then 0
                     else Stack_Word (Value.Exponent + Extended_Bias)));

         when Real                     =>
            Top := Stack_Word'Mod (Shift_Right (Bits, 48));
            return
              [Stack_Word'Mod (Bits),
               Stack_Word'Mod (Shift_Right (Bits, 16)),
               Stack_Word'Mod (Shift_Right (Bits, 32)),
               Sign
               or Top
               or (if Value.Exponent = Zero_Exponent
                   then 0
                   else Stack_Word'Mod ((Value.Exponent + 1_023) * 16)),
               0];

         when Short_Real               =>
            Top := Stack_Word'Mod (Shift_Right (Bits, 16));
            return
              [Stack_Word'Mod (Bits),
               Sign
               or Top
               or (if Value.Exponent = Zero_Exponent
                   then 0
                   else Stack_Word'Mod ((Value.Exponent + 127) * 128)),
               0,
               0,
               0];

         when Ordinal | Signed_Integer =>
            return
              [Stack_Word'Mod (Bits),
               Stack_Word'Mod (Shift_Right (Bits, 16)),
               0,
               0,
               0];
      end case;
   end Pack;

   function Fault_Bytes (Words : Float_Words) return Fault_Item;

   function Fault_Bytes (Words : Float_Words) return Fault_Item is
      Bytes : Fault_Item := [others => 0];
   begin
      for Index in Words'Range loop
         Bytes (2 * (Index - 1)) := Byte'Mod (Words (Index));
         Bytes (2 * (Index - 1) + 1) := Byte (Words (Index) / 256);
      end loop;
      return Bytes;
   end Fault_Bytes;

   procedure Evaluate
     (Op            : Stack_Operation;
      A, B          : Float_Words;
      Mode          : Stack_Word;
      Inexact_Fault : Boolean;
      Words         : out Float_Words;
      Result        : out Step_Result;
      Fault         : in out Instruction_Fault)
   with Pre => Op.Kind in Add .. Narrow_Real;

   procedure Evaluate
     (Op            : Stack_Operation;
      A, B          : Float_Words;
      Mode          : Stack_Word;
      Inexact_Fault : Boolean;
      Words         : out Float_Words;
      Result        : out Step_Result;
      Fault         : in out Instruction_Fault)
   is
      use Floating_Point;
      Strict             : constant Boolean :=
        Op.Kind
        in Divide | Remainder | Square_Root | Narrow_Ordinal .. Narrow_Real;
      Binary             : constant Boolean := Op.Kind in Add .. Remainder;
      Format             : constant Encoding :=
        (case Op.Kind is
           when Narrow_Ordinal    => Ordinal,
           when Narrow_Integer    => Signed_Integer,
           when Narrow_Short_Real => Short_Real,
           when Narrow_Real       => Real,
           when others            => Temporary_Real);
      Left, Right, Value : Number;
      Exceptional        : Exceptional_Result;
   begin
      Words := Zero;
      if not Valid (A, Op.Width, Strict)
        or else (Binary and then not Valid (B, Op.Second_Width, False))
      then
         Result := Floating_Point_Domain_Error;
         return;
      end if;

      Left := Unpack (A, Op.Width);
      if Op.Kind in Divide | Remainder and then Left.Significand < 2**63 then
         Result := Floating_Point_Domain_Error;
         return;
      end if;

      if Format = Temporary_Real then
         if Binary then
            Right := Unpack (B, Op.Second_Width);
         end if;
         Calculate
           ((case Op.Kind is
               when Add       => Floating_Point.Add,
               when Subtract  => Floating_Point.Subtract,
               when Multiply  => Floating_Point.Multiply,
               when Divide    => Floating_Point.Divide,
               when Remainder => Floating_Point.Remainder,
               when others    => Floating_Point.Square_Root),
            Left,
            Right,
            Mode,
            Inexact_Fault,
            Value,
            Exceptional,
            Result);
      else
         Convert
           (Left, Format, Mode, Inexact_Fault, Value, Exceptional, Result);
      end if;

      if Result = Executed then
         Words := Pack (Value, Format);
      elsif Result /= Floating_Point_Domain_Error then
         Fault.First :=
           Fault_Bytes
             (Pack_Extended
                (Exceptional.Significand, Exceptional.Sign_And_Exponent));
         Fault.Consumed_Words :=
           Op.Width + (if Binary then Op.Second_Width else 0);
         Fault.Inexact := Exceptional.Inexact;
      end if;
   end Evaluate;

   procedure Execute
     (Operator : GDP_Operators.Operator_Id;
      Reversed : Boolean;
      State    : in out Machine;
      Result   : out Step_Result;
      Fault    : out Instruction_Fault)
   is
      Op           : constant Stack_Operation := Describe (Operator);
      Width        : constant Word_Count := Op.Width;
      Comparison   : constant Boolean := Op.Kind in Equal .. Negative_Value;
      Binary       : constant Boolean :=
        Op.Kind in Equal .. Less_Or_Equal | Add .. Remainder;
      Second_Width : constant Word_Count :=
        (if Comparison then Width else Op.Second_Width);
      Top_Width    : constant Word_Count :=
        (if Binary and then Reversed then Second_Width else Width);
      Source_Words : constant Natural :=
        (if Binary
         then Width + Second_Width
         elsif Op.Kind = Clear
         then 0
         else Width);
      Target_Words : constant Natural :=
        (case Op.Kind is
           when Equal
              | Less
              | Less_Or_Equal
              | Equal_Zero
              | Positive_Value
              | Negative_Value                                         => 1,
           when Widen_Ordinal
              | Widen_Integer
              | Widen_Real
              | Add
              | Subtract
              | Multiply
              | Divide
              | Remainder
              | Square_Root                                            => 5,
           when Narrow_Ordinal | Narrow_Integer | Narrow_Short_Real    => 2,
           when Narrow_Real                                            => 4,
           when Unsupported | Move | Clear | Save | Negate | Magnitude =>
             Width);
      Base         : Natural;
      A, B         : Float_Words := Zero;
      Words        : Float_Words;
      Relation     : Ordering;
      Match        : Boolean;
   begin
      Fault := (others => <>);
      if Op.Kind = Unsupported then
         Result := Unsupported_Instruction;
         return;
      elsif State.Depth < Source_Words then
         Result := Stack_Underflow;
         return;
      end if;

      Base :=
        (if Op.Kind = Save then State.Depth else State.Depth - Source_Words);
      if Base + Target_Words > State.Limit then
         Result := Stack_Overflow;
         return;
      end if;

      case Op.Kind is
         when Unsupported =>
            Result := Unsupported_Instruction;
            return;

         when Move        =>
            Result := Executed;
            return;

         when Clear       =>
            null;

         when others      =>
            pragma Assert (State.Depth >= Top_Width);
            A := Read_Operand (State.Stack, State.Depth, Top_Width);
      end case;

      if Binary then
         pragma Assert (State.Depth >= Width + Second_Width);
         if Reversed then
            B := A;
            A := Read_Operand (State.Stack, State.Depth - Top_Width, Width);
         else
            B := Read_Operand (State.Stack, State.Depth - Width, Second_Width);
         end if;
      end if;

      if (Comparison or else Op.Kind in Negate | Magnitude | Widen_Real)
        and then (not Valid (A, Width, Comparison)
                  or else (Binary and then not Valid (B, Width, Comparison)))
      then
         Fault.Second := Fault_Bytes (A);
         Fault.First := Fault_Bytes (B);
         Result := Floating_Point_Domain_Error;
         return;
      end if;

      if Op.Kind = Negate then
         A (Width) := A (Width) xor Sign_Bit;
      elsif Op.Kind = Magnitude then
         A (Width) := A (Width) and not Sign_Bit;
      elsif Op.Kind = Widen_Real then
         A := Widen_Floating (A, Width);
      elsif Op.Kind in Widen_Ordinal | Widen_Integer then
         A := Widen_Discrete (A, Op.Kind = Widen_Integer);
      elsif Comparison then
         Relation := Compare (A, B, Width);
         Match :=
           (case Op.Kind is
              when Equal | Equal_Zero    => Relation = Same,
              when Less | Negative_Value => Relation = Smaller,
              when Less_Or_Equal         => Relation /= Greater,
              when Positive_Value        => Relation = Greater,
              when others                => False);
         A (1) := (if Match then 1 else 0);
      elsif Op.Kind in Add .. Narrow_Real then
         Evaluate
           (Op,
            A,
            B,
            State.Context_Mode,
            State.Inexact_Fault_Enabled,
            Words,
            Result,
            Fault);
         if Result = Floating_Point_Domain_Error then
            Fault.Second := Fault_Bytes (A);
            Fault.First := Fault_Bytes (B);
            return;
         elsif Result /= Executed then
            return;
         end if;
         A := Words;
      end if;

      for Index in 1 .. Target_Words loop
         pragma Loop_Invariant (Base + Target_Words <= Stack_Capacity);
         State.Stack (Base + Index) := A (Index);
      end loop;
      State.Depth := Base + Target_Words;
      Result := Executed;
   end Execute;
   procedure Execute
     (Operator : GDP_Operators.Operator_Id;
      Reversed : Boolean;
      State    : in out Machine;
      Result   : out Step_Result)
   is
      Unused_Fault : Instruction_Fault;
   begin
      Execute (Operator, Reversed, State, Result, Unused_Fault);
   end Execute;
end GDP.Wide_Stack;
