--  Public declarations adapted from Ada Reference Manual 13.11.4 on
--  2026-11-28.
--  AdaPX selects the supported interface and supplies the private types.
--
--  Third Edition (Ada 2012)
--
--  Copyright © 2008, 2009, 2010, 2011, 2012 AXE Consultants. All Rights
--  Reserved.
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

with System.Finalization_Primitives;
with System.Storage_Elements;

package System.Storage_Pools.Subpools with Preelaborate is
   type Root_Storage_Pool_With_Subpools is abstract
     new Root_Storage_Pool with private;
   type Root_Subpool is abstract tagged limited private;
   type Subpool_Handle is access all Root_Subpool'Class;
   for Subpool_Handle'Storage_Size use 0;

   overriding procedure Allocate
     (Pool : in out Root_Storage_Pool_With_Subpools;
      Storage_Address : out Address;
      Size_In_Storage_Elements, Alignment :
        Storage_Elements.Storage_Count);
   overriding procedure Deallocate
     (Pool : in out Root_Storage_Pool_With_Subpools;
      Storage_Address : Address;
      Size_In_Storage_Elements, Alignment :
        Storage_Elements.Storage_Count) is null;
   overriding function Storage_Size (Pool : Root_Storage_Pool_With_Subpools)
      return Storage_Elements.Storage_Count
   is (Storage_Elements.Storage_Count'Last);
   overriding procedure Finalize
     (Pool : in out Root_Storage_Pool_With_Subpools);

   procedure Allocate_From_Subpool
     (Pool : in out Root_Storage_Pool_With_Subpools;
      Storage_Address : out Address;
      Size_In_Storage_Elements, Alignment :
        Storage_Elements.Storage_Count;
      Subpool : not null Subpool_Handle) is abstract;
   function Create_Subpool (Pool : in out Root_Storage_Pool_With_Subpools)
     return not null Subpool_Handle is abstract;
   procedure Deallocate_Subpool
     (Pool : in out Root_Storage_Pool_With_Subpools;
      Subpool : in out Subpool_Handle) is abstract;
   function Default_Subpool_For_Pool
     (Pool : in out Root_Storage_Pool_With_Subpools)
      return not null Subpool_Handle;
   function Pool_Of_Subpool (Subpool : not null Subpool_Handle)
      return access Root_Storage_Pool_With_Subpools'Class;
   procedure Set_Pool_Of_Subpool
     (Subpool : not null Subpool_Handle;
      To : in out Root_Storage_Pool_With_Subpools'Class);
   procedure Finalize_And_Deallocate (Subpool : in out Subpool_Handle);

private
   package Finalization renames System.Finalization_Primitives;
   type Pool_Reference is access all Root_Storage_Pool_With_Subpools'Class;
   for Pool_Reference'Storage_Size use 0;

   type Root_Storage_Pool_With_Subpools is abstract
     new Root_Storage_Pool with record
      First : Subpool_Handle := null;
      Finalizing : Boolean := False;
   end record;

   type Root_Subpool is abstract tagged limited record
      Owner : Pool_Reference := null;
      Previous, Next : Subpool_Handle := null;
      Collection : aliased Finalization.Finalization_Collection;
   end record;

   procedure Adjust_Controlled_Dereference
     (Addr : in out Address;
      Storage_Size : in out Storage_Elements.Storage_Count;
      Alignment : Storage_Elements.Storage_Count);
   procedure Allocate_Any_Controlled
     (Pool : in out Root_Storage_Pool'Class;
      Named_Subpool : Subpool_Handle;
      Collection : in out Finalization.Finalization_Collection_Ptr;
      Addr : out Address;
      Storage_Size, Alignment : Storage_Elements.Storage_Count;
      Is_Controlled, On_Subpool : Boolean);
   procedure SS_Allocate_Any_Controlled
     (Addr : out Address;
      Storage_Size, Alignment : Storage_Elements.Storage_Count;
      Is_Controlled : Boolean);
   procedure Deallocate_Any_Controlled
     (Pool : in out Root_Storage_Pool'Class;
      Addr : Address;
      Storage_Size, Alignment : Storage_Elements.Storage_Count;
      Is_Controlled : Boolean);
   function Header_Size_With_Padding
     (Alignment : Storage_Elements.Storage_Count)
      return Storage_Elements.Storage_Count;
end System.Storage_Pools.Subpools;
