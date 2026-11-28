--  SPDX-License-Identifier: Apache-2.0

with Ada.Unchecked_Conversion;

package body System.Tasking.Protected_Objects.Single_Entry is
   type Half is mod 2 ** 16;
   type Word is mod 2 ** 32;
   function Role return Word
     with Import, Convention => C, External_Name => "adapx_process_role";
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

   procedure Initialize_Protection_Entry
     (Object           : Protection_Entry_Access;
      Ceiling_Priority : Integer;
      Compiler_Info    : Address;
      Entry_Body       : Entry_Body_Access)
   is
   begin
      Initialize_Protection (Object.Common'Unchecked_Access, Ceiling_Priority);
      Object.Compiler_Info := Compiler_Info;
      Object.Body_Descriptor := Entry_Body;
   end Initialize_Protection_Entry;

   procedure Lock_Entry (Object : Protection_Entry_Access) is
   begin
      loop
         Lock (Object.Common'Unchecked_Access);
         exit when not Object.Granted;
         Unlock (Object.Common'Unchecked_Access);
         Delay_Process (128);
      end loop;
   end Lock_Entry;

   procedure Lock_Read_Only_Entry
     (Object : Protection_Entry_Access) renames Lock_Entry;

   procedure Unlock_Entry (Object : Protection_Entry_Access) is
   begin
      Unlock (Object.Common'Unchecked_Access);
   end Unlock_Entry;

   procedure Service_Entry (Object : Protection_Entry_Access) is
   begin
      if Object.Waiter >= 0
        and then Native_Barrier (Object.Body_Descriptor.Barrier).all
          (Object.Compiler_Info, 1)
      then
         Object.Granted := True;
      end if;
      Unlock_Entry (Object);
   end Service_Entry;

   procedure Protected_Single_Entry_Call
     (Object : Protection_Entry_Access; Uninterpreted_Data : Address)
   is
      Me : constant Integer := Integer (Role);
   begin
      Lock_Entry (Object);
      if Object.Waiter >= 0 then
         Unlock_Entry (Object);
         raise Program_Error;
      end if;

      if not Native_Barrier (Object.Body_Descriptor.Barrier).all
        (Object.Compiler_Info, 1)
      then
         Object.Waiter := Me;
         loop
            Unlock_Entry (Object);
            Delay_Process (128);
            Lock (Object.Common'Unchecked_Access);
            exit when Object.Granted;
         end loop;
         Object.Waiter := -1;
         Object.Granted := False;
      end if;
      --  Run in the caller's context, where its parameter data is accessible.
      Native_Action (Object.Body_Descriptor.Action).all
        (Object.Compiler_Info, Uninterpreted_Data, 1);
      Unlock_Entry (Object);
   end Protected_Single_Entry_Call;

   procedure Exceptional_Complete_Single_Entry_Body
     (Object : Protection_Entry_Access; Ex : Ada.Exceptions.Exception_Id)
   is
      pragma Unreferenced (Ex);
   begin
      Unlock_Entry (Object);
      raise Program_Error;
   end Exceptional_Complete_Single_Entry_Body;

   function Protected_Count_Entry (Object : Protection_Entry) return Natural
   is (if Object.Waiter >= 0 then 1 else 0);
end System.Tasking.Protected_Objects.Single_Entry;
