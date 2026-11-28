--  SPDX-License-Identifier: Apache-2.0

package body System.Pool_Global is

   function Heap_Allocate (Size, Alignment : Storage_Count) return Address
     with Import, Convention => C, External_Name => "__adapx_pool_allocate";
   procedure Heap_Free (Location : Address; Alignment : Storage_Count)
     with Import, Convention => C, External_Name => "__adapx_pool_free";

   overriding procedure Allocate
     (Pool : in out Unbounded_No_Reclaim_Pool;
      Storage_Address : out Address;
      Storage_Size, Alignment : Storage_Count)
   is
      pragma Unreferenced (Pool);
   begin
      Storage_Address := Heap_Allocate (Storage_Size, Alignment);
      if Storage_Address = Null_Address then
         raise Storage_Error with "global storage pool exhausted";
      end if;
   end Allocate;

   overriding procedure Deallocate
     (Pool : in out Unbounded_No_Reclaim_Pool;
      Storage_Address : Address;
      Storage_Size, Alignment : Storage_Count)
   is
      pragma Unreferenced (Pool, Storage_Size);
   begin
      Heap_Free (Storage_Address, Alignment);
   end Deallocate;

   overriding function Storage_Size
     (Pool : Unbounded_No_Reclaim_Pool) return Storage_Count
   is
      pragma Unreferenced (Pool);
   begin
      return Storage_Count'Last;
   end Storage_Size;
end System.Pool_Global;
