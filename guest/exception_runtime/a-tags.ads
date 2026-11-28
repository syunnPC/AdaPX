--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's a-tags.ads.
--  GCC source: https://gcc.gnu.org/git/ (releases/gcc-16.1.0).
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.
--  Reduced the interface and kept the GNAT dispatch and type metadata layouts.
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

with System;
with System.Storage_Elements;

package Ada.Tags with Preelaborate is
   type Tag is private with Preelaborable_Initialization;
   No_Tag : constant Tag;

   function Expanded_Name (T : Tag) return String;
   function External_Tag (T : Tag) return String;
   function Parent_Tag (T : Tag) return Tag;
   function Is_Abstract (T : Tag) return Boolean;
   function Is_Descendant_At_Same_Level
     (Descendant, Ancestor : Tag) return Boolean;

   Tag_Error : exception;

private
   package SSE renames System.Storage_Elements;
   use type SSE.Storage_Offset;

   --  GNAT's expander constructs these dispatch and type metadata records.
   subtype C_String is String (1 .. Positive'Last);
   pragma Suppress_Initialization (C_String);
   type Cstring_Ptr is access all C_String;
   pragma No_Strict_Aliasing (Cstring_Ptr);
   type Addr_Ptr is access all System.Address;

   type Prim_Ptr is access procedure;
   type Address_Array is array (Positive range <>) of Prim_Ptr;
   pragma Suppress_Initialization (Address_Array);
   subtype Dispatch_Table is Address_Array (1 .. 1);

   type Tag is access all Dispatch_Table;
   pragma No_Strict_Aliasing (Tag);
   No_Tag : constant Tag := null;
   type Tag_Ptr is access all Tag;
   type Interface_Tag is access all Dispatch_Table;
   type Tag_Table is array (Natural range <>) of Tag;

   type Offset_To_Top_Function_Ptr is
     access function (This : System.Address) return SSE.Storage_Offset;

   type Interface_Data_Element is record
      Iface_Tag : Tag;
      Static_Offset_To_Top : Boolean;
      Offset_To_Top_Value : SSE.Storage_Offset;
      Offset_To_Top_Func : Offset_To_Top_Function_Ptr;
      Secondary_DT : Tag;
   end record;
   type Interfaces_Array is array (Natural range <>) of Interface_Data_Element;
   type Interface_Data (Nb_Ifaces : Positive) is record
      Ifaces_Table : Interfaces_Array (1 .. Nb_Ifaces);
   end record;
   type Interface_Data_Ptr is access all Interface_Data;

   type Prim_Op_Kind is
     (POK_Function, POK_Procedure, POK_Protected_Entry, POK_Protected_Function,
      POK_Protected_Procedure, POK_Task_Entry, POK_Task_Function,
      POK_Task_Procedure);
   type Select_Specific_Data_Element is record
      Index : Positive;
      Kind : Prim_Op_Kind;
   end record;
   type Select_Specific_Data_Array is
     array (Positive range <>) of Select_Specific_Data_Element;
   type Select_Specific_Data (Nb_Prim : Positive) is record
      SSD_Table : Select_Specific_Data_Array (1 .. Nb_Prim);
   end record;
   type Select_Specific_Data_Ptr is access all Select_Specific_Data;

   type Size_Ptr is
     access function (A : System.Address) return Long_Long_Integer;
   type Type_Specific_Data (Idepth : Natural) is record
      Access_Level : Natural;
      Alignment : Natural;
      Transportable : Boolean;
      Needs_Finalization : Boolean;
      Is_Abstract : Boolean;
      Expanded_Name : Cstring_Ptr;
      External_Tag : Cstring_Ptr;
      HT_Link : Tag_Ptr;
      Size_Func : Size_Ptr;
      Interfaces_Table : Interface_Data_Ptr;
      SSD : Select_Specific_Data_Ptr;
      Tags_Table : Tag_Table (0 .. Idepth);
   end record;
   type Type_Specific_Data_Ptr is access all Type_Specific_Data;
   pragma No_Strict_Aliasing (Type_Specific_Data_Ptr);

   type Signature_Kind is (Unknown, Primary_DT, Secondary_DT);
   type Tagged_Kind is
     (TK_Abstract_Limited_Tagged, TK_Abstract_Tagged, TK_Limited_Tagged,
      TK_Protected, TK_Tagged, TK_Task);
   type Dispatch_Table_Wrapper (Num_Prims : Natural) is record
      Signature : Signature_Kind;
      Tag_Kind : Tagged_Kind;
      Predef_Prims : System.Address;
      Offset_To_Top : SSE.Storage_Offset;
      TSD : System.Address;
      Prims_Ptr : aliased Address_Array (1 .. Num_Prims);
   end record;
   type Dispatch_Table_Ptr is access all Dispatch_Table_Wrapper;
   pragma No_Strict_Aliasing (Dispatch_Table_Ptr);
   type No_Dispatch_Table_Wrapper is record
      NDT_TSD : System.Address;
      NDT_Prims_Ptr : Natural;
   end record;

   Address_Bytes : constant SSE.Storage_Count :=
     Standard'Address_Size / System.Storage_Unit;
   DT_Predef_Prims_Size : constant SSE.Storage_Count := Address_Bytes;
   DT_Offset_To_Top_Size : constant SSE.Storage_Count := Address_Bytes;
   DT_Typeinfo_Ptr_Size : constant SSE.Storage_Count := Address_Bytes;
   DT_Offset_To_Top_Offset : constant SSE.Storage_Count := 2 * Address_Bytes;
   DT_Predef_Prims_Offset : constant SSE.Storage_Count := 3 * Address_Bytes;

   Max_Predef_Prims : constant Positive := 16;
   subtype Predef_Prims_Table is Address_Array (1 .. Max_Predef_Prims);
   type Predef_Prims_Table_Ptr is access all Predef_Prims_Table;

   function DT (T : Tag) return Dispatch_Table_Ptr;
   function CW_Membership (Obj_Tag, Typ_Tag : Tag) return Boolean;
   function Needs_Finalization (T : Tag) return Boolean;
   function Parent_Size
     (Obj : System.Address; T : Tag) return SSE.Storage_Count;
end Ada.Tags;
