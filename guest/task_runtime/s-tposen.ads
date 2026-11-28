--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-tposen.ads.
--  Retained single-entry declarations and changed the private state.
--
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.

with Ada.Exceptions;

package System.Tasking.Protected_Objects.Single_Entry is
   pragma Elaborate_Body;

   type Protection_Entry is limited private;
   type Protection_Entry_Access is access all Protection_Entry;
   type Entry_Body_Access is access constant Entry_Body;

   procedure Initialize_Protection_Entry
     (Object           : Protection_Entry_Access;
      Ceiling_Priority : Integer;
      Compiler_Info    : Address;
      Entry_Body       : Entry_Body_Access);
   procedure Lock_Entry (Object : Protection_Entry_Access);
   procedure Lock_Read_Only_Entry (Object : Protection_Entry_Access);
   procedure Unlock_Entry (Object : Protection_Entry_Access);
   procedure Service_Entry (Object : Protection_Entry_Access);
   procedure Protected_Single_Entry_Call
     (Object : Protection_Entry_Access; Uninterpreted_Data : Address);
   procedure Exceptional_Complete_Single_Entry_Body
     (Object : Protection_Entry_Access; Ex : Ada.Exceptions.Exception_Id);
   function Protected_Count_Entry (Object : Protection_Entry) return Natural;

private
   type Protection_Entry is limited record
      Common : aliased Protection;
      Compiler_Info : Address := Null_Address;
      Body_Descriptor : Entry_Body_Access;
      Waiter : Integer := -1;
      Granted : Boolean := False;
   end record;
end System.Tasking.Protected_Objects.Single_Entry;
