--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT.Serial_Scheduling; use AdaPX_RT.Serial_Scheduling;

package body AdaPX_RT.Serial
  with SPARK_Mode, Refined_State => (Mailbox => (Tx_Flag, Tx, Rx_Flag, Rx))
is
   type Byte is mod 2 ** 8;
   Tx_Flag : Byte with Import, Volatile, Async_Readers, Async_Writers,
     Convention => C, External_Name => "__adapx_serial_tx_flag";
   Tx : Byte with Import, Volatile, Async_Readers,
     Convention => C, External_Name => "__adapx_serial_tx";
   Rx_Flag : Byte with Import, Volatile, Async_Readers, Async_Writers,
     Convention => C, External_Name => "__adapx_serial_rx_flag";
   Rx : Byte with Import, Volatile, Async_Writers,
     Convention => C, External_Name => "__adapx_serial_rx";

   --  Keep each flag and byte exchange free of scheduling calls. On the
   --  single GDP the AP accesses each byte only during its own flag phase.
   function Try_Transmit (Item : Character) return Boolean is
      Pending : Byte;
   begin
      Pending := Tx_Flag;
      if Pending /= 0 then
         return False;
      end if;
      Tx := Character'Pos (Item);
      Tx_Flag := 1;
      return True;
   end Try_Transmit;

   procedure Transmit (Item : Character) is
      Sent : Boolean;
   begin
      loop
         Sent := Try_Transmit (Item);
         exit when Sent;
         Wait_For_Mailbox;
      end loop;
   end Transmit;

   function Receive return Word is
      Ready, Item : Byte;
   begin
      Ready := Rx_Flag;
      if Ready = 0 then
         return No_Input;
      end if;
      Item := Rx;
      Rx_Flag := 0;
      return Word (Item);
   end Receive;

   function Receive_Blocking return Word is
      Item : Word;
   begin
      loop
         Item := Receive;
         exit when Item < No_Input;
         Wait_For_Mailbox;
      end loop;
      return Item;
   end Receive_Blocking;
end AdaPX_RT.Serial;
