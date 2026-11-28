--  SPDX-License-Identifier: Apache-2.0

with GDP.Context_Execution;
with GDP.Process_Operators;
with GDP_Disassembly;
with GDP_Operators;
with GDP_Objects;
with Ada.Unchecked_Deallocation;
with GDP;
with System.Address_To_Access_Conversions;

package body AdaPX_API is
   use type System.Address;
   use type Word;
   use type GDP.Step_Result;

   subtype Interconnect_Space is GDP.Byte_Array (0 .. GDP_Objects.Max_RAM - 1);
   type Bus_Access is access Interconnect_Space;
   procedure Free_Bus is new
     Ada.Unchecked_Deallocation (Interconnect_Space, Bus_Access);

   type CPU_Handle is record
      Core : GDP.Machine;
      Bus  : Bus_Access;
   end record;

   package Handles is new System.Address_To_Access_Conversions (CPU_Handle);
   use type Handles.Object_Pointer;
   procedure Free is new
     Ada.Unchecked_Deallocation (CPU_Handle, Handles.Object_Pointer);

   function Create (Initial_IP : Word) return System.Address is
      CPU : Handles.Object_Pointer;
   begin
      if Initial_IP > Word (GDP.Bit_Address'Last) then
         return System.Null_Address;
      end if;

      CPU := new CPU_Handle;
      GDP.Reset (CPU.all.Core, GDP.Bit_Address (Initial_IP));
      return Handles.To_Address (CPU);
   exception
      when Storage_Error =>
         return System.Null_Address;
   end Create;

   function Active_Program (State : System.Address) return Word is
      CPU : constant Handles.Object_Pointer := Handles.To_Pointer (State);
   begin
      return (if CPU = null then 0 else GDP.Active_Program (CPU.all.Core));
   end Active_Program;

   procedure Destroy (State : System.Address) is
      CPU : Handles.Object_Pointer := Handles.To_Pointer (State);
   begin
      if CPU /= null then
         Free_Bus (CPU.all.Bus);
         Free (CPU);
      end if;
   end Destroy;

   function Status_Code
     (Result : GDP.Step_Result; Detail : access Word) return Word;

   function Status_Code
     (Result : GDP.Step_Result; Detail : access Word) return Word is
   begin
      case Result is
         when GDP.Executed                     =>
            return 0;

         when GDP.Truncated_Instruction        =>
            return 1;

         when GDP.Unsupported_Instruction      =>
            return 2;

         when GDP.Breakpoint                   =>
            return 5;

         when GDP.Branch_Out_Of_Range          =>
            Detail.all := 1;

         when GDP.Stack_Underflow              =>
            Detail.all := 2;

         when GDP.Stack_Overflow               =>
            Detail.all := 3;

         when GDP.Ordinal_Overflow             =>
            Detail.all := 4;

         when GDP.Floating_Point_Domain_Error  =>
            Detail.all := 9;

         when GDP.Object_Fault                 =>
            Detail.all := 10;

         when GDP.Integer_Underflow            =>
            Detail.all := 11;

         when GDP.Floating_Point_Overflow      =>
            Detail.all := 12;

         when GDP.Floating_Point_Underflow     =>
            Detail.all := 13;

         when GDP.Floating_Point_Inexact       =>
            Detail.all := 14;

         when GDP.Processor_Idle               =>
            return 7;

         when GDP.Integer_Overflow             =>
            Detail.all := 6;

         when GDP.Division_By_Zero             =>
            Detail.all := 7;

         when GDP.Character_Overflow           =>
            Detail.all := 8;

         when GDP.Instruction_Pointer_Overflow =>
            Detail.all := 5;
      end case;
      return 4;
   end Status_Code;

   function Step
     (State  : System.Address;
      Data   : System.Address;
      Length : Word;
      IP     : access Word;
      Detail : access Word) return Word
   is
      CPU    : constant Handles.Object_Pointer := Handles.To_Pointer (State);
      Result : GDP.Step_Result;
   begin
      if State = System.Null_Address
        or else IP = null
        or else Detail = null
        or else Length > GDP.Max_Code_Bytes
        or else (Length > 0 and then Data = System.Null_Address)
      then
         return 3;
      end if;

      IP.all := Word (GDP.Position (CPU.all.Core));
      Detail.all := 0;

      if Length = 0 then
         return 1;
      end if;

      declare
         Code : GDP.Byte_Array (0 .. Natural (Length) - 1)
         with Import, Address => Data;
      begin
         GDP.Step (Code, CPU.all.Core, Result);
      end;

      IP.all := Word (GDP.Position (CPU.all.Core));
      return Status_Code (Result, Detail);
   exception
      when others =>
         --  Contain unexpected Ada exceptions at the foreign call boundary.
         return 6;
   end Step;

   function Machine_Step
     (State, RAM                                 : System.Address;
      Length, Processor_ID, Entry_AD, Context_AD : Word;
      IP, Detail                                 : access Word) return Word
   is
      CPU                     : constant Handles.Object_Pointer :=
        Handles.To_Pointer (State);
      Code_Base, Code_Length  : Natural;
      Context_Data, Processor : GDP_Objects.Segment;
      Code_AD, Ctx_AD         : Word;
      Found                   : Boolean;
      Result                  : GDP.Step_Result;
   begin
      if State = System.Null_Address
        or else RAM = System.Null_Address
        or else Length not in 1 .. GDP_Objects.Max_RAM
        or else Processor_ID > 255
        or else IP = null
        or else Detail = null
      then
         return 3;
      end if;

      Detail.all := 0;
      IP.all := Word (GDP.Position (CPU.all.Core));
      declare
         Memory : GDP.Byte_Array (0 .. Natural (Length) - 1)
         with Import, Address => RAM;
      begin
         Processor :=
           GDP_Objects.Resolve_System
             (Memory, 16#0010_0001# + 16 * Processor_ID, 6);
         if CPU.all.Bus = null then
            CPU.all.Bus := new Interconnect_Space'(others => 0);
         end if;
         CPU.all.Bus.all (0) := GDP.Byte (Processor_ID);
         GDP.Context_Execution.Resume
           (Memory, CPU.all.Bus.all, Processor, CPU.all.Core, Result);
         if Result /= GDP.Executed then
            return Status_Code (Result, Detail);
         end if;
         Code_AD := GDP.Active_Program (CPU.all.Core);
         Ctx_AD := GDP.Active_Context (CPU.all.Core);
         if Code_AD = 0 then
            Code_AD := Entry_AD;
         end if;
         if Ctx_AD = 0 then
            Ctx_AD := Context_AD;
         end if;
         GDP_Objects.Locate_Program
           (Memory,
            Interfaces.Unsigned_8 (Processor_ID),
            Code_AD,
            Code_Base,
            Code_Length,
            Found);
         Context_Data := GDP_Objects.Resolve_Context (Memory, Ctx_AD);
         if not Found or else Context_Data.Length = 0 then
            return Status_Code (GDP.Object_Fault, Detail);
         end if;
         GDP.Context_Execution.Machine_Step
           (Memory,
            CPU.all.Bus.all,
            Code_Base,
            Code_Length,
            Context_Data,
            CPU.all.Core,
            Result,
            Processor);
      end;
      IP.all := Word (GDP.Position (CPU.all.Core));
      return Status_Code (Result, Detail);
   exception
      when others =>
         return 6;
   end Machine_Step;

   function Start_Processor
     (State, RAM               : System.Address;
      Length, Processor_ID     : Word;
      Entry_AD, Context_AD, IP : access Word;
      Overrides                : Word) return Word
   is
      CPU              : constant Handles.Object_Pointer :=
        Handles.To_Pointer (State);
      Override_Entry   : constant Boolean := (Overrides and 1) /= 0;
      Override_Context : constant Boolean := (Overrides and 2) /= 0;
      Override_IP      : constant Boolean := (Overrides and 4) /= 0;
      Result           : GDP.Step_Result;
      Detail           : aliased Word := 0;
   begin
      if State = System.Null_Address
        or else RAM = System.Null_Address
        or else Length not in 1 .. GDP_Objects.Max_RAM
        or else Processor_ID not in 1 .. 255
        or else Entry_AD = null
        or else Context_AD = null
        or else IP = null
        or else Entry_AD = Context_AD
        or else Entry_AD = IP
        or else Context_AD = IP
        or else Overrides > 7
        or else (Override_IP and then IP.all > Word (GDP.Bit_Address'Last))
      then
         return 3;
      end if;

      declare
         Memory : GDP.Byte_Array (0 .. Natural (Length) - 1)
         with Import, Address => RAM;
      begin
         if CPU.all.Bus = null then
            CPU.all.Bus := new Interconnect_Space'(others => 0);
         end if;
         GDP.Context_Execution.Start_Processor
           (Memory,
            CPU.all.Bus.all,
            Positive (Processor_ID),
            (if Override_Entry then Entry_AD.all else 0),
            (if Override_Context then Context_AD.all else 0),
            (if Override_IP then GDP.Bit_Address (IP.all) else 0),
            Override_Entry,
            Override_Context,
            Override_IP,
            CPU.all.Core,
            Result);
      end;
      if Result = GDP.Executed then
         Entry_AD.all := GDP.Active_Program (CPU.all.Core);
         Context_AD.all := GDP.Active_Context (CPU.all.Core);
         IP.all := Word (GDP.Position (CPU.all.Core));
      end if;
      return Status_Code (Result, Detail'Access);
   exception
      when others =>
         return 6;
   end Start_Processor;

   function Inspect
     (Data       : System.Address;
      Length, IP : Word;
      Next_IP    : access Word;
      Name       : System.Address;
      Capacity   : Word) return Word
   is
      Following : GDP.Bit_Address;
      Op        : GDP_Operators.Operator_Id;
      Status    : GDP_Disassembly.Inspect_Status;
   begin
      if Length > GDP.Max_Code_Bytes
        or else IP > Word (GDP.Bit_Address'Last)
        or else Next_IP = null
        or else Name = System.Null_Address
        or else Capacity = 0
        or else (Length > 0 and then Data = System.Null_Address)
      then
         return 3;
      end if;
      Next_IP.all := IP;
      if Length = 0 then
         return 1;
      end if;
      declare
         Code : GDP.Byte_Array (0 .. Natural (Length) - 1)
         with Import, Address => Data;
      begin
         GDP_Disassembly.Inspect
           (Code, GDP.Bit_Address (IP), Following, Op, Status);
      end;
      case Status is
         when GDP_Disassembly.Truncated_Instruction =>
            return 1;

         when GDP_Disassembly.Reserved_Encoding     =>
            return 2;

         when GDP_Disassembly.Decoded               =>
            null;
      end case;
      declare
         Label : constant String := GDP_Operators.Mnemonic (Op);
      begin
         if Capacity <= Word (Label'Length) then
            return 3;
         end if;
         declare
            Buffer : String (1 .. Label'Length + 1)
            with Import, Address => Name;
         begin
            Buffer := Label & ASCII.NUL;
         end;
      end;
      Next_IP.all := Word (Following);
      return 0;
   exception
      when others =>
         return 6;
   end Inspect;

   function Exchange_IPC
     (State                 : System.Address;
      External_ID, Incoming : Word;
      Outgoing               : access Word) return Word
   is
      CPU : constant Handles.Object_Pointer := Handles.To_Pointer (State);
      Exported : Natural;
      Posted : Boolean;
   begin
      if State = System.Null_Address
        or else External_ID not in 1 .. 255
        or else Incoming > 65_536
        or else Outgoing = null
      then
         return 0;
      end if;
      if CPU.all.Bus = null then
         CPU.all.Bus := new Interconnect_Space'(others => 0);
      end if;
      GDP.Context_Execution.Exchange_External_IPC
        (CPU.all.Bus.all, CPU.all.Core, Positive (External_ID),
         Natural (Incoming), Exported, Posted);
      Outgoing.all := Word (Exported);
      return (if Posted then 1 else 0);
   exception
      when others =>
         return 0;
   end Exchange_IPC;

   procedure Set_External_RMW (State : System.Address; Busy : Word)
   is
      CPU : constant Handles.Object_Pointer := Handles.To_Pointer (State);
   begin
      if CPU /= null then
         GDP.Context_Execution.Set_External_RMW (CPU.all.Core, Busy /= 0);
      end if;
   end Set_External_RMW;

   function Port_Clock (State : System.Address) return Word
   is
      CPU : constant Handles.Object_Pointer := Handles.To_Pointer (State);
   begin
      return (if CPU = null then 0
              else Word (GDP.Context_Execution.Port_Clock (CPU.all.Core)));
   end Port_Clock;

   function Interface_Port
     (RAM                                         : System.Address;
      Length, Processor_Base, Opcode, Port_AD,
      Message_AD, Carrier_AD, Clock, Destination_AD : Word;
      Message, Signal                             : access Word) return Word
   is
      Operation : GDP_Operators.Operator_Id;
      Incomplete : Boolean;
      Destination : Natural;
      Result : GDP.Step_Result;
      Fault : GDP.Instruction_Fault;
   begin
      if RAM = System.Null_Address
        or else Length not in 4 .. GDP_Objects.Max_RAM
        or else Processor_Base > Length - 4
        or else Message = null
        or else Signal = null
      then
         return 16#1000A#;
      end if;

      case Opcode is
         when 16#12# => Operation := GDP_Operators.Send;
         when 16#13# => Operation := GDP_Operators.Conditional_Send;
         when 16#14# => Operation := GDP_Operators.Receive;
         when 16#15# => Operation := GDP_Operators.Conditional_Receive;
         when 16#16# => Operation := GDP_Operators.Surrogate_Send;
         when 16#17# => Operation := GDP_Operators.Surrogate_Receive;
         when 16#100# => Operation := GDP_Operators.Receive;
         when others => return 16#1000C#;
      end case;

      declare
         Memory : GDP.Byte_Array (0 .. Natural (Length) - 1)
         with Import, Address => RAM;
      begin
         GDP.Process_Operators.Execute_IP_Port
           (Memory, (Natural (Processor_Base), 4, 0), Operation,
            Port_AD, Message_AD, Carrier_AD, Destination_AD,
            Interfaces.Unsigned_16'Mod (Clock), Opcode = 16#100#,
            Message.all, Incomplete,
            Destination, Result, Fault);
      end;
      Signal.all := Word (Destination);
      if Result /= GDP.Executed then
         return 16#10000# + (if Fault.Has_Code then Word (Fault.Code) else 10);
      end if;
      return (if Incomplete then 0 else 1);
   exception
      when others =>
         return 16#1000A#;
   end Interface_Port;

   function Locate_Program
     (RAM                            : System.Address;
      Length, Processor_ID, Entry_AD : Word;
      Base, Size                     : access Word) return Word
   is
      Offset, Count : Natural;
      Found         : Boolean;
   begin
      if RAM = System.Null_Address
        or else Length not in 1 .. GDP_Objects.Max_RAM
        or else Processor_ID > 255
        or else Base = null
        or else Size = null
      then
         return 3;
      end if;
      declare
         Memory : GDP.Byte_Array (0 .. Natural (Length) - 1)
         with Import, Address => RAM;
      begin
         GDP_Objects.Locate_Program
           (Memory,
            Interfaces.Unsigned_8 (Processor_ID),
            Entry_AD,
            Offset,
            Count,
            Found);
      end;
      Base.all := Word (Offset);
      Size.all := Word (Count);
      return (if Found then 0 else 4);
   exception
      when others =>
         return 6;
   end Locate_Program;
end AdaPX_API;
