--  Public declarations adapted from Ada Reference Manual 11.4.1 on 2026-11-28.
--  AdaPX selects the supported interface and supplies the private types.
--  Amendment 1 terms apply to extensions such as wide exception names.
--
--  Ada Reference Manual - Language and Standard Libraries
--
--  Copyright © 1992, 1993, 1994, 1995, Intermetrics, Inc.
--
--  This copyright is assigned to the U.S. Government. All rights reserved.
--
--  This document may be copied, in whole or in part, in any form or by any
--  means, as is or with alterations, provided that (1) alterations are
--  clearly marked as alterations and (2) this copyright notice is included
--  unmodified in any copy. Compiled copies of standard library units and
--  examples need not contain this copyright notice so long as the notice is
--  included in all copies of source code and documentation.
--
--  Amendment 1
--
--  Copyright © 2004, 2005, 2006, 2007, AXE Consultants. All Rights Reserved.
--
--  This document may be copied, in whole or in part, in any form or by any
--  means, as is, or with alterations, provided that (1) alterations are
--  clearly marked as alterations and (2) this copyright notice is included
--  unmodified in any copy. Any other use or distribution of this document is
--  prohibited without the prior express permission of AXE.
--
--  You use this document on the condition that you indemnify and hold
--  harmless AXE, its board, officers, agents, and employees, from any and all
--  liability or damages to yourself or your hardware or software, or third
--  parties, including attorneys' fees, court costs, and other related costs
--  and expenses, arising out of your use of this document irrespective of the
--  cause of said liability.
--
--  AXE MAKES THIS DOCUMENT AVAILABLE ON AN "AS IS" BASIS AND MAKES NO
--  WARRANTY, EXPRESS OR IMPLIED, AS TO THE ACCURACY, CAPABILITY, EFFICIENCY
--  MERCHANTABILITY, OR FUNCTIONING OF THIS DOCUMENT. IN NO EVENT WILL AXE BE
--  LIABLE FOR ANY GENERAL, CONSEQUENTIAL, INDIRECT, INCIDENTAL, EXEMPLARY, OR
--  SPECIAL DAMAGES, EVEN IF AXE HAS BEEN ADVISED OF THE POSSIBILITY OF SUCH
--  DAMAGES.

with System;

package Ada.Exceptions with Preelaborate is
   type Exception_Id is private with Preelaborable_Initialization;
   Null_Id : constant Exception_Id;

   type Exception_Occurrence is limited private
     with Preelaborable_Initialization;
   type Exception_Occurrence_Access is access all Exception_Occurrence;
   Null_Occurrence : constant Exception_Occurrence;

   procedure Raise_Exception (E : Exception_Id; Message : String := "")
     with No_Return;
   procedure Reraise_Occurrence (X : Exception_Occurrence);
   function Exception_Identity (X : Exception_Occurrence) return Exception_Id;

   procedure Save_Occurrence
     (Target : out Exception_Occurrence; Source : Exception_Occurrence);
   function Save_Occurrence
     (Source : Exception_Occurrence) return Exception_Occurrence_Access;

   function Exception_Name (Id : Exception_Id) return String;
   function Exception_Name (X : Exception_Occurrence) return String;
   function Wide_Exception_Name (Id : Exception_Id) return Wide_String;
   function Wide_Exception_Name (X : Exception_Occurrence) return Wide_String;
   function Wide_Wide_Exception_Name
     (Id : Exception_Id) return Wide_Wide_String;
   function Wide_Wide_Exception_Name
     (X : Exception_Occurrence) return Wide_Wide_String;
   function Exception_Message (X : Exception_Occurrence) return String;
   function Exception_Information (X : Exception_Occurrence) return String;

private
   type Exception_Id is access all System.Address;
   Null_Id : constant Exception_Id := null;

   Message_Limit : constant := 256;
   type Exception_Occurrence is limited record
      Id : Exception_Id := Null_Id;
      Length : Natural := 0;
      Message : String (1 .. Message_Limit) := (others => ' ');
   end record with Convention => C;

   pragma Warnings (Off, "non-static constant in preelaborated unit");
   Null_Occurrence : constant Exception_Occurrence :=
     (Id => Null_Id, Length => 0, Message => (others => ' '));
   pragma Warnings (On, "non-static constant in preelaborated unit");

   procedure Raise_Exception_Always
     (E : Exception_Id; Message : String := "")
     with No_Return, Export, Convention => Ada,
          External_Name => "__gnat_raise_exception";

   procedure Reraise_Occurrence_Always (X : Exception_Occurrence)
     with No_Return;

   procedure Raise_From_Controlled_Operation (X : Exception_Occurrence)
     with No_Return, Export, Convention => Ada,
          External_Name => "__gnat_raise_from_controlled_operation";

   procedure Save_Library_Failure (X : Exception_Occurrence)
     with Export, Convention => Ada,
          External_Name => "__adapx_save_library_failure";

   procedure Reraise_Library_Exception_If_Any
     with Export, Convention => Ada,
          External_Name => "__gnat_reraise_library_exception_if_any";
end Ada.Exceptions;
