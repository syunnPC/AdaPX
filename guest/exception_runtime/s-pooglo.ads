--  SPDX-License-Identifier: Apache-2.0

with System.Storage_Elements;
with System.Storage_Pools;

package System.Pool_Global with Elaborate_Body is
   subtype Storage_Count is Storage_Elements.Storage_Count;

   type Unbounded_No_Reclaim_Pool is
     new Storage_Pools.Root_Storage_Pool with null record;
   overriding procedure Allocate
     (Pool : in out Unbounded_No_Reclaim_Pool;
      Storage_Address : out Address;
      Storage_Size, Alignment : Storage_Count);
   overriding procedure Deallocate
     (Pool : in out Unbounded_No_Reclaim_Pool;
      Storage_Address : Address;
      Storage_Size, Alignment : Storage_Count);
   overriding function Storage_Size
     (Pool : Unbounded_No_Reclaim_Pool) return Storage_Count;

   Global_Pool_Object : aliased Unbounded_No_Reclaim_Pool;
end System.Pool_Global;
