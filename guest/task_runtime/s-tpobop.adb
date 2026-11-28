--  SPDX-License-Identifier: Apache-2.0

with Ada.Unchecked_Conversion;
with System.Soft_Links;

package body System.Tasking.Protected_Objects.Operations is
   use Entries;
   type Half is mod 2 ** 16;
   procedure Delay_Process (Ticks : Half)
     with Import, Convention => C, External_Name => "adapx_delay_process";

   type Barrier_Call is access
     function (O : Address; E : Protected_Entry_Index) return Boolean
     with Convention => C;
   type Action_Call is access
     procedure (O, P : Address; E : Protected_Entry_Index)
     with Convention => C;
   --  GNAT emits library-level entry callbacks without a static link.
   pragma Warnings
     (Off, "conversion between pointers with different conventions");
   function Native_Barrier is new
     Ada.Unchecked_Conversion (Barrier_Function_Pointer, Barrier_Call);
   function Native_Action is new
     Ada.Unchecked_Conversion (Entry_Action_Pointer, Action_Call);
   pragma Warnings
     (On, "conversion between pointers with different conventions");

   function Open (Object : Protection_Entries_Access) return Boolean;
   function Open (Object : Protection_Entries_Access) return Boolean is
     (Native_Barrier (Object.Body_Table (1).Barrier).all
        (Object.Compiler_Info, 1));

   procedure Service_Entries (Object : Protection_Entries_Access) is
   begin
      Object.Granted := Object.Waiting > 0 and then Open (Object);
      Unlock_Entries (Object);
   end Service_Entries;

   procedure Protected_Entry_Call
     (Object             : Protection_Entries_Access;
      E                  : Protected_Entry_Index;
      Uninterpreted_Data : Address;
      Mode               : Call_Modes;
      Block              : out Communication_Block)
   is
      Position : Ticket;
   begin
      Block := (null record);
      if E /= 1 or else Mode /= Simple_Call then
         raise Program_Error;
      end if;
      Lock_Entries (Object);
      if Object.Waiting > 0 or else not Open (Object) then
         if Object.Waiting = Object.Maximum then
            Unlock_Entries (Object);
            raise Program_Error;
         end if;
         Position := Object.Next;
         Object.Next := Object.Next + 1;
         Object.Waiting := Object.Waiting + 1;
         loop
            Unlock_Entries (Object);
            Delay_Process (128);
            Lock (Object.Common'Unchecked_Access);
            exit when Object.Granted and then Object.First = Position;
         end loop;
         Object.First := Object.First + 1;
         Object.Waiting := Object.Waiting - 1;
         Object.Granted := False;
      end if;
      --  The waiting caller retains its private entry-parameter frame.
      Native_Action (Object.Body_Table (1).Action).all
        (Object.Compiler_Info, Uninterpreted_Data, E);
      Service_Entries (Object);
   end Protected_Entry_Call;

   procedure Complete_Entry_Body
     (Object : Protection_Entries_Access)
   is
      pragma Unreferenced (Object);
   begin
      null;
   end Complete_Entry_Body;

   procedure Exceptional_Complete_Entry_Body
     (Object : Protection_Entries_Access; Ex : Ada.Exceptions.Exception_Id)
   is
      pragma Unreferenced (Ex);
   begin
      Service_Entries (Object);
      Ada.Exceptions.Reraise_Occurrence
        (System.Soft_Links.Current_Occurrence.all);
   end Exceptional_Complete_Entry_Body;

   function Protected_Count
     (Object : Protection_Entries;
      E      : Protected_Entry_Index) return Natural
   is (if E = 1 then Object.Waiting else 0);
end System.Tasking.Protected_Objects.Operations;
