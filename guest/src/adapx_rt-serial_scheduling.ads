--  SPDX-License-Identifier: Apache-2.0

private package AdaPX_RT.Serial_Scheduling with Preelaborate, SPARK_Mode is
   procedure Wait_For_Mailbox
     with Global => null, Always_Terminates => False;
end AdaPX_RT.Serial_Scheduling;
