--  SPDX-License-Identifier: Apache-2.0

package body AdaPX_RT.Storage
  with SPARK_Mode,
       Refined_State => (Arena => (Starts, Remaining, Previous_Owner,
                                 Ticket, Buffers, Clients, Sizes))
is
   type Half is mod 2 ** 16;
   Resource : constant Half := 4 * 26;
   Table : constant Half := 27;
   Physical : constant Half := 28;
   Config : constant Word := 4 * 29;
   First_Buffer : constant Half := 30;
   Frontier : constant Half := 16;
   Slot_Count : constant := 8;

   subtype Index is Word range 0 .. Slot_Count - 1;
   Remaining : Capacity := Capacity'Last;
   Previous_Owner : Owner := No_Owner;
   Last_Ticket : constant Word := Word'Last / Slot_Count;
   Ticket : Word range 1 .. Last_Ticket + 1 := 1;

   Buffers : array (Index) of Buffer := [others => No_Buffer];
   Clients : array (Index) of Owner := [others => No_Owner];
   Sizes : array (Index) of Size := [others => 0];
   Starts : array (Index) of Capacity := [others => 0];

   procedure Create (SRO : Half; TCO_And_Target, Description : Word)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_sto_create_typed";
   procedure Clear (Target : Half)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_sto_null";
   function Load (Slot, Offset : Half) return Word
     with Import, Convention => C, Global => null, Volatile_Function,
          External_Name => "adapx_sto_load";
   procedure Store (Slot, Offset : Half; Value : Word)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_sto_store";

   function Position (Item : Buffer) return Index;
   function Position (Item : Buffer) return Index is
     (Word (Item) mod Slot_Count);

   function Charge (Bytes : Size) return Capacity;
   function Charge (Bytes : Size) return Capacity is
     (8 + ((Bytes + 7) / 8) * 8);

   function Entry_Number (Header : Word) return Word;
   function Entry_Number (Header : Word) return Word is
     (Header / 2 ** 20);

   function Valid_Head (Header : Word) return Boolean;
   function Valid_Head (Header : Word) return Boolean is
     (Header mod 2 ** 20 = 4 and then Entry_Number (Header) <= Slot_Count);

   function Fits (Start, Cost : Capacity) return Boolean;
   function Fits (Start, Cost : Capacity) return Boolean is
     (Start <= Capacity'Last - Cost
      and then (for all Slot in Index =>
        Sizes (Slot) = 0
        or else Start + Cost <= Starts (Slot)
        or else Starts (Slot) + Charge (Sizes (Slot)) <= Start));

   function Find_Extent (Cost : Capacity) return Capacity
     with Post => Find_Extent'Result = Capacity'Last
       or else Fits (Find_Extent'Result, Cost);
   function Find_Extent (Cost : Capacity) return Capacity is
      Best : Capacity := Capacity'Last;
      Next : Word;
   begin
      if Fits (0, Cost) then
         return 0;
      end if;

      --  Every other free extent begins immediately after a live object.
      for Slot in Index loop
         if Sizes (Slot) /= 0 then
            Next := Starts (Slot) + Charge (Sizes (Slot));
            if Next < Best and then Fits (Next, Cost) then
               Best := Next;
            end if;
         end if;
         pragma Loop_Invariant
           (Best = Capacity'Last or else Fits (Best, Cost));
      end loop;
      return Best;
   end Find_Extent;

   function Open_Owner return Owner is
   begin
      if Previous_Owner = Owner'Last then
         return No_Owner;
      end if;
      Previous_Owner := Previous_Owner + 1;
      return Previous_Owner;
   end Open_Owner;

   function Available return Capacity is (Remaining);

   function Length (Client : Owner; Item : Buffer) return Size is
     (if Client /= No_Owner and then Item /= No_Buffer
        and then Buffers (Position (Item)) = Item
        and then Clients (Position (Item)) = Client
      then Sizes (Position (Item))
      else 0);

   function Allocate (Client : Owner; Bytes : Size) return Buffer is
      Cost : constant Capacity := Charge (Bytes);
      Item : Buffer;
      Target, Descriptor : Half;
      Header, Number, Next, Base, Limit : Word;
      Slot : Index;
      Start : Capacity;
   begin
      if Client = No_Owner or else Bytes = 0 or else Cost > Remaining
        or else Ticket > Last_Ticket
      then
         return No_Buffer;
      end if;

      Header := Load (Table, 0);
      Number := Entry_Number (Header);
      if not Valid_Head (Header) or else Number not in 1 .. Slot_Count then
         return No_Buffer;
      end if;

      Slot := Number - 1;
      Descriptor := 16 * Half (Number);
      Next := Load (Table, Descriptor);
      if Sizes (Slot) /= 0 or else Next mod 2 ** 20 /= 0
        or else Entry_Number (Next) > Slot_Count
        or else Entry_Number (Next) = Number
      then
         return No_Buffer;
      end if;

      Start := Find_Extent (Cost);
      if Start = Capacity'Last then
         return No_Buffer;
      end if;

      Base := Load (Physical, Frontier);
      Limit := Load (Physical, Frontier + 4);
      if Limit < Capacity'Last or else Base /= Limit - Capacity'Last
        or else Base mod 8 /= 0
      then
         return No_Buffer;
      end if;

      Target := 4 * (First_Buffer + Half (Slot));
      --  Expose this extent alone to GDP for the native object creation.
      Store (Physical, Frontier, Base + Start);
      Store (Physical, Frontier + 4, Base + Start + Cost);
      Create (Resource, Config + Word (Target) * 2 ** 16, Bytes + 65_535);
      Store (Physical, Frontier, Base);
      Store (Physical, Frontier + 4, Limit);

      Item := Buffer (Ticket * Slot_Count + Slot);
      Buffers (Slot) := Item;
      Clients (Slot) := Client;
      Sizes (Slot) := Bytes;
      Starts (Slot) := Start;
      Ticket := Ticket + 1;
      Remaining := Remaining - Cost;
      return Item;
   end Allocate;

   function Release (Client : Owner; Item : Buffer) return Boolean is
      Slot : constant Index := Position (Item);
      Bytes : constant Size := Length (Client, Item);
      Cost : constant Capacity := Charge (Bytes);
      Number : constant Word := Slot + 1;
      Descriptor : constant Half := 16 * Half (Number);
      Base, Limit, Header, Control, Extent : Word;
   begin
      if Bytes = 0 or else Cost > Capacity'Last - Remaining then
         return False;
      end if;

      Base := Load (Physical, Frontier);
      Limit := Load (Physical, Frontier + 4);
      Header := Load (Table, 0);
      Control := Load (Table, Descriptor);
      Extent := Load (Table, Descriptor + 4);
      if Limit < Capacity'Last or else Base /= Limit - Capacity'Last
        or else Starts (Slot) > Capacity'Last - Cost
        or else not Valid_Head (Header) or else Entry_Number (Header) = Number
        or else Control mod 256 /= 16#DF#
        or else Control / 256 /= Base + Starts (Slot) + 8
        or else Extent mod 65_536 /= Bytes - 1
      then
         return False;
      end if;

      --  The monitor's slot is the only copy of this AD outside the
      --  unreachable physical object header. Invalidate it before reuse.
      Clear (4 * (First_Buffer + Half (Slot)));
      Store (Table, Descriptor, Header and 16#FFF0_0000#);
      Store (Table, 0, Number * 2 ** 20 + 4);
      Buffers (Slot) := No_Buffer;
      Clients (Slot) := No_Owner;
      Sizes (Slot) := 0;
      Starts (Slot) := 0;
      Remaining := Remaining + Cost;
      return True;
   end Release;

   function Word_Fits (Client : Owner; Item : Buffer; Offset : Word)
                       return Boolean;
   function Word_Fits (Client : Owner; Item : Buffer; Offset : Word)
                       return Boolean
   is (Offset < Size'Last and then Offset + 4 <= Length (Client, Item));

   function Write
     (Client : Owner; Item : Buffer; Offset : Word; Value : Word)
      return Boolean
   is
   begin
      if not Word_Fits (Client, Item, Offset) then
         return False;
      end if;
      Store (First_Buffer + Half (Position (Item)), Half (Offset), Value);
      return True;
   end Write;

   procedure Read
     (Client : Owner; Item : Buffer; Offset : Word;
      Value : out Word; Success : out Boolean)
   is
   begin
      Success := Word_Fits (Client, Item, Offset);
      Value := 0;
      if Success then
         Value := Load (First_Buffer + Half (Position (Item)), Half (Offset));
      end if;
   end Read;
end AdaPX_RT.Storage;
