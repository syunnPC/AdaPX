--  SPDX-License-Identifier: Apache-2.0

with GDP.Process_Operators;
with GDP_RAM;    use GDP_RAM;
with Interfaces; use Interfaces;

package body GDP.Fault_Handling
  with SPARK_Mode
is
   use GDP_Objects;
   use GDP_Operators;

   Handler_Entry   : constant Bit_Address := 64;
   Trap_DAI        : constant := 0;
   Trace_DAI       : constant := 4;
   Trace_Right     : constant Unsigned_32 := 2**2;
   Trace_Enable    : constant Unsigned_16 := 2**6;
   Context_Faulted : constant Unsigned_16 := 2**2;

   function Contains
     (RAM : Byte_Array; Obj : Segment; Count : Natural) return Boolean
   is (RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then Obj.Length >= Count
       and then Obj.Base <= RAM'Length
       and then Count <= RAM'Length - Obj.Base);

   function Code_AD
     (RAM : Byte_Array; Ctx : Segment; DAI : Natural) return Unsigned_32
   with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;

   function Code_AD
     (RAM : Byte_Array; Ctx : Segment; DAI : Natural) return Unsigned_32
   is (Slot_AD (RAM, Access_View (RAM, Slot_AD (RAM, Ctx, 3), 2), DAI / 4));

   function Handler
     (RAM : Byte_Array; Ctx : Segment; DAI : Natural) return Unsigned_32
   with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;

   function Handler
     (RAM : Byte_Array; Ctx : Segment; DAI : Natural) return Unsigned_32
   is
      AD      : constant Unsigned_32 := Code_AD (RAM, Ctx, DAI);
      Program : constant Segment := Resolve_System (RAM, AD, 3);
   begin
      return (if Program.Length in 9 .. Max_Code_Bytes then AD else 0);
   end Handler;

   function Trace_Mode (RAM : Byte_Array; Proc : Segment) return Natural
   is (if Contains (RAM, Proc, 22)
       then (Word (RAM, Proc.Base + 20) / 16) mod 4
       else 0);

   function Open_For_Trace
     (RAM : Byte_Array; Ctx : Segment; State : Machine) return Boolean
   is (not State.Trace_Handler
       and then Contains (RAM, Ctx, 8)
       and then ((if State.Program_AD = 0
                  then Code_AD (RAM, Ctx, Word (RAM, Ctx.Base + 4))
                  else State.Program_AD)
                 and Trace_Right)
                /= 0);

   procedure Set_Trace_Enable
     (RAM : in out Byte_Array; Proc : Segment; Enable : Boolean);

   procedure Set_Trace_Enable
     (RAM : in out Byte_Array; Proc : Segment; Enable : Boolean)
   is
      Status : Unsigned_16;
   begin
      if Contains (RAM, Proc, 22) then
         Status := Unsigned_16 (Word (RAM, Proc.Base + 20));
         Status :=
           (Status and not Trace_Enable)
           or (if Enable then Trace_Enable else 0);
         Set_Word (RAM, Proc.Base + 20, Natural (Status));
      end if;
   end Set_Trace_Enable;

   procedure Transfer
     (RAM   : in out Byte_Array;
      Ctx   : Segment;
      DAI   : Natural;
      AD    : Unsigned_32;
      State : in out Machine)
   with
     Pre  => Contains (RAM, Ctx, 8) and then DAI <= 65_535,
     Post =>
       Stack_Depth (State) = Stack_Depth (State'Old)
       and then Stack_Limit (State) = Stack_Limit (State'Old);

   procedure Transfer
     (RAM   : in out Byte_Array;
      Ctx   : Segment;
      DAI   : Natural;
      AD    : Unsigned_32;
      State : in out Machine) is
   begin
      Set_Word (RAM, Ctx.Base + 4, DAI);
      Set_Word (RAM, Ctx.Base + 6, Handler_Entry);
      State.Program_AD := AD;
      State.IP := Handler_Entry;
   end Transfer;

   procedure Enter_Trace
     (RAM            : in out Byte_Array;
      Ctx, Proc      : Segment;
      DAI, IP, Event : Natural;
      State          : in out Machine;
      Transferred    : out Boolean)
   with
     Pre  =>
       RAM'First = 0
       and then RAM'Length <= Max_RAM
       and then DAI <= 65_535
       and then IP <= 65_535
       and then Event in 1 .. 5,
     Post =>
       Stack_Depth (State) = Stack_Depth (State'Old)
       and then Stack_Limit (State) = Stack_Limit (State'Old);

   procedure Enter_Trace
     (RAM            : in out Byte_Array;
      Ctx, Proc      : Segment;
      DAI, IP, Event : Natural;
      State          : in out Machine;
      Transferred    : out Boolean)
   is
      AD : constant Unsigned_32 := Handler (RAM, Ctx, Trace_DAI);
   begin
      Transferred := Contains (RAM, Ctx, 14) and then AD /= 0;
      if Transferred then
         if Event /= 4 then
            Set_Word (RAM, Ctx.Base + 8, DAI);
            Set_Word (RAM, Ctx.Base + 10, IP);
         end if;
         Set_Word (RAM, Ctx.Base + 12, Event);
         Transfer (RAM, Ctx, Trace_DAI, AD, State);
         State.Trace_Handler := True;
         Set_Trace_Enable (RAM, Proc, False);
      end if;
   end Enter_Trace;

   procedure Before_Instruction
     (RAM         : in out Byte_Array;
      Ctx, Proc   : Segment;
      Name        : Operator_Id;
      State       : in out Machine;
      Transferred : out Boolean)
   is
      Mode  : constant Natural := Trace_Mode (RAM, Proc);
      Event : constant Natural :=
        (if Name = Return_Op and then Mode >= 2
         then 2
         elsif Name = Return_And_Fault and then Mode >= 2
         then 3
         elsif Mode = 3
         then 1
         else 0);
   begin
      Transferred := False;
      if State.Skip_Pre_Trace then
         State.Skip_Pre_Trace := False;
      elsif Event /= 0
        and then State.IP < Bit_Address'Last
        and then Open_For_Trace (RAM, Ctx, State)
      then
         Enter_Trace
           (RAM,
            Ctx,
            Proc,
            Word (RAM, Ctx.Base + 4),
            State.IP,
            Event,
            State,
            Transferred);
      end if;
   end Before_Instruction;

   Operator_Numbers : constant array (Operator_Id) of Natural :=
     [Move_Character                                       => 1,
      Zero_Character                                       => 2,
      One_Character                                        => 3,
      Save_Character                                       => 4,
      And_Character                                        => 5,
      Inclusive_Or_Character                               => 6,
      Exclusive_Or_Character                               => 7,
      Equivalence_Character                                => 8,
      Not_Character                                        => 9,
      Add_Character                                        => 10,
      Subtract_Character                                   => 11,
      Increment_Character                                  => 12,
      Decrement_Character                                  => 13,
      Equal_Character                                      => 14,
      Not_Equal_Character                                  => 15,
      Equal_Zero_Character                                 => 16,
      Not_Equal_Zero_Character                             => 17,
      Less_Than_Character                                  => 18,
      Less_Than_Or_Equal_Character                         => 19,
      Convert_Character_To_Short_Ordinal                   => 20,
      Convert_Character_To_Integer                         => 21,
      Move_Short_Ordinal                                   => 22,
      Zero_Short_Ordinal                                   => 23,
      One_Short_Ordinal                                    => 24,
      Save_Short_Ordinal                                   => 25,
      And_Short_Ordinal                                    => 26,
      Inclusive_Or_Short_Ordinal                           => 27,
      Exclusive_Or_Short_Ordinal                           => 28,
      Equivalence_Short_Ordinal                            => 29,
      Not_Short_Ordinal                                    => 30,
      Extract_Short_Ordinal                                => 31,
      Insert_Short_Ordinal                                 => 32,
      Significant_Bit_Short_Ordinal                        => 33,
      Add_Short_Ordinal                                    => 34,
      Subtract_Short_Ordinal                               => 35,
      Increment_Short_Ordinal                              => 36,
      Decrement_Short_Ordinal                              => 37,
      Multiply_Short_Ordinal                               => 38,
      Divide_Short_Ordinal                                 => 39,
      Remainder_Short_Ordinal                              => 40,
      Equal_Short_Ordinal                                  => 41,
      Not_Equal_Short_Ordinal                              => 42,
      Equal_Zero_Short_Ordinal                             => 43,
      Not_Equal_Zero_Short_Ordinal                         => 44,
      Less_Than_Short_Ordinal                              => 45,
      Less_Than_Or_Equal_Short_Ordinal                     => 46,
      Convert_Short_Ordinal_To_Integer                     => 47,
      Add_Short_Integer                                    => 48,
      Subtract_Short_Integer                               => 49,
      Increment_Short_Integer                              => 50,
      Decrement_Short_Integer                              => 51,
      Negate_Short_Integer                                 => 52,
      Multiply_Short_Integer                               => 53,
      Divide_Short_Integer                                 => 54,
      Remainder_Short_Integer                              => 55,
      Less_Than_Short_Integer                              => 56,
      Less_Than_Or_Equal_Short_Integer                     => 57,
      Positive_Short_Integer                               => 58,
      Negative_Short_Integer                               => 59,
      Move_In_Range_Short_Integer                          => 60,
      Convert_Short_Integer_To_Integer                     => 61,
      Move_Ordinal                                         => 62,
      Zero_Ordinal                                         => 63,
      One_Ordinal                                          => 64,
      Save_Ordinal                                         => 65,
      And_Ordinal                                          => 66,
      Inclusive_Or_Ordinal                                 => 67,
      Exclusive_Or_Ordinal                                 => 68,
      Equivalence_Ordinal                                  => 69,
      Not_Ordinal                                          => 70,
      Extract_Ordinal                                      => 71,
      Insert_Ordinal                                       => 72,
      Significant_Bit_Ordinal                              => 73,
      Add_Ordinal                                          => 74,
      Subtract_Ordinal                                     => 75,
      Increment_Ordinal                                    => 76,
      Decrement_Ordinal                                    => 77,
      Multiply_Ordinal                                     => 78,
      Divide_Ordinal                                       => 79,
      Remainder_Ordinal                                    => 80,
      Index_Ordinal                                        => 81,
      Equal_Ordinal                                        => 82,
      Not_Equal_Ordinal                                    => 83,
      Equal_Zero_Ordinal                                   => 84,
      Not_Equal_Zero_Ordinal                               => 85,
      Less_Than_Ordinal                                    => 86,
      Less_Than_Or_Equal_Ordinal                           => 87,
      Convert_Ordinal_To_Integer                           => 88,
      Convert_Ordinal_To_Temporary_Real                    => 89,
      Add_Integer                                          => 90,
      Subtract_Integer                                     => 91,
      Increment_Integer                                    => 92,
      Decrement_Integer                                    => 93,
      Negate_Integer                                       => 94,
      Multiply_Integer                                     => 95,
      Divide_Integer                                       => 96,
      Remainder_Integer                                    => 97,
      Less_Than_Integer                                    => 98,
      Less_Than_Or_Equal_Integer                           => 99,
      Positive_Integer                                     => 100,
      Negative_Integer                                     => 101,
      Move_In_Range_Integer                                => 102,
      Convert_Integer_To_Character                         => 103,
      Convert_Integer_To_Short_Ordinal                     => 104,
      Convert_Integer_To_Short_Integer                     => 105,
      Convert_Integer_To_Temporary_Real                    => 106,
      Add_Short_Real                                       => 107,
      Add_Temporary_Real_To_Short_Real                     => 108,
      Add_Short_Real_To_Temporary_Real                     => 109,
      Subtract_Short_Real                                  => 110,
      Subtract_Temporary_Real_From_Short_Real              => 111,
      Subtract_Short_Real_From_Temporary_Real              => 112,
      Multiply_Short_Real                                  => 113,
      Multiply_Temporary_Real_By_Short_Real                => 114,
      Multiply_Short_Real_By_Temporary_Real                => 115,
      Divide_Short_Real                                    => 116,
      Divide_Temporary_Real_Into_Short_Real                => 117,
      Divide_Short_Real_Into_Temporary_Real                => 118,
      Negate_Short_Real                                    => 119,
      Absolute_Value_Short_Real                            => 120,
      Equal_Short_Real                                     => 121,
      Equal_Zero_Short_Real                                => 122,
      Less_Than_Short_Real                                 => 123,
      Less_Than_Or_Equal_Short_Real                        => 124,
      Positive_Short_Real                                  => 125,
      Negative_Short_Real                                  => 126,
      Convert_Short_Real_To_Temporary_Real                 => 127,
      Move_Real                                            => 128,
      Zero_Real                                            => 129,
      Save_Real                                            => 130,
      Add_Real                                             => 131,
      Add_Temporary_Real_To_Real                           => 132,
      Add_Real_To_Temporary_Real                           => 133,
      Subtract_Real                                        => 134,
      Subtract_Temporary_Real_From_Real                    => 135,
      Subtract_Real_From_Temporary_Real                    => 136,
      Multiply_Real                                        => 137,
      Multiply_Temporary_Real_By_Real                      => 138,
      Multiply_Real_By_Temporary_Real                      => 139,
      Divide_Real                                          => 140,
      Divide_Temporary_Real_Into_Real                      => 141,
      Divide_Real_Into_Temporary_Real                      => 142,
      Negate_Real                                          => 143,
      Absolute_Value_Real                                  => 144,
      Equal_Real                                           => 145,
      Equal_Zero_Real                                      => 146,
      Less_Than_Real                                       => 147,
      Less_Than_Or_Equal_Real                              => 148,
      Positive_Real                                        => 149,
      Negative_Real                                        => 150,
      Convert_Real_To_Temporary_Real                       => 151,
      Move_Temporary_Real                                  => 152,
      Zero_Temporary_Real                                  => 153,
      Save_Temporary_Real                                  => 154,
      Add_Temporary_Real                                   => 155,
      Subtract_Temporary_Real                              => 156,
      Multiply_Temporary_Real                              => 157,
      Divide_Temporary_Real                                => 158,
      Remainder_Temporary_Real                             => 159,
      Negate_Temporary_Real                                => 160,
      Square_Root_Temporary_Real                           => 161,
      Absolute_Value_Temporary_Real                        => 162,
      Equal_Temporary_Real                                 => 163,
      Equal_Zero_Temporary_Real                            => 164,
      Less_Than_Temporary_Real                             => 165,
      Less_Than_Or_Equal_Temporary_Real                    => 166,
      Positive_Temporary_Real                              => 167,
      Negative_Temporary_Real                              => 168,
      Convert_Temporary_Real_To_Ordinal                    => 169,
      Convert_Temporary_Real_To_Integer                    => 170,
      Convert_Temporary_Real_To_Short_Real                 => 171,
      Convert_Temporary_Real_To_Real                       => 172,
      Branch_Indirect                                      => 173,
      Branch_Intersegment                                  => 174,
      Branch_Intersegment_Without_Trace                    => 175,
      Branch_Intersegment_And_Link                         => 176,
      GDP_Operators.Breakpoint                             => 177,
      Copy_Access_Descriptor                               => 178,
      Null_Access_Descriptor                               => 179,
      Amplify_Rights                                       => 180,
      Restrict_Rights                                      => 181,
      Retrieve_Type_Definition                             => 182,
      Create_Refinement                                    => 183,
      Create_Typed_Refinement                              => 184,
      Create_Object                                        => 185,
      Create_Typed_Object                                  => 186,
      Inspect_Access_Descriptor                            => 187,
      Inspect_Object                                       => 188,
      Equal_Access                                         => 189,
      Move_To_Embedded_Data_Value                          => 190,
      Lock_Object                                          => 191,
      Unlock_Object                                        => 192,
      Indivisibly_Add_Short_Ordinal                        => 193,
      Indivisibly_Add_Ordinal                              => 194,
      Indivisibly_Insert_Short_Ordinal                     => 195,
      Indivisibly_Insert_Ordinal                           => 196,
      Enter_Environment_1                                  => 197,
      Enter_Environment_2                                  => 198,
      Enter_Environment_3                                  => 199,
      Copy_Process_Globals                                 => 200,
      Set_Context_Mode                                     => 201,
      Adjust_Stack_Pointer                                 => 202,
      Call                                                 => 203,
      Call_Through_Domain                                  => 204,
      Return_Op                                            => 205,
      Return_And_Fault                                     => 206,
      Send                                                 => 207,
      Receive                                              => 208,
      Conditional_Send                                     => 209,
      Conditional_Receive                                  => 210,
      Surrogate_Send                                       => 211,
      Surrogate_Receive                                    => 212,
      Delay_Process                                        => 213,
      Send_Process                                         => 214,
      Set_Process_Mode                                     => 215,
      Read_Process_Clock                                   => 216,
      Send_To_Processor                                    => 217,
      Read_Processor_Status                                => 218,
      Move_To_Interconnect                                 => 219,
      Move_From_Interconnect                               => 220,
      Block_Move                                           => 222,
      No_Operator | Branch_Op | Branch_True | Branch_False => 0];

   subtype Fault_Code is Natural range 0 .. 65_536;
   No_Fault : constant Fault_Code := Fault_Code'Last;

   function Encode (Result : Step_Result) return Fault_Code
   is (case Result is
         when Division_By_Zero | Floating_Point_Domain_Error => 0,
         when Ordinal_Overflow
            | Integer_Overflow
            | Character_Overflow
            | Floating_Point_Overflow                        => 1,
         when Integer_Underflow | Floating_Point_Underflow   => 2,
         when Floating_Point_Inexact                         => 3,
         when Instruction_Pointer_Overflow                   => 16#0020#,
         when Stack_Underflow                                => 16#3880#,
         when Stack_Overflow                                 => 16#7880#,
         when Truncated_Instruction | Branch_Out_Of_Range    => 16#0400#,
         when others                                         => No_Fault);

   procedure Enter_Fault
     (RAM                  : in out Byte_Array;
      Ctx, Proc            : Segment;
      Name                 : Operator_Id;
      Code, Pre_DAI        : Natural;
      Pre_IP, Following_IP : Bit_Address;
      Pre_SP, Post_SP      : Natural;
      Information          : Fault_Information;
      State                : in out Machine;
      Transferred          : out Boolean;
      Processor            : Segment)
   with
     Pre =>
       RAM'First = 0 and then RAM'Length <= Max_RAM and then Code <= 65_535;

   procedure Enter_Fault
     (RAM                  : in out Byte_Array;
      Ctx, Proc            : Segment;
      Name                 : Operator_Id;
      Code, Pre_DAI        : Natural;
      Pre_IP, Following_IP : Bit_Address;
      Pre_SP, Post_SP      : Natural;
      Information          : Fault_Information;
      State                : in out Machine;
      Transferred          : out Boolean;
      Processor            : Segment)
   is
      AD                     : constant Unsigned_32 :=
        Handler (RAM, Ctx, Trap_DAI);
      Record_Base            : Natural;
      Status                 : Unsigned_16;
      Traced                 : Boolean;
      Delivery               : Step_Result;
      Process_Vector         : Boolean;
      General_Fault          : constant Boolean := (Code / 32) mod 16 = 0;
      Level                  : constant Natural := (Code / 512) mod 4;
      Processor_Vector       : constant Boolean := General_Fault and Level = 3;
   begin
      Transferred := False;
      if not Processor_Vector
        and then (not Contains (RAM, Ctx, 8)
                  or else not Contains (RAM, Proc, 22))
      then
         return;
      end if;
      Status := (if Contains (RAM, Proc, 22)
                 then Unsigned_16 (Word (RAM, Proc.Base + 20)) else 0);
      Process_Vector :=
        (not General_Fault or else Level /= 0) and then (Status and 8) /= 0;
      if Processor_Vector then
         if not Contains (RAM, Processor, 64) then
            return;
         end if;
         Process_Operators.Deliver_Processor_Fault
           (RAM, Processor, Information.Fault_Carrier, Information.Fault_Port,
            State.Clock, State.Service_Time, State.Signal, Delivery);
         if Delivery /= Executed then
            return;
         end if;
         Record_Base := Processor.Base + 16;
      elsif Process_Vector then
         if not Contains (RAM, Processor, 4) then
            return;
         end if;
         Process_Operators.Deliver_Process_Fault
           (RAM,
            Processor,
            State.Clock,
            State.Service_Time,
            Record_Base,
            State.Signal,
            Delivery);
         if Delivery /= Executed then
            return;
         end if;
      else
         if AD = 0
           or else not Contains (RAM, Proc, 96)
           or else Proc.AP_Length not in 48 .. Proc.Base
         then
            return;
         end if;
         Record_Base := Proc.Base + 48;
      end if;
      Transferred := True;
      if Information.Allocation and then Contains (RAM, Proc, 14) then
         Set_Dword (RAM, Proc.Base + 8, Information.Allocation_SRO);
         Set_Word (RAM, Proc.Base + 12, Information.Allocation_Destination);
      end if;
      Set_Word (RAM, Record_Base, Pre_DAI mod 65_536);
      Set_Word (RAM, Record_Base + 2, Following_IP mod 65_536);
      Set_Word (RAM, Record_Base + 4, Pre_IP mod 65_536);
      Set_Word (RAM, Record_Base + 6, Post_SP mod 65_536);
      Set_Word (RAM, Record_Base + 8, Pre_SP mod 65_536);
      Set_Word
        (RAM,
         Record_Base + 10,
         (if Information.Memory_Destination then 1 else 0)
         + (if Code = 3 or else Information.Inexact then 2 else 0));
      Set_Word (RAM, Record_Base + 12, Natural (Status));
      Set_Word (RAM, Record_Base + 14, Information.Processor_Status);
      Set_Word (RAM, Record_Base + 16, Operator_Numbers (Name));
      Set_Word (RAM, Record_Base + 18, Code);
      Set_Word (RAM, Record_Base + 20, Information.Access_Selector);
      Set_Word (RAM, Record_Base + 22, Information.Displacement);
      RAM (Record_Base + 28 .. Record_Base + 37) := Information.Second;
      RAM (Record_Base + 38 .. Record_Base + 47) := Information.First;
      if Processor_Vector or else Process_Vector then
         if Contains (RAM, Ctx, 8) then
            Set_Word (RAM, Ctx.Base + 2, Post_SP mod 65_536);
            Set_Word (RAM, Ctx.Base + 6, Pre_IP mod 65_536);
         end if;
         State.Suspended := True;
         State.Service_Time := 0;
         return;
      end if;
      Set_Dword
        (RAM,
         Proc.Base - 48,
         (if State.Context_AD /= 0
          then State.Context_AD
          else Slot_AD (RAM, Proc, 3)));
      Set_Word (RAM, Proc.Base + 20, Natural (Status or Context_Faulted));

      if Pre_SP >= Post_SP and then (Pre_SP - Post_SP) / 2 <= State.Depth then
         State.Depth := State.Depth - (Pre_SP - Post_SP) / 2;
      end if;
      Set_Word (RAM, Ctx.Base + 2, Post_SP mod 65_536);
      Transfer (RAM, Ctx, Trap_DAI, AD, State);
      State.Trace_Handler := False;
      State.Skip_Pre_Trace := False;
      Set_Trace_Enable (RAM, Proc, (AD and Trace_Right) /= 0);
      if Trace_Mode (RAM, Proc) /= 0 and then (AD and Trace_Right) /= 0 then
         Enter_Trace (RAM, Ctx, Proc, 0, 0, 4, State, Traced);
         if not Traced then
            State.Skip_Pre_Trace := True;
         end if;
      end if;
   end Enter_Fault;

   procedure After_Instruction
     (RAM                  : in out Byte_Array;
      Ctx, Proc            : Segment;
      Name                 : Operator_Id;
      Pre_DAI              : Natural;
      Pre_IP, Following_IP : Bit_Address;
      Pre_SP, Post_SP      : Natural;
      State                : in out Machine;
      Result               : in out Step_Result;
      Information          : Fault_Information := (others => <>);
      Processor            : Segment := (others => 0))
   is
      Code        : constant Fault_Code :=
        (if Result = Object_Fault and then Information.Has_Code
         then Information.Code
         else Encode (Result));
      Transferred : Boolean;
      Current     : Segment := Ctx;
   begin
      if Result = GDP.Breakpoint then
         Enter_Trace
           (RAM,
            Ctx,
            Proc,
            Pre_DAI mod 65_536,
            Following_IP mod 65_536,
            5,
            State,
            Transferred);
         if Transferred then
            Result := Executed;
         end if;
      elsif Code /= No_Fault then
         Enter_Fault
           (RAM,
            Ctx,
            Proc,
            Name,
            Code,
            Pre_DAI,
            Pre_IP,
            Following_IP,
            Pre_SP,
            Post_SP,
            Information,
            State,
            Transferred,
            Processor);
         if Transferred then
            Result := Executed;
         end if;
      elsif Result = Executed
        and then Name
                 in Branch_Intersegment
                  | Branch_Intersegment_Without_Trace
                  | Branch_Intersegment_And_Link
                  | Call
                  | Call_Through_Domain
                  | Return_Op
                  | Return_And_Fault
      then
         if State.Context_Switch then
            Current := Resolve_Context (RAM, State.Context_AD);
         end if;
         if Name = Return_And_Fault then
            if not Contains (RAM, Current, 8) then
               Result := Object_Fault;
               return;
            end if;
            declare
               Caller_IP : constant Bit_Address :=
                 Word (RAM, Current.Base + 6);
               Caller_SP : constant Natural := Word (RAM, Current.Base + 2);
            begin
               Enter_Fault
                 (RAM,
                  Current,
                  Proc,
                  Name,
                  4,
                  Word (RAM, Current.Base + 4),
                  Caller_IP,
                  Caller_IP,
                  Caller_SP,
                  Caller_SP,
                  Information,
                  State,
                  Transferred,
                  Processor);
               if not Transferred then
                  Result := Object_Fault;
               end if;
               return;
            end;
         end if;
         State.Trace_Handler := False;
         Set_Trace_Enable (RAM, Proc, (State.Program_AD and Trace_Right) /= 0);
         if Name = Branch_Intersegment_Without_Trace then
            State.Skip_Pre_Trace := True;
         elsif Trace_Mode (RAM, Proc) = 2
           and then State.IP < Bit_Address'Last
           and then Open_For_Trace (RAM, Current, State)
         then
            declare
               Unused_Transferred : Boolean;
            begin
               Enter_Trace
                 (RAM,
                  Current,
                  Proc,
                  Word (RAM, Current.Base + 4),
                  State.IP,
                  1,
                  State,
                  Unused_Transferred);
            end;
         end if;
      end if;
   end After_Instruction;
end GDP.Fault_Handling;
