--  SPDX-License-Identifier: Apache-2.0

package body System.Secondary_Stack is
   use Storage_Elements;

   Capacity : Parameters.Size_Type with
     Export, Convention => C, External_Name => "__gnat_default_ss_size";
   Stack_Count : Natural with
     Export, Convention => Ada, External_Name => "__gnat_binder_ss_count";
   Buffer : Address with
     Export, Convention => Ada, External_Name => "__gnat_default_ss_pool",
     Linker_Section => ".adapx.private";
   Top : Storage_Count := 0 with Linker_Section => ".adapx.private";

   procedure SS_Allocate
     (Addr : out Address;
      Storage_Size : Storage_Count;
      Alignment : Storage_Count := Standard'Maximum_Alignment)
   is
      --  The discriminant precedes the payload in the binder-allocated stack.
      Header : constant Storage_Offset := Parameters.Size_Type'Size
        / Storage_Unit;
      Start : constant Storage_Offset :=
        (Top + Header + Alignment - 1) / Alignment * Alignment;
      Limit : constant Storage_Offset := Storage_Offset (Capacity) + Header;
   begin
      if Start > Limit or else Storage_Size > Limit - Start then
         raise Storage_Error with "secondary stack exhausted";
      end if;
      Addr := Buffer + Start;
      Top := Start + Storage_Size - Header;
   end SS_Allocate;

   function SS_Mark return Mark_Id is (Mark_Id (Top));

   procedure SS_Release (M : Mark_Id) is
   begin
      Top := Storage_Count (M);
   end SS_Release;
end System.Secondary_Stack;
