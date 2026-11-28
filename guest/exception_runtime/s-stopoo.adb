--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 2009-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-stopoo.adb.
--  GCC source: https://gcc.gnu.org/git/ (releases/gcc-16.1.0).
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.
--  Used Storage_Elements.Storage_Count for the forwarding procedures.

package body System.Storage_Pools is
   procedure Allocate_Any
     (Pool : in out Root_Storage_Pool'Class;
      Storage_Address : out Address;
      Size_In_Storage_Elements, Alignment : Storage_Elements.Storage_Count)
   is
   begin
      Allocate (Pool, Storage_Address, Size_In_Storage_Elements, Alignment);
   end Allocate_Any;

   procedure Deallocate_Any
     (Pool : in out Root_Storage_Pool'Class;
      Storage_Address : Address;
      Size_In_Storage_Elements, Alignment : Storage_Elements.Storage_Count)
   is
   begin
      Deallocate (Pool, Storage_Address, Size_In_Storage_Elements, Alignment);
   end Deallocate_Any;
end System.Storage_Pools;
