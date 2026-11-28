--  SPDX-License-Identifier: Apache-2.0

with Ada.Real_Time; use Ada.Real_Time;
with Ada.Real_Time.Delays;

package body System.Relative_Delays is
   type Half is mod 2 ** 16;
   procedure Delay_Process (Ticks : Half)
     with Import, Convention => C, External_Name => "adapx_delay_process";

   procedure Delay_For (Interval : Duration) is
   begin
      if Interval > 0.0 then
         Ada.Real_Time.Delays.Delay_Until (Clock + To_Time_Span (Interval));
      else
         Delay_Process (1);
      end if;
   end Delay_For;
end System.Relative_Delays;
