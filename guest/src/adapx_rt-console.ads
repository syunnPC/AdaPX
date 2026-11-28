--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT.Serial;

package AdaPX_RT.Console with Preelaborate, SPARK_Mode is
   procedure Put (Item : Character)
     with Global => (In_Out => Serial.Mailbox), No_Inline,
          Always_Terminates => False;
   procedure Put (Text : String)
     with Global => (In_Out => Serial.Mailbox), Inline_Always,
          Always_Terminates => False;
   procedure Put_Line (Text : String)
     with Global => (In_Out => Serial.Mailbox), Inline_Always,
          Always_Terminates => False;
   procedure Put_Hex (Value : Word)
     with Global => (In_Out => Serial.Mailbox), Always_Terminates => False;

   No_Input : constant Word := Serial.No_Input;
   function Try_Read return Word
     with Global => (In_Out => Serial.Mailbox), Side_Effects,
          Post => Try_Read'Result <= No_Input;

   function Read return Character
     with Global => (In_Out => Serial.Mailbox), Side_Effects,
          Always_Terminates => False;
end AdaPX_RT.Console;
