--  SPDX-License-Identifier: Apache-2.0

with GDP.Memory_Execution;
with Interfaces; use Interfaces;

procedure GDP.Memory_Execution_Tests is
   use GDP.Memory_Execution;

   RAM            : Byte_Array (0 .. 1023) := [others => 0];
   Code_Base      : constant := 640;
   Context_Fence  : constant := 512;
   Context_Access : constant := 24;
   Table_Base     : constant := 80;
   Data_Base      : constant := 768;
   Context_Slot   : constant := Context_Fence - 8;
   Slot_4         : constant := Context_Fence - 20;
   Data_AD        : constant Unsigned_32 := 16#001C_0011#;
   State          : Machine;
   Fault          : Instruction_Fault;

   procedure Put (Address : Natural; Value : Unsigned_32; Size : Positive);

   procedure Put (Address : Natural; Value : Unsigned_32; Size : Positive) is
   begin
      for Index in 0 .. Size - 1 loop
         RAM (Address + Index) := Byte'Mod (Shift_Right (Value, Index * 8));
      end loop;
   end Put;

   procedure Segment_Descriptor (Address, Fence, Length, Kind : Natural);

   procedure Segment_Descriptor (Address, Fence, Length, Kind : Natural) is
   begin
      RAM (Address) := 31;
      Put (Address + 1, Unsigned_32 (Fence), 3);
      Put (Address + 4, Unsigned_32 (Length - 1), 2);
      RAM (Address + 8) := Byte (Kind);
   end Segment_Descriptor;

   function Bits (Value, Count : Natural) return String;

   function Bits (Value, Count : Natural) return String is
      Field : String (1 .. Count);
   begin
      for Index in Field'Range loop
         Field (Index) :=
           (if (Value / 2**(Index - 1)) mod 2 = 1 then '1' else '0');
      end loop;
      return Field;
   end Bits;

   function Scalar
     (Selector, Offset : Natural; Long_Selector, Long_Displacement : Boolean)
      return String
   is ("00"
       & (if Long_Selector then "01" else "00")
       & (if Long_Displacement then "1" else "0")
       & Bits (Selector, (if Long_Selector then 8 else 4))
       & Bits (Offset, (if Long_Displacement then 16 else 7)));

   function Record_Item
     (Selector, Offset : Natural; Base : String) return String
   is ("10" & "00" & "0" & Bits (Selector, 4) & Bits (Offset, 7) & Base);

   function Static_Element
     (Selector, Base : Natural; Index : String) return String
   is ("01"
       & "00"
       & (if Base = 0 then "0" else "1")
       & Bits (Selector, 4)
       & (if Base = 0 then "" else Bits (Base, 16))
       & Index);

   function Same_Object (Offset : Natural) return String
   is ("01" & "0" & Bits (Offset, 7));

   function Other_Object (Selector, Offset : Natural) return String
   is ("00" & "00" & Bits (Selector, 4) & Bits (Offset, 7));

   function Dynamic_Element
     (Selector : Natural; Base, Index : String) return String
   is ("11" & "00" & Bits (Selector, 4) & Base & Index);

   function Selector_At (Selector, Offset : Natural) return String
   is ("00" & Bits (Selector, 4) & Bits (Offset, 7));

   Obj_Byte  : constant String := Scalar (4, 3, False, False);
   Obj_Short : constant String := Scalar (4, 9, False, False);
   Obj_Word  : constant String := Scalar (16, 129, True, True);
   Mov_C     : constant String := "011110";
   Mov_S     : constant String := "0010";
   Mov_W     : constant String := "0011";

   Bus : Byte_Array (0 .. 0) := [others => 0];

   procedure Execute
     (Encoding : String; Expected : Step_Result; Expected_IP : Integer := -1);

   procedure Execute
     (Encoding : String; Expected : Step_Result; Expected_IP : Integer := -1)
   is
      Length    : constant Natural := (Encoding'Length + 7) / 8;
      Result    : Step_Result;
      Before    : Byte_Array (RAM'Range);
      Old_State : Machine;
   begin
      RAM (Code_Base .. Code_Base + Length - 1) := [others => 0];
      for Index in Encoding'Range loop
         if Encoding (Index) = '1' then
            declare
               Shift   : constant Natural := Index - Encoding'First;
               Address : constant Natural := Code_Base + Shift / 8;
            begin
               RAM (Address) := RAM (Address) + 2**(Shift mod 8);
            end;
         end if;
      end loop;
      --  Keep the operand stack while selecting the next fixture instruction.
      State.IP := 0;
      Old_State := State;
      Before := RAM;
      Machine_Step
        (RAM,
         Bus,
         (Context_Fence, 0, Context_Access),
         (others => 0),
         (others => 0),
         Code_Base,
         Length,
         Context_Fence,
         Context_Access,
         State,
         Result,
         Fault);
      pragma
        Assert
          (Result = Expected,
           Result'Image & " expected" & Expected'Image & " in " & Encoding);
      if Result = Executed then
         pragma
           Assert
             (Position (State)
                = (if Expected_IP < 0 then Encoding'Length else Expected_IP));
      else
         pragma Assert (State = Old_State and RAM = Before);
      end if;
   end Execute;

begin
   Segment_Descriptor (24, Table_Base, 48, 1);
   Segment_Descriptor (40, 8, 48, 1);
   Segment_Descriptor (Table_Base + 16, Data_Base, 200, 0);
   Put (Context_Slot, Data_AD, 4);
   Put (Slot_4, Data_AD, 4);

   Reset (State, 0);
   RAM (Data_Base + 3) := 255;
   Execute ("011010" & "0" & Obj_Byte & "0", Executed);
   pragma Assert (RAM (Data_Base + 3) = 0);
   Execute ("011010" & "0" & Obj_Byte & "10", Executed);
   pragma Assert (RAM (Data_Base + 3) = 1);

   Put (Data_Base + 9, 16#A55A#, 2);
   Execute (Mov_S & "10" & Obj_Short & "0000", Executed);
   Execute (Mov_S & "110" & Scalar (4, 12, False, False) & "0000", Executed);
   pragma Assert (RAM (Data_Base + 12 .. Data_Base + 13) = [16#5A#, 16#A5#]);
   pragma Assert (State.Depth = 0);

   Put (Data_Base + 129, 16#89AB_CDEF#, 4);
   Execute
     (Mov_W & "00" & Obj_Word & Scalar (4, 130, False, True) & "000",
      Executed);
   pragma
     Assert
       (RAM (Data_Base + 130 .. Data_Base + 133)
          = [16#EF#, 16#CD#, 16#AB#, 16#89#]);

   Put (Context_Slot, 16#0014_0011#, 4);
   Execute (Mov_C & "10" & Obj_Byte & "00", Executed);
   Execute (Mov_C & "110" & Obj_Byte & "00", Object_Fault);
   pragma
     Assert
       (Fault.Has_Code
          and Fault.Code = 16#60E0#
          and Fault.Memory_Destination
          and Fault.Access_Selector = 4
          and Fault.Displacement = 3);

   Put (Context_Slot, 16#0018_0011#, 4);
   Execute (Mov_C & "10" & Obj_Byte & "00", Object_Fault);
   pragma
     Assert
       (Fault.Has_Code
          and Fault.Code = 16#20C0#
          and not Fault.Memory_Destination);
   RAM (Data_Base + 3) := 0;
   Execute (Mov_C & "110" & Obj_Byte & "00", Executed);
   pragma Assert (RAM (Data_Base + 3) = 1);

   Put (Context_Slot, Data_AD, 4);
   Execute (Mov_W & "10" & Scalar (4, 197, False, True) & "000", Object_Fault);
   Execute (Mov_W & "10" & Scalar (24, 1, True, False) & "000", Object_Fault);
   Execute (Mov_W & "10" & Scalar (5, 1, False, False) & "000", Object_Fault);
   Execute ("011011" & "1" & "010", Executed);
   Execute ("011011" & "0" & Obj_Word & "011", Executed);
   pragma Assert (RAM (Data_Base + 129 .. Data_Base + 132) = [1, 0, 0, 0]);
   pragma Assert (State.Depth = 2);
   Reset (State, 0);
   Put (Data_Base + 20, 7, 2);
   Put (Data_Base + 22, 12, 2);
   Execute
     ("0100"
      & "0000"
      & Scalar (4, 20, False, False)
      & Scalar (4, 22, False, False)
      & Obj_Short
      & "0111",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [5, 0]);

   --  Formats 0011 and 0101 reverse operands without changing
   --  the stream order.
   Execute
     ("0100"
      & "1100"
      & Scalar (4, 20, False, False)
      & Scalar (4, 22, False, False)
      & Obj_Short
      & "1100",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#FB#, 16#FF#]);

   Execute (Mov_S & "10" & Scalar (4, 20, False, False) & "0000", Executed);
   Execute (Mov_S & "10" & Scalar (4, 22, False, False) & "0000", Executed);
   Execute ("0100" & "1010" & Obj_Short & "0111", Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [5, 0]);
   pragma Assert (State.Depth = 0);

   RAM (Data_Base + 3) := 0;
   Execute
     ("100001" & "00" & Scalar (4, 22, False, False) & Obj_Byte & "01",
      Executed);
   pragma Assert (RAM (Data_Base + 3) = 1);
   Execute ("0001" & "0" & Obj_Byte & "0" & Bits (0, 10) & "0", Executed, 0);
   Execute ("0001" & "0" & Obj_Byte & "0" & Bits (0, 10) & "1", Executed);
   Execute
     ("0001" & "0" & Obj_Byte & "0" & Bits (1023, 10) & "0",
      Instruction_Pointer_Overflow);
   Execute
     ("0001" & "0" & Obj_Byte & "1" & Bits (1024, 16) & "0",
      Branch_Out_Of_Range);

   Execute
     ("0100"
      & "0001"
      & Scalar (4, 22, False, False)
      & Scalar (4, 20, False, False)
      & "0111",
      Ordinal_Overflow);
   Put (Data_Base + 20, 0, 2);
   Execute
     ("0100"
      & "0000"
      & Scalar (4, 20, False, False)
      & Scalar (4, 22, False, False)
      & Obj_Short
      & "1001",
      Division_By_Zero);
   Put (Data_Base + 30, 6, 2);
   Put (Data_Base + 40, 16#ABCD#, 2);
   Execute
     (Mov_S
      & "00"
      & Record_Item (4, 34, Same_Object (30))
      & Obj_Short
      & "0000",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#CD#, 16#AB#]);

   --  Source value is popped before the destination array index.
   Execute (Mov_S & "10" & Scalar (4, 30, False, False) & "0000", Executed);
   Execute (Mov_S & "10" & Obj_Short & "0000", Executed);
   Execute (Mov_S & "110" & Static_Element (4, 100, "1") & "0000", Executed);
   pragma Assert (RAM (Data_Base + 112 .. Data_Base + 113) = [16#CD#, 16#AB#]);
   pragma Assert (State.Depth = 0);

   --  An in-place reference consumes its addressing stack item just once.
   Execute (Mov_S & "10" & Scalar (4, 30, False, False) & "0000", Executed);
   Execute (Mov_S & "01" & Static_Element (4, 100, "1") & "0011", Executed);
   pragma Assert (RAM (Data_Base + 112 .. Data_Base + 113) = [16#CE#, 16#AB#]);
   pragma Assert (State.Depth = 0);

   --  SAVE pops the indirect base first, then reads the value below it.
   Execute ("0000" & "1" & "0010", Executed);
   Execute (Mov_S & "10" & Scalar (4, 30, False, False) & "0000", Executed);
   Execute ("0000" & "0" & Record_Item (4, 20, "1") & "0011", Executed);
   pragma Assert (RAM (Data_Base + 26 .. Data_Base + 27) = [1, 0]);
   pragma Assert (State.Depth = 1);

   Put (Data_Base + 30, 16#8000#, 2);
   Put (Data_Base + 9, 0, 2);
   Execute
     (Mov_S
      & "00"
      & Static_Element (4, 40, Same_Object (30))
      & Obj_Short
      & "0000",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#CD#, 16#AB#]);

   Execute
     (Mov_S & "10" & Static_Element (4, 199, Same_Object (30)) & "0000",
      Object_Fault);
   Put (Data_Base + 30, 4, 2);
   Put (Data_Base + 32, 80, 2);
   Put (Data_Base + 88, 16#FEED#, 2);
   Execute (Mov_S & "10" & Scalar (4, 30, False, False) & "0000", Executed);
   Execute (Mov_S & "10" & Scalar (4, 32, False, False) & "0000", Executed);
   Execute
     (Mov_S & "00" & Dynamic_Element (4, "1", "1") & Obj_Short & "0000",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#ED#, 16#FE#]);
   pragma Assert (State.Depth = 1);
   Put (Data_Base + 9, 0, 2);
   Execute
     (Mov_S
      & "00"
      & Static_Element (4, 80, Other_Object (4, 30))
      & Obj_Short
      & "0000",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#ED#, 16#FE#]);

   Put (Data_Base + 20, 16#030E#, 2);
   Put (Data_Base + 22, 5, 2);
   Put (Data_Base + 9, 16#FFFF#, 2);
   Execute
     ("0100"
      & "0000"
      & Scalar (4, 20, False, False)
      & Scalar (4, 22, False, False)
      & Obj_Short
      & "0101",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#FD#, 16#7F#]);

   Put (Data_Base + 9, 0, 2);
   Execute ("0000" & "0" & Obj_Short & "0100", Executed, 0);
   Put (Data_Base + 9, 1024, 2);
   Execute ("0000" & "0" & Obj_Short & "0100", Branch_Out_Of_Range);
   Reset (State, 0);
   Put (Data_Base + 30, 4, 2);
   Put (Data_Base + 32, 80, 2);
   Put (Data_Base + 34, 4, 2);
   Put (Data_Base + 88, 16#FEED#, 2);

   --  Dynamic addressing pops the base, index and selector in that order.
   Execute (Mov_S & "10" & Scalar (4, 34, False, False) & "0000", Executed);
   Execute (Mov_S & "10" & Scalar (4, 30, False, False) & "0000", Executed);
   Execute (Mov_S & "10" & Scalar (4, 32, False, False) & "0000", Executed);
   Put (Data_Base + 9, 0, 2);
   Execute (Mov_S & "00" & "111011" & Obj_Short & "0000", Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#ED#, 16#FE#]);
   pragma Assert (State.Depth = 0);

   Put (Data_Base + 9, 0, 2);
   Execute
     (Mov_S
      & "00"
      & "00110"
      & Selector_At (4, 34)
      & Bits (88, 7)
      & Obj_Short
      & "0000",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#ED#, 16#FE#]);
   Execute (Mov_S & "10" & Scalar (4, 34, False, False) & "0000", Executed);
   Put (Data_Base + 9, 0, 2);
   Execute
     (Mov_S
      & "00"
      & "01101"
      & Bits (80, 16)
      & Same_Object (30)
      & Obj_Short
      & "0000",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#ED#, 16#FE#]);
   pragma Assert (State.Depth = 0);

   Execute
     (Mov_S & "00" & "00100" & Bits (88, 7) & Obj_Short & "0000",
      Stack_Underflow);
   Put (Data_Base + 34, 16#1004#, 2);
   Execute
     (Mov_S
      & "00"
      & "00110"
      & Selector_At (4, 34)
      & Bits (88, 7)
      & Obj_Short
      & "0000",
      Object_Fault);
   Segment_Descriptor (Table_Base + 32, 608, 8, 0);
   Put (Table_Base + 38, 3, 2);
   Put (Context_Fence - 24, 16#0014_0021#, 4);
   Put (604, Data_AD, 4);
   Put (Data_Base + 34, 1, 2);
   Put (Data_Base + 9, 0, 2);
   Execute
     (Mov_S & "00" & Scalar (1, 88, False, False) & Obj_Short & "0000",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#ED#, 16#FE#]);
   Put (Data_Base + 9, 0, 2);
   Execute
     (Mov_S
      & "00"
      & "00110"
      & Selector_At (1, 34)
      & Bits (88, 7)
      & Obj_Short
      & "0000",
      Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#ED#, 16#FE#]);
   Execute (Mov_S & "10" & Scalar (4, 34, False, False) & "0000", Executed);
   Put (Data_Base + 9, 0, 2);
   Execute
     (Mov_S & "00" & "00100" & Bits (88, 7) & Obj_Short & "0000", Executed);
   pragma Assert (RAM (Data_Base + 9 .. Data_Base + 10) = [16#ED#, 16#FE#]);
   pragma Assert (State.Depth = 0);
   declare
      Source        : constant String := Scalar (4, 40, False, False);
      Target        : constant String := Scalar (4, 140, False, True);
      One_Temporary : constant Byte_Array (0 .. 9) :=
        [0, 0, 0, 0, 0, 0, 0, 128, 255, 63];
   begin
      Put (Data_Base + 40, 1, 4);
      Execute ("100110" & "00" & Source & Target & "0", Executed);
      pragma Assert (RAM (Data_Base + 140 .. Data_Base + 149) = One_Temporary);
      Put (Data_Base + 40, 16#FFFF_FFFF#, 4);
      Execute ("100110" & "00" & Source & Target & "10", Executed);
      pragma
        Assert
          (RAM (Data_Base + 140 .. Data_Base + 149)
             = [0, 0, 0, 0, 0, 0, 0, 128, 255, 191]);
      Put (Data_Base + 40, 16#3F80_0000#, 4);
      Execute ("100110" & "00" & Source & Target & "11", Executed);
      pragma Assert (RAM (Data_Base + 140 .. Data_Base + 149) = One_Temporary);
      Put (Data_Base + 40, 0, 4);
      Put (Data_Base + 44, 16#3FF0_0000#, 4);
      RAM (Data_Base + 140 .. Data_Base + 149) := [others => 0];
      Execute ("101001" & "00" & Source & Target, Executed);
      pragma Assert (RAM (Data_Base + 140 .. Data_Base + 149) = One_Temporary);
   end;

   declare
      Short_Source          : constant String := Scalar (4, 40, False, False);
      Extended_Source       : constant String := Scalar (4, 140, False, True);
      Target                : constant String := Scalar (4, 150, False, True);
      Add_Short_To_Extended : constant String :=
        "110110" & "0000" & Short_Source & Extended_Source & Target & "00";
   begin
      --  At 24-bit precision, 1 + 2**(-24) rounds up with this context mode.
      Put (Data_Base + 40, 16#3380_0000#, 4);
      Put (Data_Base + 140, 0, 4);
      Put (Data_Base + 144, 16#8000_0000#, 4);
      Put (Data_Base + 148, 16#3FFF#, 2);
      State.Context_Mode := 16#6000#;
      Execute (Add_Short_To_Extended, Executed);
      pragma
        Assert
          (RAM (Data_Base + 150 .. Data_Base + 159)
             = [0, 0, 0, 0, 0, 1, 0, 128, 255, 63]);
      State.Inexact_Fault_Enabled := True;
      Execute (Add_Short_To_Extended, Floating_Point_Inexact);
      pragma
        Assert
          (Fault.Memory_Destination
             and Fault.Inexact
             and Fault.Consumed_Words = 0
             and Fault.First = [0, 0, 0, 0, 128, 0, 0, 128, 255, 63]);
      State.Stack (1 .. 2) := [0, 16#3380#];
      State.Depth := 2;
      Execute
        ("110110" & "1000" & Extended_Source & "00", Floating_Point_Inexact);
      pragma Assert (Fault.Memory_Destination and Fault.Consumed_Words = 2);
      State.Depth := 0;
      State.Inexact_Fault_Enabled := False;
      State.Context_Mode := 0;
   end;

   State.Limit := 1;
   Execute (Mov_S & "10" & Obj_Short & "0000", Executed);
   Execute (Mov_S & "10" & Obj_Short & "0000", Stack_Overflow);
   Execute ("011011" & "0" & Obj_Word & "00", Executed);
   pragma Assert (RAM (Data_Base + 129 .. Data_Base + 132) = [0, 0, 0, 0]);
   pragma Assert (State.Depth = 1);
end GDP.Memory_Execution_Tests;
