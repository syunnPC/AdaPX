--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-tpobop.ads.
--  Kept the compiler's protected call interface and pruned operations.
--
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.

with Ada.Exceptions;
with System.Tasking.Protected_Objects.Entries;

package System.Tasking.Protected_Objects.Operations is
   pragma Elaborate_Body;

   type Communication_Block is null record;

   procedure Protected_Entry_Call
     (Object             : Entries.Protection_Entries_Access;
      E                  : Protected_Entry_Index;
      Uninterpreted_Data : System.Address;
      Mode               : Call_Modes;
      Block              : out Communication_Block);

   procedure Service_Entries (Object : Entries.Protection_Entries_Access);
   procedure Complete_Entry_Body (Object : Entries.Protection_Entries_Access);

   procedure Exceptional_Complete_Entry_Body
     (Object : Entries.Protection_Entries_Access;
      Ex     : Ada.Exceptions.Exception_Id);

   function Protected_Count
     (Object : Entries.Protection_Entries;
      E      : Protected_Entry_Index) return Natural;
end System.Tasking.Protected_Objects.Operations;
