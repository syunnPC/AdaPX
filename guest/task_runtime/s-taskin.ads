--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-taskin.ads.
--  Kept call modes and supplied AdaPX task and activation records.
--
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.

package System.Tasking is
   pragma Preelaborate;
   Unspecified_Priority : constant Integer := -1;
   Unspecified_CPU : constant := -1;
   type Call_Modes is
     (Simple_Call, Conditional_Call, Asynchronous_Call, Timed_Call);
   type Task_Entry_Index is new Natural;

   type Ada_Task_Control_Block (Entry_Num : Natural) is limited record
      Worker : Natural := 0;
   end record;
   type Task_Id is access all Ada_Task_Control_Block;
   type Task_Procedure_Access is access procedure (Arg : Address);
   pragma Convention (C, Task_Procedure_Access);
   type Access_Boolean is access all Boolean;

   type Activation_Chain is limited record
      Workers : Natural := 0;
   end record;
   type Activation_Chain_Access is access all Activation_Chain;
end System.Tasking;
