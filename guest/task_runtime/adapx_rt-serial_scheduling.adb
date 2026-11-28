--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT.Processes;

package body AdaPX_RT.Serial_Scheduling with SPARK_Mode is
   procedure Wait_For_Mailbox is
   begin
      Processes.Delay_Process (128);
   end Wait_For_Mailbox;
end AdaPX_RT.Serial_Scheduling;
