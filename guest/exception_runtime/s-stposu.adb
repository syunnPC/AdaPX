--  SPDX-License-Identifier: Apache-2.0

with Ada.Exceptions;
with System.Secondary_Stack;

package body System.Storage_Pools.Subpools is
   use System.Storage_Elements;
   use Ada.Exceptions;

   procedure Layout
     (Size, Alignment : in out Storage_Count; Prefix : out Storage_Count;
      Controlled : Boolean);

   function Header_Size_With_Padding (Alignment : Storage_Count)
      return Storage_Count
   is
      Header : constant Storage_Count := Finalization.Header_Size;
   begin
      return (Header + Alignment - 1) / Alignment * Alignment;
   end Header_Size_With_Padding;

   procedure Layout
     (Size, Alignment : in out Storage_Count; Prefix : out Storage_Count;
      Controlled : Boolean)
   is
   begin
      Prefix := 0;
      if Controlled then
         Prefix := Header_Size_With_Padding (Alignment);
         if Size > Storage_Count'Last - Prefix then
            raise Storage_Error with "controlled allocation size";
         end if;
         Size := Size + Prefix;
         Alignment := Storage_Count'Max
           (Alignment, Finalization.Header_Alignment);
      end if;
   end Layout;

   procedure Adjust_Controlled_Dereference
     (Addr : in out Address; Storage_Size : in out Storage_Count;
      Alignment : Storage_Count)
   is
      Prefix : constant Storage_Count := Header_Size_With_Padding (Alignment);
   begin
      Addr := Addr - Prefix;
      Storage_Size := Storage_Size + Prefix;
   end Adjust_Controlled_Dereference;

   procedure Allocate_Any_Controlled
     (Pool : in out Root_Storage_Pool'Class;
      Named_Subpool : Subpool_Handle;
      Collection : in out Finalization.Finalization_Collection_Ptr;
      Addr : out Address;
      Storage_Size, Alignment : Storage_Count;
      Is_Controlled, On_Subpool : Boolean)
   is
      Size : Storage_Count := Storage_Size;
      Aligned : Storage_Count := Alignment;
      Prefix : Storage_Count;
      Subpool : Subpool_Handle := Named_Subpool;
   begin
      Layout (Size, Aligned, Prefix, Is_Controlled);
      if Pool in Root_Storage_Pool_With_Subpools'Class then
         declare
            Parent : Root_Storage_Pool_With_Subpools'Class renames
              Root_Storage_Pool_With_Subpools'Class (Pool);
         begin
            if Subpool = null then
               Subpool := Default_Subpool_For_Pool (Parent);
            end if;
            if Subpool.Owner /= Parent'Unrestricted_Access then
               raise Program_Error with "subpool belongs to another pool";
            end if;
            Collection := Subpool.Collection'Unchecked_Access;
            Allocate_From_Subpool (Parent, Addr, Size, Aligned, Subpool);
         end;
      else
         if On_Subpool or else Subpool /= null then
            raise Program_Error with "pool does not support named subpools";
         end if;
         Allocate (Pool, Addr, Size, Aligned);
      end if;
      Addr := Addr + Prefix;
   end Allocate_Any_Controlled;

   procedure SS_Allocate_Any_Controlled
     (Addr : out Address;
      Storage_Size, Alignment : Storage_Count;
      Is_Controlled : Boolean)
   is
      Size : Storage_Count := Storage_Size;
      Aligned : Storage_Count := Alignment;
      Prefix : Storage_Count;
   begin
      Layout (Size, Aligned, Prefix, Is_Controlled);
      Secondary_Stack.SS_Allocate (Addr, Size, Aligned);
      Addr := Addr + Prefix;
   end SS_Allocate_Any_Controlled;

   procedure Deallocate_Any_Controlled
     (Pool : in out Root_Storage_Pool'Class;
      Addr : Address;
      Storage_Size, Alignment : Storage_Count;
      Is_Controlled : Boolean)
   is
      Size : Storage_Count := Storage_Size;
      Aligned : Storage_Count := Alignment;
      Prefix : Storage_Count;
   begin
      Layout (Size, Aligned, Prefix, Is_Controlled);
      Deallocate (Pool, Addr - Prefix, Size, Aligned);
   end Deallocate_Any_Controlled;

   overriding procedure Allocate
     (Pool : in out Root_Storage_Pool_With_Subpools;
      Storage_Address : out Address;
      Size_In_Storage_Elements, Alignment : Storage_Count)
   is
      Parent : Root_Storage_Pool_With_Subpools'Class renames
        Root_Storage_Pool_With_Subpools'Class (Pool);
      Subpool : constant Subpool_Handle := Default_Subpool_For_Pool (Parent);
   begin
      Allocate_From_Subpool
        (Parent, Storage_Address, Size_In_Storage_Elements, Alignment,
         Subpool);
   end Allocate;

   function Default_Subpool_For_Pool
     (Pool : in out Root_Storage_Pool_With_Subpools)
      return not null Subpool_Handle
   is
      pragma Unreferenced (Pool);
   begin
      return (raise Program_Error with "pool has no default subpool");
   end Default_Subpool_For_Pool;

   function Pool_Of_Subpool (Subpool : not null Subpool_Handle)
      return access Root_Storage_Pool_With_Subpools'Class
   is (Subpool.Owner);

   procedure Set_Pool_Of_Subpool
     (Subpool : not null Subpool_Handle;
      To : in out Root_Storage_Pool_With_Subpools'Class)
   is
   begin
      if Subpool.Owner /= null or else To.Finalizing then
         raise Program_Error with "cannot attach subpool";
      end if;
      Finalization.Initialize (Subpool.Collection);
      Subpool.Owner := To'Unrestricted_Access;
      Subpool.Next := To.First;
      if To.First /= null then
         To.First.Previous := Subpool;
      end if;
      To.First := Subpool;
   end Set_Pool_Of_Subpool;

   procedure Finalize_And_Deallocate (Subpool : in out Subpool_Handle) is
      Parent : Pool_Reference;
      Failure : Exception_Occurrence;
      Failed : Boolean := False;
   begin
      if Subpool = null or else Subpool.Owner = null then
         return;
      end if;
      Parent := Subpool.Owner;
      if Subpool.Previous = null then
         Parent.First := Subpool.Next;
      else
         Subpool.Previous.Next := Subpool.Next;
      end if;
      if Subpool.Next /= null then
         Subpool.Next.Previous := Subpool.Previous;
      end if;
      Subpool.Previous := null;
      Subpool.Next := null;
      Subpool.Owner := null;
      begin
         Finalization.Finalize (Subpool.Collection);
      exception
         when X : others =>
            Save_Occurrence (Failure, X);
            Failed := True;
      end;
      Deallocate_Subpool (Parent.all, Subpool);
      Subpool := null;
      if Failed then
         Reraise_Occurrence (Failure);
      end if;
   end Finalize_And_Deallocate;

   overriding procedure Finalize
     (Pool : in out Root_Storage_Pool_With_Subpools)
   is
      Failure : Exception_Occurrence;
      Failed : Boolean := False;
   begin
      Pool.Finalizing := True;
      while Pool.First /= null loop
         declare
            Subpool : Subpool_Handle := Pool.First;
         begin
            Finalize_And_Deallocate (Subpool);
         exception
            when X : others =>
               if not Failed then
                  Failed := True;
                  Save_Occurrence (Failure, X);
               end if;
         end;
      end loop;
      if Failed then
         Reraise_Occurrence (Failure);
      end if;
   end Finalize;
end System.Storage_Pools.Subpools;
