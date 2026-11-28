--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT; use AdaPX_RT;

procedure Runtime_Checks is
   A, B, C, D : Object_Handle;
   First, Second : Task_Ref;
   Result : Word;
   Sent : Boolean;
begin
   Initialize;
   First := Create_Task;
   Second := Create_Task;
   pragma Assert (First /= Idle and Second /= Idle and First /= Second);
   A := Allocate (First, 17);
   B := Allocate (First, 18);
   C := Allocate (First, 19);
   D := Allocate (First, 20);
   pragma Assert
     (A /= No_Object and B /= No_Object and
      C /= No_Object and D /= No_Object);
   declare
      Full : constant Object_Handle := Allocate (First, 21);
   begin
      pragma Assert (Full = No_Object);
   end;
   Release (First, A);
   D := Allocate (First, 22);
   pragma Assert (D /= A and Load (First, D) = 22);
   pragma Assert (Load (First, A) = No_Message);
   Release (First, A);
   Release (Second, D);
   pragma Assert (Load (First, D) = 22);

   Wait (First, 1);
   Wait (Second, 2);
   Sent := Send (1, 31);
   pragma Assert (Sent and Is_Ready (First) and not Is_Ready (Second));
   Sent := Send (1, 32);
   pragma Assert (not Sent and Peek (1) = 31);
   Sent := Send_Object (First, Second, 1, D);
   pragma Assert (not Sent and Load (First, D) = 22);
   Result := Receive (1);
   pragma Assert (Result = 31 and Peek (1) = No_Message);

   Sent := Send_Object (First, Second, 2, D);
   pragma Assert (Sent and Is_Ready (Second));
   Finish (First);
   pragma Assert (Load (First, B) = No_Message);
   A := Receive_Object (First, 2);
   pragma Assert (A = No_Object);
   Result := Receive (2);
   pragma Assert (Result = No_Message);
   A := Receive_Object (Second, 2);
   pragma Assert (A = D and Load (Second, A) = 22);
   Sent := Send_Object (Second, Second, 2, A);
   pragma Assert (Sent);
   Finish (Second);
   pragma Assert (Peek (2) = No_Message and Load (Second, A) = No_Message);

   Initialize;
   First := Create_Task;
   A := Allocate (First, 23);
   pragma Assert (A /= D and A /= B and Load (First, A) = 23);

   Tick (Word'Last - 1);
   Delay_Task (First, 3);
   Tick (2);
   pragma Assert (Clock = 0 and not Is_Ready (First));
   Tick;
   pragma Assert (Clock = 1 and Is_Ready (First));
end Runtime_Checks;
