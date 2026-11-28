--  SPDX-License-Identifier: Apache-2.0

package body AdaPX_RT
  with SPARK_Mode, Refined_State =>
    (Scheduler => (States, Delay_Left, Wait_Port, Cursor, Ticks_Elapsed),
     Ports => (Mailboxes, Recipients),
     Pool => (Handles, Objects, Owners, Next_Ticket))
is
   type Task_State is (Unused, Ready, Sleeping, Blocked);
   States : array (Task_Id) of Task_State := [others => Unused];
   Delay_Left : array (Task_Id) of Word := [others => 0];
   Wait_Port : array (Task_Id) of Port_Id := [others => Port_Id'First];
   Cursor : Task_Id := Task_Id'First;
   Ticks_Elapsed : Word := 0;

   Mailboxes : array (Port_Id) of Word := [others => No_Message];
   Recipients : array (Port_Id) of Task_Ref := [others => Idle];
   Capacity : constant := 4;
   subtype Slot is Word range 0 .. Capacity - 1;
   --  The low bits select a slot. Tickets never wrap or reset in a boot.
   Last_Ticket : constant Word := (Payload'Last - Slot'Last) / Capacity;
   Handles : array (Slot) of Object_Handle := [others => No_Object];
   Owners : array (Slot) of Task_Ref := [others => Idle];
   Objects : array (Slot) of Word := [others => No_Message];
   Next_Ticket : Word range 1 .. Last_Ticket + 1 := 1;

   function Is_Ready (Task_Number : Task_Id) return Boolean is
     (States (Task_Number) = Ready);

   function Waiting_On (Task_Number : Task_Id; Port : Port_Id) return Boolean
   is (States (Task_Number) = Blocked and then Wait_Port (Task_Number) = Port);

   function Peek (Port : Port_Id) return Word is (Mailboxes (Port));

   function Recipient (Port : Port_Id) return Task_Ref is
     (Recipients (Port));

   function Can_Read (Task_Number : Task_Id; Port : Port_Id) return Boolean is
     (Mailboxes (Port) /= No_Message
      and then Recipients (Port) in Idle | Task_Number);

   function Pool_Empty return Boolean is
     (for all Index in Slot => Handles (Index) = No_Object);

   function Owns_Any (Task_Number : Task_Id) return Boolean is
     (for some Index in Slot =>
        Handles (Index) /= No_Object and then Owners (Index) = Task_Number);

   procedure Initialize is
   begin
      States := [others => Unused];
      Delay_Left := [others => 0];
      Wait_Port := [others => Port_Id'First];
      Cursor := Task_Id'First;
      Ticks_Elapsed := 0;
      Mailboxes := [others => No_Message];
      Recipients := [others => Idle];
      Handles := [others => No_Object];
   end Initialize;

   function Create_Task return Task_Ref is
   begin
      for Task_Number in Task_Id loop
         if States (Task_Number) = Unused then
            States (Task_Number) := Ready;
            return Task_Number;
         end if;
      end loop;
      return Idle;
   end Create_Task;

   function Dispatch return Task_Ref is
      Candidate : Task_Id;
   begin
      for Attempt in Task_Id loop
         Candidate := Cursor;
         if Cursor = Task_Id'Last then
            Cursor := Task_Id'First;
         else
            Cursor := Cursor + 1;
         end if;
         if States (Candidate) = Ready then
            return Candidate;
         end if;
      end loop;
      return Idle;
   end Dispatch;

   procedure Finish (Task_Number : Task_Id) is
   begin
      States (Task_Number) := Unused;
      for Port in Port_Id loop
         if Recipients (Port) = Task_Number then
            Mailboxes (Port) := No_Message;
            Recipients (Port) := Idle;
         end if;
      end loop;
      for Index in Slot loop
         if Owners (Index) = Task_Number then
            Handles (Index) := No_Object;
         end if;
      end loop;
   end Finish;

   procedure Delay_Task (Task_Number : Task_Id; Ticks : Word) is
   begin
      if States (Task_Number) = Ready and then Ticks /= 0 then
         Delay_Left (Task_Number) := Ticks;
         States (Task_Number) := Sleeping;
      end if;
   end Delay_Task;

   procedure Wait (Task_Number : Task_Id; Port : Port_Id) is
   begin
      if States (Task_Number) = Ready and then not Can_Read (Task_Number, Port)
      then
         Wait_Port (Task_Number) := Port;
         States (Task_Number) := Blocked;
      end if;
   end Wait;

   procedure Tick (Elapsed : Word := 1) is
   begin
      Ticks_Elapsed := Ticks_Elapsed + Elapsed;
      for Task_Number in Task_Id loop
         if States (Task_Number) = Sleeping then
            if Delay_Left (Task_Number) <= Elapsed then
               States (Task_Number) := Ready;
            else
               Delay_Left (Task_Number) := Delay_Left (Task_Number) - Elapsed;
            end if;
         end if;
      end loop;
   end Tick;

   function Clock return Word is (Ticks_Elapsed);

   function Enqueue (Port : Port_Id; Message : Payload; To : Task_Ref)
                     return Boolean
     with Global => (Input => Wait_Port,
                     In_Out => (States, Mailboxes, Recipients)),
          Side_Effects,
          Post => Enqueue'Result = (Peek (Port)'Old = No_Message)
            and (Peek (Port)'Old = No_Message
                 or Peek (Port) = Peek (Port)'Old)
            and (if Enqueue'Result then
                   Peek (Port) = Message and Recipient (Port) = To
                   and (for all Task_Number in Task_Id =>
                          (if To in Idle | Task_Number then
                             not Waiting_On (Task_Number, Port))));

   function Enqueue (Port : Port_Id; Message : Payload; To : Task_Ref)
                     return Boolean
   is
   begin
      if Mailboxes (Port) /= No_Message then
         return False;
      end if;
      Mailboxes (Port) := Message;
      Recipients (Port) := To;
      for Task_Number in Task_Id loop
         if States (Task_Number) = Blocked
           and then Wait_Port (Task_Number) = Port
           and then To in Idle | Task_Number
         then
            States (Task_Number) := Ready;
         end if;
      end loop;
      return True;
   end Enqueue;

   function Send (Port : Port_Id; Message : Payload) return Boolean is
      Result : Boolean;
   begin
      Result := Enqueue (Port, Message, Idle);
      return Result;
   end Send;

   function Receive (Port : Port_Id) return Word is
      Message : constant Word := Mailboxes (Port);
   begin
      if Recipients (Port) /= Idle then
         return No_Message;
      end if;
      Mailboxes (Port) := No_Message;
      return Message;
   end Receive;

   function Allocate
     (Task_Number : Task_Id; Value : Payload) return Object_Handle
   is
      Handle : Object_Handle;
   begin
      if States (Task_Number) = Unused or else Next_Ticket > Last_Ticket then
         return No_Object;
      end if;

      for Index in Slot loop
         if Handles (Index) = No_Object then
            Handle := Object_Handle (Next_Ticket * Capacity + Index);
            Next_Ticket := Next_Ticket + 1;
            Handles (Index) := Handle;
            Owners (Index) := Task_Number;
            Objects (Index) := Value;
            return Handle;
         end if;
      end loop;
      return No_Object;
   end Allocate;

   function Is_Owned (Task_Number : Task_Id; Object : Object_Handle)
                      return Boolean;

   function Is_Owned (Task_Number : Task_Id; Object : Object_Handle)
                      return Boolean
   is (Object /= No_Object
       and then Handles (Word (Object) mod Capacity) = Object
       and then Owners (Word (Object) mod Capacity) = Task_Number);

   function Load (Task_Number : Task_Id; Object : Object_Handle) return Word is
     (if Is_Owned (Task_Number, Object)
      then Objects (Word (Object) mod Capacity)
      else No_Message);

   procedure Release (Task_Number : Task_Id; Object : Object_Handle) is
   begin
      if Is_Owned (Task_Number, Object) then
         Handles (Word (Object) mod Capacity) := No_Object;
      end if;
   end Release;

   function Send_Object
     (From, To : Task_Id; Port : Port_Id; Object : Object_Handle)
      return Boolean
   is
      Sent : Boolean;
   begin
      if States (To) = Unused or else Load (From, Object) = No_Message then
         return False;
      end if;
      Sent := Enqueue (Port, Word (Object), To);
      if Sent then
         Owners (Word (Object) mod Capacity) := To;
      end if;
      return Sent;
   end Send_Object;

   function Receive_Object (Task_Number : Task_Id; Port : Port_Id)
                            return Object_Handle
   is
      Message : constant Word := Mailboxes (Port);
   begin
      if Recipients (Port) /= Task_Number or else Message = No_Message then
         return No_Object;
      end if;
      Mailboxes (Port) := No_Message;
      Recipients (Port) := Idle;
      return Object_Handle (Message);
   end Receive_Object;
end AdaPX_RT;
