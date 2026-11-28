--  SPDX-License-Identifier: Apache-2.0

with GDP_RAM;    use GDP_RAM;
with Interfaces; use Interfaces;

package body GDP_Objects
  with SPARK_Mode
is
   use type GDP.Byte;
   Initial_OTD : constant := 8;
   Any_Storage : constant := 32;

   function Get
     (RAM : GDP.Byte_Array; Parent : Segment; Index, Kind : Natural)
      return Segment
   with
     Pre  =>
       RAM'First = 0
       and RAM'Length <= Max_RAM
       and Parent.Base <= Max_RAM
       and Parent.Length <= Max_RAM
       and Index <= 4095,
     Post => Valid_Segment (Get'Result, RAM'Length);

   function Get
     (RAM : GDP.Byte_Array; Parent : Segment; Index, Kind : Natural)
      return Segment
   is
      Item : Segment;
      P    : constant Natural := Parent.Base + 16 * Index;
   begin
      if 16 * Index + 16 > Parent.Length or else P + 16 > RAM'Length then
         return (others => 0);
      end if;

      --  The OD must describe allocated storage of type All or GDP.
      --  An environment can have an access part only.
      if (RAM (P) and 16#17#) /= 16#17#
        or else (Kind /= Any_Storage
                 and then Natural (RAM (P + 8) mod 32) /= Kind)
        or else RAM (P + 8) mod 32 not in 0 .. 14 | 16
        or else RAM (P + 8) >= 64
      then
         return (others => 0);
      end if;

      Item.Base :=
        Natural (RAM (P + 1))
        + 256 * Natural (RAM (P + 2))
        + 65_536 * Natural (RAM (P + 3));
      Item.Length := 1 + Natural (RAM (P + 4)) + 256 * Natural (RAM (P + 5));
      Item.AP_Length :=
        1 + Natural (RAM (P + 6)) + 256 * Natural (RAM (P + 7));
      if (RAM (P) and 8) = 0 then
         Item.Length := 0;
      end if;
      if Item.Base + Item.Length > RAM'Length
        or else (Item.AP_Length >= 4 and then Item.AP_Length > Item.Base)
      then
         return (others => 0);
      end if;
      if Item.AP_Length < 4 then
         Item.AP_Length := 0;
      end if;
      return Item;
   end Get;

   function Initial_Directory (RAM : GDP.Byte_Array) return Segment
   with
     Pre  => RAM'First = 0 and RAM'Length <= Max_RAM,
     Post => Valid_Segment (Initial_Directory'Result, RAM'Length);

   function Initial_Directory (RAM : GDP.Byte_Array) return Segment is
      Directory : constant Segment := Get (RAM, (Initial_OTD, 48, 0), 2, 1);
   begin
      if Directory.Base = Initial_OTD and then Directory.Length >= 48 then
         return Directory;
      end if;
      return (others => 0);
   end Initial_Directory;

   function Resolve
     (RAM       : GDP.Byte_Array;
      Directory : Segment;
      AD        : Unsigned_32;
      Kind      : Natural) return Segment
   with
     Pre  =>
       RAM'First = 0
       and RAM'Length <= Max_RAM
       and Directory.Base <= Max_RAM
       and Directory.Length <= Max_RAM,
     Post => Valid_Segment (Resolve'Result, RAM'Length);

   function Resolve
     (RAM       : GDP.Byte_Array;
      Directory : Segment;
      AD        : Unsigned_32;
      Kind      : Natural) return Segment
   is
      Table : Segment;
   begin
      if AD mod 2 = 0 then
         return (others => 0);
      end if;
      Table := Get (RAM, Directory, Natural (Shift_Right (AD, 20)), 1);
      return Get (RAM, Table, Natural (Shift_Right (AD, 4) mod 4096), Kind);
   end Resolve;

   procedure Resolve_Data
     (RAM          : GDP.Byte_Array;
      AD           : Unsigned_32;
      Writing      : Boolean;
      Base, Length : out Natural;
      Found        : out Boolean)
   is
      Right : constant Unsigned_32 := (if Writing then 2**19 else 2**18);
      Data  : Segment := (others => 0);
   begin
      if (AD and Right) /= 0 then
         Data := Resolve (RAM, Initial_Directory (RAM), AD, Any_Storage);
      end if;
      if Data.Length = 0 and then (AD and Right) /= 0 then
         declare
            P : constant Natural := Descriptor_Address (RAM, AD);
         begin
            if P /= 0 and then (RAM (P) and 15) = 14 then
               Data := Resolve_System (RAM, AD, Any_Storage, True);
               declare
                  Offset : constant Natural := Word (RAM, P + 6);
                  Count  : constant Natural := 1 + Word (RAM, P + 4);
               begin
                  if Count + Offset <= Data.Length then
                     Data := (Data.Base + Offset, Count, 0);
                  else
                     Data := (others => 0);
                  end if;
               end;
            end if;
         end;
      end if;
      Base := Data.Base;
      Length := Data.Length;
      Found := Length > 0;
   end Resolve_Data;

   procedure Select_AD
     (RAM                                        : GDP.Byte_Array;
      Context_Fence, Context_AP_Length, Selector : Natural;
      AD                                         : out Unsigned_32;
      Address                                    : out Natural;
      Found                                      : out Boolean;
      Changing                                   : Boolean := False)
   is
      Env    : constant Natural := Selector mod 4;
      Offset : constant Natural := (Selector / 4 + 1) * 4;
      Scope  : Segment := (Context_Fence, 0, Context_AP_Length);
   begin
      AD := 0;
      Found := False;
      Address := 0;
      if Env /= 0 then
         declare
            Env_Offset : constant Natural := 4 * (5 + Env);
            Env_AD     : Unsigned_32;
         begin
            if Env_Offset > Context_AP_Length then
               return;
            end if;
            Env_AD := Dword (RAM, Context_Fence - Env_Offset);
            if (Env_AD and 2**18) = 0
              or else (Changing and then (Env_AD and 2**19) = 0)
            then
               return;
            end if;
            Scope := Access_View (RAM, Env_AD, Any_Storage);
         end;
      end if;
      if Offset <= Scope.AP_Length then
         Address := Scope.Base - Offset;
         AD := Dword (RAM, Address);
         Found := True;
      end if;
   end Select_AD;

   function Resolve_Context
     (RAM : GDP.Byte_Array; AD : Unsigned_32) return Segment
   is
      Context_Data : constant Segment :=
        Resolve (RAM, Initial_Directory (RAM), AD, 4);
   begin
      if Context_Data.AP_Length < 64 or else Context_Data.Length < 16 then
         return (others => 0);
      end if;
      return Context_Data;
   end Resolve_Context;

   function Descriptor_Address
     (RAM : GDP.Byte_Array; AD : Unsigned_32) return Natural
   is
      Table  : constant Segment :=
        Get (RAM, Initial_Directory (RAM), Natural (Shift_Right (AD, 20)), 1);
      Offset : constant Natural := 16 * Natural (Shift_Right (AD, 4) mod 4096);
   begin
      if AD mod 2 = 0
        or else Offset + 16 > Table.Length
        or else Table.Base + Offset + 16 > RAM'Length
      then
         return 0;
      end if;
      return Table.Base + Offset;
   end Descriptor_Address;

   function Slot_AD
     (RAM : GDP.Byte_Array; Obj : Segment; Index : Natural) return Unsigned_32
   is
   begin
      if Obj.Base > RAM'Length
        or else Obj.AP_Length > Obj.Base
        or else Index >= Obj.AP_Length / 4
      then
         return 0;
      end if;
      return Dword (RAM, Obj.Base - 4 * (Index + 1));
   end Slot_AD;

   function Access_View
     (RAM : GDP.Byte_Array; AD : Unsigned_32; Kind : Natural) return Segment
   is
      P              : constant Natural := Descriptor_Address (RAM, AD);
      Base           : Segment;
      Offset, Length : Natural;
   begin
      if P = 0 or else (RAM (P) and 7) /= 6 then
         return Resolve_System (RAM, AD, Kind);
      elsif Kind /= Any_Storage and then Natural (RAM (P + 8) mod 32) /= Kind
      then
         return (others => 0);
      end if;
      Base := Resolve_System (RAM, AD, Any_Storage, True);
      Offset := Word (RAM, P + 12);
      Length := 1 + Word (RAM, P + 14);
      if Length < 4 or else Offset + Length > Base.AP_Length then
         return (others => 0);
      end if;
      return (Base.Base - Offset, 0, Length);
   end Access_View;

   function Underlying_AD
     (RAM : GDP.Byte_Array; AD : Unsigned_32) return Unsigned_32
   is
      Address      : constant Natural := Descriptor_Address (RAM, AD);
      Object_Index : constant Unsigned_32 := 16#FFF0_FFF0#;
   begin
      if Address /= 0 and then (RAM (Address) and 7) = 6 then
         return
           (Dword (RAM, Address) and Object_Index)
           or (AD and not Object_Index);
      end if;
      return AD;
   end Underlying_AD;

   function Resolve_System
     (RAM               : GDP.Byte_Array;
      AD                : Unsigned_32;
      Kind              : Natural;
      Follow_Refinement : Boolean := False) return Segment
   is
      Base_AD : constant Unsigned_32 :=
        (if Follow_Refinement then Underlying_AD (RAM, AD) else AD);
   begin
      return Resolve (RAM, Initial_Directory (RAM), Base_AD, Kind);
   end Resolve_System;

   function Object_Level
     (RAM : GDP.Byte_Array; AD : Unsigned_32) return Natural
   is
      Address : constant Natural := Descriptor_Address (RAM, AD);
   begin
      if AD mod 2 = 0 then
         return 65_535;
      elsif Address = 0 or else (RAM (Address) and 7) not in 6 | 7 then
         return 65_536;
      end if;
      return Natural (RAM (Address + 10)) + 256 * Natural (RAM (Address + 11));
   end Object_Level;

   procedure Locate_Program
     (RAM          : GDP.Byte_Array;
      Processor_ID : Unsigned_8;
      Entry_AD     : Unsigned_32;
      Base, Length : out Natural;
      Found        : out Boolean)
   is
      Directory, CPU_Table, CPU, Program : Segment;
   begin
      Base := 0;
      Length := 0;
      Found := False;
      if Entry_AD mod 2 = 0 or else RAM'Length < Initial_OTD + 48 then
         return;
      end if;

      Directory := Initial_Directory (RAM);
      if Directory.Base /= Initial_OTD or else Directory.Length < 48 then
         return;
      end if;
      CPU_Table := Get (RAM, Directory, 1, 1);
      CPU := Get (RAM, CPU_Table, Natural (Processor_ID), 6);
      if CPU.AP_Length < 80 or else CPU.Length < 64 then
         return;
      end if;
      Program := Resolve (RAM, Directory, Entry_AD, 3);
      if Program.Length in 9 .. GDP.Max_Code_Bytes then
         Base := Program.Base;
         Length := Program.Length;
         Found := True;
      end if;
   end Locate_Program;
end GDP_Objects;
