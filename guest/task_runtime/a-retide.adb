--  SPDX-License-Identifier: Apache-2.0

package body Ada.Real_Time.Delays is
   type Half is mod 2 ** 16;
   procedure Delay_Process (Ticks : Half)
     with Import, Convention => C, External_Name => "adapx_delay_process";

   procedure Delay_Until (T : Time) is
      Left : Time_Span;
   begin
      loop
         Left := T - Clock;
         exit when Left <= Time_Span_Zero;
         Delay_Process (Half (Long_Long_Integer'Min
                              (Long_Long_Integer (Left), 32_767)));
      end loop;
   end Delay_Until;

   function To_Duration (T : Time) return Duration is
     (Ada.Real_Time.To_Duration (T - Time_First));
end Ada.Real_Time.Delays;
