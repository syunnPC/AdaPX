--  SPDX-License-Identifier: Apache-2.0

package body System.Soft_Links is
   use type Occurrence_Access;

   function Get_Gnat_Exception return Ada.Exceptions.Exception_Id is
      Current : constant Occurrence_Access := Current_Occurrence;
   begin
      if Current = null then
         return Ada.Exceptions.Null_Id;
      end if;
      return Ada.Exceptions.Exception_Identity (Current.all);
   end Get_Gnat_Exception;

   procedure Save_Failure (Occurrence : Ada.Exceptions.Exception_Occurrence)
     with Import, Convention => Ada,
          External_Name => "__adapx_save_library_failure";

   procedure Save_Library_Occurrence (Occurrence : Occurrence_Access) is
   begin
      if Occurrence = null then
         Save_Failure (Ada.Exceptions.Null_Occurrence);
      else
         Save_Failure (Occurrence.all);
      end if;
   end Save_Library_Occurrence;
end System.Soft_Links;
