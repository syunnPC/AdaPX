--  SPDX-License-Identifier: Apache-2.0

with GDP.Fault_Handling; use GDP.Fault_Handling;
with GDP_Objects;        use GDP_Objects;
with GDP_Operators;      use GDP_Operators;
with GDP_RAM;            use GDP_RAM;
with Interfaces;         use Interfaces;

procedure GDP.Fault_Handling_Tests is
   RAM             : Byte_Array (0 .. 1_023) := [others => 0];
   Table           : constant := 80;
   Ctx             : constant Segment := (400, 128, 48);
   Next_Ctx        : constant Segment := (984, 32, 64);
   Proc            : constant Segment := (600, 96, 52);
   Domain          : constant Segment := (736, 0, 16);
   Code_DAI        : constant := 8;
   Trace_DAI       : constant := 4;
   Code_AD         : constant Unsigned_32 := 16#000C_0025#;
   Trace_AD        : constant Unsigned_32 := 16#000C_0035#;
   Fault_AD        : constant Unsigned_32 := 16#000C_0045#;
   Domain_AD       : constant Unsigned_32 := 16#000C_0011#;
   Context_AD      : constant Unsigned_32 := 16#000C_0051#;
   Next_Context_AD : constant Unsigned_32 := 16#000C_0061#;
   State           : Machine;
   Result          : Step_Result;
   Transferred     : Boolean;

   procedure Segment_Descriptor
     (Address, Base, Length, AP_Length, Kind : Natural);

   procedure Segment_Descriptor
     (Address, Base, Length, AP_Length, Kind : Natural) is
   begin
      RAM (Address) := 31;
      RAM (Address + 1) := Byte'Mod (Base);
      RAM (Address + 2) := Byte'Mod (Base / 256);
      RAM (Address + 3) := Byte'Mod (Base / 65_536);
      Set_Word (RAM, Address + 4, Length - 1);
      Set_Word (RAM, Address + 6, Natural'Max (1, AP_Length) - 1);
      RAM (Address + 8) := Byte (Kind);
   end Segment_Descriptor;

   procedure Start (Process_Status : Natural);

   procedure Start (Process_Status : Natural) is
   begin
      Reset (State, 70);
      State.Context_AD := Context_AD;
      State.Program_AD := Code_AD;
      State.Depth := 2;
      Set_Word (RAM, Ctx.Base + 2, 24);
      Set_Word (RAM, Ctx.Base + 4, Code_DAI);
      Set_Word (RAM, Ctx.Base + 6, 70);
      Set_Word (RAM, Proc.Base + 20, Process_Status);
   end Start;
begin
   Segment_Descriptor (40, 8, 48, 0, 1);
   Segment_Descriptor (8, Table, 112, 0, 1);
   Segment_Descriptor (Table + 16, Domain.Base, 1, Domain.AP_Length, 2);
   Segment_Descriptor (Table + 32, 780, 32, 0, 3);
   Segment_Descriptor (Table + 48, 820, 32, 0, 3);
   Segment_Descriptor (Table + 64, 860, 32, 0, 3);
   Segment_Descriptor (Table + 80, Ctx.Base, Ctx.Length, Ctx.AP_Length, 4);
   Set_Dword (RAM, Ctx.Base - 16, Domain_AD);
   Segment_Descriptor
     (Table + 96, Next_Ctx.Base, Next_Ctx.Length, Next_Ctx.AP_Length, 4);
   Set_Dword (RAM, Next_Ctx.Base - 16, Domain_AD);
   pragma Assert (Resolve_System (RAM, Code_AD, 3).Length = 32);
   pragma Assert (Resolve_System (RAM, Code_AD, Natural'Last).Length = 0);
   Set_Dword (RAM, Domain.Base - 4, Fault_AD);
   Set_Dword (RAM, Domain.Base - 8, Trace_AD);
   Set_Dword (RAM, Domain.Base - 12, Code_AD);

   --  Data fault writes the process fault record then vectors in the context.
   Start (16#2000#);
   Result := Floating_Point_Inexact;
   After_Instruction
     (RAM,
      Ctx,
      Proc,
      Divide_Temporary_Real,
      Code_DAI,
      70,
      83,
      24,
      20,
      State,
      Result,
      (Processor_Status   => 16#12AB#,
       Memory_Destination => True,
       First              => [0 => 23, others => 0],
       others             => <>));
   pragma
     Assert
       (Result = Executed
          and State.Program_AD = Fault_AD
          and Position (State) = 64);
   pragma
     Assert
       (Word (RAM, Ctx.Base + 2) = 20
          and Word (RAM, Ctx.Base + 4) = 0
          and Word (RAM, Ctx.Base + 6) = 64
          and Dword (RAM, Proc.Base - 48) = Context_AD
          and Word (RAM, Proc.Base + 20) = 16#2044#);
   pragma
     Assert
       (Word (RAM, Proc.Base + 48) = Code_DAI
          and Word (RAM, Proc.Base + 50) = 83
          and Word (RAM, Proc.Base + 52) = 70
          and Word (RAM, Proc.Base + 54) = 20
          and Word (RAM, Proc.Base + 56) = 24
          and Word (RAM, Proc.Base + 58) = 3
          and Word (RAM, Proc.Base + 60) = 16#2000#
          and Word (RAM, Proc.Base + 62) = 16#12AB#
          and Word (RAM, Proc.Base + 64) = 158
          and Word (RAM, Proc.Base + 66) = 3
          and RAM (Proc.Base + 86) = 23);

   --  Fault trace precedes the fault handler when tracing is permitted.
   Start (16#10#);
   Result := Integer_Overflow;
   After_Instruction
     (RAM, Ctx, Proc, Add_Integer, Code_DAI, 70, 80, 24, 20, State, Result);
   pragma
     Assert
       (Result = Executed
          and State.Program_AD = Trace_AD
          and Word (RAM, Ctx.Base + 12) = 4
          and Word (RAM, Proc.Base + 64) = 90);

   --  BREAKPOINT ignores trace mode and resumes at the following instruction.
   Start (0);
   Result := GDP.Breakpoint;
   After_Instruction
     (RAM,
      Ctx,
      Proc,
      GDP_Operators.Breakpoint,
      Code_DAI,
      70,
      76,
      24,
      24,
      State,
      Result);
   pragma
     Assert
       (Result = Executed
          and State.Program_AD = Trace_AD
          and Position (State) = 64
          and Word (RAM, Ctx.Base + 8) = Code_DAI
          and Word (RAM, Ctx.Base + 10) = 76
          and Word (RAM, Ctx.Base + 12) = 5);

   Start (16#30#);
   Before_Instruction (RAM, Ctx, Proc, Add_Integer, State, Transferred);
   pragma
     Assert
       (Transferred
          and Word (RAM, Ctx.Base + 4) = Trace_DAI
          and Word (RAM, Ctx.Base + 10) = 70
          and Word (RAM, Ctx.Base + 12) = 1);
   Before_Instruction (RAM, Ctx, Proc, Add_Integer, State, Transferred);
   pragma Assert (not Transferred);
   State.Program_AD := Code_AD;
   State.IP := 70;
   Set_Word (RAM, Ctx.Base + 4, Code_DAI);
   Result := Executed;
   After_Instruction
     (RAM,
      Ctx,
      Proc,
      Branch_Intersegment_Without_Trace,
      Trace_DAI,
      64,
      70,
      24,
      24,
      State,
      Result);
   Before_Instruction (RAM, Ctx, Proc, Add_Integer, State, Transferred);
   pragma Assert (not Transferred);
   Before_Instruction (RAM, Ctx, Proc, Add_Integer, State, Transferred);
   pragma Assert (Transferred);

   Start (16#20#);
   Before_Instruction (RAM, Ctx, Proc, Add_Integer, State, Transferred);
   pragma Assert (not Transferred);
   Before_Instruction (RAM, Ctx, Proc, Return_And_Fault, State, Transferred);
   pragma Assert (Transferred and Word (RAM, Ctx.Base + 12) = 3);
   Start (16#20#);
   Result := Executed;
   After_Instruction
     (RAM,
      Ctx,
      Proc,
      Branch_Intersegment,
      Trace_DAI,
      64,
      67,
      24,
      24,
      State,
      Result);
   pragma
     Assert (State.Program_AD = Trace_AD and Word (RAM, Ctx.Base + 12) = 1);

   --  The low two bits of a DAI do not select a different domain slot.
   Start (16#30#);
   State.Program_AD := 0;
   Set_Word (RAM, Ctx.Base + 4, Code_DAI + 3);
   Before_Instruction (RAM, Ctx, Proc, Add_Integer, State, Transferred);
   pragma Assert (Transferred and Word (RAM, Ctx.Base + 8) = Code_DAI + 3);

   --  Flow trace after a call is recorded in the called context.
   Start (16#20#);
   Set_Word (RAM, Next_Ctx.Base + 4, Code_DAI);
   State.Context_AD := Next_Context_AD;
   State.Context_Switch := True;
   State.IP := 64;
   Result := Executed;
   After_Instruction
     (RAM, Ctx, Proc, Call, Code_DAI, 70, 82, 24, 16, State, Result);
   pragma
     Assert
       (State.Context_AD = Next_Context_AD
          and State.Program_AD = Trace_AD
          and Word (RAM, Next_Ctx.Base + 4) = Trace_DAI
          and Word (RAM, Next_Ctx.Base + 8) = Code_DAI
          and Word (RAM, Next_Ctx.Base + 10) = 64
          and Word (RAM, Next_Ctx.Base + 12) = 1
          and Word (RAM, Ctx.Base + 4) = Code_DAI);

   --  A process-level fault can use the context handler when bit 3 is clear.
   Start (0);
   Result := Object_Fault;
   After_Instruction
     (RAM, Ctx, Proc, Move_Ordinal, Code_DAI, 70, 80, 24, 24, State, Result,
      (Has_Code        => True,
       Code            => 16#20C0#,
       Access_Selector => 12,
       Displacement    => 28,
       others          => <>));
   pragma
     Assert
       (Result = Executed
          and State.Program_AD = Fault_AD
          and Word (RAM, Proc.Base + 20) = 16#44#
          and Word (RAM, Proc.Base + 66) = 16#20C0#
          and Word (RAM, Proc.Base + 68) = 12
          and Word (RAM, Proc.Base + 70) = 28);

   --  Process-level vectoring requires a processor and its current carrier.
   Start (8);
   Result := Object_Fault;
   After_Instruction
     (RAM,
      Ctx,
      Proc,
      Move_Ordinal,
      Code_DAI,
      70,
      80,
      24,
      24,
      State,
      Result,
      (Has_Code => True, Code => 16#20C0#, others => <>));
   pragma
     Assert
       (Result = Object_Fault
          and Position (State) = 70
          and Word (RAM, Proc.Base + 20) = 8);

   --  A missing vector preserves the diagnostic outcome.
   Start (0);
   Set_Dword (RAM, Domain.Base - 4, 0);
   Set_Dword (RAM, Domain.Base - 8, 0);
   Result := Floating_Point_Domain_Error;
   After_Instruction
     (RAM,
      Ctx,
      Proc,
      Divide_Temporary_Real,
      Code_DAI,
      70,
      83,
      24,
      24,
      State,
      Result);
   pragma
     Assert
       (Result = Floating_Point_Domain_Error
          and Position (State) = 70
          and Word (RAM, Proc.Base + 20) = 0);
   Result := GDP.Breakpoint;
   After_Instruction
     (RAM,
      Ctx,
      Proc,
      GDP_Operators.Breakpoint,
      Code_DAI,
      70,
      76,
      24,
      24,
      State,
      Result);
   pragma Assert (Result = GDP.Breakpoint and Position (State) = 70);
   --  Return-and-fault requires a complete caller context header.
   Start (0);
   Result := Executed;
   After_Instruction
     (RAM,
      (RAM'Last, 1, 0),
      Proc,
      Return_And_Fault,
      Code_DAI,
      70,
      83,
      24,
      24,
      State,
      Result);
   pragma
     Assert
       (Result = Object_Fault
          and Position (State) = 70
          and Word (RAM, Proc.Base + 20) = 0);
end GDP.Fault_Handling_Tests;
