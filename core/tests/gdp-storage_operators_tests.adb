--  SPDX-License-Identifier: Apache-2.0

with GDP.Control_Operators;
with GDP.Context_Execution;
with GDP_Objects;
with GDP.Memory_Execution;
with GDP.Storage_Operators;
with GDP_Operators; use GDP_Operators;
with Interfaces;    use Interfaces;

procedure GDP.Storage_Operators_Tests is
   RAM          : Byte_Array (0 .. 12_287) := [others => 0];
   Interconnect : Byte_Array (0 .. 127) := [others => 0];
   Result       : Step_Result;
   Value        : Unsigned_64;
   State        : Machine;
   Fault        : Instruction_Fault;

   procedure Put (P : Natural; V : Unsigned_32; Size : Positive := 4);

   procedure Put (P : Natural; V : Unsigned_32; Size : Positive := 4) is
   begin
      for I in 0 .. Size - 1 loop
         RAM (P + I) := Byte'Mod (Shift_Right (V, 8 * I));
      end loop;
   end Put;

   function Get (P : Natural; Size : Positive := 4) return Unsigned_32;

   function Get (P : Natural; Size : Positive := 4) return Unsigned_32 is
      V : Unsigned_32 := 0;
   begin
      for I in 0 .. Size - 1 loop
         V := V or Shift_Left (Unsigned_32 (RAM (P + I)), 8 * I);
      end loop;
      return V;
   end Get;

   procedure Storage (P, Base, DP_Length, AP_Length, Kind : Natural);

   procedure Storage (P, Base, DP_Length, AP_Length, Kind : Natural) is
   begin
      Put
        (P,
         Shift_Left (Unsigned_32 (Base), 8)
         or (if DP_Length = 0 then 23 else 31));
      Put (P + 4, Unsigned_32 (Natural'Max (DP_Length, 1) - 1), 2);
      Put (P + 6, Unsigned_32 (Natural'Max (AP_Length, 1) - 1), 2);
      RAM (P + 8) := Byte (Kind);
   end Storage;

   procedure Run
     (Name        : Operator_Id;
      A, B, C     : Unsigned_64 := 0;
      Expected    : Step_Result := Executed;
      Code        : Integer := -1;
      Copied_Byte : Natural := 0);

   procedure Run
     (Name        : Operator_Id;
      A, B, C     : Unsigned_64 := 0;
      Expected    : Step_Result := Executed;
      Code        : Integer := -1;
      Copied_Byte : Natural := 0)
   is
      Before              : Byte_Array := RAM;
      Before_Interconnect : constant Byte_Array := Interconnect;
   begin
      if Copied_Byte /= 0 then
         Before (Copied_Byte) := Before (Copied_Byte) or 1;
      end if;
      Storage_Operators.Execute
        (RAM,
         Interconnect,
         (512, 64, 64),
         (1664, 64, 80),
         (768, 48, 52),
         Name,
         A,
         B,
         C,
         Value,
         Result,
         Fault);
      pragma
        Assert (Result = Expected, Name'Image & " returned " & Result'Image);
      pragma Assert (Fault.Has_Code = (Code >= 0));
      if Code >= 0 then
         pragma
           Assert (Fault.Code = Code, Name'Image & " code" & Fault.Code'Image);
      end if;
      if Result /= Executed then
         pragma Assert (RAM = Before and Interconnect = Before_Interconnect);
      end if;
   end Run;

   procedure Run_Encoding (Size : Positive; Expected_IP : Bit_Address);

   procedure Run_Encoding (Size : Positive; Expected_IP : Bit_Address) is
   begin
      State.IP := 0;
      Memory_Execution.Machine_Step
        (RAM,
         Interconnect,
         (512, 64, 64),
         (1664, 64, 80),
         (768, 48, 52),
         1200,
         Size,
         512,
         64,
         State,
         Result);
      pragma
        Assert
          (Result = Executed and State.IP = Expected_IP,
           Result'Image & State.IP'Image);
   end Run_Encoding;
   procedure Call_And_Return (Previous_Top : Unsigned_32);

   procedure Call_And_Return (Previous_Top : Unsigned_32) is
      Parent           : constant GDP_Objects.Segment := (512, 64, 64);
      Child            : constant GDP_Objects.Segment := (1280, 64, 64);
      Proc             : constant GDP_Objects.Segment := (768, 48, 52);
      Ignored          : Unsigned_32;
      Saved_Free_Index : constant Unsigned_32 := Get (3200);
      Saved_Free_End   : constant Unsigned_32 := Get (980);
      Descriptor_Count : Unsigned_32 := 1;
   begin
      Put (752, 16#001C0111#);
      State.IP := 72;
      Control_Operators.Execute
        (RAM,
         Parent,
         Proc,
         Call,
         4,
         16#0004001C#,
         16,
         False,
         State,
         Ignored,
         Result);
      pragma Assert (Result = Executed and State.IP = 64);
      pragma Assert (Get (1232) = Previous_Top);
      if Previous_Top = 0 then
         Put (1220, 16#001C0011#);
         Storage_Operators.Execute
           (RAM,
            Interconnect,
            Child,
            (1664, 64, 80),
            Proc,
            Create_Refinement,
            0,
            16#0038003C#,
            1,
            Value,
            Result);
         pragma Assert (Result = Executed and Get (1232) = 0);
         Descriptor_Count := 2;
      end if;

      Storage_Operators.Execute
        (RAM,
         Interconnect,
         Child,
         (1664, 64, 80),
         Proc,
         Create_Object,
         0,
         4,
         16#0003000F#,
         Value,
         Result);
      pragma Assert (Result = Executed and Get (980) = Saved_Free_End - 32);
      pragma Assert (Get (3200) = Saved_Free_Index + Descriptor_Count * 2**20);
      pragma Assert (Get (1236) = Get (1232) and Get (1232) /= Previous_Top);

      --  Returning restores both stack frontiers, including AP pad and prefix.
      Control_Operators.Execute
        (RAM, Child, Proc, Return_Op, 0, 0, 16, False, State, Ignored, Result);
      pragma Assert (Result = Executed and State.IP = 72);
      pragma
        Assert (Get (980) = Saved_Free_End and Get (3200) = Saved_Free_Index);
      pragma Assert ((RAM (984) and 2) = 2);
   end Call_And_Return;
begin
   Storage (40, 8, 64, 0, 1);
   Storage (24, 80, 256, 0, 1);
   Storage (96, 1408, 64, 8, 0);
   Put (508, 16#001C0011#);
   Run (Copy_Access_Descriptor, 0, 4);
   pragma Assert (Get (504) = 16#001D0011# and RAM (105) = 1);
   Run (Null_Access_Descriptor, 4);
   pragma Assert (Get (504) = 0);
   Run (Null_Access_Descriptor, 0, Expected => Object_Fault, Code => 16#0203#);
   Run
     (Null_Access_Descriptor, 64, Expected => Object_Fault, Code => 16#7080#);
   pragma Assert (Fault.Access_Selector = 64);
   Put (106, 3, 2);
   RAM (105) := 0;
   Run
     (Copy_Access_Descriptor,
      0,
      4,
      Expected => Object_Fault,
      Code        => 16#0204#,
      Copied_Byte => 105);
   pragma Assert (RAM (105) = 1 and Get (504) = 0);
   Put (106, 0, 2);
   Run (Move_To_Embedded_Data_Value, 16#12345679#, 4);
   pragma Assert (Get (504) = 16#12345678#);

   Put (800, 16#008C#, 2);
   Run (Lock_Object, 0, 6);
   pragma Assert (Get (1414, 2) = 16#8E# and Value = 1);
   Run (Lock_Object, 0, 6);
   pragma Assert (Get (1414, 2) = 16#8E# and Value = 0);
   Run (Unlock_Object, 0, 6);
   pragma Assert (Get (1414, 2) = 0);
   Run (Unlock_Object, 0, 6, Expected => Object_Fault, Code => 16#0209#);
   Put (508, 16#00140011#);
   Run (Lock_Object, 0, 6, Expected => Object_Fault, Code => 16#0206#);
   Put (508, 16#001C0011#);

   Run (Indivisibly_Add_Short_Ordinal, 2, 16#FFFF#);
   pragma Assert (Value = 1);
   Run (Indivisibly_Add_Ordinal, 2, 16#FFFF_FFFF#);
   pragma Assert (Value = 1);
   Run (Indivisibly_Insert_Short_Ordinal, 16#010F#, 3, 2);
   pragma Assert (Value = 16#8003#);
   Run (Indivisibly_Insert_Ordinal, 16#011F#, 3, 2);
   pragma Assert (Value = 16#8000_0003#);

   Put (112, 16#0000200C#);
   Put (116, 15, 2);
   Put (500, 16#001C0021#);
   Run (Move_To_Interconnect, 8, 2, 16#A1B2#);
   pragma Assert (Interconnect (34 .. 35) = [16#B2#, 16#A1#]);
   Run (Move_From_Interconnect, 8, 2);
   pragma Assert (Value = 16#A1B2#);
   Run (Move_To_Interconnect, 8, 1, 16#3344#, Object_Fault, 16#0206#);
   Run
     (Move_From_Interconnect,
      0,
      2,
      Expected => Object_Fault,
      Code     => 16#004C#);
   pragma Assert (Fault.Access_Selector = 1 and Fault.Displacement = 1);
   Put (112, 12);
   Run (Move_To_Interconnect, 8, 2, 0);
   pragma Assert (Fault.IPC_Destination = 0);
   Put (112, 16#0000200C#);

   --  INDIV ADD SO with a stack addend and a scalar memory destination.
   Put (1200, 4 + 3 * 2**4 + 2 * 2**(7 + 9) + 3 * 2**23);
   Put (1410, 16#FFFF#, 2);
   State.Stack (1) := 2;
   State.Depth := 1;
   Run_Encoding (4, 27);
   pragma
     Assert
       (Get (1410, 2) = 1 and State.Depth = 1 and State.Stack (1) = 16#FFFF#);

   --  A ProcLink RMW reservation stalls the GDP before it consumes operands.
   Put (1196, 16, 2);
   Put (514, 18, 2);
   Put (528, 2, 2);
   Put (1410, 16#FFFF#, 2);
   Reset (State, 64);
   Context_Execution.Set_External_RMW (State, True);
   Context_Execution.Machine_Step
     (RAM, Interconnect, 1192, 12, (512, 64, 64), State, Result,
      Processor => (1664, 64, 80));
   pragma Assert
     (Result = Processor_Idle and State.IP = 64
      and Get (1410, 2) = 16#FFFF# and Get (528, 2) = 2);
   Context_Execution.Set_External_RMW (State, False);
   Context_Execution.Machine_Step
     (RAM, Interconnect, 1192, 12, (512, 64, 64), State, Result,
      Processor => (1664, 64, 80));
   pragma Assert
     (Result = Executed and State.IP = 91 and Get (1410, 2) = 1);

   --  MOV TO ICT and MOV FM ICT address the same independent register bank.
   Put (1200, 2 + 11 * 2**4 + 15 * 2**8, 2);
   State.Stack (1 .. 3) := [16#FAC1#, 4, 8];
   State.Depth := 3;
   Run_Encoding (2, 13);
   pragma
     Assert (Interconnect (36 .. 37) = [16#C1#, 16#FA#] and State.Depth = 0);
   Put (1200, 2 + 11 * 2**4 + 31 * 2**8, 2);
   State.Stack (1 .. 2) := [4, 8];
   State.Depth := 2;
   Run_Encoding (2, 13);
   pragma Assert (State.Depth = 1 and State.Stack (1) = 16#FAC1#);

   Run (Inspect_Object, 8, 16#00100000#);
   pragma Assert (Get (1424) = 16#001C0021# and Get (1428) = Get (112));
   for I in 0 .. 31 loop
      RAM (1408 + I) := Byte (I);
   end loop;
   Run (Block_Move, 16#00080000#, 0, 23);
   for I in 0 .. 23 loop
      pragma Assert (RAM (1416 + I) = Byte (I));
   end loop;
   Run (Block_Move, 16#00390000#, 0, 7, Object_Fault, 16#6080#);
   Run (Block_Move, 16#FFFF0000#, 0, 7, Object_Fault, 1);

   --  Heap SRO uses entries 10 through 13 and a physical storage block.
   Storage (128, 896, 4, 12, 9);
   Storage (144, 960, 32, 0, 10);
   Storage (160, 1016, 4, 0, 11);
   Storage (176, 1056, 4, 4, 14);
   Storage (192, 1088, 0, 4, 13);
   Storage (208, 1120, 32, 8, 12);
   Put (208 + 12, 16#001C0071#);
   Put (496, 16#001C0033#);
   Put (492, 16#001C006F#);
   Put (488, 16#001C0081#);
   Put (892, 16#001C0041#);
   Put (888, 16#001C0091#);
   Put (884, 16#001C0051#);
   Put (1052, 16#001C0071#);
   Put (1056, 16#00080C11#);
   Run (Amplify_Rights, 0, 20, Expected => Object_Fault, Code => 16#804E#);
   pragma Assert (Fault.Access_Selector = 1 and Fault.Displacement = 1);
   Run
     (Retrieve_Type_Definition,
      28,
      24,
      Expected => Object_Fault,
      Code     => 16#0205#);
   Put (1620, 16#001C0071#);
   Put (224, 16#00A00004#);
   Put (240, 16#00B00000#);
   Put (256, 16#00C00000#);
   Put (272, 16#00D00000#);
   Put (962, 1, 2);
   Put (964, 1, 2);
   Put (976, 4096);
   Put (980, 8192);
   RAM (984) := 3;
   Put (1016, 1024);
   RAM (4096 .. 8191) := [others => 16#FF#];

   Put (496, 16#001C0031#);
   Run (Create_Object, 12, 4, 16#00030007#, Object_Fault, 16#0207#);
   Put (496, 16#001C0033#);
   Put (1016, 23);
   Run (Create_Object, 12, 4, 16#00030007#, Object_Fault, 16#020F#);
   pragma Assert (Fault.Allocation and Fault.Allocation_SRO = 16#001C0033#);
   Put (1016, 1024);
   Run (Create_Object, 12, 4, 16#00030007#);
   pragma Assert (Get (504) = 16#001F00AF# and Get (224) = 16#00B00004#);
   pragma Assert (Get (240) = 16#001010DF# and Get (244) = 16#00030007#);
   pragma
     Assert (Get (4096) = Get (504) and Get (4108) = 0 and Get (4112) = 0);
   pragma Assert (Get (976) = 4120 and Get (1016) = 1_000);
   Run (Create_Typed_Object, 12, 16#00040010#, 16#00010000#);
   pragma Assert (Get (504) = 16#001F00BF# and Get (224) = 16#00C00004#);
   pragma
     Assert (RAM (264) = 12 and Get (268) = 16#001D0071# and RAM (201) = 1);

   RAM (217) := 0;
   Run
     (Create_Refinement,
      12,
      16#00140004#,
      16#0008000700020003#,
      Object_Fault,
      16#0209#,
      Copied_Byte => 217);
   Run
     (Create_Refinement,
      12,
      16#00140004#,
      16#001F000700000001#,
      Object_Fault,
      16#020A#);
   Run (Create_Refinement, 12, 16#00140004#, 16#0008000700040003#);
   pragma Assert (Get (504) = 16#001F00C1# and Get (224) = 16#00D00004#);
   pragma Assert (Get (272) = 16#0010008E# and Get (276) = 16#00080007#);
   pragma Assert (Get (284) = 16#00030004#);
   Storage (320, 1096, 0, 4, 13);
   Put (1052, 16#001C00F1#);
   Run (Create_Typed_Refinement, 16#00140004000C0010#, 16#0000000700000003#);
   Run (Amplify_Rights, 16, 4, Expected => Object_Fault, Code => 16#0208#);
   Put (1052, 16#001C0071#);
   pragma
     Assert (Get (504) = 16#001F00D1# and Get (224) = 4 and RAM (296) = 12);
   Run (Create_Refinement, 12, 16#00140004#, 1, Object_Fault, 16#020B#);
   pragma
     Assert
       (Fault.Allocation
          and Fault.Allocation_SRO = 16#001C0033#
          and Fault.Allocation_Destination = 4);

   Run (Retrieve_Type_Definition, 4, 24);
   pragma Assert (Get (484) = 16#001D0071#);
   Put (484, 0);
   Run (Retrieve_Type_Definition, 0, 24);
   pragma Assert (Get (484) = 16#001D0071#);
   Put (504, Get (504) and not 16#0008_0000#);
   Run (Amplify_Rights, 16, 4);
   pragma Assert ((Get (504) and 16#0008_0000#) /= 0);
   Run (Amplify_Rights, 16, 0, Expected => Object_Fault, Code => 16#0208#);

   --  Current process allocation increments the stack table
   --  and takes PSO space from the end.
   Put (764, 16#001C0041#);
   Put (760, 16#001C0091#);
   Put (224, 16#00D00024#);
   Put (228, 16#00F0#, 2);
   Run (Create_Object, 0, 4, 16#00010007#);
   pragma Assert (Get (224) = 16#00E00024# and Get (504) = 16#001F00EF#);
   pragma Assert (Get (980) = 8176 and Get (8176) = Get (504));
   pragma Assert (Get (468) = 16#001E00EF# and Get (464) = 16#001E00EF#);

   Storage (56, 3200, 192, 0, 1);
   Storage (24, 80, 384, 0, 1);
   Storage (336, 1600, 1, 16, 2);
   Storage (352, 512, 64, 64, 4);
   Storage (368, 1280, 64, 64, 4);
   Storage (384, 1152, 16, 0, 3);
   Storage (400, 1184, 16, 0, 3);
   Put (3200, 16#24#);
   Put (3204, 16#B0#, 2);
   Put (760, 16#003C0001#);
   Put (772, 63, 2);
   Put (774, 63, 2);
   Put (980, 8192);
   Put (408, 3, 1);
   Put (496, 16#001C0101#);
   Put (480, 16#001C0101#);
   Put (472, 16#001C0121#);
   Put (468, 0);
   Put (464, 0);
   Put (1244, 16#001C0113#);
   Put (1596, 16#001C0133#);
   Put (1592, 16#001C0143#);
   Put (1184, 63, 2);
   Put (1186, 63, 2);
   Put (1188, 16, 2);
   Call_And_Return (0);

   Run (Create_Object, 0, 4, 16#00030007#);
   Call_And_Return (Get (464));

   Storage (416, 2048, 6000, 0, 0);
   Put (508, 16#001C0151#);
   RAM (2048 .. 8047) := [others => 0];
   RAM (6144 .. 7047) := [others => 16#AA#];
   RAM (4096) := 16#55#;
   RAM (7056) := 16#55#;
   Run (Block_Move, 16#00080000#, 0, 4999);
   pragma
     Assert
       (RAM (6152 .. 7055) = [6152 .. 7055 => 16#AA#]
          and RAM (7056) = 16#55#
          and RAM (4096) = 16#55#);
   --  A protected destination faults through the defining domain's vector.
   Storage (416, 1100, 32, 0, 3);
   Storage (432, 1000, 1, 32, 8);
   Storage (448, 768, 96, 52, 5);
   Put (968, 16#001C0171#);
   Put (1660, 16#001C0161#);
   Put (1596, 16#001C0151#);
   Put (508, 16#001C0011#);
   Put (1204, 16, 2);
   Put (1208, 16#150#, 2);
   Put (514, 18, 2);
   Put (516, 4, 2);
   Put (528, 0, 2);
   Reset (State, 64);
   Context_Execution.Machine_Step
     (RAM,
      Interconnect,
      1200,
      32,
      (512, 64, 64),
      State,
      Result,
      Processor => (1664, 64, 80));
   pragma
     Assert
       (Result = Executed
          and State.Program_AD = 16#001C0151#
          and State.IP = 64);
   pragma
     Assert
       (Get (834, 2) = 16#0203#
          and Get (832, 2) = 179
          and Get (508) = 16#001C0011#
          and Get (514, 2) = 16);

   --  A vectored copy retains the mark preceding the Store AD fault.
   Put (834, 0, 2);
   Put (504, 16#001C0021#);
   RAM (121) := 0;
   Put (1208, 4 + 7 * 2**4 + 2**7, 2);
   Put (514, 20, 2);
   Put (516, 4, 2);
   Put (528, 0, 2);
   Put (530, 4, 2);
   Reset (State, 64);
   Context_Execution.Machine_Step
     (RAM,
      Interconnect,
      1200,
      32,
      (512, 64, 64),
      State,
      Result,
      Processor => (1664, 64, 80));
   pragma
     Assert
       (Result = Executed
          and Get (834, 2) = 16#0203#
          and RAM (121) = 1
          and Get (508) = 16#001C0011#);

   --  Exhausting the heap free list also records the allocation operands.
   Put (504, 16#001C0033#);
   Put (224, 4);
   Put (1208, 3 + 11 * 2**6, 2);
   Put (514, 24, 2);
   Put (516, 4, 2);
   Put (528, 7, 2);
   Put (530, 1, 2);
   Put (532, 8, 2);
   Put (534, 4, 2);
   Reset (State, 64);
   Context_Execution.Machine_Step
     (RAM,
      Interconnect,
      1200,
      32,
      (512, 64, 64),
      State,
      Result,
      Processor => (1664, 64, 80));
   pragma
     Assert
       (Result = Executed
          and State.Program_AD = 16#001C0151#
          and Get (834, 2) = 16#020B#
          and Get (832, 2) = 185,
        Result'Image
          & State.Program_AD'Image
          & Get (834, 2)'Image
          & Get (832, 2)'Image);
   pragma Assert (Get (776) = 16#001C0033# and Get (780, 2) = 8);
end GDP.Storage_Operators_Tests;
