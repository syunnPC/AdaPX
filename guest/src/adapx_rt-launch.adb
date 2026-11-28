--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT.Processes; use AdaPX_RT.Processes;

package body AdaPX_RT.Launch
  with SPARK_Mode, Refined_State => (Worker => (Created, Dispatched, Retired))
is
   Created, Dispatched, Retired : Boolean := False;

   Template : constant Selector := 4 * 42;
   Process : constant Selector := 4 * 43;
   Carrier : constant Selector := 4 * 44;
   Config : constant Word := 4 * 45;
   Resource : constant Selector := 4 * 46;
   Context_Slot : constant Selector := 47;
   Context : constant Selector := 4 * Context_Slot;
   Info : constant Selector := 48;
   Dispatch_Port : constant Selector := 4 * 24;
   Table_View : constant Selector := 49;
   Physical : constant Selector := 50;
   Frontier : constant Selector := 16;

   procedure Create (SRO : Selector; TCO_And_Target, Description : Word)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_sto_create_typed";
   function Load (Slot, Offset : Selector) return Word
     with Import, Convention => C, Global => null, Volatile_Function,
          External_Name => "adapx_sto_load";
   procedure Store (Slot, Offset : Selector; Value : Word)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_sto_store";
   procedure Enter (Environment, Source : Selector)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_enter_environment";
   procedure Clear (Target : Selector)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_sto_null";
   procedure Copy (Source, Target : Selector)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_copy_ad";

   function Activate return Boolean is
      Description, Stack_Word, Entry_Word : Word;
      Done : Status;
      Slots : Word;
      Last_Slot : Selector;
   begin
      if Role /= 0 or else Retired then
         return False;
      elsif Dispatched then
         return True;
      end if;

      if not Created then
         Description := Load (Info, 0);
         Slots := (Description / 65_536 + 1) / 4;
         if Slots < 51 then
            return False;
         end if;
         Last_Slot := Selector (Word'Min (Slots - 1, 63));
         Stack_Word := Load (Info, 4);
         Entry_Word := Load (Info, 8);
         Create (Resource, Config + Word (Context) * 2 ** 16, Description);
         Store (Context_Slot, 0, Stack_Word);
         Store (Context_Slot, 4, Entry_Word);

         Enter (1, Template);
         Enter (2, Context);
         Enter (3, Process);
         Copy (Context, 2);
         for Slot in Selector range 1 .. 41 loop
            Copy (4 * Slot + 1, 4 * Slot + 2);
         end loop;
         for Slot in Selector range 52 .. Last_Slot loop
            Copy (4 * Slot + 1, 4 * Slot + 2);
         end loop;
         Copy (Context, 4 * 3 + 3);
         Enter (1, 4 * 3);
         Enter (2, 4 * 2);
         Enter (3, 4 * 2);
         Created := True;
      end if;

      Done := Try_Send (Dispatch_Port, Carrier);
      Dispatched := Done /= 0;
      return Dispatched;
   end Activate;
   function Rounded (Bytes : Word) return Word;
   function Rounded (Bytes : Word) return Word is (((Bytes + 7) / 8) * 8);

   function Reclaim_Stopped return Boolean is
      Description, Index, Start, Limit, Header, Descriptor, State : Word;
      Access_Bytes, Total_Bytes : Word;
      Position : Selector;
   begin
      if Role /= 0 or else not Created then
         return False;
      end if;
      State := Load (Process / 4, 20);
      if (State and 1) = 0 then
         return False;
      end if;

      Description := Load (Info, 0);
      Index := Load (Info, 12);
      if Index not in 1 .. 4_095 then
         return False;
      end if;
      Position := 16 * Selector (Index);
      Access_Bytes := Rounded (Description / 65_536 + 1);
      Total_Bytes := 8 + Access_Bytes + Rounded (Description mod 65_536 + 1);
      Start := Load (Physical, Frontier);
      Limit := Load (Physical, Frontier + 4);
      Header := Load (Table_View, 0);
      Descriptor := Load (Table_View, Position);
      if Start /= Limit or else Limit < Total_Bytes or else Header /= 4
        or else Descriptor mod 256 /= 16#DF#
        or else Descriptor / 256 /= Limit - Total_Bytes + 8 + Access_Bytes
      then
         return False;
      end if;

      --  The supervisor drains parked carriers before releasing the context.
      Enter (2, Context);
      Clear (2);
      Enter (3, Process);
      Clear (4 * 3 + 3);
      Enter (2, 4 * 2);
      Enter (3, 4 * 2);
      Clear (Context);
      Store (Table_View, Position, 0);
      Store (Table_View, 0, Index * 2 ** 20 + 4);
      Store (Physical, Frontier, Limit - Total_Bytes);
      Created := False;
      Dispatched := False;
      Retired := True;
      return True;
   end Reclaim_Stopped;
end AdaPX_RT.Launch;
