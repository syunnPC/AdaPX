--  SPDX-License-Identifier: Apache-2.0

package AdaPX_RT.Serial
  with Preelaborate, SPARK_Mode,
       Abstract_State =>
         (Mailbox with
          External => (Async_Readers, Async_Writers)),
       Initializes => null
is
   function Try_Transmit (Item : Character) return Boolean
     with Global => (In_Out => Mailbox), Side_Effects;

   procedure Transmit (Item : Character)
     with Global => (In_Out => Mailbox), Always_Terminates => False;

   No_Input : constant Word := 256;
   function Receive return Word
     with Global => (In_Out => Mailbox), Side_Effects,
          Post => Receive'Result <= No_Input;

   function Receive_Blocking return Word
     with Global => (In_Out => Mailbox), Side_Effects,
          Always_Terminates => False,
          Post => Receive_Blocking'Result < No_Input;
end AdaPX_RT.Serial;
