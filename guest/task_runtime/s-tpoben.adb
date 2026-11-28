--  SPDX-License-Identifier: Apache-2.0

package body System.Tasking.Protected_Objects.Entries is
   type Half is mod 2 ** 16;
   procedure Delay_Process (Ticks : Half)
     with Import, Convention => C, External_Name => "adapx_delay_process";

   procedure Initialize_Protection_Entries
     (Object            : Protection_Entries_Access;
      Ceiling_Priority  : Integer;
      Compiler_Info     : Address;
      Entry_Queue_Maxes : Protected_Entry_Queue_Max_Access;
      Entry_Bodies      : Protected_Entry_Body_Access;
      Find_Body_Index   : Find_Body_Index_Access)
   is
      pragma Unreferenced (Find_Body_Index);
   begin
      Initialize_Protection (Object.Common'Unchecked_Access, Ceiling_Priority);
      if Object.Num_Entries /= 1 then
         raise Program_Error;
      end if;
      Object.Compiler_Info := Compiler_Info;
      Object.Body_Table := Entry_Bodies;
      if Entry_Queue_Maxes /= null and then Entry_Queue_Maxes (1) /= 0 then
         Object.Maximum := Natural'Min (Max_Callers, Entry_Queue_Maxes (1));
      end if;
   end Initialize_Protection_Entries;

   procedure Lock_Entries (Object : Protection_Entries_Access) is
   begin
      loop
         Lock (Object.Common'Unchecked_Access);
         exit when not Object.Granted;
         Unlock (Object.Common'Unchecked_Access);
         Delay_Process (128);
      end loop;
   end Lock_Entries;

   procedure Lock_Read_Only_Entries
     (Object : Protection_Entries_Access) renames Lock_Entries;

   procedure Unlock_Entries (Object : Protection_Entries_Access) is
   begin
      Unlock (Object.Common'Unchecked_Access);
   end Unlock_Entries;
end System.Tasking.Protected_Objects.Entries;
