--  SPDX-License-Identifier: Apache-2.0

package body System.Tasking.Protected_Objects is
   procedure Take (Mutex : Address)
     with Import, Convention => C, External_Name => "adapx_protected_lock";
   procedure Drop (Mutex : Address)
     with Import, Convention => C, External_Name => "adapx_protected_unlock";

   procedure Initialize_Protection
     (Object : Protection_Access; Ceiling_Priority : Integer)
   is
   begin
      if Ceiling_Priority /= Unspecified_Priority then
         raise Program_Error;
      end if;
      Object.Held := 0;
   end Initialize_Protection;

   procedure Lock (Object : Protection_Access) is
   begin
      Take (Object.Held'Address);
   end Lock;

   procedure Lock_Read_Only (Object : Protection_Access) renames Lock;

   procedure Unlock (Object : Protection_Access) is
   begin
      Drop (Object.Held'Address);
   end Unlock;
end System.Tasking.Protected_Objects;
