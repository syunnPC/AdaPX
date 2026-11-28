--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-tpoben.ads.
--  Kept compiler-facing entry types and supplied AdaPX queue state.
--
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.

package System.Tasking.Protected_Objects.Entries is
   pragma Elaborate_Body;

   subtype Positive_Protected_Entry_Index is
     Protected_Entry_Index range 1 .. Protected_Entry_Index'Last;

   type Find_Body_Index_Access is access
     function
       (O : System.Address;
        E : Protected_Entry_Index)
        return Protected_Entry_Index;

   type Protected_Entry_Body_Array is
     array (Positive_Protected_Entry_Index range <>) of Entry_Body;
   type Protected_Entry_Body_Access is access constant
     Protected_Entry_Body_Array;
   type Protected_Entry_Queue_Max_Array is
     array (Positive_Protected_Entry_Index range <>) of Natural;
   type Protected_Entry_Queue_Max_Access is access constant
     Protected_Entry_Queue_Max_Array;

   type Ticket is mod 2 ** 16;
   Max_Callers : constant := 9;
   type Protection_Entries (Num_Entries : Protected_Entry_Index)
   is limited record
      Common : aliased Protection;
      Compiler_Info : Address := Null_Address;
      Body_Table : Protected_Entry_Body_Access;
      Maximum : Natural range 0 .. Max_Callers := Max_Callers;
      Waiting : Natural range 0 .. Max_Callers := 0 with Volatile;
      First : Ticket := 0;
      Next : Ticket := 0;
      Granted : Boolean := False;
   end record;
   type Protection_Entries_Access is access all Protection_Entries;

   procedure Initialize_Protection_Entries
     (Object            : Protection_Entries_Access;
      Ceiling_Priority  : Integer;
      Compiler_Info     : Address;
      Entry_Queue_Maxes : Protected_Entry_Queue_Max_Access;
      Entry_Bodies      : Protected_Entry_Body_Access;
      Find_Body_Index   : Find_Body_Index_Access);
   procedure Lock_Entries (Object : Protection_Entries_Access);
   procedure Lock_Read_Only_Entries (Object : Protection_Entries_Access);
   procedure Unlock_Entries (Object : Protection_Entries_Access);
end System.Tasking.Protected_Objects.Entries;
