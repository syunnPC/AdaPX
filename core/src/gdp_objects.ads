--  SPDX-License-Identifier: Apache-2.0

with GDP;
with Interfaces;

package GDP_Objects
  with SPARK_Mode
is
   Max_RAM : constant := 2**24;

   type Segment is record
      Base, Length, AP_Length : Natural;
   end record;

   function Valid_Segment (Obj : Segment; RAM_Length : Natural) return Boolean
   is (Obj.Base <= RAM_Length
       and then Obj.AP_Length <= Obj.Base
       and then Obj.Length <= RAM_Length - Obj.Base
       and then Obj.Length <= 65_536
       and then Obj.AP_Length <= 65_536);

   procedure Resolve_Data
     (RAM          : GDP.Byte_Array;
      AD           : Interfaces.Unsigned_32;
      Writing      : Boolean;
      Base, Length : out Natural;
      Found        : out Boolean)
   with
     Pre  => RAM'First = 0 and RAM'Length <= Max_RAM,
     Post => (if Found then Length > 0 and then Base + Length <= RAM'Length);

   procedure Select_AD
     (RAM                                        : GDP.Byte_Array;
      Context_Fence, Context_AP_Length, Selector : Natural;
      AD                                         : out Interfaces.Unsigned_32;
      Address                                    : out Natural;
      Found                                      : out Boolean;
      Changing                                   : Boolean := False)
   with
     Pre  =>
       RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then Context_Fence <= RAM'Length
       and then Context_AP_Length <= Context_Fence
       and then Selector <= 65_535,
     Post =>
       (if Found then RAM'Length >= 4 and then Address <= RAM'Length - 4);

   function Descriptor_Address
     (RAM : GDP.Byte_Array; AD : Interfaces.Unsigned_32) return Natural
   with
     Pre  => RAM'First = 0 and RAM'Length <= Max_RAM,
     Post =>
       (if Descriptor_Address'Result /= 0
        then
          RAM'Length >= 16
          and then Descriptor_Address'Result <= RAM'Length - 16);

   function Slot_AD
     (RAM : GDP.Byte_Array; Obj : Segment; Index : Natural)
      return Interfaces.Unsigned_32
   with Pre => RAM'First = 0 and RAM'Length <= Max_RAM;

   function Access_View
     (RAM : GDP.Byte_Array; AD : Interfaces.Unsigned_32; Kind : Natural)
      return Segment
   with
     Pre  => RAM'First = 0 and RAM'Length <= Max_RAM,
     Post => Valid_Segment (Access_View'Result, RAM'Length);

   function Resolve_Context
     (RAM : GDP.Byte_Array; AD : Interfaces.Unsigned_32) return Segment
   with
     Pre  => RAM'First = 0 and RAM'Length <= Max_RAM,
     Post =>
       Valid_Segment (Resolve_Context'Result, RAM'Length)
       and then (if Resolve_Context'Result.Length > 0
                 then
                   Resolve_Context'Result.Length >= 16
                   and then Resolve_Context'Result.AP_Length >= 64);

   function Underlying_AD
     (RAM : GDP.Byte_Array; AD : Interfaces.Unsigned_32)
      return Interfaces.Unsigned_32
   with Pre => RAM'First = 0 and RAM'Length <= Max_RAM;

   function Resolve_System
     (RAM               : GDP.Byte_Array;
      AD                : Interfaces.Unsigned_32;
      Kind              : Natural;
      Follow_Refinement : Boolean := False) return Segment
   with
     Pre  => RAM'First = 0 and RAM'Length <= Max_RAM,
     Post => Valid_Segment (Resolve_System'Result, RAM'Length);

   function Object_Level
     (RAM : GDP.Byte_Array; AD : Interfaces.Unsigned_32) return Natural
   with Pre => RAM'First = 0 and RAM'Length <= Max_RAM;

   --  Resolve Entry_AD through the initial object table directory.
   procedure Locate_Program
     (RAM          : GDP.Byte_Array;
      Processor_ID : Interfaces.Unsigned_8;
      Entry_AD     : Interfaces.Unsigned_32;
      Base, Length : out Natural;
      Found        : out Boolean)
   with
     Pre  => RAM'First = 0 and RAM'Length <= Max_RAM,
     Post =>
       (if Found
        then
          Length in 9 .. GDP.Max_Code_Bytes
          and then Base + Length <= RAM'Length);
end GDP_Objects;
