--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 2023-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-finpri.ads.
--  GCC source: https://gcc.gnu.org/git/ (releases/gcc-16.1.0).
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.
--  Reduced the compiler-facing finalization interface.

with System.Storage_Elements;

package System.Finalization_Primitives with Preelaborate is
   type Finalize_Address_Ptr is access procedure (Obj : Address);
   type Master_Node is private;
   type Master_Node_Ptr is access all Master_Node;
   for Master_Node_Ptr'Storage_Size use 0;

   type Finalization_Master
     (Exceptions_OK, Extra_Info, Library_Level : Boolean) is limited private;

   procedure Attach_Object_To_Master
     (Object_Address : Address;
      Finalize_Address : not null Finalize_Address_Ptr;
      Node : not null Master_Node_Ptr;
      Master : in out Finalization_Master);

   procedure Attach_Object_To_Node
     (Object_Address : Address;
      Finalize_Address : not null Finalize_Address_Ptr;
      Node : in out Master_Node);

   procedure Chain_Node_To_Master
     (Node : not null Master_Node_Ptr; Master : in out Finalization_Master);

   procedure Finalize_Master (Master : in out Finalization_Master);

   procedure Finalize_Object
     (Node : in out Master_Node; Finalize_Address : Finalize_Address_Ptr);

   procedure Suppress_Object_Finalize_At_End (Node : in out Master_Node);

   type Finalization_Collection is limited private
     with Finalizable => (Initialize => Initialize,
                          Finalize => Finalize,
                          Relaxed_Finalization => Standard.False);
   type Finalization_Collection_Ptr is access all Finalization_Collection;
   for Finalization_Collection_Ptr'Storage_Size use 0;

   procedure Initialize (Collection : in out Finalization_Collection);
   procedure Finalize (Collection : in out Finalization_Collection);

   procedure Attach_Object_To_Collection
     (Object_Address : Address;
      Finalize_Address : not null Finalize_Address_Ptr;
      Collection : in out Finalization_Collection);

   procedure Detach_Object_From_Collection (Object_Address : Address);
   function Header_Alignment return Storage_Elements.Storage_Count;
   function Header_Size return Storage_Elements.Storage_Count;

private
   use type Storage_Elements.Storage_Offset;

   type Master_Node is record
      Callback : Finalize_Address_Ptr := null;
      Object : Address := Null_Address;
      Next : Master_Node_Ptr := null;
   end record;

   type Finalization_Master
     (Exceptions_OK, Extra_Info, Library_Level : Boolean) is limited record
      Head : Master_Node_Ptr := null;
   end record;

   type Collection_Node;
   type Collection_Node_Ptr is access all Collection_Node;
   for Collection_Node_Ptr'Storage_Size use 0;

   type Collection_Node is record
      Callback : Finalize_Address_Ptr;
      Owner : Finalization_Collection_Ptr;
      Previous, Next : Collection_Node_Ptr;
   end record;

   type Finalization_Collection is limited record
      Head : Collection_Node_Ptr;
      Finalizing : Boolean;
   end record;

   function Header_Alignment return Storage_Elements.Storage_Count
   is (Collection_Node'Alignment);

   function Header_Size return Storage_Elements.Storage_Count
   is (Collection_Node'Object_Size / Storage_Unit);
end System.Finalization_Primitives;
