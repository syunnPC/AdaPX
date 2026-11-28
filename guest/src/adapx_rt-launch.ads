--  SPDX-License-Identifier: Apache-2.0

package AdaPX_RT.Launch
  with Preelaborate, SPARK_Mode, Abstract_State => Worker,
       Initializes => Worker
is
   function Activate return Boolean
     with Global => (In_Out => Worker), Side_Effects;
   function Reclaim_Stopped return Boolean
     with Global => (In_Out => Worker), Side_Effects;
end AdaPX_RT.Launch;
