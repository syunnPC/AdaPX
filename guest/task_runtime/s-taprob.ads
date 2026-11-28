--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-taprob.ads.
--  Retained the entry descriptors and replaced the protection state.
--
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.

package System.Tasking.Protected_Objects with Preelaborate is
   type Entry_Index is range 0 .. 1;
   subtype Protected_Entry_Index is Entry_Index range 0 .. 1;

   type Barrier_Function_Pointer is access
     function (O : Address; E : Protected_Entry_Index) return Boolean;
   type Entry_Action_Pointer is access
     procedure (O, P : Address; E : Protected_Entry_Index);

   type Entry_Body is record
      Barrier : Barrier_Function_Pointer;
      Action  : Entry_Action_Pointer;
   end record;

   type Protection is limited private;
   type Protection_Access is access all Protection;
   Null_PO : constant Protection_Access := null;

   procedure Initialize_Protection
     (Object : Protection_Access; Ceiling_Priority : Integer);
   procedure Lock (Object : Protection_Access);
   procedure Lock_Read_Only (Object : Protection_Access);
   procedure Unlock (Object : Protection_Access);

private
   type Protection is limited record
      Held : Integer := 0 with Volatile;
   end record;
end System.Tasking.Protected_Objects;
