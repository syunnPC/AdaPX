--  SPDX-License-Identifier: Apache-2.0

with Ada.Exceptions;

package System.Soft_Links with Preelaborate is
   subtype Occurrence_Access is Ada.Exceptions.Exception_Occurrence_Access;

   procedure Save_Library_Occurrence (Occurrence : Occurrence_Access);

   function Current_Occurrence return Occurrence_Access
     with Import, Convention => C,
          External_Name => "__adapx_current_occurrence";

   function Get_Gnat_Exception return Ada.Exceptions.Exception_Id;

   type Current_Exception_Access is access function return Occurrence_Access
     with Convention => C;
   Get_Current_Excep : constant Current_Exception_Access :=
     Current_Occurrence'Access;
end System.Soft_Links;
