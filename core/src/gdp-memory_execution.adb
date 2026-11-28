--  SPDX-License-Identifier: Apache-2.0

with GDP.Control_Operators;
with GDP.Process_Operators;
with GDP.Storage_Operators;
with GDP.Wide_Stack;
with GDP_Bit_Streams;
with GDP_Disassembly; use GDP_Disassembly;
with GDP_Operators;   use GDP_Operators;
with Interfaces;      use Interfaces;

package body GDP.Memory_Execution
  with SPARK_Mode
is
   subtype RAM_Index is Natural range 0 .. GDP_Objects.Max_RAM;
   subtype Operand_Number is Positive range 1 .. 3;
   subtype Field_Width is GDP_Bit_Streams.Field_Width range 1 .. 16;
   subtype Displacement is Natural range 0 .. 65_535;
   subtype Access_Selector is Natural range 0 .. 65_535;
   type Indirect_Kind is (None, Operand_Stack, Same_Object, Other_Object);
   type Indirect_Reference is record
      Kind     : Indirect_Kind := None;
      Selector : Access_Selector := 0;
      Offset   : Displacement := 0;
   end record;
   type Reference_Mode is (Scalar, Record_Item, Static_Array, Dynamic_Array);
   type Data_Reference is record
      Mode            : Reference_Mode := Scalar;
      Selector        : Access_Selector := 0;
      Selector_Source : Indirect_Reference;
      Offset          : Displacement := 0;
      Base_Source     : Indirect_Reference;
      Index_Source    : Indirect_Reference;
   end record;
   type Data_References is array (Positive range 1 .. 3) of Data_Reference;
   type Effective_Reference is record
      Ready       : Boolean := False;
      Selector    : Access_Selector := 0;
      Base, Index : Displacement := 0;
   end record;
   type Effective_References is
     array (Positive range 1 .. 3) of Effective_Reference;
   subtype Operand_Bytes is Natural range 1 .. 10;
   subtype Data_Value is Byte_Array (0 .. Operand_Bytes'Last - 1);

   type Location is (Unused, Ref_1, Ref_2, Ref_3, Stack_Top, Stack_Next);
   subtype Explicit_Reference is Location range Ref_1 .. Ref_3;
   subtype Format_Encoding is Natural range 0 .. 15;
   subtype Stack_Format_Length is Positive range 1 .. 4;
   subtype Opcode_Encoding is Natural range 0 .. 31;
   subtype Stack_Code is Byte_Array (0 .. 1);
   type Operand_Locations is array (Positive range 1 .. 3) of Location;

   --  The reference stream always follows the numbered data references.
   Binary_Formats : constant array (Format_Encoding) of Operand_Locations :=
     [0  => [Ref_1, Ref_2, Ref_3],
      1  => [Stack_Top, Ref_1, Ref_1],
      2  => [Ref_1, Stack_Top, Ref_2],
      3  => [Ref_2, Ref_1, Ref_3],
      4  => [Ref_1, Ref_2, Ref_1],
      5  => [Stack_Next, Stack_Top, Ref_1],
      6  => [Ref_1, Stack_Top, Stack_Top],
      7  => [Stack_Top, Stack_Next, Ref_1],
      8  => [Ref_1, Ref_2, Ref_2],
      9  => [Stack_Top, Ref_1, Stack_Top],
      10 => [Ref_1, Stack_Top, Ref_1],
      11 => [Stack_Top, Stack_Next, Stack_Top],
      12 => [Ref_1, Ref_2, Stack_Top],
      13 => [Stack_Next, Stack_Top, Stack_Top],
      14 => [Stack_Top, Ref_1, Ref_2],
      15 => [Ref_2, Ref_1, Stack_Top]];

   function Encode_Stack_Instruction
     (Class         : Class_Info;
      Format        : Format_Encoding;
      Format_Length : Stack_Format_Length;
      Opcode        : Opcode_Encoding) return Stack_Code;

   function Encode_Stack_Instruction
     (Class         : Class_Info;
      Format        : Format_Encoding;
      Format_Length : Stack_Format_Length;
      Opcode        : Opcode_Encoding) return Stack_Code
   is
      Encoding : constant Unsigned_16 :=
        Unsigned_16 (Class.Encoding)
        + Shift_Left (Unsigned_16 (Format), Class.Length)
        + Shift_Left (Unsigned_16 (Opcode), Class.Length + Format_Length);
   begin
      return [Byte'Mod (Encoding), Byte (Shift_Right (Encoding, 8))];
   end Encode_Stack_Instruction;

   function Reference_Number (Item : Explicit_Reference) return Operand_Number
   is (Location'Pos (Item));

   function Words (Size : Operand_Bytes) return Positive
   is ((Size + 1) / 2);

   function Read_Stack
     (Stack : Stack_Array; Top : Natural; Size : Operand_Bytes)
      return Data_Value
   with Pre => Top in Words (Size) .. Stack_Capacity;

   function Read_Stack
     (Stack : Stack_Array; Top : Natural; Size : Operand_Bytes)
      return Data_Value
   is
      Value : Data_Value := [others => 0];
   begin
      for Index in 0 .. Size - 1 loop
         Value (Index) :=
           Byte'Mod
             (Stack (Top - Words (Size) + 1 + Index / 2)
              / 2**(8 * (Index mod 2)));
      end loop;
      return Value;
   end Read_Stack;

   procedure Push
     (State : in out Machine; Value : Data_Value; Size : Operand_Bytes)
   with
     Pre  => State.Depth + Words (Size) <= Stack_Capacity,
     Post =>
       State.Depth = State.Depth'Old + Words (Size)
       and then State.Limit = State.Limit'Old
       and then State.IP = State.IP'Old;

   procedure Push
     (State : in out Machine; Value : Data_Value; Size : Operand_Bytes) is
   begin
      for Index in 0 .. Words (Size) - 1 loop
         State.Stack (State.Depth + Index + 1) :=
           Stack_Word (Value (Index * 2))
           + Stack_Word (Value (Index * 2 + 1)) * 256;
      end loop;
      State.Depth := State.Depth + Words (Size);
   end Push;

   function Supports (Name : Operator_Id) return Boolean
   is (Wide_Stack.Supports (Name)
       or else Name
               in Branch_True
                | Branch_False
                | Branch_Indirect
                | Zero_Character
                | One_Character
                | Save_Character
                | Zero_Short_Ordinal
                | One_Short_Ordinal
                | Save_Short_Ordinal
                | Zero_Ordinal
                | One_Ordinal
                | Save_Ordinal
                | Move_Character
                | Not_Character
                | Increment_Character
                | Decrement_Character
                | Equal_Zero_Character
                | Not_Equal_Zero_Character
                | Convert_Character_To_Short_Ordinal
                | Convert_Character_To_Integer
                | Equal_Zero_Short_Ordinal
                | Not_Equal_Zero_Short_Ordinal
                | Positive_Short_Integer
                | Negative_Short_Integer
                | Move_Short_Ordinal
                | Not_Short_Ordinal
                | Significant_Bit_Short_Ordinal
                | Increment_Short_Ordinal
                | Decrement_Short_Ordinal
                | Increment_Short_Integer
                | Decrement_Short_Integer
                | Negate_Short_Integer
                | Convert_Short_Ordinal_To_Integer
                | Convert_Short_Integer_To_Integer
                | Equal_Zero_Ordinal
                | Not_Equal_Zero_Ordinal
                | Positive_Integer
                | Negative_Integer
                | Convert_Integer_To_Character
                | Equal_Zero_Short_Real
                | Positive_Short_Real
                | Negative_Short_Real
                | Significant_Bit_Ordinal
                | Convert_Integer_To_Short_Ordinal
                | Convert_Integer_To_Short_Integer
                | Move_Ordinal
                | Not_Ordinal
                | Increment_Ordinal
                | Decrement_Ordinal
                | Convert_Ordinal_To_Integer
                | Increment_Integer
                | Decrement_Integer
                | Negate_Integer
                | Negate_Short_Real
                | Absolute_Value_Short_Real
                | And_Character
                | Inclusive_Or_Character
                | Exclusive_Or_Character
                | Equivalence_Character
                | Add_Character
                | Subtract_Character
                | Equal_Character
                | Not_Equal_Character
                | Less_Than_Character
                | Less_Than_Or_Equal_Character
                | Equal_Short_Ordinal
                | Not_Equal_Short_Ordinal
                | Less_Than_Short_Ordinal
                | Less_Than_Or_Equal_Short_Ordinal
                | Less_Than_Short_Integer
                | Less_Than_Or_Equal_Short_Integer
                | And_Short_Ordinal
                | Inclusive_Or_Short_Ordinal
                | Exclusive_Or_Short_Ordinal
                | Equivalence_Short_Ordinal
                | Add_Short_Ordinal
                | Subtract_Short_Ordinal
                | Multiply_Short_Ordinal
                | Divide_Short_Ordinal
                | Remainder_Short_Ordinal
                | Add_Short_Integer
                | Subtract_Short_Integer
                | Multiply_Short_Integer
                | Divide_Short_Integer
                | Remainder_Short_Integer
                | Equal_Ordinal
                | Not_Equal_Ordinal
                | Less_Than_Ordinal
                | Less_Than_Or_Equal_Ordinal
                | Less_Than_Integer
                | Less_Than_Or_Equal_Integer
                | Equal_Short_Real
                | Less_Than_Short_Real
                | Less_Than_Or_Equal_Short_Real
                | And_Ordinal
                | Inclusive_Or_Ordinal
                | Exclusive_Or_Ordinal
                | Equivalence_Ordinal
                | Add_Ordinal
                | Subtract_Ordinal
                | Multiply_Ordinal
                | Divide_Ordinal
                | Remainder_Ordinal
                | Add_Integer
                | Subtract_Integer
                | Multiply_Integer
                | Divide_Integer
                | Remainder_Integer
                | Extract_Short_Ordinal
                | Insert_Short_Ordinal
                | Extract_Ordinal
                | Insert_Ordinal
                | Index_Ordinal
                | Move_In_Range_Short_Integer
                | Move_In_Range_Integer);

   function Duplicates (Name : Operator_Id) return Boolean
   is (Name
       in Save_Character
        | Save_Short_Ordinal
        | Save_Ordinal
        | Save_Real
        | Save_Temporary_Real);

   type Memory_Write is record
      Pending : Boolean := False;
      Address : RAM_Index := 0;
      Size    : Operand_Bytes := 1;
      Value   : Data_Value := [others => 0];
   end record;

   procedure Evaluate
     (RAM, Interconnect                                        :
        in out Byte_Array;
      Ctx, Processor, Current_Process                          :
        GDP_Objects.Segment;
      Code_Base, Code_Length, Context_Fence, Context_AP_Length : Natural;
      State                                                    :
        in out Machine;
      Write                                                    :
        out Memory_Write;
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
        else State.IP < Bit_Address'Last)
       and then State.Limit = State.Limit'Old
       and then (if State.Depth'Old <= State.Limit'Old
                 then State.Depth <= State.Limit)
       and then (if Write.Pending
                 then
                   Result = Executed
                   and then Write.Address + Write.Size <= RAM'Length);

   procedure Evaluate
     (RAM, Interconnect                                        :
        in out Byte_Array;
      Ctx, Processor, Current_Process                          :
        GDP_Objects.Segment;
      Code_Base, Code_Length, Context_Fence, Context_AP_Length : Natural;
      State                                                    :
        in out Machine;
      Write                                                    :
        out Memory_Write;
      Result                                                   :
        out Step_Result;
      Fault                                                    :
        out Instruction_Fault)
   is
      type Bit_Reader is record
         Cursor : Bit_Address;
         Valid  : Boolean := True;
      end record;
      Stream    : Bit_Reader := (Cursor => State.IP, others => <>);
      Limit     : constant Bit_Address := Code_Length * 8;
      System_Op : Boolean;
      End_IP    : Bit_Address;
      Name      : Operator_Id;
      Status    : Inspect_Status;

      function Valid_Code_Range return Boolean
      is (RAM'First = 0
          and then RAM'Length <= GDP_Objects.Max_RAM
          and then Code_Length in 1 .. Max_Code_Bytes
          and then Code_Base <= RAM'Length
          and then Code_Length <= RAM'Length - Code_Base);

      function Valid_Context_Range return Boolean
      is (RAM'First = 0
          and then RAM'Length <= GDP_Objects.Max_RAM
          and then Context_Fence <= RAM'Length
          and then Context_AP_Length <= Context_Fence);

      procedure Read
        (Reader : in out Bit_Reader; Width : Field_Width; Part : out Natural)
      with
        Pre  => Valid_Code_Range,
        Post => Part < GDP_Bit_Streams.Modulus (Width);

      procedure Read
        (Reader : in out Bit_Reader; Width : Field_Width; Part : out Natural)
      is
      begin
         Part := 0;
         if Reader.Cursor > Limit or else Width > Limit - Reader.Cursor then
            Reader.Valid := False;
            return;
         end if;
         Part :=
           GDP_Bit_Streams.Extract
             (RAM (Code_Base .. Code_Base + Code_Length - 1),
              Reader.Cursor,
              Width);
         Reader.Cursor := Reader.Cursor + Width;
      end Read;

      procedure Read_General_Indirect
        (Reader : in out Bit_Reader; Ref : out Indirect_Reference)
      with Pre => Valid_Code_Range;

      procedure Read_General_Indirect
        (Reader : in out Bit_Reader; Ref : out Indirect_Reference)
      is
         Selector_Length, Offset_Length, Field : Natural;
      begin
         Read (Reader, 1, Selector_Length);
         Read (Reader, 1, Offset_Length);
         Read (Reader, (if Selector_Length = 0 then 4 else 8), Field);
         Ref := (Other_Object, Field, 0);
         Read (Reader, (if Offset_Length = 0 then 7 else 16), Field);
         Ref.Offset := Field;
      end Read_General_Indirect;

      procedure Read_Indirect
        (Reader : in out Bit_Reader; Ref : out Indirect_Reference)
      with Pre => Valid_Code_Range;

      procedure Read_Indirect
        (Reader : in out Bit_Reader; Ref : out Indirect_Reference)
      is
         Mode, Length_Control, Field : Natural;
      begin
         Ref := (others => <>);
         Read (Reader, 1, Mode);
         if Mode = 1 then
            Ref.Kind := Operand_Stack;
            return;
         end if;
         Read (Reader, 1, Mode);
         if Mode = 0 then
            Read_General_Indirect (Reader, Ref);
         else
            Ref.Kind := Same_Object;
            Read (Reader, 1, Length_Control);
            Read (Reader, (if Length_Control = 0 then 7 else 16), Field);
            Ref.Offset := Field;
         end if;
      end Read_Indirect;

      procedure Read_Reference
        (Reader : in out Bit_Reader; Ref : out Data_Reference)
      with Pre => Valid_Code_Range;

      procedure Read_Reference
        (Reader : in out Bit_Reader; Ref : out Data_Reference)
      is
         Mode, Selection_Mode, Length_Control, Field : Natural;
      begin
         Ref := (others => <>);
         Read (Reader, 2, Mode);
         Read (Reader, 2, Selection_Mode);
         Ref.Mode := Reference_Mode'Val (Mode);
         if Ref.Mode /= Dynamic_Array then
            Read (Reader, 1, Length_Control);
         else
            Length_Control := 0;
         end if;
         case Selection_Mode is
            when 0 | 2  =>
               Read (Reader, (if Selection_Mode = 0 then 4 else 8), Field);
               Ref.Selector := Field;

            when 1      =>
               Ref.Selector_Source.Kind := Operand_Stack;

            when 3      =>
               Read_General_Indirect (Reader, Ref.Selector_Source);

            when others =>
               return;
         end case;

         if Ref.Mode in Scalar | Record_Item then
            Read (Reader, (if Length_Control = 0 then 7 else 16), Field);
            Ref.Offset := Field;
         elsif Length_Control = 1 then
            Read (Reader, 16, Field);
            Ref.Offset := Field;
         end if;

         if Ref.Mode in Record_Item | Dynamic_Array then
            Read_Indirect (Reader, Ref.Base_Source);
         end if;
         if Ref.Mode in Static_Array | Dynamic_Array then
            Read_Indirect (Reader, Ref.Index_Source);
         end if;
      end Read_Reference;

      procedure Resolve_Scalar
        (Selector : Access_Selector;
         Offset   : Displacement;
         Size     : Operand_Bytes;
         Writing  : Boolean;
         Address  : out RAM_Index;
         Found    : out Boolean)
      with
        Pre  => Valid_Context_Range,
        Post => (if Found then Address + Size <= RAM'Length);

      procedure Resolve_Scalar
        (Selector : Access_Selector;
         Offset   : Displacement;
         Size     : Operand_Bytes;
         Writing  : Boolean;
         Address  : out RAM_Index;
         Found    : out Boolean)
      is
         Unused_Slot, Base, Length : Natural;
         AD                        : Unsigned_32;
      begin
         Address := 0;
         GDP_Objects.Select_AD
           (RAM,
            Context_Fence,
            Context_AP_Length,
            Selector,
            AD,
            Unused_Slot,
            Found);
         Fault.Access_Selector := Selector;
         Fault.Displacement := Offset;
         if not Found then
            return;
         elsif (AD and 1) = 0 then
            Fault.Has_Code := True;
            Fault.Code := 16#0200#;
            Found := False;
            return;
         elsif (AD and (if Writing then 2**19 else 2**18)) = 0 then
            Fault.Has_Code := True;
            Fault.Code := (if Writing then 16#60E0# else 16#20C0#);
            Found := False;
            return;
         end if;
         GDP_Objects.Resolve_Data (RAM, AD, Writing, Base, Length, Found);
         if not Found then
            if GDP_Objects.Descriptor_Address (RAM, AD) = 0 then
               Fault.Has_Code := True;
               Fault.Code := 16#0201#;
            end if;
         elsif Offset + Size > Length then
            Fault.Has_Code := True;
            Fault.Code := (if Writing then 16#6080# else 16#2080#);
            Found := False;
         else
            Address := Base + Offset;
         end if;
      end Resolve_Scalar;

      Encoding, Format, High_Bits : Natural;
      Class                       : Class_Info;
      Locations                   : Operand_Locations := [others => Unused];
      Refs                        : Data_References :=
        [others => (others => <>)];
      Ref_Count                   : Natural range 0 .. 3 := 0;
      type Operand_State is record
         Effective : Effective_References := [others => (others => <>)];
         Depth     : Natural range 0 .. Stack_Capacity;
         Error     : Step_Result := Executed;
      end record;

      procedure Report_Operand_Fault (Operands : Operand_State)
      with
        Pre  =>
          Operands.Depth <= State.Depth
          and then State.Depth - Operands.Depth <= 256,
        Post => Result = Operands.Error;

      procedure Report_Operand_Fault (Operands : Operand_State) is
      begin
         Result := Operands.Error;
         if Fault.Has_Code then
            Fault.Consumed_Words := State.Depth - Operands.Depth;
         end if;
      end Report_Operand_Fault;

      procedure Pop_Indirect
        (Operands : in out Operand_State;
         Ref      : Indirect_Reference;
         Value    : in out Displacement)
      with
        Post =>
          Operands.Depth <= Operands.Depth'Old
          and then Operands.Depth + 1 >= Operands.Depth'Old;

      procedure Pop_Indirect
        (Operands : in out Operand_State;
         Ref      : Indirect_Reference;
         Value    : in out Displacement) is
      begin
         if Ref.Kind /= Operand_Stack or else Operands.Error /= Executed then
            return;
         end if;
         if Operands.Depth = 0 then
            Operands.Error := Stack_Underflow;
            return;
         end if;
         Value := Natural (State.Stack (Operands.Depth));
         Operands.Depth := Operands.Depth - 1;
      end Pop_Indirect;

      procedure Evaluate_Indirect
        (Error    : in out Step_Result;
         Ref      : Indirect_Reference;
         Selector : Access_Selector;
         Value    : in out Displacement)
      with Pre => Valid_Context_Range;

      procedure Evaluate_Indirect
        (Error    : in out Step_Result;
         Ref      : Indirect_Reference;
         Selector : Access_Selector;
         Value    : in out Displacement)
      is
         Address : RAM_Index;
         Found   : Boolean;
      begin
         if Ref.Kind not in Same_Object | Other_Object
           or else Error /= Executed
         then
            return;
         end if;
         Resolve_Scalar
           ((if Ref.Kind = Same_Object then Selector else Ref.Selector),
            Ref.Offset,
            2,
            False,
            Address,
            Found);
         if not Found then
            Error := Object_Fault;
            return;
         end if;
         Value := Natural (RAM (Address)) + 256 * Natural (RAM (Address + 1));
      end Evaluate_Indirect;

      procedure Resolve
        (Operands : in out Operand_State;
         Item     : Explicit_Reference;
         Size     : Operand_Bytes;
         Writing  : Boolean;
         Address  : out RAM_Index;
         Found    : out Boolean)
      with
        Pre  => Valid_Context_Range,
        Post =>
          (if Found
           then Address + Size <= RAM'Length
           else Operands.Error /= Executed)
          and then Operands.Depth <= Operands.Depth'Old
          and then Operands.Depth + 3 >= Operands.Depth'Old;

      procedure Resolve
        (Operands : in out Operand_State;
         Item     : Explicit_Reference;
         Size     : Operand_Bytes;
         Writing  : Boolean;
         Address  : out RAM_Index;
         Found    : out Boolean)
      is
         Number      : constant Positive := Reference_Number (Item);
         Ref         : constant Data_Reference := Refs (Number);
         Base, Index : Displacement := 0;
         Offset      : Displacement;
         Selector    : Access_Selector := Ref.Selector;
         Scale       : constant Natural := (if Size = 10 then 16 else Size);
      begin
         Address := 0;
         Found := False;
         if Operands.Error /= Executed then
            return;
         end if;

         --  A repeated data reference reuses its indirect stack items.
         if not Operands.Effective (Number).Ready then
            --  Stack address components are ordered base, index, selector.
            Pop_Indirect (Operands, Ref.Base_Source, Base);
            Pop_Indirect (Operands, Ref.Index_Source, Index);
            Pop_Indirect (Operands, Ref.Selector_Source, Selector);
            Evaluate_Indirect
              (Operands.Error, Ref.Selector_Source, 0, Selector);
            Evaluate_Indirect
              (Operands.Error, Ref.Base_Source, Selector, Base);
            Evaluate_Indirect
              (Operands.Error, Ref.Index_Source, Selector, Index);
            if Operands.Error /= Executed then
               return;
            end if;
            Operands.Effective (Number) := (True, Selector, Base, Index);
         end if;
         Offset :=
           (Ref.Offset
            + Operands.Effective (Number).Base
            + Scale * Operands.Effective (Number).Index)
           mod 65_536;
         Resolve_Scalar
           (Operands.Effective (Number).Selector,
            Offset,
            Size,
            Writing,
            Address,
            Found);
         if not Found then
            Operands.Error := Object_Fault;
         end if;
      end Resolve;

      procedure Load
        (Operands : in out Operand_State;
         Item     : Location;
         Size     : Operand_Bytes;
         Value    : out Data_Value)
      with
        Pre  => Valid_Context_Range,
        Post =>
          Operands.Depth <= Operands.Depth'Old
          and then Operands.Depth + Natural'Max (Words (Size), 3)
                   >= Operands.Depth'Old;

      procedure Load
        (Operands : in out Operand_State;
         Item     : Location;
         Size     : Operand_Bytes;
         Value    : out Data_Value)
      is
         Address : RAM_Index;
         Found   : Boolean;
      begin
         Value := [others => 0];
         if Operands.Error /= Executed then
            return;
         end if;
         if Item in Stack_Top | Stack_Next then
            if Operands.Depth < Words (Size) then
               Operands.Error := Stack_Underflow;
               return;
            end if;
            Value := Read_Stack (State.Stack, Operands.Depth, Size);
            Operands.Depth := Operands.Depth - Words (Size);
         elsif Item in Explicit_Reference then
            Resolve (Operands, Item, Size, False, Address, Found);
            if not Found then
               return;
            end if;
            Value (0 .. Size - 1) := RAM (Address .. Address + Size - 1);
         end if;
      end Load;

      procedure Run_System
      with
        Pre  =>
          Valid_Context_Range
          and then (for all I in 1 .. Class.Order =>
                      Class.Operand_Bits (I) in 8 | 16 | 32 | 64 | 80)
          and then (if Locations (1) = Stack_Next then Class.Order >= 2)
          and then not Write.Pending,
        Post =>
          (if Result /= Executed
           then State = State'Old
           else State.IP < Bit_Address'Last)
          and then State.Limit = State.Limit'Old
          and then (if State.Depth'Old <= State.Limit'Old
                    then State.Depth <= State.Limit)
          and then (if Write.Pending
                    then
                      Result = Executed
                      and then Write.Address + Write.Size <= RAM'Length);

      procedure Run_System is
         Operands        : Operand_State :=
           (Depth => State.Depth, others => <>);
         Input           : array (Positive range 1 .. 3) of Unsigned_64 :=
           [others => 0];
         Sources         : array (Positive range 1 .. 2) of Data_Value :=
           [others => [others => 0]];
         Output          : Unsigned_64;
         Narrow          : Unsigned_32;
         Narrow_Code     : Natural;
         Candidate       : Machine := State;
         Output_Bytes    : Data_Value := [others => 0];
         Atomic          : constant Boolean :=
           Name
           in Indivisibly_Add_Short_Ordinal
            | Indivisibly_Add_Ordinal
            | Indivisibly_Insert_Short_Ordinal
            | Indivisibly_Insert_Ordinal;
         Has_Target      : constant Boolean :=
           Atomic
           or else Name
                   in Move_From_Interconnect
                    | Lock_Object
                    | Adjust_Stack_Pointer
                    | Branch_Intersegment_And_Link
                    | Read_Process_Clock
                    | Read_Processor_Status
                    | Conditional_Receive
                    | Conditional_Send
                    | Send_To_Processor
                    | Equal_Access
                    | Inspect_Access_Descriptor;
         Target_Location : constant Location :=
           Locations (Positive'Max (1, Class.Order));
         Target_Size     : constant Operand_Bytes :=
           (if Name = Adjust_Stack_Pointer
            then 2
            elsif Class.Order = 0
            then 1
            else Class.Operand_Bits (Class.Order) / 8);
         Target_Address  : RAM_Index := 0;
         Target_Found    : Boolean;
         Prior           : Data_Value := [others => 0];

         procedure Read_Operand (Number : Operand_Number)
         with
           Pre  =>
             Number <= Class.Order
             and then Class.Operand_Bits (Number) in 8 | 16 | 32 | 64 | 80
             and then Valid_Context_Range,
           Post =>
             Operands.Depth <= Operands.Depth'Old
             and then Operands.Depth + 5 >= Operands.Depth'Old;

         procedure Read_Operand (Number : Operand_Number) is
            Item : constant Location := Locations (Number);
            Size : constant Operand_Bytes := Class.Operand_Bits (Number) / 8;
            Data : Data_Value;
         begin
            if Number = Class.Order and then Has_Target and then not Atomic
            then
               return;
            end if;
            Load (Operands, Item, Size, Data);
            if Operands.Error = Executed and then Number in Sources'Range then
               Sources (Number) := Data;
            end if;
            for I in 0 .. Size - 1 loop
               Input (Number) :=
                 Input (Number) or Shift_Left (Unsigned_64 (Data (I)), 8 * I);
            end loop;
            if Atomic and then Number = Class.Order then
               Prior := Data;
            end if;
         end Read_Operand;
      begin
         if End_IP = Bit_Address'Last then
            Result := Instruction_Pointer_Overflow;
            return;
         end if;
         Fault.Memory_Destination :=
           Has_Target and then Target_Location in Explicit_Reference;
         if Locations (1) = Stack_Next then
            Read_Operand (2);
            Read_Operand (1);
         else
            if Class.Order >= 1 then
               Read_Operand (1);
            end if;
            if Class.Order >= 2 then
               Read_Operand (2);
            end if;
         end if;
         if Class.Order = 3 then
            Read_Operand (3);
         end if;
         if Has_Target and then Target_Location in Explicit_Reference then
            Resolve
              (Operands,
               Target_Location,
               Target_Size,
               True,
               Target_Address,
               Target_Found);
            if not Target_Found then
               Report_Operand_Fault (Operands);
               return;
            end if;
         elsif Has_Target and then Target_Location /= Stack_Top then
            Result := Unsupported_Instruction;
            return;
         end if;
         if Operands.Error /= Executed then
            Report_Operand_Fault (Operands);
            return;
         end if;
         if Has_Target
           and then Name /= Adjust_Stack_Pointer
           and then Operands.Depth
                    + Words (Target_Size)
                      * (Boolean'Pos (Atomic)
                         + Boolean'Pos (Target_Location = Stack_Top))
                    > State.Limit
         then
            Result := Stack_Overflow;
            return;
         end if;

         if Ctx.Length < 16
           and then Control_Operators.Handles (Name)
           and then Name
                    not in Equal_Access
                         | Inspect_Access_Descriptor
                         | Restrict_Rights
         then
            Result := Object_Fault;
            return;
         end if;
         Candidate.Depth := Operands.Depth;
         Candidate.IP := End_IP;
         if Storage_Operators.Handles (Name) then
            if Ctx.Base > RAM'Length
              or else Ctx.AP_Length > Ctx.Base
              or else Interconnect'First /= 0
              or else Interconnect'Length > GDP_Objects.Max_RAM
            then
               Result := Object_Fault;
               return;
            end if;
            Storage_Operators.Execute
              (RAM,
               Interconnect,
               Ctx,
               Processor,
               Current_Process,
               Name,
               Input (1),
               Input (2),
               Input (3),
               Output,
               Result,
               Fault);
         elsif Process_Operators.Handles (Name) then
            Process_Operators.Execute
              (RAM,
               Processor,
               Ctx,
               Name,
               Unsigned_32'Mod (Input (1)),
               Unsigned_32'Mod (Input (2)),
               Unsigned_32'Mod (Input (3)),
               State.Clock,
               State.Service_Time,
               Narrow,
               Candidate.Suspended,
               Candidate.Signal,
               Result,
               Fault);
            Output := Unsigned_64 (Narrow);
         else
            Control_Operators.Execute
              (RAM,
               Ctx,
               Current_Process,
               Name,
               Unsigned_32'Mod (Input (1)),
               Unsigned_32'Mod (Input (2)),
               State.Stack_Base,
               Target_Location = Stack_Top,
               Candidate,
               Narrow,
               Result,
               Narrow_Code);
            Output := Unsigned_64 (Narrow);
            if Narrow_Code <= 65_535 then
               Fault.Has_Code := True;
               Fault.Code := Narrow_Code;
            end if;
         end if;
         if Result /= Executed then
            Fault.Memory_Destination :=
              Has_Target and then Target_Location in Explicit_Reference;
            if Fault.Has_Code then
               if Fault.Code /= 0 and then Fault.Consumed_Words = 0 then
                  Fault.Consumed_Words := State.Depth - Operands.Depth;
               end if;
               if not Fault.Allocation
                 and then Fault.First = Fault_Item'(others => 0)
                 and then Fault.Second = Fault_Item'(others => 0)
               then
                  Fault.Second := Sources (1);
                  Fault.First := Sources (2);
               end if;
            end if;
            return;
         end if;
         if Fault.IPC_Destination <= 65_535 then
            Candidate.Signal := Fault.IPC_Destination;
         end if;
         State := Candidate;
         if Has_Target then
            for I in 0 .. Target_Size - 1 loop
               Output_Bytes (I) := Byte'Mod (Shift_Right (Output, 8 * I));
            end loop;
            if Target_Location = Stack_Top then
               Push (State, Output_Bytes, Target_Size);
            else
               Write := (True, Target_Address, Target_Size, Output_Bytes);
            end if;
         end if;
         if Atomic then
            Push (State, Prior, Target_Size);
         end if;

      end Run_System;

      procedure Run_Branch
      with
        Pre  => Valid_Code_Range and then Valid_Context_Range,
        Post =>
          (if Result /= Executed
           then State = State'Old
           else State.IP < Bit_Address'Last)
          and then State.Limit = State.Limit'Old
          and then (if State.Depth'Old <= State.Limit'Old
                    then State.Depth <= State.Limit);

      procedure Run_Branch is
         Operands                   : Operand_State :=
           (Depth => State.Depth, others => <>);
         Reader                     : Bit_Reader := Stream;
         Next_IP                    : Bit_Address := End_IP;
         Value                      : Data_Value;
         Branch_Mode, Branch_Offset : Natural;
         Branch_Target              : Integer;
         Take_Branch                : Boolean;
      begin
         if Name = Branch_Indirect then
            Load (Operands, Ref_1, 2, Value);
            Take_Branch := True;
            Branch_Target := Natural (Value (0)) + Natural (Value (1)) * 256;
         else
            Read (Reader, 1, Branch_Mode);
            Read (Reader, (if Branch_Mode = 0 then 10 else 16), Branch_Offset);
            if not Reader.Valid then
               Result := GDP.Truncated_Instruction;
               return;
            end if;
            Load (Operands, Ref_1, 1, Value);
            Take_Branch := (Value (0) mod 2 = 1) = (Name = Branch_True);
            Branch_Target :=
              (if Branch_Mode /= 0
               then Branch_Offset
               elsif Branch_Offset < 512
               then State.IP + Branch_Offset
               else State.IP + Branch_Offset - 1_024);
         end if;
         if Operands.Error /= Executed then
            Report_Operand_Fault (Operands);
            return;
         end if;
         if Take_Branch then
            if Branch_Target not in 0 .. Bit_Address'Last - 1 then
               Fault.Consumed_Words := State.Depth - Operands.Depth;
               Result := Instruction_Pointer_Overflow;
               return;
            elsif Branch_Target >= Limit then
               Fault.Consumed_Words := State.Depth - Operands.Depth;
               Result := Branch_Out_Of_Range;
               return;
            end if;
            Next_IP := Branch_Target;
         end if;
         if Next_IP = Bit_Address'Last then
            Result := Instruction_Pointer_Overflow;
            return;
         end if;
         State.Depth := Operands.Depth;
         State.IP := Next_IP;
         Result := Executed;
         return;
      end Run_Branch;

      procedure Run_Data_Operator
      with
        Pre  =>
          Valid_Code_Range
          and then Valid_Context_Range
          and then not Write.Pending
          and then Class.Length in 0 | 4 | 6
          and then (for all I in 1 .. Class.Order =>
                      Class.Operand_Bits (I) in 8 | 16 | 32 | 64 | 80),
        Post =>
          (if Result /= Executed
           then State = State'Old
           else State.IP < Bit_Address'Last)
          and then State.Limit = State.Limit'Old
          and then (if State.Depth'Old <= State.Limit'Old
                    then State.Depth <= State.Limit)
          and then (if Write.Pending
                    then
                      Result = Executed
                      and then Write.Address + Write.Size <= RAM'Length);

      procedure Run_Data_Operator is
         Operands                    : Operand_State :=
           (Depth => State.Depth, others => <>);
         Reader                      : Bit_Reader := Stream;
         Stack_Format                : Format_Encoding;
         Stack_Format_Bits           : Stack_Format_Length;
         Opcode                      : Opcode_Encoding;
         Scratch                     : Machine;
         From_1, From_2, Value       : Data_Value;
         Size_1, Size_2, Size_Target : Operand_Bytes;
         Destination                 : Location;
         Target                      : RAM_Index := 0;
         Target_Found                : Boolean;
      begin
         Result := Unsupported_Instruction;
         if Class.Order = 0
           or else Reader.Cursor > End_IP
           or else End_IP - Reader.Cursor > 5
         then
            return;
         elsif Reader.Cursor = End_IP then
            Opcode := 0;
         else
            declare
               Width : constant Positive range 1 .. 5 :=
                 End_IP - Reader.Cursor;
               Part  : Natural;
            begin
               Read (Reader, Width, Part);
               Opcode := Part;
            end;
         end if;

         if not Reader.Valid then
            return;
         end if;
         if End_IP = Bit_Address'Last then
            Result := Instruction_Pointer_Overflow;
            return;
         end if;

         --  Use the stack format, where operand 1 is at the top.
         Destination := Locations (Class.Order);
         Fault.Memory_Destination := Destination in Explicit_Reference;
         Size_Target := Class.Operand_Bits (Class.Order) / 8;
         Reset (Scratch, 0);
         Scratch.Context_Mode := State.Context_Mode;
         Scratch.Inexact_Fault_Enabled := State.Inexact_Fault_Enabled;
         case Class.Order is
            when 1      =>
               Resolve
                 (Operands, Ref_1, Size_Target, True, Target, Target_Found);
               if not Target_Found then
                  Report_Operand_Fault (Operands);
                  return;
               end if;
               if Duplicates (Name) then
                  if Operands.Depth < Words (Size_Target) then
                     Result := Stack_Underflow;
                     return;
                  end if;
                  From_1 :=
                    Read_Stack (State.Stack, Operands.Depth, Size_Target);
                  Push (Scratch, From_1, Size_Target);
               end if;
               Stack_Format := 1;
               Stack_Format_Bits := 1;

            when 2      =>
               Size_1 := Class.Operand_Bits (1) / 8;
               Load (Operands, Locations (1), Size_1, From_1);
               Push (Scratch, From_1, Size_1);
               Stack_Format := 7;
               Stack_Format_Bits := 3;

            when 3      =>
               Size_1 := Class.Operand_Bits (1) / 8;
               Size_2 := Class.Operand_Bits (2) / 8;
               if Locations (1) = Stack_Next then
                  Load (Operands, Locations (2), Size_2, From_2);
                  Load (Operands, Locations (1), Size_1, From_1);
               else
                  Load (Operands, Locations (1), Size_1, From_1);
                  Load (Operands, Locations (2), Size_2, From_2);
               end if;
               if Name in Insert_Short_Ordinal | Insert_Ordinal then
                  Load (Operands, Destination, Size_Target, Value);
                  Push (Scratch, Value, Size_Target);
               end if;
               Push (Scratch, From_2, Size_2);
               Push (Scratch, From_1, Size_1);
               Stack_Format := 11;
               Stack_Format_Bits := 4;

            when others =>
               return;
         end case;

         if Operands.Error /= Executed then
            Report_Operand_Fault (Operands);
            return;
         end if;
         if Destination = Stack_Top then
            if Operands.Depth + Words (Size_Target) > State.Limit then
               Result := Stack_Overflow;
               return;
            end if;
         elsif Destination in Explicit_Reference then
            if Class.Order /= 1 then
               Resolve
                 (Operands,
                  Destination,
                  Size_Target,
                  True,
                  Target,
                  Target_Found);
               if not Target_Found then
                  Report_Operand_Fault (Operands);
                  return;
               end if;
            end if;
         else
            return;
         end if;

         GDP.Step
           (Encode_Stack_Instruction
              (Class, Stack_Format, Stack_Format_Bits, Opcode),
            Scratch,
            Result,
            Fault);
         if Result /= Executed then
            Fault.Memory_Destination := Destination in Explicit_Reference;
            if Fault.Consumed_Words > 0 then
               Fault.Consumed_Words := State.Depth - Operands.Depth;
            end if;
            return;
         end if;
         if Scratch.Depth < Words (Size_Target) then
            Result := Unsupported_Instruction;
            return;
         end if;
         Value := Read_Stack (Scratch.Stack, Scratch.Depth, Size_Target);

         State.Depth := Operands.Depth;
         if Destination = Stack_Top then
            Push (State, Value, Size_Target);
         else
            Write := (True, Target, Size_Target, Value);
         end if;
         State.IP := End_IP;
      end Run_Data_Operator;

   begin
      Write := (others => <>);
      GDP.Step
        (RAM (Code_Base .. Code_Base + Code_Length - 1), State, Result, Fault);
      if Result /= Unsupported_Instruction then
         return;
      end if;

      --  Parse the original stream before changing the stack or RAM.
      Inspect
        (RAM (Code_Base .. Code_Base + Code_Length - 1),
         State.IP,
         End_IP,
         Name,
         Status);
      if Status = GDP_Disassembly.Truncated_Instruction then
         Result := GDP.Truncated_Instruction;
         return;
      elsif Status /= Decoded then
         return;
      end if;

      System_Op :=
        Storage_Operators.Handles (Name)
        or else Process_Operators.Handles (Name)
        or else Control_Operators.Handles (Name);
      if not System_Op and then not Supports (Name) then
         return;
      end if;
      Read (Stream, 4, Encoding);
      Class := Decode_Class (Encoding, 4);
      if Class.Length = 0 then
         Read (Stream, 2, High_Bits);
         Class := Decode_Class (Encoding + High_Bits * 16, 6);
      end if;

      case Class.Order is
         when 1 =>
            Read (Stream, 1, Format);
            if Format = 0 then
               Locations (1) := Ref_1;
            elsif System_Op then
               Locations (1) := Stack_Top;
            else
               return;
            end if;

         when 2 =>
            Read (Stream, 2, Format);
            case Format is
               when 0      =>
                  Locations := [Ref_1, Ref_2, Unused];

               when 1      =>
                  Locations := [Ref_1, Stack_Top, Unused];

               when 2      =>
                  Locations := [Ref_1, Ref_1, Unused];

               when 3      =>
                  Read (Stream, 1, Format);
                  if Format = 0 then
                     Locations := [Stack_Top, Ref_1, Unused];
                  elsif System_Op then
                     Locations := [Stack_Top, Stack_Top, Unused];
                  else
                     return;
                  end if;

               when others =>
                  return;
            end case;

         when 3 =>
            Read (Stream, 4, Format);
            Locations := Binary_Formats (Format);

         when 0 =>
            if not System_Op then
               return;
            end if;
      end case;

      for Item of Locations loop
         if Item in Explicit_Reference then
            Ref_Count := Natural'Max (Ref_Count, Reference_Number (Item));
         end if;
      end loop;
      if Ref_Count = 0 and then not System_Op then
         return;
      end if;
      for Index in 1 .. Ref_Count loop
         Read_Reference (Stream, Refs (Index));
      end loop;
      if not Stream.Valid then
         return;
      end if;

      if System_Op then
         Run_System;
      elsif Name in Branch_True | Branch_False | Branch_Indirect then
         Run_Branch;
      else
         Run_Data_Operator;
      end if;
   end Evaluate;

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
   is
      Write : Memory_Write;
   begin
      Evaluate
        (RAM,
         Interconnect,
         Ctx,
         Processor,
         Current_Process,
         Code_Base,
         Code_Length,
         Context_Fence,
         Context_AP_Length,
         State,
         Write,
         Result,
         Fault);
      if Write.Pending then
         RAM (Write.Address .. Write.Address + Write.Size - 1) :=
           Write.Value (0 .. Write.Size - 1);
      end if;
   end Machine_Step;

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
   is
      Unused_Fault : Instruction_Fault;
   begin
      Machine_Step
        (RAM,
         Interconnect,
         Ctx,
         Processor,
         Current_Process,
         Code_Base,
         Code_Length,
         Context_Fence,
         Context_AP_Length,
         State,
         Result,
         Unused_Fault);
   end Machine_Step;

   procedure Step
     (RAM                                                      :
        in out Byte_Array;
      Code_Base, Code_Length, Context_Fence, Context_AP_Length : Natural;
      State                                                    :
        in out Machine;
      Result                                                   :
        out Step_Result)
   is
      Unused_Bus : Byte_Array (0 .. 0) := [others => 0];
   begin
      Machine_Step
        (RAM,
         Unused_Bus,
         (Context_Fence, 0, Context_AP_Length),
         (others => 0),
         (others => 0),
         Code_Base,
         Code_Length,
         Context_Fence,
         Context_AP_Length,
         State,
         Result);
   end Step;
end GDP.Memory_Execution;
