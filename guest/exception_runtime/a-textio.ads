--  Public declarations adapted from Ada Reference Manual A.10.1 and A.10.7 on
--  2026-11-28.
--  AdaPX selects the supported interface and supplies the private types.
--  The Corrigendum terms apply to Flush and the Amendment terms to the
--  Get_Line functions. Earlier declarations retain the Ada 95 terms.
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
--  Technical Corrigendum 1
--
--  Copyright © 2000, The MITRE Corporation. All Rights Reserved.
--
--  This document may be copied, in whole or in part, in any form or by any
--  means, as is, or with alterations, provided that (1) alterations are
--  clearly marked as alterations and (2) this copyright notice is included
--  unmodified in any copy. Any other use or distribution of this document is
--  prohibited without the prior express permission of MITRE.
--
--  You use this document on the condition that you indemnify and hold
--  harmless MITRE, its Board of Trustees, officers, agents, and employees,
--  from any and all liability or damages to yourself or your hardware or
--  software, or third parties, including attorneys' fees, court costs, and
--  other related costs and expenses, arising out of your use of this document
--  irrespective of the cause of said liability.
--
--  MITRE MAKES THIS DOCUMENT AVAILABLE ON AN "AS IS" BASIS AND MAKES NO
--  WARRANTY, EXPRESS OR IMPLIED, AS TO THE ACCURACY, CAPABILITY, EFFICIENCY
--  MERCHANTABILITY, OR FUNCTIONING OF THIS DOCUMENT. IN NO EVENT WILL MITRE
--  BE LIABLE FOR ANY GENERAL, CONSEQUENTIAL, INDIRECT, INCIDENTAL, EXEMPLARY,
--  OR SPECIAL DAMAGES, EVEN IF MITRE HAS BEEN ADVISED OF THE POSSIBILITY OF
--  SUCH DAMAGES.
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

with Ada.IO_Exceptions;

package Ada.Text_IO is
   pragma Elaborate_Body;

   type File_Type is limited private;
   type File_Mode is (In_File, Out_File, Append_File);
   type Count is range 0 .. Natural'Last;
   subtype Positive_Count is Count range 1 .. Count'Last;
   Unbounded : constant Count := 0;
   subtype Field is Integer range 0 .. 255;
   subtype Number_Base is Integer range 2 .. 16;
   type Type_Set is (Lower_Case, Upper_Case);

   procedure Create
     (File : in out File_Type; Mode : File_Mode := Out_File;
      Name : String := ""; Form : String := "");
   procedure Open
     (File : in out File_Type; Mode : File_Mode;
      Name : String; Form : String := "");
   procedure Close (File : in out File_Type);
   procedure Delete (File : in out File_Type);
   procedure Reset (File : in out File_Type; Mode : File_Mode);
   procedure Reset (File : in out File_Type);
   function Mode (File : File_Type) return File_Mode;
   function Name (File : File_Type) return String;
   function Form (File : File_Type) return String;
   function Is_Open (File : File_Type) return Boolean;

   procedure Set_Input (File : File_Type);
   procedure Set_Output (File : File_Type);
   procedure Set_Error (File : File_Type);
   function Standard_Input return File_Type;
   function Standard_Output return File_Type;
   function Standard_Error return File_Type;
   function Current_Input return File_Type;
   function Current_Output return File_Type;
   function Current_Error return File_Type;
   type File_Access is access constant File_Type;
   function Standard_Input return File_Access;
   function Standard_Output return File_Access;
   function Standard_Error return File_Access;
   function Current_Input return File_Access;
   function Current_Output return File_Access;
   function Current_Error return File_Access;

   procedure Flush (File : File_Type);
   procedure Flush;
   procedure Set_Line_Length (File : File_Type; To : Count);
   procedure Set_Line_Length (To : Count);
   procedure Set_Page_Length (File : File_Type; To : Count);
   procedure Set_Page_Length (To : Count);
   function Line_Length (File : File_Type) return Count;
   function Line_Length return Count;
   function Page_Length (File : File_Type) return Count;
   function Page_Length return Count;

   procedure New_Line (File : File_Type; Spacing : Positive_Count := 1);
   procedure New_Line (Spacing : Positive_Count := 1);
   procedure Skip_Line (File : File_Type; Spacing : Positive_Count := 1);
   procedure Skip_Line (Spacing : Positive_Count := 1);
   function End_Of_Line (File : File_Type) return Boolean;
   function End_Of_Line return Boolean;
   procedure New_Page (File : File_Type);
   procedure New_Page;
   procedure Skip_Page (File : File_Type);
   procedure Skip_Page;
   function End_Of_Page (File : File_Type) return Boolean;
   function End_Of_Page return Boolean;
   function End_Of_File (File : File_Type) return Boolean;
   function End_Of_File return Boolean;

   procedure Set_Col (File : File_Type; To : Positive_Count);
   procedure Set_Col (To : Positive_Count);
   procedure Set_Line (File : File_Type; To : Positive_Count);
   procedure Set_Line (To : Positive_Count);
   function Col (File : File_Type) return Positive_Count;
   function Col return Positive_Count;
   function Line (File : File_Type) return Positive_Count;
   function Line return Positive_Count;
   function Page (File : File_Type) return Positive_Count;
   function Page return Positive_Count;

   procedure Get (File : File_Type; Item : out Character);
   procedure Get (Item : out Character);
   procedure Put (File : File_Type; Item : Character);
   procedure Put (Item : Character);
   procedure Look_Ahead
     (File : File_Type; Item : out Character; End_Of_Line : out Boolean);
   procedure Look_Ahead (Item : out Character; End_Of_Line : out Boolean);
   procedure Get_Immediate (File : File_Type; Item : out Character);
   procedure Get_Immediate (Item : out Character);
   procedure Get_Immediate
     (File : File_Type; Item : out Character; Available : out Boolean);
   procedure Get_Immediate
     (Item : out Character; Available : out Boolean);

   procedure Get (File : File_Type; Item : out String);
   procedure Get (Item : out String);
   procedure Put (File : File_Type; Item : String);
   procedure Put (Item : String);
   procedure Get_Line (File : File_Type; Item : out String; Last : out Natural);
   procedure Get_Line (Item : out String; Last : out Natural);
   function Get_Line (File : File_Type) return String;
   function Get_Line return String;
   procedure Put_Line (File : File_Type; Item : String);
   procedure Put_Line (Item : String);

   Status_Error : exception renames IO_Exceptions.Status_Error;
   Mode_Error : exception renames IO_Exceptions.Mode_Error;
   Name_Error : exception renames IO_Exceptions.Name_Error;
   Use_Error : exception renames IO_Exceptions.Use_Error;
   Device_Error : exception renames IO_Exceptions.Device_Error;
   End_Error : exception renames IO_Exceptions.End_Error;
   Data_Error : exception renames IO_Exceptions.Data_Error;
   Layout_Error : exception renames IO_Exceptions.Layout_Error;

private
   type Stream is (Closed, Input, Output, Error);
   type File_Type is limited record
      Kind : Stream := Closed;
   end record;
end Ada.Text_IO;
