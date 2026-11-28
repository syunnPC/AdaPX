--  SPDX-License-Identifier: Apache-2.0

package Ada.Real_Time.Delays with Preelaborate is
   subtype Time is Ada.Real_Time.Time;
   procedure Delay_Until (T : Time);
   function To_Duration (T : Time) return Duration;
end Ada.Real_Time.Delays;
