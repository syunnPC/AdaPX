--  SPDX-License-Identifier: Apache-2.0

with GDP.Integer_Stack;
with GDP_Objects; use GDP_Objects;
with Interfaces;  use Interfaces;

package body GDP.Storage_Operators
  with SPARK_Mode
is
   Valid      : constant Unsigned_32 := 1;
   Delete_Bit : constant Unsigned_32 := 2**16;
   Unchecked  : constant Unsigned_32 := 2**17;
   Read_Bit   : constant Unsigned_32 := 2**18;
   Write_Bit  : constant Unsigned_32 := 2**19;
   Rights     : constant Unsigned_32 := 16#000F_000E#;
   Indices    : constant Unsigned_32 := 16#FFF0_FFF0#;

   AD_Invalid      : constant := 16#0200#;
   OD_Invalid      : constant := 16#0201#;
   Delete_Denied   : constant := 16#0203#;
   Level_Mismatch  : constant := 16#0204#;
   Source_Invalid  : constant := 16#0205#;
   Rights_Denied   : constant := 16#0206#;
   Create_Denied   : constant := 16#0207#;
   Type_Mismatch   : constant := 16#0208#;
   Lock_Mismatch   : constant := 16#0209#;
   Invalid_Extent  : constant := 16#0209#;
   Refine_Overflow : constant := 16#020A#;
   OD_Exhausted    : constant := 16#020B#;

   Segment_Overflow : constant := 16#0080#;
   Read_Denied      : constant := 16#00C0#;
   Write_Denied     : constant := 16#00E0#;
   Access_Env       : constant := 16#2000#;
   Context_AP       : constant := 16#3000#;
   Interconnect_DP  : constant := 16#B000#;
   On_Write         : constant := 16#4000#;
   Entry_Type       : constant := 16#0040#;
   System_Type      : constant := 16#8040#;

   procedure Set_Fault
     (Fault    : in out Instruction_Fault;
      Code     : Positive;
      Selector : Natural := 0;
      Offset   : Natural := 0)
   with Pre => Code <= 65_535 and then Selector <= 65_535;

   procedure Set_Fault
     (Fault    : in out Instruction_Fault;
      Code     : Positive;
      Selector : Natural := 0;
      Offset   : Natural := 0) is
   begin
      Fault.Has_Code := True;
      Fault.Code := Code;
      Fault.Access_Selector := Selector;
      Fault.Displacement := Offset mod 65_536;
   end Set_Fault;

   procedure Descriptor_Fault
     (Fault : in out Instruction_Fault; Code : Positive; AD : Unsigned_32)
   with Pre => Code <= 65_535;

   procedure Descriptor_Fault
     (Fault : in out Instruction_Fault; Code : Positive; AD : Unsigned_32) is
   begin
      Set_Fault
        (Fault,
         Code,
         Natural (Shift_Right (AD, 4) and 4095),
         Natural (Shift_Right (AD, 20)));
   end Descriptor_Fault;

   function Read
     (Memory : Byte_Array; Address : Natural; Size : Positive)
      return Unsigned_32
   with
     Pre  =>
       Size <= 4
       and then Address in Memory'Range
       and then Size - 1 <= Memory'Last - Address,
     Post =>
       (case Size is
          when 1      => Read'Result <= 255,
          when 2      => Read'Result <= 65_535,
          when 3      => Read'Result <= 16#FF_FFFF#,
          when others => True);

   function Read
     (Memory : Byte_Array; Address : Natural; Size : Positive)
      return Unsigned_32
   is
      Data : Unsigned_32 := Unsigned_32 (Memory (Address));
   begin
      if Size >= 2 then
         Data := Data + 256 * Unsigned_32 (Memory (Address + 1));
      end if;
      if Size >= 3 then
         Data := Data + 65_536 * Unsigned_32 (Memory (Address + 2));
      end if;
      if Size = 4 then
         Data := Data + 16#100_0000# * Unsigned_32 (Memory (Address + 3));
      end if;
      return Data;
   end Read;

   procedure Write
     (Memory  : in out Byte_Array;
      Address : Natural;
      Size    : Positive;
      Data    : Unsigned_32)
   with
     Pre =>
       Size <= 4
       and then Address in Memory'Range
       and then Size - 1 <= Memory'Last - Address;

   procedure Write
     (Memory  : in out Byte_Array;
      Address : Natural;
      Size    : Positive;
      Data    : Unsigned_32) is
   begin
      for I in 0 .. Size - 1 loop
         Memory (Address + I) := Byte'Mod (Shift_Right (Data, 8 * I));
      end loop;
   end Write;

   function Part (Data : Unsigned_64; Shift : Natural := 0) return Natural
   is (Natural (Shift_Right (Data, Shift) and 16#FFFF#))
   with Post => Part'Result <= 65_535;

   function Fits (Base, Length, Address, Size : Natural) return Boolean
   is (Address <= Length
       and then Size <= Length - Address
       and then Base <= Max_RAM
       and then Address <= Max_RAM - Base
       and then Size <= Max_RAM - Base - Address);

   type View is record
      DP, AP, DP_Length, AP_Length : Natural := 0;
      OD, Root                     : Natural := 0;
   end record;

   function Storage_View (RAM : Byte_Array; AD : Unsigned_32) return View
   with
     Pre  => RAM'First = 0 and then RAM'Length <= Max_RAM,
     Post =>
       (if Storage_View'Result.OD /= 0
        then
          RAM'Length >= 16
          and then Storage_View'Result.OD <= RAM'Length - 16
          and then Storage_View'Result.Root in 1 .. RAM'Length - 16
          and then (if Storage_View'Result.DP_Length /= 0
                    then
                      Storage_View'Result.DP <= RAM'Length
                      and then Storage_View'Result.DP_Length
                               <= RAM'Length - Storage_View'Result.DP));

   function Storage_View (RAM : Byte_Array; AD : Unsigned_32) return View is
      OD                   : constant Natural := Descriptor_Address (RAM, AD);
      Root                 : Natural := OD;
      Data                 : View;
      DP_Offset, AP_Offset : Natural := 0;
   begin
      if OD = 0 then
         return Data;
      end if;
      if (RAM (OD) and 7) = 6 then
         Root := Descriptor_Address (RAM, Underlying_AD (RAM, AD));
         DP_Offset := Natural (Read (RAM, OD + 6, 2));
         AP_Offset := Natural (Read (RAM, OD + 12, 2));
      end if;
      if Root = 0
        or else (RAM (Root) and 16#17#) /= 16#17#
        or else RAM (OD + 8) >= 64
        or else RAM (Root + 8) >= 64
        or else RAM (OD + 8) mod 32 not in 0 .. 14 | 16
        or else RAM (Root + 8) mod 32 not in 0 .. 14 | 16
      then
         return Data;
      end if;

      Data.DP := Natural (Read (RAM, Root + 1, 3));
      Data.AP := Data.DP;
      Data.DP_Length :=
        (if (RAM (Root) and 8) /= 0
         then 1 + Natural (Read (RAM, Root + 4, 2))
         else 0);
      Data.AP_Length := 1 + Natural (Read (RAM, Root + 6, 2));
      if Data.AP_Length < 4 then
         Data.AP_Length := 0;
      end if;
      if Data.AP_Length > Data.AP or else Data.DP + Data.DP_Length > RAM'Length
      then
         return (others => 0);
      end if;
      if OD /= Root then
         declare
            DP_Length  : constant Natural :=
              (if (RAM (OD) and 8) /= 0
               then 1 + Natural (Read (RAM, OD + 4, 2))
               else 0);
            AP_Length  : constant Natural :=
              1 + Natural (Read (RAM, OD + 14, 2));
            Visible_AP : constant Natural :=
              (if AP_Length < 4 then 0 else AP_Length);
         begin
            if (DP_Length /= 0 and then DP_Offset + DP_Length > Data.DP_Length)
              or else AP_Offset mod 4 /= 0
              or else AP_Offset + Visible_AP > Data.AP_Length
            then
               return (others => 0);
            end if;
            Data.DP := Data.DP + DP_Offset;
            Data.AP := Data.AP - AP_Offset;
            Data.DP_Length := DP_Length;
            Data.AP_Length := Visible_AP;
         end;
      end if;
      Data.OD := OD;
      Data.Root := Root;
      return Data;
   end Storage_View;

   type Selected_AD is record
      Image : Unsigned_32 := 0;
      Slot  : Natural := 0;
      Level : Natural := 0;
      Found : Boolean := False;
   end record;

   function Has_AP
     (RAM : Byte_Array; Obj : Segment; Size : Natural) return Boolean
   is (Size <= Obj.AP_Length
       and then Size <= Obj.Base
       and then Obj.Base <= RAM'Length)
   with Pre => RAM'Length <= Max_RAM;

   function Has_DP
     (RAM : Byte_Array; Obj : Segment; Size : Natural) return Boolean
   is (Size <= Obj.Length
       and then Obj.Base <= RAM'Length
       and then Size <= RAM'Length - Obj.Base)
   with Pre => RAM'Length <= Max_RAM;

   function Select_Slot
     (RAM                  : Byte_Array;
      Ctx, Current_Process : Segment;
      Selector             : Natural;
      Changing             : Boolean := False) return Selected_AD
   with
     Pre  =>
       RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then Ctx.Base <= RAM'Length
       and then Ctx.AP_Length <= Ctx.Base
       and then Selector <= 65_535,
     Post =>
       (if Select_Slot'Result.Found
        then
          RAM'Length >= 4 and then Select_Slot'Result.Slot <= RAM'Length - 4);

   function Select_Slot
     (RAM                  : Byte_Array;
      Ctx, Current_Process : Segment;
      Selector             : Natural;
      Changing             : Boolean := False) return Selected_AD
   is
      Env         : constant Natural := Selector mod 4;
      Selected    : Selected_AD;
      Env_AD      : Unsigned_32;
      Environment : Segment;
   begin
      Select_AD
        (RAM,
         Ctx.Base,
         Ctx.AP_Length,
         Selector,
         Selected.Image,
         Selected.Slot,
         Selected.Found,
         Changing);
      if not Selected.Found then
         return Selected;
      end if;
      if Env /= 0 then
         Env_AD := Slot_AD (RAM, Ctx, 4 + Env);
         Selected.Level := Object_Level (RAM, Underlying_AD (RAM, Env_AD));
      else
         Env_AD := Slot_AD (RAM, Current_Process, 3);
         Environment := Resolve_Context (RAM, Env_AD);
         if Environment.Base = Ctx.Base and then Environment.Length /= 0 then
            Selected.Level := Object_Level (RAM, Env_AD);
         elsif Has_DP (RAM, Current_Process, 4) then
            Selected.Level :=
              Natural (Read (RAM, Current_Process.Base + 2, 2));
         end if;
      end if;
      return Selected;
   end Select_Slot;

   function Can_Copy
     (RAM : Byte_Array; AD : Unsigned_32; Level : Natural) return Boolean
   with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;

   function Can_Copy
     (RAM : Byte_Array; AD : Unsigned_32; Level : Natural) return Boolean
   is
      OD : constant Natural := Descriptor_Address (RAM, AD);
   begin
      return
        (AD and Valid) = 0
        or else (OD /= 0
                 and then ((AD and Unchecked) /= 0
                           or else Read (RAM, OD + 10, 2)
                                   <= Unsigned_32 (Level)));
   end Can_Copy;

   function Can_Overwrite (Destination : Selected_AD) return Boolean
   is (Destination.Found
       and then ((Destination.Image and Valid) = 0
                 or else (Destination.Image and Delete_Bit) /= 0));

   procedure Selection_Fault
     (RAM      : Byte_Array;
      Ctx      : Segment;
      Selector : Natural;
      Changing : Boolean;
      Fault    : in out Instruction_Fault)
   with
     Pre =>
       RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then Selector <= 65_535;

   procedure Selection_Fault
     (RAM      : Byte_Array;
      Ctx      : Segment;
      Selector : Natural;
      Changing : Boolean;
      Fault    : in out Instruction_Fault)
   is
      Env       : constant Natural := Selector mod 4;
      Offset    : constant Natural := 4 * (Selector / 4 + 1);
      Direction : constant Natural := (if Changing then On_Write else 0);
      Env_AD    : Unsigned_32;
      Scope     : Segment;
   begin
      if Env = 0 then
         Set_Fault
           (Fault,
            Context_AP + Direction + Segment_Overflow,
            Selector,
            Offset);
         return;
      end if;
      if not Has_AP (RAM, Ctx, 4 * (5 + Env)) then
         Set_Fault
           (Fault, Context_AP + Segment_Overflow, Selector, 4 * (5 + Env));
         return;
      end if;
      Env_AD := Slot_AD (RAM, Ctx, 4 + Env);
      if (Env_AD and Valid) = 0 then
         Set_Fault (Fault, AD_Invalid, Selector);
      elsif (Env_AD and Read_Bit) = 0 then
         Set_Fault (Fault, Access_Env + Read_Denied, Selector, Offset);
      elsif Changing and then (Env_AD and Write_Bit) = 0 then
         Set_Fault
           (Fault, Access_Env + On_Write + Write_Denied, Selector, Offset);
      else
         Scope := Access_View (RAM, Env_AD, 32);
         if Scope.AP_Length /= 0 and then Offset > Scope.AP_Length then
            Set_Fault
              (Fault,
               Access_Env + Direction + Segment_Overflow,
               Selector,
               Offset);
         end if;
      end if;
   end Selection_Fault;

   procedure Qualification_Fault
     (RAM      : Byte_Array;
      AD       : Unsigned_32;
      Expected : Natural;
      Fault    : in out Instruction_Fault)
   with
     Pre =>
       RAM'First = 0 and then RAM'Length <= Max_RAM and then Expected <= 31;

   procedure Qualification_Fault
     (RAM      : Byte_Array;
      AD       : Unsigned_32;
      Expected : Natural;
      Fault    : in out Instruction_Fault)
   is
      OD : constant Natural := Descriptor_Address (RAM, AD);
   begin
      if (AD and Valid) = 0 then
         Descriptor_Fault (Fault, AD_Invalid, AD);
      elsif OD /= 0 then
         if (RAM (OD) and 4) = 0 then
            Descriptor_Fault (Fault, OD_Invalid, AD);
         elsif (RAM (OD) and 16#17#) /= 16#17# then
            Descriptor_Fault (Fault, Entry_Type + 23, AD);
         elsif Natural (RAM (OD + 8) mod 32) /= Expected then
            Descriptor_Fault (Fault, System_Type + Expected, AD);
         end if;
      end if;
   end Qualification_Fault;

   procedure Copy_Fault
     (RAM             : Byte_Array;
      AD              : Unsigned_32;
      Level, Selector : Natural;
      Fault           : in out Instruction_Fault)
   with
     Pre =>
       RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then Selector <= 65_535;

   procedure Copy_Fault
     (RAM             : Byte_Array;
      AD              : Unsigned_32;
      Level, Selector : Natural;
      Fault           : in out Instruction_Fault)
   is
      OD : constant Natural := Descriptor_Address (RAM, AD);
   begin
      if OD /= 0
        and then (AD and Unchecked) = 0
        and then Read (RAM, OD + 10, 2) > Unsigned_32 (Level)
      then
         Set_Fault (Fault, Level_Mismatch, Selector);
      end if;
   end Copy_Fault;

   procedure Set_Copied (RAM : in out Byte_Array; AD : Unsigned_32)
   with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;

   procedure Set_Copied (RAM : in out Byte_Array; AD : Unsigned_32) is
      OD : constant Natural := Descriptor_Address (RAM, AD);
   begin
      if OD /= 0 then
         RAM (OD + 9) := RAM (OD + 9) or 1;
      end if;
   end Set_Copied;

   procedure Store_AD
     (RAM : in out Byte_Array; Destination : Selected_AD; AD : Unsigned_32)
   with
     Pre =>
       RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then RAM'Length >= 4
       and then Destination.Slot <= RAM'Length - 4;

   procedure Store_AD
     (RAM : in out Byte_Array; Destination : Selected_AD; AD : Unsigned_32) is
   begin
      Write
        (RAM,
         Destination.Slot,
         4,
         (if (AD and Valid) /= 0 then AD or Delete_Bit else AD));
   end Store_AD;

   type Allocation is record
      AD                            : Unsigned_32 := 0;
      OD, Header, Level, Next_Index : Natural := 0;
      Resource                      : Segment := (others => 0);
      Failure                       : Natural := 0;
      Fault_AD                      : Unsigned_32 := 0;
   end record;

   function Plan_OD
     (RAM : Byte_Array; Ctx, Current_Process : Segment; Selector : Natural)
      return Allocation
   with
     Pre  =>
       RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then Ctx.Base <= RAM'Length
       and then Ctx.AP_Length <= Ctx.Base
       and then Selector <= 65_535,
     Post =>
       Plan_OD'Result.Failure <= 65_535
       and then (if Plan_OD'Result.OD /= 0
                 then
                   RAM'Length >= 16
                   and then Plan_OD'Result.OD <= RAM'Length - 16
                   and then Plan_OD'Result.Header in 1 .. RAM'Length - 16
                   and then Has_AP (RAM, Plan_OD'Result.Resource, 12)
                   and then Plan_OD'Result.Level <= 65_535);

   function Plan_OD
     (RAM : Byte_Array; Ctx, Current_Process : Segment; Selector : Natural)
      return Allocation
   is
      Plan         : Allocation;
      Source       : Selected_AD;
      Header_AD    : Unsigned_32;
      First, Index : Natural;
      Stack        : constant Boolean := Selector = 0;
      Header_Flags : Byte;
   begin
      if Stack then
         Plan.Resource := Current_Process;
      else
         Source := Select_Slot (RAM, Ctx, Current_Process, Selector);
         if not Source.Found then
            return (others => <>);
         elsif (Source.Image and Valid) = 0 then
            return
              (Failure => AD_Invalid, Fault_AD => Source.Image, others => <>);
         elsif (Source.Image and 2) = 0 then
            return
              (Failure  => Create_Denied,
               Fault_AD => Source.Image,
               others   => <>);
         end if;
         Plan.Resource := Resolve_System (RAM, Source.Image, 9);
         if Plan.Resource = (0, 0, 0) then
            return (Fault_AD => Source.Image, others => <>);
         end if;
      end if;
      if not Has_AP (RAM, Plan.Resource, 12)
        or else not Has_DP (RAM, Plan.Resource, 4)
      then
         return (others => <>);
      end if;
      Header_AD := Read (RAM, Plan.Resource.Base - 8, 4);
      Plan.Header := Descriptor_Address (RAM, Header_AD);
      if Plan.Header = 0 then
         return (others => <>);
      end if;
      Header_Flags := RAM (Plan.Header) and 16#3F#;
      if (Header_Flags and 16#1F#) /= 4 then
         return
           (Failure => Entry_Type + 4, Fault_AD => Header_AD, others => <>);
      elsif Header_Flags /= (if Stack then 16#24# else 4) then
         return (others => <>);
      end if;
      First := Natural (Shift_Right (Read (RAM, Plan.Header, 4), 20));
      if Stack then
         if First >= Natural (Shift_Right (Read (RAM, Plan.Header + 4, 2), 4))
         then
            return (Failure => OD_Exhausted, others => <>);
         end if;
         Index := First + 1;
         Plan.Next_Index := Index;
      else
         if First = 0 then
            return (Failure => OD_Exhausted, others => <>);
         end if;
         Index := First;
      end if;
      Plan.Level := Natural (Read (RAM, Plan.Resource.Base + 2, 2));
      Plan.AD :=
        (Header_AD and 16#FFF0_0000#)
        or Shift_Left (Unsigned_32 (Index), 4)
        or 16#000D_000F#;
      if Plan.Level = 0 then
         Plan.AD := Plan.AD or Unchecked;
      end if;
      Plan.OD := Descriptor_Address (RAM, Plan.AD);
      if Plan.OD = 0 or else Plan.OD = Plan.Header then
         return (others => <>);
      end if;
      if not Stack then
         if (RAM (Plan.OD) and 16#1F#) /= 0 then
            return (Failure => Entry_Type, Fault_AD => Plan.AD, others => <>);
         end if;
         Plan.Next_Index := Natural (Shift_Right (Read (RAM, Plan.OD, 4), 20));
         if Plan.Next_Index = Index then
            return (others => <>);
         end if;
      end if;
      return Plan;
   end Plan_OD;

   function Rounded (Length : Natural) return Natural
   is ((Length + 7) / 8 * 8)
   with Pre => Length <= 65_536, Post => Rounded'Result <= 65_536;

   procedure Reclaim_Stack
     (RAM                          : in out Byte_Array;
      Ctx, Caller, Current_Process : Segment;
      Success                      : out Boolean)
   is
      Child_Descriptor          : constant Unsigned_32 :=
        Slot_AD (RAM, Ctx, 10);
      Caller_Descriptor         : constant Unsigned_32 :=
        Slot_AD (RAM, Caller, 10);
      Child_Storage             : constant Unsigned_32 :=
        Slot_AD (RAM, Ctx, 11);
      Caller_Storage            : constant Unsigned_32 :=
        Slot_AD (RAM, Caller, 11);
      Header_AD                 : constant Unsigned_32 :=
        Slot_AD (RAM, Current_Process, 1);
      Child_Index               : constant Natural :=
        Natural (Shift_Right (Child_Descriptor, 4) and 16#FFF#);
      Caller_Index              : constant Natural :=
        (if (Caller_Descriptor and Valid) = 0
         then 0
         else Natural (Shift_Right (Caller_Descriptor, 4) and 16#FFF#));
      Header, Block, Resume_End : Natural := 0;
      Base, Length, OD          : Natural;
      PSO                       : Segment;
      Block_Offset              : Natural;
   begin
      Success := False;
      if Child_Descriptor /= Caller_Descriptor then
         Header := Descriptor_Address (RAM, Header_AD);
         if Header = 0
           or else (RAM (Header) and 16#3F#) /= 16#24#
           or else (Child_Descriptor and Valid) = 0
           or else (Child_Descriptor and 16#FFF0_0000#)
                   /= (Header_AD and 16#FFF0_0000#)
           or else ((Caller_Descriptor and Valid) /= 0
                    and then (Caller_Descriptor and 16#FFF0_0000#)
                             /= (Header_AD and 16#FFF0_0000#))
           or else Caller_Index >= Child_Index
           or else Child_Index
                   /= Natural (Shift_Right (Read (RAM, Header, 4), 20))
         then
            return;
         end if;
      end if;
      if Child_Storage /= Caller_Storage then
         PSO := Resolve_System (RAM, Slot_AD (RAM, Current_Process, 0), 10);
         if Header = 0
           or else (Child_Storage and Valid) = 0
           or else (Child_Storage and 16#FFF0_0000#)
                   /= (Header_AD and 16#FFF0_0000#)
           or else not Has_DP (RAM, PSO, 32)
           or else (RAM (PSO.Base) and 3) /= 0
         then
            return;
         end if;
         Block_Offset :=
           16 * Natural (Read (RAM, PSO.Base + 4, 2) and 16#FFF#);
         if Block_Offset < 16
           or else not Has_DP (RAM, PSO, Block_Offset + 16)
           or else Read (RAM, PSO.Base + 2, 2) /= Read (RAM, PSO.Base + 4, 2)
         then
            return;
         end if;
         Block := PSO.Base + Block_Offset;
         if (Caller_Storage and Valid) /= 0 then
            OD := Descriptor_Address (RAM, Caller_Storage);
            if OD = 0
              or else (RAM (OD) and 16#17#) /= 16#17#
              or else (Caller_Storage and 16#FFF0_0000#)
                      /= (Header_AD and 16#FFF0_0000#)
            then
               return;
            end if;
            Base := Natural (Read (RAM, OD + 1, 3));
            Length := 1 + Natural (Read (RAM, OD + 6, 2));
            Length := (if Length < 4 then 0 else Rounded (Length));
            if Base < Length + 8 then
               return;
            end if;
            Resume_End := Base - Length - 8;
         else
            --  An empty caller stack has no previous storage AD.
            --  The first child storage object ends at the old free boundary.
            for I in Caller_Index + 1 .. Child_Index loop
               OD :=
                 Descriptor_Address
                   (RAM,
                    (Header_AD and 16#FFF0_0000#)
                    or Shift_Left (Unsigned_32 (I), 4)
                    or Valid);
               if OD = 0 then
                  return;
               end if;
               if (RAM (OD) and 16#17#) = 16#17# then
                  Base := Natural (Read (RAM, OD + 1, 3));
                  Length :=
                    (if (RAM (OD) and 8) /= 0
                     then Rounded (1 + Natural (Read (RAM, OD + 4, 2)))
                     else 0);
                  Resume_End := Base + Length;
                  exit;
               end if;
            end loop;
         end if;
         if Resume_End mod 8 /= 0
           or else Resume_End > RAM'Length
           or else Unsigned_32 (Resume_End) <= Read (RAM, Block + 4, 4)
         then
            return;
         end if;
      end if;

      if Block /= 0 then
         Write (RAM, Block + 4, 4, Unsigned_32 (Resume_End));
         RAM (Block + 8) := RAM (Block + 8) or 2;
      end if;
      if Header /= 0 then
         Write
           (RAM,
            Header,
            4,
            (Read (RAM, Header, 4) and 16#000F_FFFF#)
            or Shift_Left (Unsigned_32 (Caller_Index), 20));
      end if;
      Success := True;
   end Reclaim_Stack;

   type Physical_Allocation is record
      Start, Block, Index, Current, Claim : Natural := 0;
      Failure, Expected_Type              : Natural := 0;
      Fault_AD                            : Unsigned_32 := 0;
   end record;

   function Plan_Physical
     (RAM                    : Byte_Array;
      Request                : Allocation;
      Total, Rounded_Content : Natural;
      Stack                  : Boolean) return Physical_Allocation
   with
     Pre  =>
       RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then Has_AP (RAM, Request.Resource, 12)
       and then Total in 8 .. 131_080,
     Post =>
       Plan_Physical'Result.Failure <= 65_535
       and then Plan_Physical'Result.Expected_Type <= 31
       and then (if Plan_Physical'Result.Block /= 0
                 then
                   Total <= RAM'Length
                   and then Plan_Physical'Result.Start <= RAM'Length - Total
                   and then RAM'Length >= 16
                   and then Plan_Physical'Result.Block <= RAM'Length - 16
                   and then Plan_Physical'Result.Current <= RAM'Length - 2
                   and then (if Plan_Physical'Result.Claim /= 0
                             then
                               Plan_Physical'Result.Claim <= RAM'Length - 4));

   function Plan_Physical
     (RAM                    : Byte_Array;
      Request                : Allocation;
      Total, Rounded_Content : Natural;
      Stack                  : Boolean) return Physical_Allocation
   is
      PSO_AD                                    : constant Unsigned_32 :=
        Read (RAM, Request.Resource.Base - 4, 4);
      Claim_AD                                  : constant Unsigned_32 :=
        Read (RAM, Request.Resource.Base - 12, 4);
      PSO                                       : constant Segment :=
        Resolve_System (RAM, PSO_AD, 10);
      Claim                                     : Segment;
      Plan                                      : Physical_Allocation;
      First, Last, Initial, Index, Count, Block : Natural;
      Start, Finish                             : Long_Long_Integer;
   begin
      if not Has_DP (RAM, PSO, 32) then
         return (Expected_Type => 10, Fault_AD => PSO_AD, others => <>);
      elsif (RAM (PSO.Base) and 3) /= 0 then
         return (Failure => 16#0209#, others => <>);
      end if;
      if not Stack and then (Claim_AD and Valid) /= 0 then
         Claim := Resolve_System (RAM, Claim_AD, 11);
         if not Has_DP (RAM, Claim, 4) then
            return (Expected_Type => 11, Fault_AD => Claim_AD, others => <>);
         elsif Read (RAM, Claim.Base, 4)
               not in Unsigned_32 (Total) .. 16#7FFF_FFFF#
         then
            return (Failure => 16#020F#, others => <>);
         end if;
         Plan.Claim := Claim.Base;
      end if;
      First := Natural (Read (RAM, PSO.Base + 2, 2) and 16#FFF#);
      Initial := Natural (Read (RAM, PSO.Base + 4, 2) and 16#FFF#);
      Count := PSO.Length / 16;
      if First = 0 or else Initial not in First .. Count - 1 then
         return (others => <>);
      end if;
      Last := First;
      while Last < Count and then (RAM (PSO.Base + 16 * Last + 8) and 1) = 0
      loop
         pragma Loop_Invariant (Last in First .. Count - 1);
         pragma Loop_Variant (Increases => Last);
         Last := Last + 1;
      end loop;
      if Last = Count then
         return (Failure => 16#020D#, others => <>);
      elsif Initial > Last
        or else (Stack and then (First /= Last or else First /= Initial))
      then
         return (others => <>);
      end if;
      Index := Initial;
      for Attempt in First .. Last loop
         pragma Loop_Invariant (Index in First .. Last);
         pragma
           Loop_Invariant
             (Plan.Claim = 0 or else Plan.Claim <= RAM'Length - 4);
         Block := PSO.Base + 16 * Index;
         Start := Long_Long_Integer (Read (RAM, Block, 4));
         Finish := Long_Long_Integer (Read (RAM, Block + 4, 4));
         if Start mod 8 /= 0
           or else Finish mod 8 /= 0
           or else Finish > Long_Long_Integer (RAM'Length)
           or else Start > Finish
         then
            return (others => <>);
         end if;
         if Finish - Start >= Long_Long_Integer (Total) then
            if (RAM (Block + 8) and 2) /= 0 and then Rounded_Content > 2_304
            then
               return (Failure => 16#0208#, others => <>);
            end if;
            Plan.Start :=
              (if Stack then Natural (Finish) - Total else Natural (Start));
            Plan.Block := Block;
            Plan.Index := Index;
            Plan.Current := PSO.Base + 4;
            return Plan;
         end if;
         Index := (if Index = Last then First else Index + 1);
      end loop;
      return (Failure => 16#020E#, others => <>);
   end Plan_Physical;

   procedure Create
     (RAM                  : in out Byte_Array;
      Ctx, Current_Process : Segment;
      Name                 : Operator_Id;
      A, B, C              : Unsigned_64;
      Done                 : out Boolean;
      Fault                : in out Instruction_Fault)
   with
     Pre =>
       RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then Ctx.Base <= RAM'Length
       and then Ctx.AP_Length <= Ctx.Base;

   procedure Create
     (RAM                  : in out Byte_Array;
      Ctx, Current_Process : Segment;
      Name                 : Operator_Id;
      A, B, C              : Unsigned_64;
      Done                 : out Boolean;
      Fault                : in out Instruction_Fault)
   is
      Refine                                                   :
        constant Boolean :=
          Name in Create_Refinement | Create_Typed_Refinement;
      Typed                                                    :
        constant Boolean :=
          Name in Create_Typed_Object | Create_Typed_Refinement;
      Resource                                                 :
        constant Natural :=
          (if Name = Create_Typed_Refinement then Part (A, 16) else Part (A));
      Destination                                              :
        constant Natural :=
          (if Name = Create_Typed_Refinement
           then Part (A, 32)
           elsif Name = Create_Typed_Object
           then Part (B, 16)
           else Part (B));
      Description                                              :
        constant Unsigned_64 :=
          (if Name = Create_Typed_Refinement then B else C);
      Target                                                   :
        constant Selected_AD :=
          Select_Slot
            (RAM, Ctx, Current_Process, Destination, Changing => True);
      Plan                                                     : Allocation;
      Source_Selector                                          :
        constant Natural := (if Typed then Part (A, 48) else Part (B, 16));
      TCO_Selector, AP_Length, DP_Length, AP_Offset, DP_Offset : Natural := 0;
      Object_Type                                              : Unsigned_32 :=
        0;
      TDO, Bypass                                              : Unsigned_32 :=
        0;
      AD                                                       : Unsigned_32;
      Source                                                   : Selected_AD;
      Physical                                                 :
        Physical_Allocation;
      Fence, Total                                             : Natural := 0;
      AP_Rounded, DP_Rounded                                   : Natural;
      Size_Field                                               : Natural;
      TCO                                                      : Segment;
      procedure Set_Allocation_Details
      with
        Pre =>
          RAM'First = 0
          and then RAM'Length <= Max_RAM
          and then Ctx.Base <= RAM'Length
          and then Ctx.AP_Length <= Ctx.Base;

      procedure Set_Allocation_Details is
      begin
         if Fault.Has_Code then
            Fault.Allocation := True;
            Fault.Allocation_Destination := Destination;
            if Resource /= 0 then
               Fault.Allocation_SRO :=
                 Select_Slot (RAM, Ctx, Current_Process, Resource).Image;
            end if;
         end if;
      end Set_Allocation_Details;
   begin
      Done := False;
      if Typed then
         TCO_Selector := (if Refine then Part (A) else Part (B));
         Source := Select_Slot (RAM, Ctx, Current_Process, TCO_Selector);
         if not Source.Found then
            Selection_Fault (RAM, Ctx, TCO_Selector, False, Fault);
            return;
         end if;
         TCO := Resolve_System (RAM, Source.Image, 14);
         if not Has_AP (RAM, TCO, 4) or else not Has_DP (RAM, TCO, 4) then
            Qualification_Fault (RAM, Source.Image, 14, Fault);
            return;
         elsif (Source.Image and (if Refine then 8 else 2)) = 0 then
            Set_Fault (Fault, Rights_Denied, TCO_Selector);
            return;
         end if;
         if not Refine then
            TDO := Read (RAM, TCO.Base - 4, 4);
            Set_Copied (RAM, TDO);
         end if;
         Object_Type := Read (RAM, TCO.Base + 1, 1);
         if Object_Type / 32 > 2 or else Object_Type mod 32 not in 0 .. 14 | 16
         then
            return;
         end if;
      end if;

      if Refine then
         Source := Select_Slot (RAM, Ctx, Current_Process, Source_Selector);
         if not Source.Found then
            Selection_Fault (RAM, Ctx, Source_Selector, False, Fault);
            return;
         elsif (Source.Image and Valid) = 0 then
            Set_Fault (Fault, Source_Invalid, Source_Selector);
            return;
         end if;
         Set_Copied (RAM, Source.Image);
         AP_Offset := Part (Description, 16);
         DP_Offset := Part (Description, 48);
         Size_Field := Part (Description) / 2;
         if (Description and 1) /= 0 then
            DP_Length := Part (Description, 32) + 1;
         end if;
         declare
            Base : constant View := Storage_View (RAM, Source.Image);
         begin
            if Size_Field /= 0 then
               AP_Length := Size_Field * 2 + 2;
            end if;
            if Base.OD = 0 then
               declare
                  Source_OD : constant Natural :=
                    Descriptor_Address (RAM, Source.Image);
               begin
                  if Source_OD /= 0
                    and then (RAM (Source_OD) and 7) not in 6 | 7
                  then
                     Descriptor_Fault (Fault, Entry_Type + 6, Source.Image);
                  end if;
               end;
               return;
            elsif Typed and then Unsigned_32 (RAM (Base.OD + 8)) /= Object_Type
            then
               Set_Fault (Fault, Type_Mismatch, Source_Selector);
               return;
            elsif AP_Offset mod 4 /= 0
              or else AP_Offset + AP_Length > 65_536
              or else (DP_Length > 0 and then DP_Offset + DP_Length > 65_536)
            then
               Set_Fault (Fault, Invalid_Extent, Source_Selector);
               return;
            elsif AP_Offset + AP_Length > Base.AP_Length
              or else (DP_Length > 0
                       and then DP_Offset + DP_Length > Base.DP_Length)
            then
               Set_Fault (Fault, Refine_Overflow, Source_Selector);
               return;
            end if;
            Bypass := Source.Image and Indices;
            if Base.Root /= Base.OD then
               Bypass := Read (RAM, Base.OD, 4) and Indices;
               AP_Offset := AP_Offset + Natural (Read (RAM, Base.OD + 12, 2));
               DP_Offset := DP_Offset + Natural (Read (RAM, Base.OD + 6, 2));
               if DP_Offset > 65_535 or else AP_Offset > 65_535 then
                  return;
               end if;
            end if;
         end;
      end if;

      Plan := Plan_OD (RAM, Ctx, Current_Process, Resource);
      if Plan.OD = 0 then
         if Plan.Failure in Entry_Type | Entry_Type + 4 then
            Descriptor_Fault (Fault, Plan.Failure, Plan.Fault_AD);
         elsif Plan.Failure /= 0 then
            Set_Fault (Fault, Plan.Failure, Resource);
         elsif Plan.Fault_AD /= 0 then
            Qualification_Fault (RAM, Plan.Fault_AD, 9, Fault);
         elsif Resource /= 0
           and then not Select_Slot (RAM, Ctx, Current_Process, Resource).Found
         then
            Selection_Fault (RAM, Ctx, Resource, False, Fault);
         end if;
         Set_Allocation_Details;
         return;
      elsif Resource = 0 and then not Has_AP (RAM, Ctx, 48) then
         return;
      end if;
      AD := Plan.AD;
      if Refine then
         if not Can_Copy (RAM, Source.Image, Plan.Level) then
            Copy_Fault (RAM, Source.Image, Plan.Level, Source_Selector, Fault);
            return;
         end if;
         AD :=
           (AD and not (Read_Bit or Write_Bit or 14))
           or (Source.Image and (Read_Bit or Write_Bit or 14));
      else
         if not Can_Copy (RAM, TDO, Plan.Level) then
            Copy_Fault (RAM, TDO, Plan.Level, TCO_Selector, Fault);
            return;
         end if;
         Size_Field := Part (Description, 16) / 2;
         if Size_Field /= 0 then
            AP_Length := Size_Field * 2 + 2;
         end if;
         if (Description and 2**16) /= 0 then
            DP_Length := Part (Description) + 1;
         end if;
         AP_Rounded := Rounded (AP_Length);
         DP_Rounded := Rounded (DP_Length);
         Total := 8 + AP_Rounded + DP_Rounded;
         Physical :=
           Plan_Physical
             (RAM, Plan, Total, AP_Rounded + DP_Rounded, Resource = 0);
         if Physical.Block = 0 then
            if Physical.Failure /= 0 then
               Set_Fault (Fault, Physical.Failure, Resource);
            elsif Physical.Expected_Type /= 0 then
               Qualification_Fault
                 (RAM, Physical.Fault_AD, Physical.Expected_Type, Fault);
            end if;
            Set_Allocation_Details;
            return;
         end if;
         Fence := Physical.Start + 8 + AP_Rounded;
         if Fence >= Max_RAM then
            return;
         end if;
      end if;
      if not Target.Found then
         Selection_Fault (RAM, Ctx, Destination, True, Fault);
         return;
      elsif (AD and Unchecked) = 0 and then Plan.Level > Target.Level then
         Set_Fault (Fault, Level_Mismatch, Destination);
         return;
      elsif not Can_Overwrite (Target) then
         Set_Fault (Fault, Delete_Denied, Destination);
         return;
      end if;
      Write
        (RAM,
         Plan.Header,
         4,
         (Read (RAM, Plan.Header, 4) and 16#000F_FFFF#)
         or Shift_Left (Unsigned_32 (Plan.Next_Index), 20));
      RAM (Plan.OD .. Plan.OD + 15) := [others => 0];
      RAM (Plan.OD + 8) := Byte (Object_Type);
      RAM (Plan.OD + 9) := 1;
      Write (RAM, Plan.OD + 10, 2, Unsigned_32 (Plan.Level));
      Write
        (RAM, Plan.OD + 4, 2, Unsigned_32 (Natural'Max (1, DP_Length) - 1));
      if Refine then
         Write (RAM, Plan.OD, 4, Bypass or (if DP_Length = 0 then 6 else 14));
         Write (RAM, Plan.OD + 6, 2, Unsigned_32 (DP_Offset));
         Write (RAM, Plan.OD + 12, 2, Unsigned_32 (AP_Offset));
         Write
           (RAM,
            Plan.OD + 14,
            2,
            Unsigned_32 (Natural'Max (1, AP_Length) - 1));
      else
         if Resource = 0 then
            Write (RAM, Physical.Block + 4, 4, Unsigned_32 (Physical.Start));
         else
            Write
              (RAM, Physical.Block, 4, Unsigned_32 (Physical.Start + Total));
         end if;
         Write (RAM, Physical.Current, 2, Unsigned_32 (Physical.Index));
         if Physical.Claim /= 0 then
            Write
              (RAM,
               Physical.Claim,
               4,
               Read (RAM, Physical.Claim, 4) - Unsigned_32 (Total));
         end if;
         if Total > 8 then
            RAM (Physical.Start + 8 .. Physical.Start + Total - 1) :=
              [others => 0];
         end if;
         Write (RAM, Physical.Start, 4, AD);
         Write
           (RAM,
            Plan.OD,
            4,
            Shift_Left (Unsigned_32 (Fence), 8)
            or (if DP_Length /= 0 then 16#DF# else 16#D7#));
         Write
           (RAM, Plan.OD + 6, 2, Unsigned_32 (Natural'Max (1, AP_Length) - 1));
         Write (RAM, Plan.OD + 12, 4, TDO or Delete_Bit);
      end if;
      Store_AD (RAM, Target, AD);
      if Resource = 0 then
         Write (RAM, Ctx.Base - 44, 4, AD and not Delete_Bit);
         if not Refine then
            Write (RAM, Ctx.Base - 48, 4, AD and not Delete_Bit);
         end if;
      end if;
      Done := True;
   end Create;

   procedure Execute
     (RAM, Interconnect               : in out Byte_Array;
      Ctx, Processor, Current_Process : Segment;
      Name                            : Operator_Id;
      A, B, C                         : Unsigned_64;
      Value                           : out Unsigned_64;
      Result                          : out Step_Result;
      Fault                           : out Instruction_Fault)
   is
      Source, Target                                       : Selected_AD;
      Destination, Source_Object                           : View;
      AD, Rights_And_Type, Defining                        : Unsigned_32;
      Address, Offset, OD, Length, Count, Begin_At, End_At : Natural;
      Process_Lock, Object_Lock                            : Unsigned_32;
      TCO                                                  : Segment;
      Done                                                 : Boolean;
      Target_Selector                                      :
        constant Natural :=
          (if Name in Null_Access_Descriptor | Block_Move
           then Part (A)
           else Part (B));

      procedure Data_Access
        (Selected                     : Selected_AD;
         Obj                          : View;
         Selector, Displacement, Size : Natural;
         Writing                      : Boolean;
         Allowed                      : out Boolean)
      with
        Pre  =>
          RAM'First = 0
          and then RAM'Length <= Max_RAM
          and then Selector <= 65_535
          and then Size > 0
          and then (if Obj.OD /= 0 and then Obj.DP_Length /= 0
                    then
                      Obj.DP <= RAM'Length
                      and then Obj.DP_Length <= RAM'Length - Obj.DP),
        Post =>
          (if Allowed
           then
             Obj.DP <= RAM'Length
             and then Displacement <= RAM'Length - Obj.DP
             and then Size <= RAM'Length - Obj.DP - Displacement);

      procedure Data_Access
        (Selected                     : Selected_AD;
         Obj                          : View;
         Selector, Displacement, Size : Natural;
         Writing                      : Boolean;
         Allowed                      : out Boolean)
      is
         Right     : constant Unsigned_32 :=
           (if Writing then Write_Bit else Read_Bit);
         Direction : constant Natural := (if Writing then On_Write else 0);
      begin
         Allowed := False;
         if not Selected.Found then
            Selection_Fault (RAM, Ctx, Selector, False, Fault);
         elsif (Selected.Image and Valid) = 0 then
            Set_Fault (Fault, AD_Invalid, Selector, Displacement);
         elsif (Selected.Image and Right) = 0 then
            Set_Fault
              (Fault,
               Access_Env
               + Direction
               + (if Writing then Write_Denied else Read_Denied),
               Selector,
               Displacement);
         elsif Obj.OD = 0 then
            return;
         elsif not Fits (Obj.DP, Obj.DP_Length, Displacement, Size) then
            Set_Fault
              (Fault,
               Access_Env + Direction + Segment_Overflow,
               Selector,
               Displacement);
         else
            Allowed := True;
         end if;
      end Data_Access;
   begin
      Fault := (others => <>);
      Value := 0;
      Result := Object_Fault;
      case Name is
         when Null_Access_Descriptor
            | Move_To_Embedded_Data_Value
            | Copy_Access_Descriptor
            | Retrieve_Type_Definition                                      =>
            Target :=
              Select_Slot
                (RAM, Ctx, Current_Process, Target_Selector, Changing => True);
            case Name is
               when Null_Access_Descriptor      =>
                  AD := 0;

               when Move_To_Embedded_Data_Value =>
                  AD := Unsigned_32'Mod (A) and not Valid;

               when others                      =>
                  Source := Select_Slot (RAM, Ctx, Current_Process, Part (A));
                  if not Source.Found then
                     Selection_Fault (RAM, Ctx, Part (A), False, Fault);
                     return;
                  end if;
                  AD := Source.Image;
                  if Name = Retrieve_Type_Definition then
                     if (AD and Valid) = 0 then
                        Set_Fault (Fault, Source_Invalid, Part (A));
                        return;
                     end if;
                     OD := Descriptor_Address (RAM, AD);
                     if OD = 0 or else (RAM (OD) and 7) not in 6 | 7 then
                        return;
                     end if;
                     if RAM (OD + 8) mod 32 = 0 then
                        if not Has_AP (RAM, Processor, 44) then
                           return;
                        end if;
                        AD := Read (RAM, Processor.Base - 44, 4);
                     else
                        if (RAM (OD) and 7) = 6 then
                           OD :=
                             Descriptor_Address (RAM, Underlying_AD (RAM, AD));
                        end if;
                        if OD = 0 or else (RAM (OD) and 7) /= 7 then
                           return;
                        end if;
                        AD := Read (RAM, OD + 12, 4);
                     end if;
                  end if;
            end case;
            Set_Copied (RAM, AD);
            if not Target.Found then
               Selection_Fault (RAM, Ctx, Target_Selector, True, Fault);
               return;
            elsif not Can_Copy (RAM, AD, Target.Level) then
               Copy_Fault (RAM, AD, Target.Level, Target_Selector, Fault);
               return;
            elsif not Can_Overwrite (Target) then
               Set_Fault (Fault, Delete_Denied, Target_Selector);
               return;
            end if;
            Store_AD (RAM, Target, AD);

         when Amplify_Rights                                                =>
            Target :=
              Select_Slot
                (RAM, Ctx, Current_Process, Part (B), Changing => True);
            if not Target.Found then
               Selection_Fault (RAM, Ctx, Part (B), True, Fault);
               return;
            end if;
            if (Target.Image and Valid) /= 0 then
               Source := Select_Slot (RAM, Ctx, Current_Process, Part (A));
               TCO := Resolve_System (RAM, Source.Image, 14);
               if not Source.Found then
                  Selection_Fault (RAM, Ctx, Part (A), False, Fault);
                  return;
               elsif not Has_DP (RAM, TCO, 4) or else not Has_AP (RAM, TCO, 4)
               then
                  Qualification_Fault (RAM, Source.Image, 14, Fault);
                  return;
               elsif (Source.Image and 4) = 0 then
                  Set_Fault (Fault, Rights_Denied, Part (A));
                  return;
               end if;
               Rights_And_Type := Read (RAM, TCO.Base, 4);
               if (Rights_And_Type and 16) /= 0 then
                  OD := Descriptor_Address (RAM, Target.Image);
                  if OD = 0 or else (RAM (OD) and 7) not in 6 | 7 then
                     return;
                  elsif Unsigned_32 (RAM (OD + 8))
                    /= (Shift_Right (Rights_And_Type, 8) and 255)
                  then
                     Set_Fault (Fault, Type_Mismatch, Part (B));
                     return;
                  end if;
                  if (Rights_And_Type and 1) /= 0 then
                     if (RAM (OD) and 7) = 6 then
                        OD :=
                          Descriptor_Address
                            (RAM, Underlying_AD (RAM, Target.Image));
                     end if;
                     if OD = 0 or else (RAM (OD) and 7) /= 7 then
                        return;
                     end if;
                     AD := Read (RAM, OD + 12, 4);
                     Defining := Read (RAM, TCO.Base - 4, 4);
                     if (AD and (Indices or Valid))
                       /= (Defining and (Indices or Valid))
                     then
                        Set_Fault (Fault, Type_Mismatch, Part (B));
                        return;
                     end if;
                  end if;
               end if;
               Write
                 (RAM,
                  Target.Slot,
                  4,
                  Target.Image or (Rights_And_Type and Rights));
            end if;

         when Inspect_Object                                                =>
            Source := Select_Slot (RAM, Ctx, Current_Process, Part (A));
            Target := Select_Slot (RAM, Ctx, Current_Process, Part (B));
            OD := Descriptor_Address (RAM, Source.Image);
            Destination := Storage_View (RAM, Target.Image);
            Offset := Part (B, 16);
            if not Source.Found then
               Selection_Fault (RAM, Ctx, Part (A), False, Fault);
               return;
            elsif (Source.Image and Valid) = 0
              or else (OD /= 0 and then (RAM (OD) and 4) = 0)
            then
               Set_Fault (Fault, Source_Invalid, Part (A));
               return;
            elsif OD = 0 then
               return;
            end if;
            Data_Access
              (Target, Destination, Part (B), Offset, 20, True, Done);
            if not Done then
               return;
            end if;
            Address := Destination.DP + Offset;
            declare
               Descriptor : constant Byte_Array := RAM (OD .. OD + 15);
            begin
               Write (RAM, Address, 4, Source.Image);
               RAM (Address + 4 .. Address + 19) := Descriptor;
            end;

         when Lock_Object | Unlock_Object                                   =>
            Source := Select_Slot (RAM, Ctx, Current_Process, Part (A));
            Source_Object := Storage_View (RAM, Source.Image);
            Offset := Part (B);
            if not Source.Found then
               Selection_Fault (RAM, Ctx, Part (A), False, Fault);
               return;
            elsif (Source.Image and Valid) = 0 then
               Set_Fault (Fault, AD_Invalid, Part (A), Offset);
               return;
            elsif (Source.Image and (Read_Bit or Write_Bit))
              /= (Read_Bit or Write_Bit)
            then
               Set_Fault (Fault, Rights_Denied, Part (A), Offset);
               return;
            end if;
            Data_Access
              (Source, Source_Object, Part (A), Offset, 2, True, Done);
            if not Done or else not Has_DP (RAM, Current_Process, 34) then
               return;
            end if;
            Process_Lock := Read (RAM, Current_Process.Base + 32, 2);
            if Process_Lock = 0 or else Process_Lock mod 4 /= 0 then
               return;
            end if;
            Process_Lock := Process_Lock or 2;
            Address := Source_Object.DP + Offset;
            Object_Lock := Read (RAM, Address, 2);
            if Name = Lock_Object then
               if Object_Lock mod 4 = 0 then
                  Write (RAM, Address, 2, Process_Lock);
                  Value := 1;
               end if;
            elsif Object_Lock = Process_Lock then
               Write (RAM, Address, 2, 0);
            else
               Set_Fault (Fault, Lock_Mismatch, Part (A), Offset);
               return;
            end if;

         when Move_To_Interconnect | Move_From_Interconnect                 =>
            Source := Select_Slot (RAM, Ctx, Current_Process, Part (A));
            OD := Descriptor_Address (RAM, Source.Image);
            Offset := Part (B);
            if not Source.Found then
               Selection_Fault (RAM, Ctx, Part (A), False, Fault);
               return;
            elsif (Source.Image and Valid) = 0 then
               Set_Fault (Fault, AD_Invalid, Part (A), Offset);
               return;
            elsif OD = 0 then
               return;
            elsif (RAM (OD) and 4) = 0 then
               Descriptor_Fault (Fault, OD_Invalid, Source.Image);
               return;
            elsif (RAM (OD) and 16#1F#) /= 12 then
               Descriptor_Fault (Fault, Entry_Type + 12, Source.Image);
               return;
            elsif Offset mod 2 /= 0 then
               Set_Fault (Fault, Rights_Denied, Part (A), Offset);
               return;
            end if;
            Address := Natural (Read (RAM, OD + 1, 3));
            Length := Natural (Read (RAM, OD + 4, 2)) + 1;
            if Address mod 2 /= 0 then
               Set_Fault (Fault, Source_Invalid, Part (A), Offset);
               return;
            elsif Length mod 2 /= 0 then
               return;
            elsif Name = Move_To_Interconnect
              and then (Source.Image and Write_Bit) = 0
            then
               Set_Fault
                 (Fault,
                  Interconnect_DP + On_Write + Write_Denied,
                  Part (A),
                  Offset);
               return;
            elsif Name = Move_From_Interconnect
              and then (Source.Image and Read_Bit) = 0
            then
               Set_Fault
                 (Fault, Interconnect_DP + Read_Denied, Part (A), Offset);
               return;
            elsif Offset + 2 > Length then
               Set_Fault
                 (Fault,
                  Interconnect_DP
                  + Segment_Overflow
                  + (if Name = Move_To_Interconnect then On_Write else 0),
                  Part (A),
                  Offset);
               return;
            elsif not Fits (Address, Length, Offset, 2)
              or else Address + Offset + 2 > Interconnect'Length
            then
               return;
            end if;
            Address := Address + Offset;
            if Name = Move_To_Interconnect then
               Write (Interconnect, Address, 2, Unsigned_32'Mod (C));
               if Address = 2 then
                  Fault.IPC_Destination := Part (C);
               end if;
            else
               Value := Unsigned_64 (Read (Interconnect, Address, 2));
            end if;

         when Block_Move                                                    =>
            Target := Select_Slot (RAM, Ctx, Current_Process, Part (A));
            Source := Select_Slot (RAM, Ctx, Current_Process, Part (B));
            Destination := Storage_View (RAM, Target.Image);
            Source_Object := Storage_View (RAM, Source.Image);
            Length := (Part (C) + 8) / 8 * 8;
            Count := (Length - 1) mod 2_048 + 1;
            if Part (A, 16) + Length > 65_536 then
               Set_Fault (Fault, 1, Part (A), Part (A, 16));
               return;
            elsif Part (B, 16) + Length > 65_536 then
               Set_Fault (Fault, 1, Part (B), Part (B, 16));
               return;
            end if;
            Data_Access
              (Target,
               Destination,
               Part (A),
               Part (A, 16),
               Length,
               True,
               Done);
            if not Done then
               return;
            end if;
            Data_Access
              (Source,
               Source_Object,
               Part (B),
               Part (B, 16),
               Length,
               False,
               Done);
            if not Done then
               return;
            end if;
            Begin_At := Source_Object.DP + Part (B, 16) + Length - Count;
            End_At := Destination.DP + Part (A, 16) + Length - Count;
            for I in reverse 0 .. Count / 8 - 1 loop
               RAM (End_At + I * 8 .. End_At + I * 8 + 7) :=
                 RAM (Begin_At + I * 8 .. Begin_At + I * 8 + 7);
            end loop;

         when Indivisibly_Add_Short_Ordinal                                 =>
            Value := (A + B) mod 2**16;

         when Indivisibly_Add_Ordinal                                       =>
            Value := (A + B) mod 2**32;

         when Indivisibly_Insert_Short_Ordinal | Indivisibly_Insert_Ordinal =>
            Value :=
              Unsigned_64
                (Integer_Stack.Insert_Field
                   (Unsigned_32'Mod (A),
                    Unsigned_32'Mod (B),
                    Unsigned_32'Mod (C),
                    Short => Name = Indivisibly_Insert_Short_Ordinal));

         when Create_Object
            | Create_Typed_Object
            | Create_Refinement
            | Create_Typed_Refinement                                       =>
            Create (RAM, Ctx, Current_Process, Name, A, B, C, Done, Fault);
            if not Done then
               return;
            end if;

         when others                                                        =>
            Result := Unsupported_Instruction;
            return;
      end case;
      Result := Executed;
   end Execute;
   procedure Execute
     (RAM, Interconnect               : in out Byte_Array;
      Ctx, Processor, Current_Process : Segment;
      Name                            : Operator_Id;
      A, B, C                         : Unsigned_64;
      Value                           : out Unsigned_64;
      Result                          : out Step_Result)
   is
      Ignored : Instruction_Fault;
   begin
      Execute
        (RAM,
         Interconnect,
         Ctx,
         Processor,
         Current_Process,
         Name,
         A,
         B,
         C,
         Value,
         Result,
         Ignored);
   end Execute;
end GDP.Storage_Operators;
