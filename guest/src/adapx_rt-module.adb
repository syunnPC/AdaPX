--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT.Processes; use AdaPX_RT.Processes;

package body AdaPX_RT.Module with SPARK_Mode is
   procedure Complete is
   begin
      Suspend_On (4 * 20);
   end Complete;
end AdaPX_RT.Module;
