--  SPDX-License-Identifier: Apache-2.0

with Ada.Exceptions;

package body System.Tasking.Restricted.Stages is
   type Half is mod 2 ** 16;
   type Word is mod 2 ** 32;
   type Byte is mod 2 ** 8;

   function Role return Word
     with Import, Convention => C, External_Name => "adapx_process_role";
   procedure Delay_Process (Ticks : Half)
     with Import, Convention => C, External_Name => "adapx_delay_process";
   procedure Park (Port : Half)
     with Import, Convention => C, External_Name => "adapx_send_process";
   procedure Receive (Port : Half)
     with Import, Convention => C, External_Name => "adapx_receive";
   procedure Set_Priority (Worker : Half; Queuing : Word)
     with Import, Convention => C,
          External_Name => "adapx_task_set_priority";
   function Try_Receive (Port : Half) return Byte
     with Import, Convention => C,
          External_Name => "adapx_conditional_receive";
   procedure Invoke (Body_Call : Task_Procedure_Access; Argument : Address)
     with Import, Convention => C, External_Name => "adapx_task_invoke";

   procedure Report_Failure (Worker : Word; Id : Ada.Exceptions.Exception_Id)
     with Import, Convention => C,
          External_Name => "adapx_task_report_failure";

   subtype Worker_Id is Positive range 1 .. 8;
   type Phase is
     (Registered, Pending, Active, Terminated, Failed, Activation_Failed);
   type Task_Start is record
      Body_Call : Task_Procedure_Access;
      Argument  : Address;
      Elaborated : Access_Boolean;
      State     : Phase := Registered with Volatile;
   end record;
   Tasks : array (Worker_Id) of Task_Start;
   Registered_Tasks : Natural range 0 .. Worker_Id'Last := 0;
   Received_Exits : Natural range 0 .. Worker_Id'Last := 0;
   Exit_Port : constant Half := 4 * 23;
   Dispatch_Port : constant Half := 4 * 24;
   Poll_Ticks : constant Half := 8_192;

   procedure Register_Task
     (State : Task_Procedure_Access; Argument : Address;
      Elaborated : Access_Boolean; Priority : Integer; T : Task_Id);
   procedure Register_Task
     (State : Task_Procedure_Access; Argument : Address;
      Elaborated : Access_Boolean; Priority : Integer; T : Task_Id)
   is
      Rank : constant Integer :=
        (if Priority = Unspecified_Priority then Default_Priority
         else Priority);
   begin
      if Registered_Tasks = Worker_Id'Last or else Role /= 0 then
         raise Storage_Error;
      end if;
      if Rank not in System.Priority then
         raise Program_Error;
      end if;
      declare
         Worker : constant Worker_Id := Registered_Tasks + 1;
      begin
         Tasks (Worker).Body_Call := State;
         Tasks (Worker).Argument := Argument;
         Tasks (Worker).Elaborated := Elaborated;
         Set_Priority (Half (Worker), Word (Rank) * 65_536);
         T.Worker := Worker;
         Registered_Tasks := Worker;
      end;
   end Register_Task;

   procedure Create_Restricted_Task
     (Priority          : Integer;
      Stack_Address     : Address;
      Stack_Size        : Parameters.Size_Type;
      Sec_Stack_Address : Secondary_Stack.SS_Stack_Ptr;
      Sec_Stack_Size    : Parameters.Size_Type;
      Task_Info         : System.Task_Info.Task_Info_Type;
      CPU               : Integer;
      State             : Task_Procedure_Access;
      Discriminants     : Address;
      Elaborated        : Access_Boolean;
      Chain             : in out Activation_Chain;
      Task_Image        : String;
      Created_Task      : Task_Id)
   is
      pragma Unreferenced
        (Stack_Address, Stack_Size, Sec_Stack_Address,
         Sec_Stack_Size, Task_Info, Task_Image);
   begin
      if CPU /= Unspecified_CPU then
         raise Program_Error;
      end if;
      Register_Task (State, Discriminants, Elaborated, Priority, Created_Task);
      Chain.Workers := Chain.Workers + 2 ** Created_Task.Worker;
   end Create_Restricted_Task;

   procedure Create_Restricted_Task_Sequential
     (Priority          : Integer;
      Stack_Address     : Address;
      Stack_Size        : Parameters.Size_Type;
      Sec_Stack_Address : Secondary_Stack.SS_Stack_Ptr;
      Sec_Stack_Size    : Parameters.Size_Type;
      Task_Info         : System.Task_Info.Task_Info_Type;
      CPU               : Integer;
      State             : Task_Procedure_Access;
      Discriminants     : Address;
      Elaborated        : Access_Boolean;
      Task_Image        : String;
      Created_Task      : Task_Id)
   is
      pragma Unreferenced
        (Stack_Address, Stack_Size, Sec_Stack_Address,
         Sec_Stack_Size, Task_Info, Task_Image);
   begin
      if CPU /= Unspecified_CPU then
         raise Program_Error;
      end if;
      Register_Task (State, Discriminants, Elaborated, Priority, Created_Task);
   end Create_Restricted_Task_Sequential;

   procedure Observe_Exit;
   procedure Observe_Exit is
      Terminated_Tasks : Natural := 0;
   begin
      Received_Exits := Received_Exits + 1;
      for Worker in 1 .. Registered_Tasks loop
         if Tasks (Worker).State >= Terminated then
            Terminated_Tasks := Terminated_Tasks + 1;
         end if;
      end loop;
      if Received_Exits > Terminated_Tasks then
         raise Tasking_Error;
      end if;
   end Observe_Exit;

   procedure Activate (Mask : Natural);
   procedure Activate (Mask : Natural) is
      Failed_Activation : Boolean := False;
   begin
      for Worker in 1 .. Registered_Tasks loop
         if (Mask / 2 ** Worker) mod 2 = 1 then
            if not Tasks (Worker).Elaborated.all then
               raise Program_Error;
            end if;
            Tasks (Worker).State := Pending;
         end if;
      end loop;
      for Worker in 1 .. Registered_Tasks loop
         if (Mask / 2 ** Worker) mod 2 = 1 then
            while Tasks (Worker).State < Active loop
               while Try_Receive (Exit_Port) /= 0 loop
                  Observe_Exit;
               end loop;
               Delay_Process (Poll_Ticks);
            end loop;
            Failed_Activation := Failed_Activation
              or else Tasks (Worker).State = Activation_Failed;
         end if;
      end loop;
      if Failed_Activation then
         raise Tasking_Error;
      end if;
   end Activate;

   procedure Activate_Restricted_Tasks
     (Chain_Access : Activation_Chain_Access)
   is
   begin
      Activate (Chain_Access.Workers);
      Chain_Access.Workers := 0;
   end Activate_Restricted_Tasks;

   procedure Activate_All_Tasks_Sequential is
   begin
      Activate (2 ** (Registered_Tasks + 1) - 2);
   end Activate_All_Tasks_Sequential;

   procedure Complete_Restricted_Activation is
   begin
      Tasks (Worker_Id (Role)).State := Active;
   end Complete_Restricted_Activation;

   procedure Complete_Restricted_Task is null;

   function Restricted_Terminated (T : Task_Id) return Boolean is
     (Tasks (T.Worker).State >= Terminated);

   procedure Finalize_Global_Tasks is
   begin
      while Received_Exits < Registered_Tasks loop
         Receive (Exit_Port);
         Observe_Exit;
      end loop;
   end Finalize_Global_Tasks;

   procedure Run_Worker (Worker : Positive) is
   begin
      Park (Dispatch_Port);
      while Tasks (Worker).State = Registered loop
         Delay_Process (Poll_Ticks);
      end loop;
      begin
         Invoke (Tasks (Worker).Body_Call, Tasks (Worker).Argument);
         Tasks (Worker).State := Terminated;
      exception
         when Occurrence : others =>
            Report_Failure
              (Word (Worker),
               Ada.Exceptions.Exception_Identity (Occurrence));
            Tasks (Worker).State :=
              (if Tasks (Worker).State = Active then Failed
               else Activation_Failed);
      end;
      loop
         Park (Exit_Port);
      end loop;
   end Run_Worker;
end System.Tasking.Restricted.Stages;
