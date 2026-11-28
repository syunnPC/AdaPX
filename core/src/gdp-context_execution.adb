--  SPDX-License-Identifier: Apache-2.0

with GDP_Disassembly; use GDP_Disassembly;
with GDP_Operators;
with GDP.Fault_Handling;
with GDP.Process_Operators;
with GDP_RAM;         use GDP_RAM;
with Interfaces;      use Interfaces;
with GDP.Memory_Execution;

package body GDP.Context_Execution
  with SPARK_Mode
is
   procedure Post_Signal
     (Interconnect : in out Byte_Array; State : in out Machine)
   with Pre => Interconnect'First = 0;

   procedure Post_Signal
     (Interconnect : in out Byte_Array; State : in out Machine) is
   begin
      if State.Signal /= Process_Operators.No_Signal then
         if Interconnect'Length >= 4 then
            Set_Word (Interconnect, 2, State.Signal);
         end if;
         State.Pending_IPC := State.Signal;
         State.Signal := Process_Operators.No_Signal;
      end if;
   end Post_Signal;

   function Uses_RMW (Name : GDP_Operators.Operator_Id) return Boolean;

   function Uses_RMW (Name : GDP_Operators.Operator_Id) return Boolean is
      use GDP_Operators;
   begin
      return Name in Lock_Object | Unlock_Object
                      | Indivisibly_Add_Short_Ordinal | Indivisibly_Add_Ordinal
                      | Indivisibly_Insert_Short_Ordinal
                      | Indivisibly_Insert_Ordinal | Amplify_Rights
                      | Create_Object | Create_Typed_Object
                      | Create_Refinement | Create_Typed_Refinement
                      | Send | Receive | Conditional_Send | Conditional_Receive
                      | Surrogate_Send | Surrogate_Receive | Send_Process
                      | Delay_Process | Send_To_Processor | Set_Process_Mode;
   end Uses_RMW;

   procedure Machine_Step
     (RAM, Interconnect      : in out Byte_Array;
      Code_Base, Code_Length : Natural;
      Ctx                    : GDP_Objects.Segment;
      State                  : in out Machine;
      Result                 : out Step_Result;
      Processor              : GDP_Objects.Segment := (others => 0))
   is
      Bottom        : constant Natural :=
        (if State.Stack_Base /= 0 and then State.Stack_Context = Ctx.Base
         then State.Stack_Base
         else Word (RAM, Code_Base + 4));
      SP            : constant Natural := Word (RAM, Ctx.Base + 2);
      Stack_End     : constant Natural := Natural'Min (65_535, Ctx.Length);
      Working       : Machine := State;
      Depth         : Natural;
      Before        : Stack_Array;
      DAI           : constant Natural := Word (RAM, Ctx.Base + 4);
      Following     : Bit_Address;
      Name          : GDP_Operators.Operator_Id;
      Decode_Status : Inspect_Status;
      Traced        : Boolean;
      Information   : Fault_Handling.Fault_Information;
      Carrier       : constant GDP_Objects.Segment :=
        GDP_Objects.Resolve_System
          (RAM, GDP_Objects.Slot_AD (RAM, Processor, 0), 8);
      Proc          : constant GDP_Objects.Segment :=
        GDP_Objects.Resolve_System
          (RAM, GDP_Objects.Slot_AD (RAM, Carrier, 7), 5);
   begin
      if Bottom < 16
        or else Bottom mod 2 /= 0
        or else SP mod 2 /= 0
        or else SP not in Bottom .. Stack_End
      then
         Result := Object_Fault;
         return;
      end if;
      Working.Limit := (Stack_End - Bottom) / 2;
      Depth := (SP - Bottom) / 2;
      if Depth > Working.Limit then
         Result := Stack_Overflow;
         return;
      end if;
      Working.Stack_Context := Ctx.Base;
      Working.Stack_Base := Bottom;
      Working.Depth := Depth;
      for I in 1 .. Depth loop
         Working.Stack (I) :=
           Stack_Word (Word (RAM, Ctx.Base + Bottom + 2 * (I - 1)));
      end loop;

      Before := Working.Stack;
      Working.Context_Switch := False;
      Working.Context_Mode := Stack_Word (Word (RAM, Ctx.Base));
      Working.Inexact_Fault_Enabled :=
        Proc.Length >= 22 and then (RAM (Proc.Base + 21) and 16#20#) /= 0;
      Working.Clock := Working.Clock + 1;
      Working.Service_Time := Working.Service_Time + 1;
      Inspect
        (RAM (Code_Base .. Code_Base + Code_Length - 1),
         State.IP,
         Following,
         Name,
         Decode_Status);
      if State.External_RMW_Busy and then Decode_Status = Decoded
        and then Uses_RMW (Name)
      then
         State.Clock := Working.Clock;
         Result := Processor_Idle;
         return;
      end if;
      Fault_Handling.Before_Instruction
        (RAM, Ctx, Proc, Name, Working, Traced);
      if Traced then
         State := Working;
         Result := Executed;
         return;
      end if;
      Memory_Execution.Machine_Step
        (RAM,
         Interconnect,
         Ctx,
         Processor,
         Proc,
         Code_Base,
         Code_Length,
         Ctx.Base,
         Ctx.AP_Length,
         Working,
         Result,
         Information);
      if Result = Executed then
         for I in 1 .. Working.Depth loop
            if I > Depth or else Before (I) /= Working.Stack (I) then
               Set_Word
                 (RAM,
                  Ctx.Base + Bottom + 2 * (I - 1),
                  Natural (Working.Stack (I)));
            end if;
         end loop;
         Set_Word (RAM, Ctx.Base + 2, Bottom + 2 * Working.Depth);
         if not Working.Context_Switch then
            Set_Word (RAM, Ctx.Base + 6, Working.IP);
         end if;
         if Working.Suspended then
            Working.Service_Time := 0;
         end if;
      end if;
      if Processor.Length >= 4 then
         Information.Processor_Status := Word (RAM, Processor.Base + 2);
      end if;
      Fault_Handling.After_Instruction
        (RAM,
         Ctx,
         Proc,
         Name,
         DAI,
         State.IP,
         Following,
         SP,
         (if Result = Executed
          then Bottom + 2 * Working.Depth
          else SP - 2 * Natural'Min (Depth, Information.Consumed_Words)),
         Working,
         Result,
         Information,
         Processor);
      if Result = Executed then
         Post_Signal (Interconnect, Working);
         State := Working;
      end if;
   end Machine_Step;

   procedure Step
     (RAM                    : in out Byte_Array;
      Code_Base, Code_Length : Natural;
      Ctx                    : GDP_Objects.Segment;
      State                  : in out Machine;
      Result                 : out Step_Result;
      Processor              : GDP_Objects.Segment := (others => 0))
   is
      Unused_Bus : Byte_Array (0 .. 0) := [others => 0];
   begin
      Machine_Step
        (RAM,
         Unused_Bus,
         Code_Base,
         Code_Length,
         Ctx,
         State,
         Result,
         Processor);
   end Step;

   procedure Set_External_RMW (State : in out Machine; Busy : Boolean)
   is
   begin
      State.External_RMW_Busy := Busy;
   end Set_External_RMW;

   function Port_Clock (State : Machine) return Interfaces.Unsigned_16
   is (State.Clock);

   procedure Exchange_External_IPC
     (Interconnect    : in out Byte_Array;
      State           : in out Machine;
      External_ID     : Positive;
      Incoming        : Natural;
      Outgoing        : out Natural;
      Incoming_Posted : out Boolean)
   is
      No_Signal : constant Natural := Process_Operators.No_Signal;
   begin
      Outgoing := No_Signal;
      if State.Pending_IPC = External_ID then
         Outgoing := External_ID;
         State.Pending_IPC := No_Signal;
      elsif State.Pending_IPC = 0 then
         --  The GDP and the external processor observe the same broadcast.
         Outgoing := 0;
      end if;
      Incoming_Posted := Incoming = No_Signal;
      if Incoming /= No_Signal and then State.Pending_IPC = No_Signal then
         State.Pending_IPC := Incoming;
         if Interconnect'Length >= 4 then
            Set_Word (Interconnect, 2, Incoming);
         end if;
         Incoming_Posted := True;
      end if;
   end Exchange_External_IPC;

   procedure Resume
     (RAM, Interconnect : in out Byte_Array;
      Processor         : GDP_Objects.Segment;
      State             : in out Machine;
      Result            : out Step_Result)
   is
      use GDP_Objects;
      Action      : Process_Operators.IPC_Action;
      New_AD      : Unsigned_32 := 0;
      Code_AD     : Unsigned_32;
      Ctx, Domain : Segment;
      Fault       : Instruction_Fault;

      procedure Route_Fault
      with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;

      procedure Route_Fault is
         Carrier : constant Segment :=
           Resolve_System (RAM, Slot_AD (RAM, Processor, 0), 8);
         Proc : constant Segment :=
           Resolve_System (RAM, Slot_AD (RAM, Carrier, 7), 5);
         Current : constant Segment :=
           Resolve_Context (RAM, Slot_AD (RAM, Proc, 3));
         SP, DAI, IP : Natural := 0;
      begin
         if Current.Length >= 8 and then Current.Base <= RAM'Length
           and then 8 <= RAM'Length - Current.Base
         then
            SP := Word (RAM, Current.Base + 2);
            DAI := Word (RAM, Current.Base + 4);
            IP := Word (RAM, Current.Base + 6);
         end if;
         Fault_Handling.After_Instruction
           (RAM, Current, Proc, GDP_Operators.No_Operator,
            DAI, IP, IP, SP, SP,
            State, Result, Fault, Processor);
      end Route_Fault;
   begin
      if State.External_RMW_Busy
        and then (State.Suspended
                  or else State.Pending_IPC /= Process_Operators.No_Signal)
      then
         State.Clock := State.Clock + 1;
         Result := Processor_Idle;
         return;
      end if;
      Result := Executed;
      if State.Pending_IPC /= Process_Operators.No_Signal then
         Process_Operators.Accept_IPC
           (RAM,
            Processor,
            State.Pending_IPC,
            State.Service_Time,
            Action,
            Result,
            Fault);
         if Fault.Has_Code then
            Route_Fault;
         end if;
         if Result /= Executed then
            return;
         end if;
         State.Pending_IPC := Process_Operators.No_Signal;
         Post_Signal (Interconnect, State);
         case Action is
            when Process_Operators.Refresh_Context =>
               declare
                  Carrier : constant Segment :=
                    Resolve_System (RAM, Slot_AD (RAM, Processor, 0), 8);
                  Proc    : constant Segment :=
                    Resolve_System (RAM, Slot_AD (RAM, Carrier, 7), 5);
               begin
                  New_AD := Slot_AD (RAM, Proc, 3);
                  if New_AD mod 2 = 0 then
                     Result := Object_Fault;
                     return;
                  end if;
                  State.Suspended := False;
               end;

            when Process_Operators.Enter_Dispatch
               | Process_Operators.Halt_Processor  =>
               State.Suspended := True;
               State.Service_Time := 0;

            when Process_Operators.Keep_Running    =>
               null;
         end case;
      end if;
      if State.Suspended then
         State.Clock := State.Clock + 1;
         if Processor.Length >= 4
           and then (RAM (Processor.Base + 2) and 16#40#) /= 0
         then
            Result := Processor_Idle;
            return;
         end if;
         Process_Operators.Dispatch
           (RAM, Processor, State.Clock, New_AD, State.Signal, Result, Fault);
         if Fault.Has_Code and then Fault.Code = 16#0601# then
            Route_Fault;
            if Result = Executed then
               Post_Signal (Interconnect, State);
               Process_Operators.Dispatch
                 (RAM, Processor, State.Clock, New_AD, State.Signal, Result,
                  Fault);
               if Fault.Has_Code then
                  Result := Object_Fault;
                  return;
               end if;
            end if;
         end if;
         if Result /= Executed then
            return;
         end if;
         Post_Signal (Interconnect, State);
         if New_AD = 0 then
            Result := Processor_Idle;
            return;
         end if;
      elsif New_AD = 0 then
         return;
      end if;
      Ctx := Resolve_Context (RAM, New_AD);
      if Ctx.Length = 0 then
         Result := Object_Fault;
         return;
      end if;
      Domain := Access_View (RAM, Slot_AD (RAM, Ctx, 3), 2);
      Code_AD := Slot_AD (RAM, Domain, Word (RAM, Ctx.Base + 4) / 4);
      if Resolve_System (RAM, Code_AD, 3).Length not in 9 .. Max_Code_Bytes
      then
         Result := Object_Fault;
         return;
      end if;
      if State.Stack_Context /= Ctx.Base then
         State.Stack_Context := Ctx.Base;
         State.Stack_Base := 16;
      end if;
      State.Program_AD := Code_AD;
      State.Context_AD := New_AD;
      State.IP := Word (RAM, Ctx.Base + 6);
      State.Suspended := False;
   end Resume;

   procedure Start_Processor
     (RAM, Interconnect                             : in out Byte_Array;
      Processor_ID                                  : Positive;
      Entry_AD, Context_AD                          : Unsigned_32;
      IP                                            : Bit_Address;
      Override_Entry, Override_Context, Override_IP : Boolean;
      State                                         : in out Machine;
      Result                                        : out Step_Result)
   is
      use GDP_Objects;
      Processor : constant Segment :=
        Resolve_System
          (RAM, 16#0010_0001# + 16 * Unsigned_32 (Processor_ID), 6);
      PCO       : constant Segment :=
        Resolve_System (RAM, Slot_AD (RAM, Processor, 1), 16);
      Working   : Machine;
   begin
      Result := Object_Fault;
      if Processor.Length < 64
        or else Processor.AP_Length < 80
        or else Word (RAM, Processor.Base + 2) / 256 /= Processor_ID
        or else PCO.Length < 10
        or else Word (RAM, PCO.Base) mod 4 /= 0
        or else Word (RAM, PCO.Base + 2) /= 1
        or else Word (RAM, PCO.Base + 4) /= 1
        or else Word (RAM, PCO.Base + 6) /= 1
        or else Word (RAM, PCO.Base + 8) /= Processor_ID
      then
         return;
      end if;
      if Override_Entry
        and then Resolve_System (RAM, Entry_AD, 3).Length
                 not in 9 .. Max_Code_Bytes
      then
         return;
      end if;
      if Override_Context and then Resolve_Context (RAM, Context_AD).Length = 0
      then
         return;
      end if;

      Reset (Working, 0);
      Interconnect (0) := Byte (Processor_ID);
      Working.Signal := Processor_ID;
      Post_Signal (Interconnect, Working);
      Resume (RAM, Interconnect, Processor, Working, Result);
      if Result /= Executed then
         return;
      end if;
      if Override_Entry then
         Working.Program_AD := Entry_AD;
      end if;
      if Override_Context then
         Working.Context_AD := Context_AD;
      end if;
      if Override_IP then
         Working.IP := IP;
      end if;
      Working.Stack_Base := 0;
      State := Working;
   end Start_Processor;
end GDP.Context_Execution;
