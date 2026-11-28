--  SPDX-License-Identifier: Apache-2.0

package body AdaPX_RT.Console with SPARK_Mode is
   procedure Put (Item : Character) is
   begin
      Serial.Transmit (Item);
   end Put;

   procedure Put (Text : String) is
   begin
      for Item of Text loop
         Put (Item);
      end loop;
   end Put;

   procedure Put_Line (Text : String) is
   begin
      Put (Text);
      Put (ASCII.LF);
   end Put_Line;

   procedure Put_Hex (Value : Word) is
      Remaining : Word := Value;
      Digit : Word;
   begin
      for Index in 1 .. 8 loop
         Digit := Remaining / 16#1000_0000#;
         if Digit < 10 then
            Put (Character'Val (Character'Pos ('0') + Digit));
         else
            Put (Character'Val (Character'Pos ('a') + Digit - 10));
         end if;
         Remaining := Remaining * 16;
      end loop;
   end Put_Hex;

   function Try_Read return Word is
      Item : Word;
   begin
      Item := Serial.Receive;
      return Item;
   end Try_Read;

   function Read return Character is
      Item : Word;
   begin
      Item := Serial.Receive_Blocking;
      return Character'Val (Item);
   end Read;
end AdaPX_RT.Console;
