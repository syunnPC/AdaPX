--  SPDX-License-Identifier: Apache-2.0

with GDP.Storage_Operators;
with GDP_RAM;     use GDP_RAM;
with GDP_Objects; use GDP_Objects;
with Interfaces;  use Interfaces;

package body GDP.Control_Operators
  with SPARK_Mode
is
   Delete_Right : constant Unsigned_32 := 2**16;
   Write_Right  : constant Unsigned_32 := 2**19;
   subtype Checked_Type is Natural range 2 .. 4;

   procedure Execute
     (RAM               : in out Byte_Array;
      Ctx, Proc         : Segment;
      Name              : Operator_Id;
      A, B              : Unsigned_32;
      Bottom            : Natural;
      Stack_Destination : Boolean;
      State             : in out Machine;
      Value             : out Unsigned_32;
      Result            : out Step_Result;
      Code              : out Natural)
   is
      procedure Select_Operand
        (Selector : Unsigned_32;
         AD       : out Unsigned_32;
         Slot     : out Natural;
         Changing : Boolean := False)
      with
        Pre  =>
          RAM'First = 0
          and then RAM'Length <= Max_RAM
          and then Ctx.Base <= RAM'Length
          and then Ctx.AP_Length <= Ctx.Base,
        Post =>
          Slot = RAM'Length
          or else (Slot in RAM'Range and then RAM'Last - Slot >= 3);

      procedure Select_Operand
        (Selector : Unsigned_32;
         AD       : out Unsigned_32;
         Slot     : out Natural;
         Changing : Boolean := False)
      is
         Found : Boolean;
      begin
         Select_AD
           (RAM,
            Ctx.Base,
            Ctx.AP_Length,
            Natural (Selector mod 65_536),
            AD,
            Slot,
            Found,
            Changing);
         if not Found then
            Slot := RAM'Length;
         end if;
      end Select_Operand;

      procedure Write_AD (Obj : Segment; Index : Natural; AD : Unsigned_32)
      with
        Pre =>
          RAM'First = 0
          and then RAM'Length <= Max_RAM
          and then Obj.Base <= RAM'Length
          and then Index < Obj.Base / 4;

      procedure Write_AD (Obj : Segment; Index : Natural; AD : Unsigned_32) is
      begin
         Set_Dword (RAM, Obj.Base - 4 * (Index + 1), AD);
      end Write_AD;

      procedure Mark_Copied (AD : Unsigned_32)
      with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;

      procedure Mark_Copied (AD : Unsigned_32) is
         Slot : constant Natural := Descriptor_Address (RAM, AD);
      begin
         if Slot /= 0 then
            RAM (Slot + 9) := RAM (Slot + 9) or 1;
         end if;
      end Mark_Copied;

      procedure Check_Type (AD : Unsigned_32; Kind : Checked_Type)
      with
        Pre  =>
          RAM'First = 0 and then RAM'Length <= Max_RAM and then Code <= 65_536,
        Post => Code <= 65_536;

      procedure Check_Type (AD : Unsigned_32; Kind : Checked_Type) is
         P : constant Natural := Descriptor_Address (RAM, AD);
      begin
         if P /= 0
           and then (RAM (P) and 7) in 6 | 7
           and then Natural (RAM (P + 8) mod 32) /= Kind
         then
            Code := 16#8040# + Kind;
         end if;
      end Check_Type;

      function Valid_Code (AD : Unsigned_32; IP : Natural) return Boolean
      with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;

      function Valid_Code (AD : Unsigned_32; IP : Natural) return Boolean is
         Obj : constant Segment := Resolve_System (RAM, AD, 3);
      begin
         return Obj.Length in 9 .. Max_Code_Bytes and then IP < Obj.Length * 8;
      end Valid_Code;

      Slot, Other_Slot, Index, Level  : Natural;
      Src, Other, Domain_AD, Entry_AD : Unsigned_32;
      Domain                          : Segment;
   begin
      Code := 65_536;
      Value := 0;
      Result := Object_Fault;
      if not Valid_Segment (Ctx, RAM'Length)
        or else not Valid_Segment (Proc, RAM'Length)
      then
         return;
      end if;
      case Name is
         when Set_Context_Mode
         =>
            if A > 65_535 or else Ctx.Length < 2 then
               return;
            end if;
            State.Context_Mode := Stack_Word (A);
            Set_Word (RAM, Ctx.Base, Natural (A));

         when Adjust_Stack_Pointer
         =>
            if A > 65_535 or else Bottom > Ctx.Length then
               return;
            end if;
            declare
               SP       : constant Natural := Bottom + 2 * State.Depth;
               Delta_SP : constant Integer :=
                 (if A >= 32_768 then Integer (A) - 65_536 else Integer (A));
               Target   : constant Integer := SP + Delta_SP;
            begin
               if Target < Bottom then
                  Result := Stack_Underflow;
                  return;
               elsif Target mod 2 /= 0 then
                  return;
               elsif Target > Bottom + 2 * State.Limit
                 or else (Stack_Destination
                          and then Target + 2 > Bottom + 2 * State.Limit)
               then
                  Result := Stack_Overflow;
                  return;
               end if;
               if Target > Ctx.Length then
                  Result := Stack_Overflow;
                  return;
               end if;
               Value := Unsigned_32 (SP);
               for I in State.Depth + 1 .. (Target - Bottom) / 2 loop
                  State.Stack (I) :=
                    Stack_Word (Word (RAM, Ctx.Base + Bottom + 2 * (I - 1)));
               end loop;
               State.Depth := (Target - Bottom) / 2;
            end;

         when Inspect_Access_Descriptor | Equal_Access | Restrict_Rights
         =>
            if Name = Restrict_Rights then
               Select_Operand (B, Src, Slot, True);
               if Slot >= RAM'Length then
                  return;
               end if;
               if (Src and 16#10001#) = 16#10001# then
                  Set_Dword (RAM, Slot, Src and not (A and 16#000F_000E#));
               end if;
            else
               Select_Operand (A, Src, Slot);
               if Slot >= RAM'Length then
                  return;
               end if;
               Value := Src;
               if Name = Equal_Access then
                  Select_Operand (B, Other, Other_Slot);
                  if Other_Slot >= RAM'Length then
                     return;
                  end if;
                  Value :=
                    Boolean'Pos
                      ((Src mod 2 = 0 and Other mod 2 = 0)
                       or else ((Src and Other and 1) /= 0
                                and then ((Src xor Other) and 16#FFF0_FFF0#)
                                         = 0));
               end if;
            end if;

         when Enter_Environment_1 | Enter_Environment_2 | Enter_Environment_3
         =>
            if Proc.Length < 32 or else Ctx.AP_Length < 32 then
               return;
            end if;
            Select_Operand (A, Src, Slot);
            Level := Object_Level (RAM, Underlying_AD (RAM, Src));
            if Slot >= RAM'Length or else Level > 65_535 then
               return;
            end if;
            Index :=
              Operator_Id'Pos (Name) - Operator_Id'Pos (Enter_Environment_1);
            Mark_Copied (Src);
            Write_AD (Ctx, 5 + Index, Src and not Delete_Right);
            Set_Word (RAM, Proc.Base + 26 + 2 * Index, Level);

         when Copy_Process_Globals
         =>
            if Proc.AP_Length < 20 then
               return;
            end if;
            Src := Slot_AD (RAM, Proc, 4);
            Mark_Copied (Src);
            Select_Operand (A, Other, Slot, True);
            if Slot >= RAM'Length then
               return;
            end if;
            Index := Natural (A mod 4);
            Domain_AD :=
              Slot_AD (RAM, Ctx, (if Index = 0 then 0 else 4 + Index));
            Level := Object_Level (RAM, Src);
            if Src mod 2 = 1
              and then (Level > 65_535
                        or else ((Src and 2**17) = 0
                                 and then Level
                                          > Object_Level
                                              (RAM,
                                               Underlying_AD
                                                 (RAM, Domain_AD))))
            then
               if Level <= 65_535 then
                  Code := 16#0204#;
               end if;
               return;
            end if;
            if (Other and 16#10001#) = 1 then
               Code := 16#0203#;
               return;
            end if;
            Set_Dword
              (RAM,
               Slot,
               (if Src mod 2 = 1 then Src or Delete_Right else Src));

         when Branch_Intersegment
            | Branch_Intersegment_Without_Trace
            | Branch_Intersegment_And_Link
         =>
            Index := Natural (A mod 65_536) / 4;
            Domain := Access_View (RAM, Slot_AD (RAM, Ctx, 3), 2);
            if Index >= Domain.AP_Length / 4 and then Domain.AP_Length > 0 then
               Code := 16#0202#;
               return;
            end if;
            Entry_AD := Slot_AD (RAM, Domain, Index);
            if not Valid_Code (Entry_AD, Natural (Shift_Right (A, 16))) then
               Check_Type (Entry_AD, 3);
               if Resolve_System (RAM, Entry_AD, 3).Length
                  in 9 .. Max_Code_Bytes
               then
                  Code := 16#0400#;
               end if;
               return;
            end if;
            if Ctx.Length < 6 then
               return;
            end if;
            Value :=
              Shift_Left (Unsigned_32 (State.IP), 16)
              or Unsigned_32 (Word (RAM, Ctx.Base + 4));
            Set_Word (RAM, Ctx.Base + 4, 4 * Index);
            State.Program_AD := Entry_AD;
            State.IP := Natural (Shift_Right (A, 16));

         when Call | Call_Through_Domain
         =>
            declare
               Link, Local_AD                               : Unsigned_32;
               Static_Link                                  : Unsigned_32 := 0;
               Child, Program                               : Segment;
               Descriptor, DP, AP, Initial_SP, Active_Calls : Natural;
            begin
               if Ctx.AP_Length < 64
                 or else Ctx.Length < 8
                 or else Proc.Length < 32
                 or else Proc.AP_Length < 16
               then
                  return;
               end if;
               Active_Calls := Word (RAM, Proc.Base + 2);
               if Active_Calls = 65_535 or else State.IP > 65_535 then
                  return;
               end if;
               if A /= 4 then
                  Select_Operand (A, Static_Link, Slot);
                  if Slot >= RAM'Length then
                     return;
                  end if;
               end if;
               if Name = Call then
                  Select_Operand (B mod 65_536, Domain_AD, Slot);
                  if Slot >= RAM'Length then
                     return;
                  end if;
               else
                  Domain := Access_View (RAM, Slot_AD (RAM, Ctx, 3), 2);
                  Domain_AD :=
                    Slot_AD (RAM, Domain, Natural (B mod 65_536) / 4);
               end if;
               Mark_Copied (Domain_AD);
               Domain := Access_View (RAM, Domain_AD, 2);
               Index := Natural (Shift_Right (B, 16)) / 4;
               if Domain.AP_Length = 0 then
                  Check_Type (Domain_AD, 2);
                  return;
               elsif Index >= Domain.AP_Length / 4 then
                  Code := 16#0202#;
                  return;
               end if;
               Entry_AD := Slot_AD (RAM, Domain, Index);
               Program := Resolve_System (RAM, Entry_AD, 3);
               if Program.Length not in 9 .. Max_Code_Bytes then
                  Check_Type (Entry_AD, 3);
                  return;
               elsif (Entry_AD and 2) = 0 then
                  Code := 16#0205#;
                  return;
               end if;
               Domain_AD := Underlying_AD (RAM, Domain_AD);
               declare
                  Whole : constant Segment :=
                    Resolve_System (RAM, Domain_AD, 2);
               begin
                  if Domain.Base > Whole.Base then
                     return;
                  end if;
                  Index := Index + (Whole.Base - Domain.Base) / 4;
                  Domain := Whole;
               end;
               Level := Object_Level (RAM, Domain_AD);
               Link := Slot_AD (RAM, Ctx, 9);
               Child := Resolve_Context (RAM, Link);
               Descriptor := Descriptor_Address (RAM, Link);
               DP := 1 + Word (RAM, Program.Base);
               AP := 1 + Word (RAM, Program.Base + 2);
               Initial_SP := Word (RAM, Program.Base + 4);
               if Descriptor = 0
                 or else Child.Length = 0
                 or else Child.Base = Ctx.Base
               then
                  Check_Type (Link, 4);
                  return;
               elsif DP < 16
                 or else AP < 64
                 or else AP > Child.Base
                 or else DP > RAM'Length - Child.Base
                 or else Level > 65_535
                 or else DP > Word (RAM, Proc.Base + 4) + 1
                 or else AP > Word (RAM, Proc.Base + 6) + 1
                 or else Initial_SP not in 16 .. DP
                 or else Initial_SP mod 2 /= 0
                 or else Index > 16_383
               then
                  Code := 16#0206#;
                  return;
               elsif Word (RAM, Program.Base + 6) / 4 >= Domain.AP_Length / 4
               then
                  Code := 16#0202#;
                  return;
               end if;
               Local_AD :=
                 Slot_AD (RAM, Domain, Word (RAM, Program.Base + 6) / 4);
               Set_Word (RAM, Descriptor + 10, Active_Calls + 1);
               Set_Word (RAM, Descriptor + 4, DP - 1);
               Set_Word (RAM, Descriptor + 6, AP - 1);
               RAM (Child.Base - AP .. Child.Base - 57) := [others => 0];
               RAM (Child.Base .. Child.Base + DP - 1) := [others => 0];
               Domain_AD := (Domain_AD or Write_Right) and not Delete_Right;
               Write_AD (Child, 3, Domain_AD);
               Write_AD (Child, 4, Local_AD);
               Write_AD (Child, 5, Domain_AD);
               Write_AD (Child, 6, 0);
               Write_AD (Child, 7, 0);
               Write_AD (Child, 10, Slot_AD (RAM, Ctx, 10));
               Write_AD (Child, 11, Slot_AD (RAM, Ctx, 11));
               Write_AD (Child, 12, Static_Link);
               Write_AD (Child, 13, 0);
               Set_Word (RAM, Child.Base, Natural (State.Context_Mode));
               Set_Word (RAM, Child.Base + 2, Initial_SP);
               Set_Word (RAM, Child.Base + 4, 4 * Index);
               Set_Word (RAM, Child.Base + 6, 64);
               Set_Word (RAM, Ctx.Base + 6, State.IP);
               Set_Word (RAM, Proc.Base + 2, Active_Calls + 1);
               Write_AD (Proc, 3, Link);
               Set_Word (RAM, Proc.Base + 26, Level);
               Set_Dword (RAM, Proc.Base + 28, Unsigned_32'Last);
               State.Stack_Context := Child.Base;
               State.Stack_Base := Initial_SP;
               State.Context_AD := Link;
               State.Program_AD := Entry_AD;
               State.IP := 64;
               State.Context_Switch := True;
            end;

         when Return_Op | Return_And_Fault
         =>
            declare
               Caller_AD        : constant Unsigned_32 :=
                 Slot_AD (RAM, Ctx, 8);
               Caller           : constant Segment :=
                 Resolve_Context (RAM, Caller_AD);
               IP, Active_Calls : Natural;
               Reclaimed        : Boolean;
            begin
               if (Caller_AD and 2) = 0 then
                  Code := 16#0207#;
                  return;
               elsif Caller.Length < 8
                 or else Proc.Length < 32
                 or else Proc.AP_Length < 16
               then
                  return;
               end if;
               Active_Calls := Word (RAM, Proc.Base + 2);
               if Active_Calls = 0 then
                  return;
               end if;
               Index :=
                 (if Name = Return_Op
                  then Word (RAM, Caller.Base + 4) / 4
                  else 0);
               IP :=
                 (if Name = Return_Op
                  then Word (RAM, Caller.Base + 6)
                  else 64);
               Domain := Access_View (RAM, Slot_AD (RAM, Caller, 3), 2);
               Entry_AD := Slot_AD (RAM, Domain, Index);
               if not Valid_Code (Entry_AD, IP)
                 or else (Name = Return_And_Fault
                          and then (Proc.Length < 96
                                    or else Proc.AP_Length < 48))
               then
                  return;
               end if;
               Storage_Operators.Reclaim_Stack
                 (RAM, Ctx, Caller, Proc, Reclaimed);
               if not Reclaimed then
                  return;
               end if;
               Set_Word (RAM, Proc.Base + 2, Active_Calls - 1);
               Write_AD (Proc, 3, Caller_AD);
               for Env in 0 .. 2 loop
                  Level :=
                    Object_Level
                      (RAM,
                       Underlying_AD (RAM, Slot_AD (RAM, Caller, 5 + Env)));
                  Set_Word
                    (RAM,
                     Proc.Base + 26 + 2 * Env,
                     Natural'Min (65_535, Level));
               end loop;
               --  A caller can return to an intersegment branch target.
               --  Only callable instruction objects define header fields.
               State.Stack_Context := Caller.Base;
               State.Stack_Base := 16;
               State.Context_AD := Caller_AD;
               State.Program_AD := Entry_AD;
               State.IP := IP;
               State.Context_Switch := True;
            end;

         when others
         =>
            Result := Unsupported_Instruction;
            return;
      end case;
      Result := Executed;
   end Execute;
   procedure Execute
     (RAM               : in out Byte_Array;
      Ctx, Proc         : Segment;
      Name              : Operator_Id;
      A, B              : Unsigned_32;
      Bottom            : Natural;
      Stack_Destination : Boolean;
      State             : in out Machine;
      Value             : out Unsigned_32;
      Result            : out Step_Result)
   is
      Code : Natural;
   begin
      Execute
        (RAM,
         Ctx,
         Proc,
         Name,
         A,
         B,
         Bottom,
         Stack_Destination,
         State,
         Value,
         Result,
         Code);
      pragma Assert (Code <= 65_536);
   end Execute;
end GDP.Control_Operators;
