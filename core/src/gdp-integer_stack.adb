--  SPDX-License-Identifier: Apache-2.0

with Interfaces; use Interfaces;

package body GDP.Integer_Stack
  with SPARK_Mode
is
   use GDP_Operators;

   function Supports (Operator : Operator_Id) return Boolean
   is (Operator
       in Extract_Short_Ordinal
        | Insert_Short_Ordinal
        | Extract_Ordinal
        | Insert_Ordinal
        | Index_Ordinal
        | Move_In_Range_Short_Integer
        | Move_In_Range_Integer);

   subtype Word_Count is Positive range 1 .. 2;

   function Read_Operand
     (Stack : Stack_Array; Top : Natural; Count : Word_Count)
      return Unsigned_32
   with Pre => Top in Count .. Stack_Capacity;

   function Read_Operand
     (Stack : Stack_Array; Top : Natural; Count : Word_Count)
      return Unsigned_32 is
   begin
      if Count = 1 then
         return Unsigned_32 (Stack (Top));
      end if;
      return
        Unsigned_32 (Stack (Top - 1))
        + Shift_Left (Unsigned_32 (Stack (Top)), 16);
   end Read_Operand;

   function Signed_Value
     (Value : Unsigned_32; Count : Word_Count) return Long_Long_Integer;

   function Signed_Value
     (Value : Unsigned_32; Count : Word_Count) return Long_Long_Integer
   is
      Sign_Bit : constant Unsigned_32 := Shift_Left (1, Count * 16 - 1);
   begin
      if (Value and Sign_Bit) /= 0 then
         return Long_Long_Integer (Value) - 2**(Count * 16);
      end if;
      return Long_Long_Integer (Value);
   end Signed_Value;

   --  The field specifier uses the low four or five bits of each byte.
   --  Bits past the end of the operand wrap to its least significant end.
   function Bit_Field
     (Specifier, Source, Destination : Unsigned_32;
      Count                          : Word_Count;
      Inserting                      : Boolean) return Unsigned_32;

   function Bit_Field
     (Specifier, Source, Destination : Unsigned_32;
      Count                          : Word_Count;
      Inserting                      : Boolean) return Unsigned_32
   is
      Width  : constant Positive := Count * 16;
      Start  : constant Natural := Natural (Specifier mod 32) mod Width;
      Length : constant Positive :=
        Natural (Shift_Right (Specifier, 8)) mod Width + 1;
      Value  : Unsigned_32 := (if Inserting then Destination else 0);
   begin
      for Offset in 0 .. Length - 1 loop
         declare
            Field_Bit  : constant Natural := (Start + Offset) mod Width;
            Source_Bit : constant Natural :=
              (if Inserting then Offset else Field_Bit);
            Target_Bit : constant Natural :=
              (if Inserting then Field_Bit else Offset);
            Mask       : constant Unsigned_32 := Shift_Left (1, Target_Bit);
         begin
            if (Shift_Right (Source, Source_Bit) and 1) /= 0 then
               Value := Value or Mask;
            else
               Value := Value and not Mask;
            end if;
         end;
      end loop;
      return Value;
   end Bit_Field;

   function Insert_Field
     (Specifier, Source, Destination : Unsigned_32; Short : Boolean)
      return Unsigned_32
   is (Bit_Field
         (Specifier,
          Source,
          Destination,
          (if Short then 1 else 2),
          Inserting => True));

   function Array_Index (Base, Index : Unsigned_32) return Unsigned_32;

   function Array_Index (Base, Index : Unsigned_32) return Unsigned_32 is
      Scaled       : constant Unsigned_32 :=
        Shift_Left (Index, Natural (Base and 15));
      Selector     : constant Unsigned_32 := Shift_Right (Base, 16);
      Environment  : constant Unsigned_32 := Selector and 3;
      Access_Index : constant Unsigned_32 :=
        (Shift_Right (Selector, 2) + Shift_Right (Scaled, 11)) mod 2**14;
   begin
      return
        Shift_Left (Access_Index * 4 + Environment, 16)
        + (Scaled and (2**11 - 1));
   end Array_Index;

   procedure Execute
     (Operator : GDP_Operators.Operator_Id;
      Reversed : Boolean;
      State    : in out Machine;
      Result   : out Step_Result)
   is
      Count                       : constant Word_Count :=
        (if Operator
            in Extract_Short_Ordinal
             | Insert_Short_Ordinal
             | Move_In_Range_Short_Integer
         then 1
         else 2);
      Range_Check                 : constant Boolean :=
        Operator in Move_In_Range_Short_Integer | Move_In_Range_Integer;
      Inserting                   : constant Boolean :=
        Operator in Insert_Short_Ordinal | Insert_Ordinal;
      First_Words                 : constant Positive :=
        (if Range_Check
         then 2 * Count
         elsif Operator = Index_Ordinal
         then Count
         else 1);
      Source_Words                : constant Natural :=
        First_Words + Count + (if Inserting then Count else 0);
      Depth                       : constant Natural := State.Depth;
      First_Top, Second_Top, Base : Natural;
      First, Second, Value        : Unsigned_32;
   begin
      if not Supports (Operator) then
         Result := Unsupported_Instruction;
         return;
      elsif Depth < Source_Words then
         Result := Stack_Underflow;
         return;
      end if;

      First_Top := (if Reversed then Depth - Count else Depth);
      Second_Top := (if Reversed then Depth else Depth - First_Words);
      Base := Depth - Source_Words;
      pragma Assert (Second_Top in Count .. Stack_Capacity);
      Second := Read_Operand (State.Stack, Second_Top, Count);

      if Range_Check then
         pragma Assert (First_Top - Count in Count .. Stack_Capacity);
         pragma Assert (First_Top in Count .. Stack_Capacity);
         declare
            Lower  : constant Long_Long_Integer :=
              Signed_Value
                (Read_Operand (State.Stack, First_Top - Count, Count), Count);
            Upper  : constant Long_Long_Integer :=
              Signed_Value
                (Read_Operand (State.Stack, First_Top, Count), Count);
            Source : constant Long_Long_Integer :=
              Signed_Value (Second, Count);
         begin
            if Source < Lower then
               Result := Integer_Underflow;
               return;
            elsif Source > Upper then
               Result := Integer_Overflow;
               return;
            end if;
         end;
         Value := Second;
      elsif Operator = Index_Ordinal then
         pragma Assert (First_Top in Count .. Stack_Capacity);
         First := Read_Operand (State.Stack, First_Top, Count);
         Value := Array_Index (First, Second);
      else
         pragma Assert (First_Top in 1 .. Stack_Capacity);
         First := Read_Operand (State.Stack, First_Top, 1);
         Value :=
           Bit_Field
             (First,
              Second,
              (if Inserting
               then Read_Operand (State.Stack, Base + Count, Count)
               else 0),
              Count,
              Inserting);
      end if;

      pragma Assert (Base + Count <= Stack_Capacity);
      State.Stack (Base + 1) := Stack_Word'Mod (Value);
      if Count = 2 then
         State.Stack (Base + 2) := Stack_Word (Shift_Right (Value, 16));
      end if;
      State.Depth := Base + Count;
      Result := Executed;
   end Execute;
end GDP.Integer_Stack;
