--  SPDX-License-Identifier: Apache-2.0

package AdaPX_RT.Processes with Preelaborate, SPARK_Mode is
   --  An environment selector is four times its access slot.
   type Selector is mod 2 ** 16;
   type Status is mod 2 ** 8;
   subtype Delay_Ticks is Selector range 1 .. 32_767;

   function Role return Word
     with Import, Convention => C, Global => null,
          External_Name => "adapx_process_role";

   function Try_Send (Port, Object : Selector) return Status
     with Import, Convention => C, Global => null, Side_Effects,
          Always_Terminates => True,
          External_Name => "adapx_conditional_send";

   function Try_Receive (Port : Selector) return Status
     with Import, Convention => C, Global => null, Side_Effects,
          Always_Terminates => True,
          External_Name => "adapx_conditional_receive";

   procedure Receive (Port : Selector)
     with Import, Convention => C, Global => null, Always_Terminates => False,
          External_Name => "adapx_receive";

   procedure Delay_Process (Ticks : Delay_Ticks)
     with Import, Convention => C, Global => null, Always_Terminates => False,
          External_Name => "adapx_delay_process";

   procedure Suspend_On (Port : Selector)
     with Import, Convention => C, Global => null, Always_Terminates => False,
          External_Name => "adapx_send_process";

   function Received_Word return Word
     with Import, Convention => C, Global => null, Volatile_Function,
          External_Name => "adapx_received_word";

   procedure Write_Message (Data : Word)
     with Import, Convention => C, Global => null, Always_Terminates => True,
          External_Name => "adapx_write_message_word";
end AdaPX_RT.Processes;
