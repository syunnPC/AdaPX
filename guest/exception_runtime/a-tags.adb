--  SPDX-License-Identifier: Apache-2.0

with Ada.Unchecked_Conversion;

package body Ada.Tags is
   function TSD (T : Tag) return Type_Specific_Data_Ptr;
   function Text (Source : Cstring_Ptr) return String;

   function Tag_Address is new Ada.Unchecked_Conversion
     (Tag, System.Address);
   function To_Dispatch_Table is new Ada.Unchecked_Conversion
     (System.Address, Dispatch_Table_Ptr);
   function To_TSD is new Ada.Unchecked_Conversion
     (System.Address, Type_Specific_Data_Ptr);

   function DT (T : Tag) return Dispatch_Table_Ptr is
      Wrapper : constant Dispatch_Table_Ptr :=
        To_Dispatch_Table (Tag_Address (T));
   begin
      return To_Dispatch_Table
        (Tag_Address (T) - SSE.Storage_Offset (Wrapper.Prims_Ptr'Position));
   end DT;

   function TSD (T : Tag) return Type_Specific_Data_Ptr is
   begin
      if T = No_Tag then
         raise Tag_Error;
      end if;
      return To_TSD (DT (T).TSD);
   end TSD;

   function Text (Source : Cstring_Ptr) return String is
      Length : Natural := 0;
   begin
      while Source (Length + 1) /= ASCII.NUL loop
         Length := Length + 1;
      end loop;
      return Source (1 .. Length);
   end Text;

   function Expanded_Name (T : Tag) return String is
     (Text (TSD (T).Expanded_Name));
   function External_Tag (T : Tag) return String is
     (Text (TSD (T).External_Tag));
   function Is_Abstract (T : Tag) return Boolean is
     (TSD (T).Is_Abstract);
   function Needs_Finalization (T : Tag) return Boolean is
     (TSD (T).Needs_Finalization);

   function Parent_Tag (T : Tag) return Tag is
      Data : constant Type_Specific_Data_Ptr := TSD (T);
   begin
      return (if Data.Idepth = 0 then No_Tag else Data.Tags_Table (1));
   end Parent_Tag;

   function CW_Membership (Obj_Tag, Typ_Tag : Tag) return Boolean is
      Actual : constant Type_Specific_Data_Ptr := TSD (Obj_Tag);
      Target : constant Type_Specific_Data_Ptr := TSD (Typ_Tag);
      Distance : constant Integer := Actual.Idepth - Target.Idepth;
   begin
      return Distance >= 0 and then Actual.Tags_Table (Distance) = Typ_Tag;
   end CW_Membership;

   function Is_Descendant_At_Same_Level
     (Descendant, Ancestor : Tag) return Boolean
   is
     (CW_Membership (Descendant, Ancestor)
      and then TSD (Descendant).Access_Level = TSD (Ancestor).Access_Level);

   function Parent_Size
     (Obj : System.Address; T : Tag) return SSE.Storage_Count
   is
     (SSE.Storage_Count (TSD (Parent_Tag (T)).Size_Func (Obj)));
end Ada.Tags;
