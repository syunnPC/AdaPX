--  SPDX-License-Identifier: Apache-2.0

with Ada.Unchecked_Deallocation;
with GDP_Operators; use GDP_Operators;
with GDP_RAM;       use GDP_RAM;
with Interfaces;    use Interfaces;

package body GDP.Process_Operators
  with SPARK_Mode
is
   use GDP_Objects;

   Port_Kind       : constant := 7;
   Carrier_Kind    : constant := 8;
   Process_Kind    : constant := 5;
   PCO_Kind        : constant := 16;
   Process_Status  : constant := 20;
   Process_Clock   : constant := 22;
   First_Done      : constant Unsigned_32 := 16#8000#;
   Null_Second     : constant Unsigned_32 := 16#4000#;
   Waiting         : constant Unsigned_32 := 16#80#;
   Unbound         : constant Unsigned_32 := 1;
   Process_Faulted : constant Unsigned_32 := 2;
   Received        : constant Unsigned_32 := 4;
   Unblocked       : constant Unsigned_32 := 8;
   Object_Index    : constant Unsigned_32 := 16#FFF0_FFF0#;

   type RAM_Image is access Byte_Array;
   procedure Release is new Ada.Unchecked_Deallocation (Byte_Array, RAM_Image);

   subtype Physical_RAM is Byte_Array
   with
     Dynamic_Predicate =>
       Physical_RAM'First = 0 and then Physical_RAM'Length <= Max_RAM;
   subtype Bounded_Segment is Segment
   with
     Dynamic_Predicate =>
       Bounded_Segment.Base <= Max_RAM
       and then Bounded_Segment.Length <= Max_RAM;
   subtype Port_Entry_Address is Natural range 0 .. Max_RAM + 65_535;
   subtype Transfer_Size is Positive range 1 .. 4;
   subtype Signal_Number is Natural range 0 .. No_Signal;
   subtype Object_Kind is Natural range 0 .. 31;
   subtype Halfword is Natural range 0 .. 65_535;
   subtype Signed_Halfword is Integer range -32_768 .. 32_767;

   type Operation is
     (Execute_Operator, Select_Ready_Process, Deliver_Fault, Diagnose_Fault,
      Interface_Port, Cancel_Interface_Port);

   procedure Apply
     (RAM          : in out Physical_RAM;
      Processor    : Bounded_Segment;
      Ctx          : Segment;
      Name         : Operator_Id;
      A, B, C      : Unsigned_32;
      Clock        : Unsigned_16;
      Service_Time : Unsigned_32;
      Value        : out Unsigned_32;
      Suspended    : out Boolean;
      Signal       : out Signal_Number;
      Result       : out Step_Result;
      Mode         : Operation;
      Fault        : out Instruction_Fault;
      Destination_AD : Unsigned_32 := 0)
   with
     Post =>
       (if Mode = Deliver_Fault and then Result = Executed
        then
          Value <= Unsigned_32 (Max_RAM)
          and then Natural (Value) + 48 <= RAM'Length);

   procedure Apply
     (RAM          : in out Physical_RAM;
      Processor    : Bounded_Segment;
      Ctx          : Segment;
      Name         : Operator_Id;
      A, B, C      : Unsigned_32;
      Clock        : Unsigned_16;
      Service_Time : Unsigned_32;
      Value        : out Unsigned_32;
      Suspended    : out Boolean;
      Signal       : out Signal_Number;
      Result       : out Step_Result;
      Mode         : Operation;
      Fault        : out Instruction_Fault;
      Destination_AD : Unsigned_32 := 0)
   is
      type Progress is record
         Failed         : Boolean := False;
         Forward_Budget : Natural;
      end record;
      Execution                        : Progress := (False, RAM'Length / 4);
      Process, Carrier, Port           : Bounded_Segment;
      Message                          : Unsigned_32 := 0;
      Process_AD                       : Unsigned_32;
      Carrier_AD, Port_AD, Queue_Value : Unsigned_32;
      Second_AD, Packed                : Unsigned_32;
      Status                           : Unsigned_32;
      Second                           : Bounded_Segment;
      Is_Send                          : constant Boolean :=
        Name
        in Send
         | Conditional_Send
         | Surrogate_Send
         | Delay_Process
         | Send_Process;
      Conditional                      : constant Boolean :=
        Name in Conditional_Send | Conditional_Receive;
      Surrogate                        : constant Boolean :=
        Name in Surrogate_Send | Surrogate_Receive;
      Done, Locked                     : Boolean;
      Selected                         : Unsigned_32;

      procedure Record_Fault (Code : Halfword; AD : Unsigned_32 := 0);

      procedure Record_Fault (Code : Halfword; AD : Unsigned_32 := 0) is
      begin
         if not Execution.Failed then
            Fault.Has_Code := True;
            Fault.Code := Code;
            if Code in 16#0040# .. 16#005F# | 16#8040# .. 16#805F# then
               Fault.Access_Selector :=
                 Natural (Shift_Right (AD, 4) mod 4_096);
               Fault.Displacement := Natural (AD / 2**20);
            end if;
         end if;
      end Record_Fault;

      procedure Fail (Code : Halfword; AD : Unsigned_32 := 0);

      procedure Fail (Code : Halfword; AD : Unsigned_32 := 0) is
      begin
         Record_Fault (Code, AD);
         Execution.Failed := True;
      end Fail;

      function Read
        (P : Natural; Size : Transfer_Size := 2) return Unsigned_32;

      function Read (P : Natural; Size : Transfer_Size := 2) return Unsigned_32
      is
         Data : Unsigned_32 := 0;
      begin
         if P > RAM'Length or else Size > RAM'Length - P then
            return 0;
         end if;
         for I in 0 .. Size - 1 loop
            Data := Data or Shift_Left (Unsigned_32 (RAM (P + I)), 8 * I);
         end loop;
         return Data;
      end Read;

      procedure Write
        (P : Natural; Data : Unsigned_32; Size : Transfer_Size := 2);

      procedure Write
        (P : Natural; Data : Unsigned_32; Size : Transfer_Size := 2) is
      begin
         if P > RAM'Length or else Size > RAM'Length - P then
            Execution.Failed := True;
         elsif not Execution.Failed then
            for I in 0 .. Size - 1 loop
               RAM (P + I) := Byte'Mod (Shift_Right (Data, 8 * I));
            end loop;
         end if;
      end Write;

      function Is_Null (AD : Unsigned_32) return Boolean
      is (AD mod 2 = 0);

      function Copy_AD (AD : Unsigned_32) return Unsigned_32
      is (if Is_Null (AD) then AD else AD or 16#1_0000#);

      procedure Copy_To (Address : Natural; AD : Unsigned_32);

      procedure Copy_To (Address : Natural; AD : Unsigned_32) is
         Descriptor : constant Natural := Descriptor_Address (RAM, AD);
      begin
         if Descriptor /= 0 then
            Write (Descriptor + 9, Read (Descriptor + 9, 1) or 1, 1);
         end if;
         Write (Address, Copy_AD (AD), 4);
      end Copy_To;

      function Slot (Object : Segment; Index : Natural) return Natural;

      function Slot (Object : Segment; Index : Natural) return Natural is
         Extent : constant Natural :=
           Natural'Min (Object.AP_Length, Object.Base);
      begin
         if Index >= Extent / 4 then
            return RAM'Length;
         end if;
         return Object.Base - 4 * (Index + 1);
      end Slot;

      function Access_At (Object : Segment; Index : Natural) return Unsigned_32
      is (Read (Slot (Object, Index), 4));

      procedure Put_AD (Object : Segment; Index : Natural; AD : Unsigned_32);

      procedure Put_AD (Object : Segment; Index : Natural; AD : Unsigned_32) is
      begin
         Write (Slot (Object, Index), AD, 4);
      end Put_AD;

      procedure Select_AD (Selector : Unsigned_32; AD : out Unsigned_32);

      procedure Select_AD (Selector : Unsigned_32; AD : out Unsigned_32) is
         Unused_Address : Natural;
         Found          : Boolean;
      begin
         AD := 0;
         if Selector > 65_535
           or else Ctx.Base > RAM'Length
           or else Ctx.AP_Length > Ctx.Base
         then
            Execution.Failed := True;
            return;
         end if;
         GDP_Objects.Select_AD
           (RAM,
            Ctx.Base,
            Ctx.AP_Length,
            Natural (Selector),
            AD,
            Unused_Address,
            Found);
         Execution.Failed := Execution.Failed or not Found;
      end Select_AD;

      procedure Resolve_Typed
        (AD                : Unsigned_32;
         Kind              : Object_Kind;
         Object            : out Bounded_Segment;
         Right             : Unsigned_32 := 0;
         Follow_Refinement : Boolean := False;
         Right_Fault       : Halfword := 16#0206#)
      with
        Post =>
          Object.Base <= RAM'Length
          and then Object.Length <= RAM'Length - Object.Base;

      procedure Resolve_Typed
        (AD                : Unsigned_32;
         Kind              : Object_Kind;
         Object            : out Bounded_Segment;
         Right             : Unsigned_32 := 0;
         Follow_Refinement : Boolean := False;
         Right_Fault       : Halfword := 16#0206#)
      is
         Base_AD : constant Unsigned_32 :=
           (if Follow_Refinement then Underlying_AD (RAM, AD) else AD);
         Address : constant Natural := Descriptor_Address (RAM, Base_AD);
         Min_DP  : constant Natural :=
           (case Kind is
              when Port_Kind    => 16,
              when Carrier_Kind => 12,
              when Process_Kind => 48,
              when PCO_Kind     => 10,
              when others       => 1);
         Min_AP  : constant Natural :=
           (case Kind is
              when Port_Kind    => 8,
              when Carrier_Kind => 32,
              when others       => 0);
      begin
         Object := Resolve_System (RAM, AD, Kind, Follow_Refinement);
         if Is_Null (AD) then
            Fail (16#0200#);
         elsif (AD and Right) /= Right then
            Fail (Right_Fault);
         elsif Object.Length < Min_DP or else Object.AP_Length < Min_AP then
            if Address = 0 or else (RAM (Address) and 4) = 0 then
               Fail (16#0201#);
            elsif (RAM (Address) and 3) /= 3 then
               Fail (16#005F#, Base_AD);
            elsif Kind /= Natural (RAM (Address + 8) mod 32) then
               Fail (16#8040# + Kind, Base_AD);
            else
               Fail (16#0201#);
            end if;
         end if;
      end Resolve_Typed;

      procedure Try_Lock (Object : Bounded_Segment; Acquired : out Boolean);

      procedure Try_Lock (Object : Bounded_Segment; Acquired : out Boolean) is
      begin
         Acquired :=
           not Execution.Failed and then Read (Object.Base) mod 4 = 0;
         if Acquired then
            Write (Object.Base, (Read (Processor.Base + 2) and 16#FF00#) or 1);
         end if;
      end Try_Lock;

      procedure Unlock (Object : Bounded_Segment);

      procedure Unlock (Object : Bounded_Segment) is
      begin
         Write (Object.Base, 0);
      end Unlock;

      procedure IPC
        (PCO : Bounded_Segment; Code : Unsigned_32; Sent : out Boolean);

      procedure IPC
        (PCO : Bounded_Segment; Code : Unsigned_32; Sent : out Boolean)
      is
         PCO_Locked : Boolean;
      begin
         Sent := False;
         Try_Lock (PCO, PCO_Locked);
         if PCO_Locked then
            if Read (PCO.Base + 4) = 0 then
               Write (PCO.Base + 4, Read (PCO.Base + 6));
               Write (PCO.Base + 2, Code);
               Signal := Natural (Unsigned_16'Mod (Read (PCO.Base + 8)));
               Sent := True;
            end if;
            Unlock (PCO);
         end if;
      end IPC;

      function Entry_At
        (P : Bounded_Segment; Offset : Unsigned_32) return Port_Entry_Address;

      function Entry_At
        (P : Bounded_Segment; Offset : Unsigned_32) return Port_Entry_Address
      is
         I : constant Natural := Natural (Offset mod 65_536);
      begin
         if I < 16 or else I + 6 > P.Length or else (I - 16) mod 6 /= 0 then
            return RAM'Length;
         end if;
         return P.Base + I;
      end Entry_At;

      function Entry_AD
        (P : Bounded_Segment; Offset : Unsigned_32) return Natural
      is (if Offset not in 16 .. 65_535
          then RAM'Length
          else Slot (P, 2 + (Natural (Offset mod 65_536) - 16) / 6));

      function Signed (X : Unsigned_32) return Signed_Halfword
      is (if X mod 65_536 < 32_768
          then Integer (X mod 65_536)
          else Integer (X mod 65_536) - 65_536);

      procedure Age (P : Bounded_Segment; Head : Unsigned_32);

      procedure Age (P : Bounded_Segment; Head : Unsigned_32) is
         Elapsed  : constant Natural :=
           Natural (Clock - Unsigned_16'Mod (Read (P.Base + 10)));
         Pos      : Natural;
         Deadline : Integer;
      begin
         if Head /= 0 and then Read (P.Base + 2) mod 4 in 2 .. 3 then
            Pos := Entry_At (P, Head) + 2;
            Deadline := Signed (Read (Pos)) - Elapsed;
            Write (Pos, Unsigned_32'Mod (Integer'Max (-16_384, Deadline)));
         end if;
         Write (P.Base + 10, Unsigned_32 (Clock));
      end Age;

      procedure Enqueue_Message
        (P : Bounded_Segment; AD, Queuing : Unsigned_32);

      procedure Enqueue_Message
        (P : Bounded_Segment; AD, Queuing : Unsigned_32)
      is
         E                    : constant Unsigned_32 := Read (P.Base + 4);
         Pos                  : constant Natural := Entry_At (P, E);
         Head                 : constant Unsigned_32 := Read (P.Base + 6);
         Tail                 : constant Unsigned_32 := Read (P.Base + 8);
         Discipline           : constant Unsigned_32 :=
           Read (P.Base + 2) mod 4;
         Link                 : Natural := P.Base + 6;
         Next                 : Unsigned_32 := Head;
         Priority             : Unsigned_32 := Shift_Right (Queuing, 16);
         Previous_Priority, Q : Unsigned_32;
         Deadline             : constant Long_Long_Integer :=
           Long_Long_Integer (Signed (Queuing));
         Relative, Current    : Long_Long_Integer := 0;
      begin
         if Execution.Failed or else Pos = RAM'Length then
            Execution.Failed := True;
            return;
         end if;
         if Discipline = 0 then
            if Tail /= 0 then
               Link := Entry_At (P, Tail);
            end if;
            Next := 0;
         else
            if Discipline = 3 then
               Priority := 0;
            end if;
            Age (P, Head);
            for I in 1 .. P.Length / 6 loop
               exit when Next = 0;
               if Entry_At (P, Next) = RAM'Length then
                  Execution.Failed := True;
                  return;
               end if;
               Q := Read (Entry_At (P, Next) + 2, 4);
               Previous_Priority :=
                 (if Discipline = 3 then 0 else Shift_Right (Q, 16));
               Current := Relative + Long_Long_Integer (Signed (Q));
               exit when
                 Priority > Previous_Priority
                 or else (Discipline >= 2
                          and then Priority = Previous_Priority
                          and then Deadline < Current);
               Relative := Current;
               pragma
                 Loop_Invariant
                   (abs Relative <= 32_768 * Long_Long_Integer (I));
               Link := Entry_At (P, Next);
               Next := Read (Link);
               if I = P.Length / 6 then
                  Execution.Failed := True;
                  return;
               end if;
            end loop;
         end if;

         Write (P.Base + 4, Read (Pos));
         Write (Link, E);
         Write (Pos, Next);
         Copy_To (Entry_AD (P, E), AD);
         if Next = 0 then
            Write (P.Base + 8, E);
         elsif Discipline >= 2 then
            Write
              (Entry_At (P, Next) + 2, Unsigned_32'Mod (Current - Deadline));
         end if;
         if Discipline /= 0 then
            Write
              (Pos + 2,
               Shift_Left (Priority, 16)
               or (Unsigned_32'Mod (Deadline - Relative) and 16#FFFF#),
               4);
         end if;
      end Enqueue_Message;

      procedure Dequeue_Message
        (P : Bounded_Segment; AD : out Unsigned_32; Available : out Boolean);

      procedure Dequeue_Message
        (P : Bounded_Segment; AD : out Unsigned_32; Available : out Boolean)
      is
         Head       : constant Unsigned_32 := Read (P.Base + 6);
         Discipline : constant Unsigned_32 := Read (P.Base + 2) mod 4;
         Pos        : Port_Entry_Address;
         AD_Pos     : Natural;
         Next       : Unsigned_32;
      begin
         AD := 0;
         Available := False;
         if Head = 0 then
            return;
         end if;
         Pos := Entry_At (P, Head);
         if Pos = RAM'Length or else Entry_AD (P, Head) = RAM'Length then
            Execution.Failed := True;
            return;
         end if;
         if Discipline >= 2 then
            Age (P, Head);
            if Discipline = 3 and then Signed (Read (Pos + 2)) > 0 then
               return;
            end if;
         end if;
         AD_Pos := Entry_AD (P, Head);
         AD := Read (AD_Pos, 4);
         Next := Read (Pos);
         Write (P.Base + 6, Next);
         if Next = 0 then
            Write (P.Base + 8, 0);
         elsif Discipline >= 2 then
            Write
              (Entry_At (P, Next) + 2,
               Read (Pos + 2) + Read (Entry_At (P, Next) + 2));
         end if;
         Write (Pos, Read (P.Base + 4));
         Write (P.Base + 4, Head);
         Write (AD_Pos, 0, 4);
         Available := True;
      end Dequeue_Message;

      procedure Enqueue_Carrier
        (P : Bounded_Segment; P_AD, K_AD : Unsigned_32; K : Bounded_Segment);

      procedure Enqueue_Carrier
        (P : Bounded_Segment; P_AD, K_AD : Unsigned_32; K : Bounded_Segment)
      is
         Tail_AD : constant Unsigned_32 := Access_At (P, 1);
         Tail    : Bounded_Segment;
      begin
         if not Is_Null (Access_At (K, 0))
           or else not Is_Null (Access_At (K, 1))
         then
            Fail (16#020C#);
            return;
         end if;
         if Is_Null (Tail_AD) then
            Put_AD (P, 0, K_AD);
         else
            Resolve_Typed (Tail_AD, Carrier_Kind, Tail);
            Put_AD (Tail, 0, K_AD);
         end if;
         Put_AD (P, 1, K_AD);
         Put_AD (K, 1, P_AD);
      end Enqueue_Carrier;

      procedure Dequeue_Carrier (P, K : Bounded_Segment);

      procedure Dequeue_Carrier (P, K : Bounded_Segment) is
         Next : constant Unsigned_32 := Access_At (K, 0);
      begin
         Put_AD (P, 0, Next);
         if Is_Null (Next) then
            Put_AD (P, 1, 0);
         end if;
         Put_AD (K, 0, 0);
         Put_AD (K, 1, 0);
      end Dequeue_Carrier;

      procedure Cancel_Carrier (K_AD : Unsigned_32);

      procedure Cancel_Carrier (K_AD : Unsigned_32) is
         Owner, Queue, Previous, Item : Bounded_Segment;
         Queue_AD, Prior_AD, Cursor, Next_AD : Unsigned_32;
         Locked_Port : Boolean;
      begin
         Resolve_Typed (K_AD, Carrier_Kind, Owner);
         if Execution.Failed then
            return;
         end if;
         Queue_AD := Access_At (Owner, 1);
         if Is_Null (Queue_AD) then
            return;
         end if;
         Resolve_Typed (Queue_AD, Port_Kind, Queue);
         Try_Lock (Queue, Locked_Port);
         if not Locked_Port then
            Fail (16#020A#);
            return;
         end if;
         if Read (Owner.Base) /= 0
           and then Read (Owner.Base) /=
             ((Read (Processor.Base + 2) and 16#FF00#) or 1)
         then
            Fail (16#0209#);
            return;
         end if;
         Previous := (others => 0);
         Prior_AD := 0;
         Cursor := Access_At (Queue, 0);
         for I in 1 .. RAM'Length / 4 loop
            if Is_Null (Cursor) then
               exit;
            end if;
            Resolve_Typed (Cursor, Carrier_Kind, Item);
            if Execution.Failed then
               return;
            end if;
            Next_AD := Access_At (Item, 0);
            if (Cursor and Object_Index) = (K_AD and Object_Index) then
               if Is_Null (Prior_AD) then
                  Put_AD (Queue, 0, Next_AD);
               else
                  Put_AD (Previous, 0, Next_AD);
               end if;
               if Is_Null (Next_AD) then
                  Put_AD (Queue, 1, Prior_AD);
               end if;
               Put_AD (Owner, 0, 0);
               Put_AD (Owner, 1, 0);
               Put_AD (Owner, 5, 0);
               Put_AD (Owner, 6, 0);
               Write
                 (Owner.Base + 2,
                  Read (Owner.Base + 2) and not (Received or Unblocked));
               Unlock (Owner);
               Unlock (Queue);
               return;
            end if;
            Previous := Item;
            Prior_AD := Cursor;
            Cursor := Next_AD;
         end loop;
         Fail (16#020C#);
      end Cancel_Carrier;

      procedure Deliver (K : Bounded_Segment; AD : Unsigned_32);

      procedure Deliver (K : Bounded_Segment; AD : Unsigned_32) is
      begin
         Copy_To (Slot (K, 6), AD);
         Write (K.Base + 2, Read (K.Base + 2) or Received or Unblocked);
      end Deliver;

      procedure Send_Common
        (P_AD        : Unsigned_32;
         P           : Bounded_Segment;
         K_AD        : Unsigned_32;
         K           : Bounded_Segment;
         AD, Queuing : Unsigned_32;
         Cond        : Boolean;
         Complete    : out Boolean);

      procedure Forward (K_AD : Unsigned_32; K : Bounded_Segment);

      procedure Forward (K_AD : Unsigned_32; K : Bounded_Segment) is
         Destination      : constant Unsigned_32 := Access_At (K, 2);
         Destination_Port : Bounded_Segment;
         Forwarded        : Boolean;
      begin
         if Is_Null (Destination) then
            Unlock (K);
            return;
         end if;
         if Execution.Forward_Budget = 0 then
            Execution.Failed := True;
            return;
         end if;
         Execution.Forward_Budget := Execution.Forward_Budget - 1;
         Resolve_Typed (Destination, Port_Kind, Destination_Port);
         if Execution.Failed then
            return;
         end if;
         Put_AD (K, 2, 0);
         Send_Common
           (Destination,
            Destination_Port,
            K_AD,
            K,
            Access_At (K, 4),
            Read (K.Base + 8, 4),
            False,
            Forwarded);
         if Forwarded then
            Unlock (K);
         end if;
      end Forward;

      procedure Send_Common
        (P_AD        : Unsigned_32;
         P           : Bounded_Segment;
         K_AD        : Unsigned_32;
         K           : Bounded_Segment;
         AD, Queuing : Unsigned_32;
         Cond        : Boolean;
         Complete    : out Boolean)
      is
         Waiter_AD                : constant Unsigned_32 := Access_At (P, 0);
         Waiter, PCO              : Bounded_Segment;
         Unused_Sent, Port_Locked : Boolean;
      begin
         Complete := False;
         Try_Lock (P, Port_Locked);
         if not Port_Locked then
            Fail (16#020A#);
            return;
         end if;
         if Read (P.Base + 6) = 0 and then not Is_Null (Waiter_AD) then
            Resolve_Typed (Waiter_AD, Carrier_Kind, Waiter);
            if Execution.Failed then
               return;
            end if;
            if (Read (Waiter.Base + 2) and Unblocked) = 0 then
               Dequeue_Carrier (P, Waiter);
               Deliver (Waiter, AD);
               Unlock (P);
               Complete := True;
               if Read (Waiter.Base + 2) mod 4 = 0 then
                  Resolve_Typed (Access_At (Waiter, 8), PCO_Kind, PCO);
                  IPC (PCO, 0, Unused_Sent);
                  Unlock (Waiter);
               else
                  Forward (Waiter_AD, Waiter);
               end if;
               return;
            end if;
         end if;
         if Read (P.Base + 4) /= 0 then
            Enqueue_Message (P, AD, Queuing);
            Complete := True;
         elsif not Cond then
            Copy_To (Slot (K, 5), AD);
            Write (K.Base + 4, Queuing, 4);
            Write (K.Base + 2, Read (K.Base + 2) or Unblocked);
            Enqueue_Carrier (P, P_AD, K_AD, K);
         end if;
         Unlock (P);
      end Send_Common;

      procedure Receive_Common
        (P_AD     : Unsigned_32;
         P        : Bounded_Segment;
         K_AD     : Unsigned_32;
         K        : Bounded_Segment;
         Cond     : Boolean;
         AD       : out Unsigned_32;
         Complete : out Boolean);

      procedure Receive_Common
        (P_AD     : Unsigned_32;
         P        : Bounded_Segment;
         K_AD     : Unsigned_32;
         K        : Bounded_Segment;
         Cond     : Boolean;
         AD       : out Unsigned_32;
         Complete : out Boolean)
      is
         Waiter_AD           : constant Unsigned_32 := Access_At (P, 0);
         Waiter              : Bounded_Segment := (others => 0);
         Queued, Port_Locked : Boolean;
         Sending             : Boolean := False;
      begin
         AD := 0;
         Complete := False;
         Try_Lock (P, Port_Locked);
         if not Port_Locked then
            Fail (16#020A#);
            return;
         end if;
         Dequeue_Message (P, AD, Queued);
         if not Is_Null (Waiter_AD) then
            Resolve_Typed (Waiter_AD, Carrier_Kind, Waiter);
            if Execution.Failed then
               return;
            end if;
            Sending := (Read (Waiter.Base + 2) and Unblocked) /= 0;
         end if;
         Complete := Queued or else (Sending and then Read (P.Base + 6) = 0);
         if Complete then
            if Sending then
               Dequeue_Carrier (P, Waiter);
               if Queued then
                  Enqueue_Message
                    (P, Access_At (Waiter, 5), Read (Waiter.Base + 4, 4));
               else
                  AD := Access_At (Waiter, 5);
               end if;
               Put_AD (Waiter, 5, 0);
            end if;
            if not Is_Null (K_AD) then
               Deliver (K, AD);
            end if;
         elsif not Cond then
            Write
              (K.Base + 2, Read (K.Base + 2) and not (Received or Unblocked));
            Enqueue_Carrier (P, P_AD, K_AD, K);
         end if;
         Unlock (P);
         if Complete and then Sending then
            Forward (Waiter_AD, Waiter);
         end if;
      end Receive_Common;

      procedure Check_Level (AD : Unsigned_32; Minimum : Natural);

      procedure Check_Level (AD : Unsigned_32; Minimum : Natural) is
         Level : constant Natural := Object_Level (RAM, AD);
      begin
         if Level > 65_535 then
            Fail (16#0201#);
         elsif Level < Minimum then
            Fail (16#0204#);
         end if;
      end Check_Level;

      procedure Suspend_Process;

      procedure Suspend_Process is
      begin
         Status := Status or Unbound;
         Write
           (Process.Base + Process_Clock,
            Read (Process.Base + Process_Clock, 4) + Service_Time,
            4);
         Unlock (Process);
         Put_AD (Processor, 0, 0);
         Write
           (Processor.Base + 2, (Read (Processor.Base + 2) and 16#FFF0#) or 2);
         Suspended := True;
      end Suspend_Process;

      procedure Select_Process;

      procedure Select_Process is
         Delay_AD                                    : constant Unsigned_32 :=
           Access_At (Processor, 7);
         K_AD                                        : constant Unsigned_32 :=
           Access_At (Processor, 4);
         P_AD                                        : constant Unsigned_32 :=
           Access_At (Processor, 5);
         Dispatch_Carrier, Dispatch_Port, Delay_Port : Bounded_Segment;
         Context, Selected_Process, Selected_Carrier : Bounded_Segment;
         Selected_Process_AD, Status_Word            : Unsigned_32;
         Candidate, Dispatch_AD                      : Unsigned_32;
         Available, Lock_Held, Restore_Port          : Boolean;
         Restart_Status                              : Unsigned_32;
      begin
         if (Read (Processor.Base + 2) and 16#40#) /= 0 then
            return;
         end if;
         if not Is_Null (Delay_AD) then
            Resolve_Typed (Delay_AD, Port_Kind, Delay_Port);
            Try_Lock (Delay_Port, Lock_Held);
            if not Lock_Held then
               Execution.Failed := True;
               return;
            end if;
            loop
               Dequeue_Message (Delay_Port, Candidate, Available);
               exit when not Available;
               Resolve_Typed (Candidate, Carrier_Kind, Selected_Carrier);
               exit when Execution.Failed;
               Dispatch_AD := Access_At (Selected_Carrier, 3);
               Put_AD (Selected_Carrier, 3, 0);
               Put_AD (Selected_Carrier, 2, Dispatch_AD);
               Unlock (Delay_Port);
               Forward (Candidate, Selected_Carrier);
               Try_Lock (Delay_Port, Lock_Held);
               if Execution.Forward_Budget = 0 or else not Lock_Held then
                  Execution.Failed := True;
                  return;
               end if;
            end loop;
            Unlock (Delay_Port);
         end if;

         if Is_Null (K_AD) or else Is_Null (P_AD) then
            Write
              (Processor.Base + 2,
               (Read (Processor.Base + 2) and 16#FFF0#) or 1);
            return;
         end if;
         Resolve_Typed (K_AD, Carrier_Kind, Dispatch_Carrier);
         Resolve_Typed (P_AD, Port_Kind, Dispatch_Port);
         if Execution.Failed then
            return;
         end if;
         Status_Word := Read (Dispatch_Carrier.Base + 2);
         if Status_Word mod 4 /= 0 then
            Execution.Failed := True;
            return;
         elsif (Status_Word and Received) /= 0 then
            Candidate := Access_At (Dispatch_Carrier, 6);
         elsif Is_Null (Access_At (Dispatch_Carrier, 1)) then
            Receive_Common
              (P_AD,
               Dispatch_Port,
               K_AD,
               Dispatch_Carrier,
               False,
               Candidate,
               Available);
            if not Available then
               Write
                 (Processor.Base + 2,
                  (Read (Processor.Base + 2) and 16#FFF0#) or 1);
               return;
            end if;
         else
            return;
         end if;

         Resolve_Typed (Candidate, Carrier_Kind, Selected_Carrier);
         if Execution.Failed then
            return;
         end if;
         if Read (Selected_Carrier.Base + 2) mod 4 /= 1 then
            Execution.Failed := True;
            return;
         end if;
         Selected_Process_AD := Access_At (Selected_Carrier, 7);
         Resolve_Typed (Selected_Process_AD, Process_Kind, Selected_Process);
         if Execution.Failed then
            return;
         end if;
         Lock_Held :=
           Read (Selected_Process.Base)
             = ((Read (Processor.Base + 2) and 16#FF00#) or 1);
         if not Lock_Held then
            Try_Lock (Selected_Process, Lock_Held);
         end if;
         if not Lock_Held then
            Fail (16#0601#);
            Fault.Fault_Carrier := Candidate;
            Fault.Fault_Port := P_AD;
            Fault.Processor_Status :=
              Natural (Unsigned_16'Mod (Read (Processor.Base + 2)));
            return;
         end if;
         Status_Word := Read (Selected_Process.Base + Process_Status);
         Value := Access_At (Selected_Process, 3);
         Context := Resolve_Context (RAM, Value);
         if Context.Length = 0 then
            Execution.Failed := True;
            return;
         end if;
         Restore_Port :=
           (Status_Word and Process_Faulted) /= 0
           or else not Is_Null (Access_At (Selected_Carrier, 3));
         if Selected_Carrier.Length >= 24 then
            Restart_Status := Read (Selected_Carrier.Base + 16);
            if (Restart_Status and 1) /= 0 then
               Status_Word := Restart_Status;
               Write (Context.Base + 2, Read (Selected_Carrier.Base + 18));
               Write (Context.Base + 4, Read (Selected_Carrier.Base + 20));
               Write (Context.Base + 6, Read (Selected_Carrier.Base + 22));
               Write (Selected_Carrier.Base + 16, Restart_Status and not 1);
            end if;
         end if;
         if (Status_Word and Waiting) /= 0 then
            if (Read (Selected_Carrier.Base + 2) and Received) = 0 then
               Execution.Failed := True;
               return;
            end if;
            Copy_To (Slot (Context, 13), Access_At (Selected_Carrier, 6));
            Put_AD (Selected_Carrier, 6, 0);
            Write
              (Selected_Carrier.Base + 2,
               Read (Selected_Carrier.Base + 2) and not Received);
         end if;
         Write
           (Selected_Process.Base + Process_Status,
            Status_Word and not (Waiting or Unbound));
         if Restore_Port then
            Put_AD (Selected_Carrier, 2, Access_At (Selected_Carrier, 3));
            Put_AD (Selected_Carrier, 3, 0);
         else
            Put_AD (Selected_Carrier, 2, Access_At (Selected_Process, 6));
         end if;
         Put_AD (Dispatch_Carrier, 6, 0);
         Write
           (Dispatch_Carrier.Base + 2,
            Read (Dispatch_Carrier.Base + 2) and not Received);
         Put_AD (Processor, 0, Candidate);
         Write
           (Processor.Base + 2, (Read (Processor.Base + 2) and 16#FFF0#) or 4);
      end Select_Process;

   begin
      Value := 0;
      Suspended := False;
      Signal := No_Signal;
      Fault := (others => <>);
      Result := Object_Fault;
      if not Handles (Name)
        or else Processor.Length < 4
        or else Processor.Base > RAM'Length
        or else Processor.Length > RAM'Length - Processor.Base
        or else Processor.AP_Length > Processor.Base
      then
         return;
      end if;

      if Mode = Cancel_Interface_Port then
         Cancel_Carrier (C);
         if not Execution.Failed then
            Result := Executed;
         end if;
         return;
      end if;

      if Mode = Interface_Port then
         Resolve_Typed (A, Port_Kind, Port, (if Is_Send then 2 else 4));
         Carrier := (others => 0);
         if not Is_Null (C) then
            Resolve_Typed (C, Carrier_Kind, Carrier);
         elsif not Conditional then
            Fail (16#0205#);
         end if;
         if Surrogate then
            if Read (Carrier.Base + 2) mod 4 /= 2 then
               Fail (16#0205#);
            end if;
            Resolve_Typed (C, Carrier_Kind, Carrier, 2);
            Try_Lock (Carrier, Locked);
            if not Locked then
               Fail (16#0209#);
            end if;
            if not Is_Null (Destination_AD) then
               declare
                  Unused_Destination : Bounded_Segment;
               begin
                  Resolve_Typed
                    (Destination_AD, Port_Kind, Unused_Destination, 2);
               end;
               if Object_Level (RAM, Destination_AD) /= Object_Level (RAM, A)
               then
                  Fail (16#0204#);
               end if;
            end if;
            if Object_Level (RAM, C) /= Object_Level (RAM, A) then
               Fail (16#0204#);
            end if;
            Put_AD (Carrier, 2, Destination_AD);
         end if;
         if Is_Send then
            Check_Level (B, Object_Level (RAM, A));
         end if;
         if Execution.Failed then
            return;
         end if;
         if Is_Send then
            Send_Common
              (A, Port, C, Carrier, B,
               (if Surrogate then Read (Carrier.Base + 8, 4) else 0),
               Conditional,
               Done);
         else
            Receive_Common (A, Port, C, Carrier, Conditional, Value, Done);
         end if;
         if Done and then Surrogate then
            Forward (C, Carrier);
         end if;
         if not Execution.Failed then
            Suspended := not Done;
            Result := Executed;
         end if;
         return;
      end if;

      if Mode = Select_Ready_Process then
         Select_Process;
         if not Execution.Failed then
            Result := Executed;
         end if;
         return;
      end if;

      if Mode = Diagnose_Fault then
         Carrier_AD := Access_At (Processor, 0);
         if not Is_Null (Carrier_AD) then
            Resolve_Typed (Carrier_AD, Carrier_Kind, Carrier);
            Process_AD := Access_At (Carrier, 7);
            Resolve_Typed (Process_AD, Process_Kind, Process);
            if Execution.Failed then
               return;
            end if;
            Status := Read (Process.Base + Process_Status);
            if (Status and Process_Faulted) = 0 then
               Forward (Carrier_AD, Carrier);
            else
               Resolve_Typed
                 (Access_At (Processor, 4), Carrier_Kind, Second);
               Put_AD (Second, 6, Carrier_AD);
               Write (Second.Base + 2, Read (Second.Base + 2) or Received);
            end if;
            Suspend_Process;
            Write (Process.Base + Process_Status, Status);
         end if;
         Put_AD (Processor, 8, A);
         Put_AD (Processor, 9, B);
         Put_AD (Processor, 4, Access_At (Processor, 18));
         Put_AD (Processor, 5, Access_At (Processor, 19));
         Write
           (Processor.Base + 2, (Read (Processor.Base + 2) and 16#FFC0#) or
              16#32#);
         if not Execution.Failed then
            Result := Executed;
         end if;
         return;
      end if;

      if Mode = Execute_Operator then
         case Name is
            when Read_Processor_Status =>
               Value :=
                 Shift_Left (Unsigned_32 (Clock), 16)
                 or Read (Processor.Base + 2);
               Result := Executed;
               return;

            when Send_To_Processor     =>
               Select_AD (A, Selected);
               Resolve_Typed (Selected, PCO_Kind, Second, 2);
               IPC (Second, B, Done);
               Value := Boolean'Pos (Done);
               if not Execution.Failed then
                  Result := Executed;
               end if;
               return;

            when others                =>
               null;
         end case;
      end if;

      Carrier_AD := Access_At (Processor, 0);
      Resolve_Typed (Carrier_AD, Carrier_Kind, Carrier);
      Process_AD := Access_At (Carrier, 7);
      Resolve_Typed (Process_AD, Process_Kind, Process);
      if Execution.Failed then
         return;
      end if;
      Status := Read (Process.Base + Process_Status);
      if Mode = Deliver_Fault then
         if Carrier.Length < 72
           or else Process.AP_Length < 52
           or else Read (Carrier.Base + 2) mod 4 /= 1
         then
            return;
         end if;
         Port_AD := Access_At (Process, 12);
         Resolve_Typed (Port_AD, Port_Kind, Port);
         Put_AD (Carrier, 3, Access_At (Carrier, 2));
         Put_AD (Carrier, 2, 0);
         Status := Status or Process_Faulted;
         declare
            Unused_Done : Boolean;
         begin
            Send_Common
              (Port_AD,
               Port,
               Carrier_AD,
               Carrier,
               Carrier_AD,
               Read (Carrier.Base + 8, 4),
               False,
               Unused_Done);
         end;
         if not Execution.Failed then
            Suspend_Process;
            Write (Process.Base + Process_Status, Status);
            if not Execution.Failed then
               Value := Unsigned_32 (Carrier.Base + 24);
               pragma Assert (Natural (Value) + 48 <= RAM'Length);
               Result := Executed;
            end if;
         end if;
         return;
      end if;

      case Name is
         when Read_Process_Clock =>
            Value := Read (Process.Base + Process_Clock, 4) + Service_Time;
            Result := Executed;
            return;

         when Set_Process_Mode   =>
            Select_AD (A, Message);
            Resolve_Typed (Message, Process_Kind, Second, 2);
            if (Message and Object_Index) /= (Process_AD and Object_Index) then
               Record_Fault (16#0208#);
               return;
            end if;
            Write
              (Second.Base + Process_Status,
               (Status and 16#43#) or (B and not 16#43#));
            if not Execution.Failed then
               Result := Executed;
            end if;
            return;

         when others             =>
            null;
      end case;

      Queue_Value := 0;
      if Name = Delay_Process then
         if A not in 1 .. 32_767 then
            Result := Integer_Underflow;
            return;
         end if;
         Second_AD := Access_At (Carrier, 2);
         if (Read (Processor.Base + 2) and 16#30#) = 0 then
            Put_AD (Carrier, 3, Second_AD);
            Port_AD := Access_At (Processor, 7);
            Queue_Value := A;
         else
            Port_AD := Second_AD;
            Queue_Value := Read (Carrier.Base + 8, 4);
         end if;
         Put_AD (Carrier, 2, 0);
         Resolve_Typed (Port_AD, Port_Kind, Port);
         Message := Access_At (Carrier, 4);
      elsif Name = Send_Process then
         Select_AD (A, Port_AD);
         Resolve_Typed (Port_AD, Port_Kind, Port, 8);
         Put_AD (Carrier, 2, 0);
         Queue_Value := Read (Carrier.Base + 8, 4);
         Message := Access_At (Carrier, 4);
         Status := Status or First_Done or Null_Second;
      else
         Select_AD (A, Port_AD);
         Resolve_Typed (Port_AD, Port_Kind, Port, (if Is_Send then 2 else 4));
         Status := Status and not (First_Done or Null_Second);
         if Surrogate then
            Packed := (if Is_Send then C else B);
            Select_AD (Shift_Right (Packed, 16), Carrier_AD);
            if Is_Null (Carrier_AD) then
               Record_Fault (16#0205#);
               return;
            end if;
            Resolve_Typed
              (Carrier_AD,
               Carrier_Kind,
               Carrier,
               2,
               True,
               Right_Fault => 16#0205#);
            Carrier_AD := Underlying_AD (RAM, Carrier_AD);
            if Read (Carrier.Base + 2) mod 4 /= 2 then
               Record_Fault (16#0205#);
               return;
            end if;
            Try_Lock (Carrier, Locked);
            if not Locked then
               Record_Fault (16#0209#);
               return;
            elsif not Is_Null (Access_At (Carrier, 1)) then
               Record_Fault (16#020C#);
               return;
            end if;
            Select_AD (Packed and 16#FFFF#, Second_AD);
            if Is_Null (Second_AD) then
               Status := Status or Null_Second;
            else
               declare
                  Unused_Second : Bounded_Segment;
               begin
                  Resolve_Typed
                    (Second_AD,
                     Port_Kind,
                     Unused_Second,
                     2,
                     Right_Fault => 16#0207#);
               end;
               if Object_Level (RAM, Second_AD) /= Object_Level (RAM, Port_AD)
               then
                  Record_Fault (16#0204#);
                  return;
               end if;
            end if;
            if Object_Level (RAM, Carrier_AD) /= Object_Level (RAM, Port_AD)
            then
               Record_Fault (16#0204#);
               return;
            end if;
            Put_AD (Carrier, 2, Second_AD);
            Queue_Value := Read (Carrier.Base + 8, 4);
         end if;
         if Is_Send then
            Select_AD (B, Message);
            Check_Level (Message, Object_Level (RAM, Port_AD));
         end if;
      end if;

      if Is_Send then
         Send_Common
           (Port_AD,
            Port,
            Carrier_AD,
            Carrier,
            Message,
            Queue_Value,
            Conditional,
            Done);
      else
         Receive_Common
           (Port_AD, Port, Carrier_AD, Carrier, Conditional, Message, Done);
      end if;

      if Done then
         Status := Status or First_Done;
         if Surrogate then
            Forward (Carrier_AD, Carrier);
         elsif not Is_Send then
            Copy_To (Slot (Ctx, 13), Message);
         end if;
      end if;

      if Name in Send_Process | Delay_Process
        or else (not (Surrogate or Conditional) and then not Done)
      then
         if not Is_Send then
            Status := Status or Waiting;
         end if;
         Suspend_Process;
      end if;
      Write (Process.Base + Process_Status, Status);
      Value := Boolean'Pos (Done);
      if not Execution.Failed then
         Result := Executed;
      end if;
   end Apply;

   procedure Run
     (RAM            : in out Byte_Array;
      Processor, Ctx : Segment;
      Name           : Operator_Id;
      A, B, C        : Unsigned_32;
      Clock          : Unsigned_16;
      Service_Time   : Unsigned_32;
      Value          : out Unsigned_32;
      Suspended      : out Boolean;
      Signal         : out Natural;
      Result         : out Step_Result;
      Mode           : Operation;
      Fault          : out Instruction_Fault;
      Destination_AD : Unsigned_32 := 0)
   with
     Pre  => RAM'First = 0 and then RAM'Length <= Max_RAM,
     Post =>
       Signal <= No_Signal
       and then (if Mode = Deliver_Fault
                 then
                   (if Result = Executed
                    then
                      Value <= Unsigned_32 (Max_RAM)
                      and then Natural (Value) + 48 <= RAM'Length
                    else Value = 0 and then RAM = RAM'Old));

   procedure Run
     (RAM            : in out Byte_Array;
      Processor, Ctx : Segment;
      Name           : Operator_Id;
      A, B, C        : Unsigned_32;
      Clock          : Unsigned_16;
      Service_Time   : Unsigned_32;
      Value          : out Unsigned_32;
      Suspended      : out Boolean;
      Signal         : out Natural;
      Result         : out Step_Result;
      Mode           : Operation;
      Fault          : out Instruction_Fault;
      Destination_AD : Unsigned_32 := 0)
   is
      Staged : RAM_Image;
   begin
      if Processor.Base > Max_RAM or else Processor.Length > Max_RAM then
         Value := 0;
         Suspended := False;
         Signal := No_Signal;
         Result := Object_Fault;
         Fault := (others => <>);
         return;
      end if;
      if Mode = Execute_Operator
        and then Name in Read_Process_Clock | Read_Processor_Status
      then
         Apply
           (RAM,
            Processor,
            Ctx,
            Name,
            A,
            B,
            C,
            Clock,
            Service_Time,
            Value,
            Suspended,
            Signal,
            Result,
            Mode,
            Fault,
            Destination_AD);
         return;
      end if;
      --  Stage queue changes so a locked port leaves RAM unchanged.
      Staged := new Byte_Array'(RAM);
      Apply
        (Staged.all,
         Processor,
         Ctx,
         Name,
         A,
         B,
         C,
         Clock,
         Service_Time,
         Value,
         Suspended,
         Signal,
         Result,
         Mode,
         Fault,
         Destination_AD);
      if Result = Executed then
         RAM := Staged.all;
      else
         Value := 0;
         Suspended := False;
         Signal := No_Signal;
      end if;
      Release (Staged);
   end Run;

   procedure Execute_IP_Port
     (RAM                   : in out Byte_Array;
      Processor             : Segment;
      Name                  : Operator_Id;
      Port, Message, Carrier, Destination : Unsigned_32;
      Clock                 : Unsigned_16;
      Cancel                : Boolean;
      Received_AD              : out Unsigned_32;
      Incomplete            : out Boolean;
      Signal                : out Natural;
      Result                : out Step_Result;
      Fault                 : out Instruction_Fault)
   is
   begin
      Run
        (RAM, Processor, (others => 0), Name, Port, Message, Carrier, Clock, 0,
         Received_AD, Incomplete, Signal, Result,
         (if Cancel then Cancel_Interface_Port else Interface_Port), Fault,
         Destination);
   end Execute_IP_Port;

   procedure Execute
     (RAM            : in out Byte_Array;
      Processor, Ctx : Segment;
      Name           : Operator_Id;
      A, B, C        : Unsigned_32;
      Clock          : Unsigned_16;
      Service_Time   : Unsigned_32;
      Value          : out Unsigned_32;
      Suspended      : out Boolean;
      Signal         : out Natural;
      Result         : out Step_Result)
   is
      Unused_Fault : Instruction_Fault;
   begin
      Execute
        (RAM,
         Processor,
         Ctx,
         Name,
         A,
         B,
         C,
         Clock,
         Service_Time,
         Value,
         Suspended,
         Signal,
         Result,
         Unused_Fault);
   end Execute;

   procedure Execute
     (RAM            : in out Byte_Array;
      Processor, Ctx : Segment;
      Name           : Operator_Id;
      A, B, C        : Unsigned_32;
      Clock          : Unsigned_16;
      Service_Time   : Unsigned_32;
      Value          : out Unsigned_32;
      Suspended      : out Boolean;
      Signal         : out Natural;
      Result         : out Step_Result;
      Fault          : out Instruction_Fault) is
   begin
      Run
        (RAM,
         Processor,
         Ctx,
         Name,
         A,
         B,
         C,
         Clock,
         Service_Time,
         Value,
         Suspended,
         Signal,
         Result,
         Mode  => Execute_Operator,
         Fault => Fault);
   end Execute;

   procedure Accept_IPC
     (RAM          : in out Byte_Array;
      Processor    : Segment;
      Destination  : Natural;
      Service_Time : Unsigned_32;
      Action       : out IPC_Action;
      Result       : out Step_Result;
      Fault        : out Instruction_Fault)
   is
      Status                                  : Unsigned_16;
      Dispatch_Carrier_AD, Current_Carrier_AD : Unsigned_32;
      PCO, Proc, New_Carrier, New_Port        : Segment;
      Old_Carrier                             : Segment := (others => 0);
      Count, Code                             : Halfword;
      Mode_Index, ID                          : Natural;
      New_Carrier_AD, New_Port_AD             : Unsigned_32 := 0;
      Change_Mode                             : Boolean := False;

      function Fits (Object : Segment; DP, AP : Natural) return Boolean
      is (Object.Length >= DP
          and then Object.AP_Length >= AP
          and then Object.Base >= AP
          and then Object.Base <= RAM'Length
          and then DP <= RAM'Length - Object.Base)
      with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;
   begin
      Action := Keep_Running;
      Result := Executed;
      Fault := (others => <>);
      if Destination = No_Signal then
         return;
      elsif not Fits (Processor, 4, 12) then
         Result := Object_Fault;
         return;
      end if;

      Status := Unsigned_16 (Word (RAM, Processor.Base + 2));
      ID := Natural (Shift_Right (Status, 8));
      if Destination = 0 then
         if (Status and 16#80#) = 0 then
            return;
         end if;
         PCO := Resolve_System (RAM, Slot_AD (RAM, Processor, 2), PCO_Kind);
      elsif Destination = ID then
         PCO := Resolve_System (RAM, Slot_AD (RAM, Processor, 1), PCO_Kind);
      else
         return;
      end if;
      if not Fits (PCO, 10, 0) then
         Result := Object_Fault;
         return;
      end if;
      Count := Word (RAM, PCO.Base + 4);
      if Count = 0 or else Word (RAM, PCO.Base) mod 4 /= 0 then
         Result := Object_Fault;
         Fault :=
           (Has_Code         => True,
            Code             =>
              (if Word (RAM, PCO.Base) mod 4 /= 0 then 16#0603#
               else 16#0602#),
            Processor_Status => Natural (Status),
            others           => <>);
         return;
      end if;

      Code := Word (RAM, PCO.Base + 2);
      Current_Carrier_AD := Slot_AD (RAM, Processor, 0);
      if Code = 6 or else Code in 11 .. 14 then
         if not Fits (Processor, 4, 80) then
            Result := Object_Fault;
            return;
         end if;
         Mode_Index := (if Code = 6 then 12 else 12 + 2 * (Code - 11));
         New_Carrier_AD := Slot_AD (RAM, Processor, Mode_Index);
         New_Port_AD := Slot_AD (RAM, Processor, Mode_Index + 1);
         New_Carrier := Resolve_System (RAM, New_Carrier_AD, Carrier_Kind);
         New_Port := Resolve_System (RAM, New_Port_AD, Port_Kind);
         if (New_Carrier_AD mod 2 = 1 and then not Fits (New_Carrier, 12, 32))
           or else (New_Port_AD mod 2 = 1 and then not Fits (New_Port, 16, 8))
         then
            Result := Object_Fault;
            return;
         end if;
         Dispatch_Carrier_AD := Slot_AD (RAM, Processor, 4);
         Change_Mode :=
           Code = 6
           or else (Dispatch_Carrier_AD and Object_Index)
                   /= (New_Carrier_AD and Object_Index);
         if Change_Mode and then Current_Carrier_AD mod 2 = 1 then
            Old_Carrier :=
              Resolve_System (RAM, Dispatch_Carrier_AD, Carrier_Kind);
            if not Fits (Old_Carrier, 12, 32) then
               Result := Object_Fault;
               return;
            end if;
         end if;
      end if;

      if (Code = 2 or else Change_Mode) and then Current_Carrier_AD mod 2 = 1
      then
         declare
            Bound : constant Segment :=
              Resolve_System (RAM, Current_Carrier_AD, Carrier_Kind);
         begin
            Proc :=
              Resolve_System (RAM, Slot_AD (RAM, Bound, 7), Process_Kind);
            if not Fits (Proc, 48, 0) then
               Result := Object_Fault;
               return;
            end if;
            Set_Dword
              (RAM,
               Proc.Base + Process_Clock,
               Dword (RAM, Proc.Base + Process_Clock) + Service_Time);
         end;
      end if;

      Set_Word (RAM, PCO.Base + 4, Count - 1);
      case Code is
         when 0            =>
            if Current_Carrier_AD mod 2 = 0 and then (Status and 16#40#) = 0
            then
               Action := Enter_Dispatch;
            end if;

         when 1            =>
            if Current_Carrier_AD mod 2 = 0 then
               Status := (Status and 16#FFB0#) or 2;
               Action := Enter_Dispatch;
            else
               Status := (Status and 16#FFB0#) or 4;
               Action := Refresh_Context;
            end if;

         when 2            =>
            Status := (Status and 16#FFF0#) or 16#41#;
            Action := Halt_Processor;

         when 3            =>
            Status := Status or 16#80#;

         when 4            =>
            Status := Status and not 16#80#;

         when 7 .. 9       =>
            if Current_Carrier_AD mod 2 = 1 and then (Status and 16#40#) = 0
            then
               Action := Refresh_Context;
            end if;

         when 6 | 11 .. 14 =>
            if Change_Mode and then Current_Carrier_AD mod 2 = 1 then
               Set_Dword (RAM, Old_Carrier.Base - 28, Current_Carrier_AD);
               Set_Word
                 (RAM,
                  Old_Carrier.Base + 2,
                  Natural
                    (Unsigned_16 (Word (RAM, Old_Carrier.Base + 2))
                     or Unsigned_16 (Received)));
               Set_Dword (RAM, Processor.Base - 4, 0);
            end if;
            Set_Dword (RAM, Processor.Base - 20, New_Carrier_AD);
            Set_Dword (RAM, Processor.Base - 24, New_Port_AD);
            if Code = 6 then
               Status := (Status and 16#FF00#) or 16#40#;
               Action := Halt_Processor;
            elsif Change_Mode then
               Status :=
                 (Status and 16#FFC0#) or Unsigned_16 (16 * (Code - 11) + 2);
               Action := Enter_Dispatch;
            else
               Status :=
                 (Status and 16#FFCF#) or Unsigned_16 (16 * (Code - 11));
            end if;

         when others       =>
            null;
      end case;
      Set_Word (RAM, Processor.Base + 2, Natural (Status));
   end Accept_IPC;

   procedure Deliver_Process_Fault
     (RAM          : in out Byte_Array;
      Processor    : Segment;
      Clock        : Unsigned_16;
      Service_Time : Unsigned_32;
      Record_Base  : out Natural;
      Signal       : out Natural;
      Result       : out Step_Result)
   is
      Value            : Unsigned_32;
      Unused_Suspended : Boolean;
      Unused_Fault     : Instruction_Fault;
   begin
      Run
        (RAM,
         Processor,
         (others => 0),
         Read_Processor_Status,
         0,
         0,
         0,
         Clock,
         Service_Time,
         Value,
         Unused_Suspended,
         Signal,
         Result,
         Mode  => Deliver_Fault,
         Fault => Unused_Fault);
      Record_Base := (if Result = Executed then Natural (Value) else 0);
   end Deliver_Process_Fault;

   procedure Deliver_Processor_Fault
     (RAM                  : in out Byte_Array;
      Processor            : Segment;
      Carrier_AD, Port_AD  : Unsigned_32;
      Clock                : Unsigned_16;
      Service_Time         : Unsigned_32;
      Signal               : out Natural;
      Result               : out Step_Result)
   is
      Unused_Value     : Unsigned_32;
      Unused_Suspended : Boolean;
      Unused_Fault     : Instruction_Fault;
   begin
      if Processor.AP_Length < 80 or else Processor.Base < 80
        or else Processor.Length < 64 or else Processor.Base > RAM'Length
        or else 64 > RAM'Length - Processor.Base
      then
         Signal := No_Signal;
         Result := Object_Fault;
         return;
      end if;
      Run
        (RAM, Processor, (others => 0), Read_Processor_Status,
         Carrier_AD, Port_AD, 0, Clock, Service_Time, Unused_Value,
         Unused_Suspended, Signal, Result, Diagnose_Fault, Unused_Fault);
   end Deliver_Processor_Fault;

   procedure Dispatch
     (RAM        : in out Byte_Array;
      Processor  : Segment;
      Clock      : Unsigned_16;
      Context_AD : out Unsigned_32;
      Signal     : out Natural;
      Result     : out Step_Result;
      Fault      : out Instruction_Fault)
   is
      Unused_Suspended : Boolean;

      function Fits (Object : Segment; DP, AP : Natural) return Boolean
      is (Object.Length >= DP
          and then Object.AP_Length >= AP
          and then Object.Base >= AP
          and then Object.Base <= RAM'Length
          and then Object.Length <= RAM'Length - Object.Base)
      with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;

      function Waiting_For_Work return Boolean
      with Pre => RAM'First = 0 and then RAM'Length <= Max_RAM;

      function Waiting_For_Work return Boolean is
         Status                            : Unsigned_32;
         Delay_AD, Dispatch_AD, Carrier_AD : Unsigned_32;
         Delay_Port, Dispatch_Port, K      : Segment;
         Head, Deadline                    : Halfword;
      begin
         if not Fits (Processor, 4, 32) then
            return False;
         end if;
         Status := Unsigned_32 (Word (RAM, Processor.Base + 2));
         if (Status and 16#40#) /= 0 then
            return True;
         elsif Status mod 16 /= 1 then
            return False;
         end if;

         Delay_AD := Slot_AD (RAM, Processor, 7);
         if Delay_AD mod 2 = 1 then
            Delay_Port := Resolve_System (RAM, Delay_AD, Port_Kind);
            if not Fits (Delay_Port, 16, 8)
              or else Word (RAM, Delay_Port.Base) mod 4 /= 0
            then
               return False;
            end if;
            Head := Word (RAM, Delay_Port.Base + 6);
            if Head /= 0 then
               if Head < 16
                 or else Head + 6 > Delay_Port.Length
                 or else (Head - 16) mod 6 /= 0
                 or else Word (RAM, Delay_Port.Base + 2) mod 4 /= 3
               then
                  return False;
               end if;
               Deadline := Word (RAM, Delay_Port.Base + Head + 2);
               if Deadline not in 1 .. 32_767
                 or else Natural
                           (Clock
                            - Unsigned_16 (Word (RAM, Delay_Port.Base + 10)))
                         >= Deadline
               then
                  return False;
               end if;
            end if;
         end if;

         Dispatch_AD := Slot_AD (RAM, Processor, 5);
         Carrier_AD := Slot_AD (RAM, Processor, 4);
         if Dispatch_AD mod 2 = 0 or else Carrier_AD mod 2 = 0 then
            return True;
         end if;
         Dispatch_Port := Resolve_System (RAM, Dispatch_AD, Port_Kind);
         K := Resolve_System (RAM, Carrier_AD, Carrier_Kind);
         return
           Fits (Dispatch_Port, 16, 8)
           and then Fits (K, 12, 32)
           and then Word (RAM, K.Base + 2) mod 8 = 0
           and then Slot_AD (RAM, K, 1) mod 2 = 1;
      end Waiting_For_Work;
   begin
      if Waiting_For_Work then
         Fault := (others => <>);
         Context_AD := 0;
         Signal := No_Signal;
         Result := Executed;
         return;
      end if;
      Run
        (RAM,
         Processor,
         (others => 0),
         Read_Processor_Status,
         0,
         0,
         0,
         Clock,
         0,
         Context_AD,
         Unused_Suspended,
         Signal,
         Result,
         Mode  => Select_Ready_Process,
         Fault => Fault);
   end Dispatch;
end GDP.Process_Operators;
