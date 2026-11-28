--  SPDX-License-Identifier: Apache-2.0

with Ada.Unchecked_Conversion;
with System.Storage_Elements;

package body Ada.Exceptions is
   use System.Storage_Elements;

   Library_Failure : Exception_Occurrence
     with Linker_Section => ".adapx.private";
   Library_Failed : Boolean := False with Linker_Section => ".adapx.private";

   procedure Raise_Payload
     (Id : Exception_Id; Message : System.Address; Length : Natural)
     with No_Return, Import, Convention => C,
          External_Name => "__gnat_raise_adapx";

   function Name_Address (Id : Exception_Id) return System.Address
     with Import, Convention => C, External_Name => "__adapx_ada_name";
   function Name_Length (Id : Exception_Id) return Natural
     with Import, Convention => C, External_Name => "__adapx_ada_name_length";

   type Character_Access is access all Character;
   function To_Character is new Ada.Unchecked_Conversion
     (System.Address, Character_Access);

   procedure Raise_Exception (E : Exception_Id; Message : String := "") is
   begin
      Raise_Exception_Always (E, Message);
   end Raise_Exception;

   procedure Raise_Exception_Always
     (E : Exception_Id; Message : String := "") is
   begin
      Raise_Payload (E, Message'Address, Message'Length);
   end Raise_Exception_Always;

   procedure Reraise_Occurrence_Always (X : Exception_Occurrence) is
   begin
      Raise_Payload (X.Id, X.Message'Address, X.Length);
   end Reraise_Occurrence_Always;

   procedure Reraise_Occurrence (X : Exception_Occurrence) is
   begin
      if X.Id /= Null_Id then
         Reraise_Occurrence_Always (X);
      end if;
   end Reraise_Occurrence;

   function Exception_Identity (X : Exception_Occurrence) return Exception_Id
   is (X.Id);

   procedure Save_Occurrence
     (Target : out Exception_Occurrence; Source : Exception_Occurrence) is
   begin
      Target.Id := Source.Id;
      Target.Length := Source.Length;
      Target.Message (1 .. Source.Length) :=
        Source.Message (1 .. Source.Length);
   end Save_Occurrence;

   function Save_Occurrence
     (Source : Exception_Occurrence) return Exception_Occurrence_Access
   is
      Target : constant Exception_Occurrence_Access :=
        new Exception_Occurrence;
   begin
      Save_Occurrence (Target.all, Source);
      return Target;
   end Save_Occurrence;

   function Exception_Name (Id : Exception_Id) return String is
   begin
      if Id = Null_Id then
         raise Constraint_Error with "null exception identity";
      end if;

      declare
         Address : constant System.Address := Name_Address (Id);
      begin
         return Result : String (1 .. Name_Length (Id)) do
            for J in Result'Range loop
               Result (J) := To_Character
                 (Address + Storage_Offset (J - 1)).all;
            end loop;
         end return;
      end;
   end Exception_Name;

   function Exception_Name (X : Exception_Occurrence) return String
   is (Exception_Name (X.Id));

   function Wide_Exception_Name (Id : Exception_Id) return Wide_String is
      Name : constant String := Exception_Name (Id);
   begin
      return Result : Wide_String (Name'Range) do
         for J in Result'Range loop
            Result (J) := Wide_Character'Val (Character'Pos (Name (J)));
         end loop;
      end return;
   end Wide_Exception_Name;

   function Wide_Exception_Name (X : Exception_Occurrence) return Wide_String
   is (Wide_Exception_Name (X.Id));

   function Wide_Wide_Exception_Name
     (Id : Exception_Id) return Wide_Wide_String
   is
      Name : constant String := Exception_Name (Id);
   begin
      return Result : Wide_Wide_String (Name'Range) do
         for J in Result'Range loop
            Result (J) := Wide_Wide_Character'Val (Character'Pos (Name (J)));
         end loop;
      end return;
   end Wide_Wide_Exception_Name;

   function Wide_Wide_Exception_Name
     (X : Exception_Occurrence) return Wide_Wide_String
   is (Wide_Wide_Exception_Name (X.Id));

   function Exception_Message (X : Exception_Occurrence) return String is
   begin
      if X.Id = Null_Id then
         raise Constraint_Error with "null exception occurrence";
      end if;
      return X.Message (1 .. X.Length);
   end Exception_Message;

   function Exception_Information (X : Exception_Occurrence) return String is
   begin
      return Exception_Name (X) & ASCII.LF & Exception_Message (X);
   end Exception_Information;

   procedure Raise_From_Controlled_Operation (X : Exception_Occurrence) is
   begin
      if X.Length = 0 then
         raise Program_Error with "controlled operation raised an exception";
      end if;
      Raise_Payload (Program_Error'Identity, X.Message'Address, X.Length);
   end Raise_From_Controlled_Operation;

   procedure Save_Library_Failure (X : Exception_Occurrence) is
   begin
      if not Library_Failed then
         Save_Occurrence (Library_Failure, X);
         Library_Failed := True;
      end if;
   end Save_Library_Failure;

   procedure Reraise_Library_Exception_If_Any is
   begin
      if Library_Failed then
         Raise_From_Controlled_Operation (Library_Failure);
      end if;
   end Reraise_Library_Exception_If_Any;
end Ada.Exceptions;
