--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT.Processes; use AdaPX_RT.Processes;

package body AdaPX_RT.Shared with SPARK_Mode is
   function Load (Offset : Selector) return Word
     with Import, Convention => C, Global => null, Volatile_Function,
          External_Name => "adapx_shared_load";
   procedure Store (Offset : Selector; Value : Word)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_shared_store";

   function Read (Item : Cell) return Word is
      Value : constant Word := Load (4 * Selector (Item));
   begin
      return Value;
   end Read;

   function Publish (Item : Cell; Value : Word) return Boolean is
   begin
      if Role /= 0 then
         return False;
      end if;
      Store (4 * Selector (Item), Value);
      return True;
   end Publish;
end AdaPX_RT.Shared;
