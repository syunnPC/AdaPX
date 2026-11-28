--  SPDX-License-Identifier: Apache-2.0

package AdaPX_RT
  with Preelaborate, SPARK_Mode, Abstract_State => (Scheduler, Ports, Pool),
       Initializes => (Scheduler, Ports, Pool)
is
   type Word is mod 2 ** 32;
   No_Message : constant Word := Word'Last;
   subtype Payload is Word range 0 .. No_Message - 1;

   Idle : constant := 0;
   subtype Task_Ref is Word range Idle .. 4;
   subtype Task_Id is Task_Ref range 1 .. Task_Ref'Last;
   type Port_Id is range 1 .. 2;

   type Object_Handle is new Word range 0 .. Payload'Last;
   No_Object : constant Object_Handle := 0;

   function Clock return Word
     with Global => (Input => Scheduler);
   function Is_Ready (Task_Number : Task_Id) return Boolean
     with Global => (Input => Scheduler);
   function Waiting_On (Task_Number : Task_Id; Port : Port_Id) return Boolean
     with Global => (Input => Scheduler), Ghost;
   function Peek (Port : Port_Id) return Word
     with Global => (Input => Ports);
   function Recipient (Port : Port_Id) return Task_Ref
     with Global => (Input => Ports);
   function Can_Read (Task_Number : Task_Id; Port : Port_Id) return Boolean
     with Global => (Input => Ports);
   function Load (Task_Number : Task_Id; Object : Object_Handle) return Word
     with Global => (Input => Pool);

   function Pool_Empty return Boolean
     with Global => (Input => Pool), Ghost;
   function Owns_Any (Task_Number : Task_Id) return Boolean
     with Global => (Input => Pool), Ghost;

   procedure Initialize
     with Global => (In_Out => (Scheduler, Ports, Pool)),
          Post => Clock = 0
            and then (for all Task_Number in Task_Id =>
                        not Is_Ready (Task_Number))
            and then (for all Port in Port_Id => Peek (Port) = No_Message)
            and then Pool_Empty;

   function Create_Task return Task_Ref
     with Global => (In_Out => Scheduler), Side_Effects,
          Post => (if Create_Task'Result /= Idle then
                     Is_Ready (Create_Task'Result));
   function Dispatch return Task_Ref
     with Global => (In_Out => Scheduler), Side_Effects,
          Post => (if Dispatch'Result /= Idle then Is_Ready (Dispatch'Result));
   procedure Finish (Task_Number : Task_Id)
     with Global => (In_Out => (Scheduler, Ports, Pool)),
          Post => not Is_Ready (Task_Number)
            and then not Owns_Any (Task_Number)
            and then (for all Port in Port_Id =>
                        Recipient (Port) /= Task_Number);
   procedure Delay_Task (Task_Number : Task_Id; Ticks : Word)
     with Global => (In_Out => Scheduler),
          Post => (if Ticks /= 0 then not Is_Ready (Task_Number));
   procedure Wait (Task_Number : Task_Id; Port : Port_Id)
     with Global => (Input => Ports, In_Out => Scheduler),
          Post => (if not Can_Read (Task_Number, Port) then
                     not Is_Ready (Task_Number))
            and (if Is_Ready (Task_Number)'Old
                    and not Can_Read (Task_Number, Port)
                 then Waiting_On (Task_Number, Port));
   procedure Tick (Elapsed : Word := 1)
     with Global => (In_Out => Scheduler),
          Post => Clock = Clock'Old + Elapsed;

   function Send (Port : Port_Id; Message : Payload) return Boolean
     with Global => (In_Out => (Ports, Scheduler)), Side_Effects,
          Post => Send'Result = (Peek (Port)'Old = No_Message)
            and (Peek (Port)'Old = No_Message
                 or Peek (Port) = Peek (Port)'Old)
            and (if Send'Result then
                   Peek (Port) = Message and then Recipient (Port) = Idle
                   and then (for all Task_Number in Task_Id =>
                               not Waiting_On (Task_Number, Port)));
   function Receive (Port : Port_Id) return Word
     with Global => (In_Out => Ports), Side_Effects,
          Contract_Cases =>
            (Recipient (Port) = Idle =>
               Receive'Result = Peek (Port)'Old and Peek (Port) = No_Message,
             others => Receive'Result = No_Message
               and Peek (Port) = Peek (Port)'Old);

   function Allocate
     (Task_Number : Task_Id; Value : Payload) return Object_Handle
     with Global => (Input => Scheduler, In_Out => Pool), Side_Effects,
          Post => (if Allocate'Result /= No_Object then
                     Load (Task_Number, Allocate'Result) = Value);
   procedure Release (Task_Number : Task_Id; Object : Object_Handle)
     with Global => (In_Out => Pool),
          Post => Load (Task_Number, Object) = No_Message;
   function Send_Object
     (From, To : Task_Id; Port : Port_Id; Object : Object_Handle)
      return Boolean
     with Global => (In_Out => (Scheduler, Ports, Pool)), Side_Effects,
          Post => (if Send_Object'Result then
                     Peek (Port) = Word (Object)
                     and then Recipient (Port) = To
                     and then Load (To, Object) /= No_Message
                     and then (if To /= From then
                                 Load (From, Object) = No_Message));
   function Receive_Object (Task_Number : Task_Id; Port : Port_Id)
                            return Object_Handle
     with Global => (In_Out => Ports), Side_Effects,
          Contract_Cases =>
            (Recipient (Port) = Task_Number and Peek (Port) /= No_Message =>
               Peek (Port) = No_Message and Recipient (Port) = Idle
               and Word (Receive_Object'Result) = Peek (Port)'Old,
             others => Receive_Object'Result = No_Object
               and Peek (Port) = Peek (Port)'Old);
end AdaPX_RT;
