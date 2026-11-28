--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;

package Native_IPC with SPARK_Mode is
   procedure Start with Always_Terminates => False;
   procedure Exchange (Data : AdaPX_RT.Word)
     with Always_Terminates => False;
   procedure Test_Fault with Always_Terminates => False;
   function Stop return Boolean
     with Side_Effects, Always_Terminates => False;
   procedure Restart with Always_Terminates => False;
   procedure Retire_Workers with Always_Terminates => False;
   procedure Serve (Worker : AdaPX_RT.Word)
     with Always_Terminates => False, No_Return;
end Native_IPC;
