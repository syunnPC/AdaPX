--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-stopoo.ads.
--  GCC source: https://gcc.gnu.org/git/ (releases/gcc-16.1.0).
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.
--  Reduced storage pool declarations and used the guest storage-count subtype.
--
--  The GCC copyright and license apply to the private part.
--  The public declarations are derived from the Ada Reference Manual.
--
--  Ada Reference Manual - Language and Standard Libraries
--
--  Copyright © 1992, 1993, 1994, 1995, Intermetrics, Inc.
--
--  This copyright is assigned to the U.S. Government. All rights reserved.
--
--  This document may be copied, in whole or in part, in any form or by any
--  means, as is or with alterations, provided that (1) alterations are
--  clearly marked as alterations and (2) this copyright notice is included
--  unmodified in any copy. Compiled copies of standard library units and
--  examples need not contain this copyright notice so long as the notice is
--  included in all copies of source code and documentation.

with Ada.Finalization;
with System.Storage_Elements;

package System.Storage_Pools with Pure is
   type Root_Storage_Pool is abstract
     new Ada.Finalization.Limited_Controlled with private
     with Preelaborable_Initialization;

   procedure Allocate
     (Pool : in out Root_Storage_Pool;
      Storage_Address : out Address;
      Size_In_Storage_Elements, Alignment : Storage_Elements.Storage_Count)
     is abstract;
   procedure Deallocate
     (Pool : in out Root_Storage_Pool;
      Storage_Address : Address;
      Size_In_Storage_Elements, Alignment : Storage_Elements.Storage_Count)
     is abstract;
   function Storage_Size (Pool : Root_Storage_Pool)
     return Storage_Elements.Storage_Count is abstract;

private
   type Root_Storage_Pool is abstract
     new Ada.Finalization.Limited_Controlled with null record;
   type Root_Storage_Pool_Ptr is access all Root_Storage_Pool'Class;
   for Root_Storage_Pool_Ptr'Storage_Size use 0;

   procedure Allocate_Any
     (Pool : in out Root_Storage_Pool'Class;
      Storage_Address : out Address;
      Size_In_Storage_Elements, Alignment : Storage_Elements.Storage_Count);
   procedure Deallocate_Any
     (Pool : in out Root_Storage_Pool'Class;
      Storage_Address : Address;
      Size_In_Storage_Elements, Alignment : Storage_Elements.Storage_Count);
end System.Storage_Pools;
