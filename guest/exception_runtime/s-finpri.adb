--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 2023-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-finpri.adb.
--  GCC source: https://gcc.gnu.org/git/ (releases/gcc-16.1.0).
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.
--  Implemented finalization using AdaPX master and collection state.

with Ada.Exceptions;
with Ada.Unchecked_Conversion;

package body System.Finalization_Primitives is
   use Ada.Exceptions;
   use Storage_Elements;

   procedure Raise_From_Controlled_Operation (X : Exception_Occurrence)
     with Import, Convention => Ada,
          External_Name => "__gnat_raise_from_controlled_operation";

   procedure Save_Library_Failure (X : Exception_Occurrence)
     with Import, Convention => Ada,
          External_Name => "__adapx_save_library_failure";

   function To_Node is new Ada.Unchecked_Conversion
     (Address, Collection_Node_Ptr);

   procedure Detach (Node : not null Collection_Node_Ptr);

   procedure Attach_Object_To_Node
     (Object_Address : Address;
      Finalize_Address : not null Finalize_Address_Ptr;
      Node : in out Master_Node)
   is
   begin
      Node.Object := Object_Address;
      Node.Callback := Finalize_Address;
   end Attach_Object_To_Node;

   procedure Chain_Node_To_Master
     (Node : not null Master_Node_Ptr; Master : in out Finalization_Master)
   is
   begin
      Node.Next := Master.Head;
      Master.Head := Node;
   end Chain_Node_To_Master;

   procedure Attach_Object_To_Master
     (Object_Address : Address;
      Finalize_Address : not null Finalize_Address_Ptr;
      Node : not null Master_Node_Ptr;
      Master : in out Finalization_Master)
   is
   begin
      Attach_Object_To_Node (Object_Address, Finalize_Address, Node.all);
      Chain_Node_To_Master (Node, Master);
   end Attach_Object_To_Master;

   procedure Suppress_Object_Finalize_At_End (Node : in out Master_Node) is
   begin
      Node.Object := Null_Address;
   end Suppress_Object_Finalize_At_End;

   procedure Finalize_Object
     (Node : in out Master_Node; Finalize_Address : Finalize_Address_Ptr)
   is
      Object : constant Address := Node.Object;
   begin
      if Object /= Null_Address then
         Suppress_Object_Finalize_At_End (Node);
         Finalize_Address (Object);
      end if;
   end Finalize_Object;

   procedure Finalize_Master (Master : in out Finalization_Master) is
      Failure : Exception_Occurrence;
      Failed : Boolean := False;
   begin
      while Master.Head /= null loop
         declare
            Node : constant Master_Node_Ptr := Master.Head;
         begin
            Master.Head := Node.Next;
            if Master.Exceptions_OK then
               begin
                  Finalize_Object (Node.all, Node.Callback);
               exception
                  when X : others =>
                     if not Failed then
                        Failed := True;
                        Save_Occurrence (Failure, X);
                     end if;
               end;
            else
               Finalize_Object (Node.all, Node.Callback);
            end if;
         end;
      end loop;
      if Failed then
         if Master.Library_Level then
            Save_Library_Failure (Failure);
         elsif Master.Extra_Info then
            Raise_From_Controlled_Operation (Failure);
         else
            raise Program_Error with "finalization raised an exception";
         end if;
      end if;
   end Finalize_Master;

   procedure Initialize (Collection : in out Finalization_Collection) is
   begin
      Collection.Head := null;
      Collection.Finalizing := False;
   end Initialize;

   procedure Attach_Object_To_Collection
     (Object_Address : Address;
      Finalize_Address : not null Finalize_Address_Ptr;
      Collection : in out Finalization_Collection)
   is
      Node : constant Collection_Node_Ptr :=
        To_Node (Object_Address - Header_Size);
   begin
      if Collection.Finalizing then
         raise Program_Error with "allocation into a finalizing collection";
      end if;
      Node.all := (Callback => Finalize_Address,
                   Owner => Collection'Unrestricted_Access,
                   Previous => null,
                   Next => Collection.Head);
      if Collection.Head /= null then
         Collection.Head.Previous := Node;
      end if;
      Collection.Head := Node;
   end Attach_Object_To_Collection;

   procedure Detach (Node : not null Collection_Node_Ptr) is
   begin
      if Node.Owner = null then
         return;
      end if;
      if Node.Previous = null then
         Node.Owner.Head := Node.Next;
      else
         Node.Previous.Next := Node.Next;
      end if;
      if Node.Next /= null then
         Node.Next.Previous := Node.Previous;
      end if;
      Node.Owner := null;
   end Detach;

   procedure Detach_Object_From_Collection (Object_Address : Address) is
   begin
      Detach (To_Node (Object_Address - Header_Size));
   end Detach_Object_From_Collection;

   procedure Finalize (Collection : in out Finalization_Collection) is
      Failure : Exception_Occurrence;
      Failed : Boolean := False;
   begin
      if Collection.Finalizing then
         return;
      end if;
      Collection.Finalizing := True;
      while Collection.Head /= null loop
         declare
            Node : constant Collection_Node_Ptr := Collection.Head;
         begin
            Detach (Node);
            Node.Callback (Node.all'Address + Header_Size);
         exception
            when X : others =>
               if not Failed then
                  Failed := True;
                  Save_Occurrence (Failure, X);
               end if;
         end;
      end loop;
      if Failed then
         Raise_From_Controlled_Operation (Failure);
      end if;
   end Finalize;
end System.Finalization_Primitives;
