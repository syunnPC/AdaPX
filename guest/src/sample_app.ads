--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;

package Sample_App with SPARK_Mode is
   subtype Sample_Count is AdaPX_RT.Payload range 1 .. 5;
   procedure Run (Count : Sample_Count)
     with Always_Terminates => False;
end Sample_App;
