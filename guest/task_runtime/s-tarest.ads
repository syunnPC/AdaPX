--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-tarest.ads.
--  Retained task-creation declarations and added AdaPX worker entry.
--
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.

with System.Parameters;
with System.Secondary_Stack;
with System.Task_Info;

package System.Tasking.Restricted.Stages is
   pragma Elaborate_Body;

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
      Created_Task      : Task_Id);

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
      Created_Task      : Task_Id);

   procedure Activate_Restricted_Tasks
     (Chain_Access : Activation_Chain_Access);
   procedure Activate_All_Tasks_Sequential
     with Export, Convention => C,
          External_Name => "__gnat_activate_all_tasks";
   procedure Complete_Restricted_Activation;
   procedure Complete_Restricted_Task;
   function Restricted_Terminated (T : Task_Id) return Boolean;
   procedure Finalize_Global_Tasks;

   procedure Run_Worker (Worker : Positive) with No_Return;
end System.Tasking.Restricted.Stages;
