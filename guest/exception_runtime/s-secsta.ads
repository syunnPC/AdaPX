--  SPDX-License-Identifier: Apache-2.0

with System.Parameters;
with System.Storage_Elements;

package System.Secondary_Stack with Preelaborate is
   type SS_Stack (Size : Parameters.Size_Type) is private;
   type SS_Stack_Ptr is access all SS_Stack;
   type Mark_Id is private;

   procedure SS_Allocate
     (Addr : out Address;
      Storage_Size : Storage_Elements.Storage_Count;
      Alignment : Storage_Elements.Storage_Count :=
        Standard'Maximum_Alignment);
   function SS_Mark return Mark_Id;
   procedure SS_Release (M : Mark_Id);

private
   type Bytes is array (Parameters.Size_Type range <>) of aliased Character;
   type SS_Stack (Size : Parameters.Size_Type) is record
      Data : Bytes (1 .. Size);
   end record;
   for SS_Stack'Alignment use Standard'Maximum_Alignment;

   SS_Pool : Integer := 0;
   type Mark_Id is new Storage_Elements.Storage_Count;
end System.Secondary_Stack;
