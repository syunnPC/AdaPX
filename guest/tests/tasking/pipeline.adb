--  SPDX-License-Identifier: Apache-2.0

with Ada.Real_Time;      use Ada.Real_Time;
with AdaPX_RT;           use AdaPX_RT;
with AdaPX_RT.Console;   use AdaPX_RT.Console;
with AdaPX_RT.Processes; use AdaPX_RT.Processes;

package body Pipeline is
   type Byte is mod 2 ** 8;
   type Payload is array (Natural range 0 .. 16_999) of Byte
     with Volatile_Components;
   type Buffer is access all Payload with Convention => C;
   function Allocate (Length : Word) return Buffer
     with Import, Convention => C, External_Name => "malloc";
   procedure Free (Item : Buffer)
     with Import, Convention => C, External_Name => "free";

   protected Start_Order is
      procedure Mark (Id : Word);
      function Correct return Boolean;
   private
      Order : Word := 0;
   end Start_Order;

   protected Input is
      procedure Publish (Value : Word);
      entry Take (Value : out Word);
   private
      Data : Word := 0;
      Remaining : Natural := 0;
      Ready : Boolean := False;
   end Input;

   protected Result is
      procedure Publish (Value : Word);
      procedure Confirm (Item : Character);
      entry Take (Value : out Word);
   private
      Data : Word := 0;
      Ready : Boolean := False;
      Produced : Boolean := False;
      Receipts : Natural := 0;
      Received_X, Received_Y : Boolean := False;
   end Result;

   protected Audit_Gate is
      procedure Open;
      entry Wait;
   private
      Released : Boolean := False;
   end Audit_Gate;

   protected body Input is
      procedure Publish (Value : Word) is
      begin
         Data := (if Take'Count = 2 then Value else 0);
         Remaining := 2;
         Ready := True;
      end Publish;

      entry Take (Value : out Word) when Ready is
      begin
         Value := Data;
         Data := Data + 1;
         Remaining := Remaining - 1;
         Ready := Remaining /= 0;
      end Take;
   end Input;

   protected body Result is
      procedure Publish (Value : Word) is
      begin
         Data := Value;
         Produced := True;
         Ready := Receipts = 2;
      end Publish;

      procedure Confirm (Item : Character) is
      begin
         Received_X := Received_X or Item = 'x';
         Received_Y := Received_Y or Item = 'y';
         Receipts := Receipts + 1;
         Ready := Produced and Receipts = 2;
      end Confirm;

      entry Take (Value : out Word) when Ready is
      begin
         Value := (if Received_X and Received_Y then Data else 0);
         Ready := False;
      end Take;
   end Result;

   protected body Start_Order is
      procedure Mark (Id : Word) is
      begin
         Order := Order * 10 + Id;
      end Mark;

      function Correct return Boolean is (Order = 231);
   end Start_Order;

   protected body Audit_Gate is
      procedure Open is
      begin
         Released := True;
      end Open;

      entry Wait when Released is
      begin
         null;
      end Wait;
   end Audit_Gate;

   procedure Acknowledge_Input;

   procedure Acknowledge_Input is
      Item : Character;
   begin
      Item := Read;
      Put ('+');
      Put ('+');
      Result.Confirm (Item);
   end Acknowledge_Input;

   task Consumer with Priority => 5;
   task Producer with Priority => 10;
   task Auditor with Priority => 7;

   task body Consumer is
      Value : Word;
      Near_Data : constant Buffer := Allocate (10_000);
      Far_Data : constant Buffer := Allocate (17_000);
      Small, Reused : Buffer;
   begin
      Start_Order.Mark (Role);
      if Near_Data = null or else Far_Data = null then
         Result.Publish (0);
      else
         Near_Data (9_999) := 55;
         Far_Data (16_999) := 172;
         Input.Take (Value);
         Acknowledge_Input;
         if Near_Data (9_999) /= 55 or else Far_Data (16_999) /= 172 then
            Value := 0;
         end if;
         Free (Near_Data);
         Free (Far_Data);
         for Attempt in 1 .. 4 loop
            Small := Allocate (10_000);
            Reused := Allocate (17_000);
            if Small = null or else Reused = null then
               Value := 0;
            end if;
            Free (Small);
            Free (Reused);
         end loop;
         Result.Publish (Value * 2 + Role);
      end if;
   end Consumer;

   task body Producer is
      Near_Data : constant Buffer := Allocate (10_000);
      Far_Data : constant Buffer := Allocate (17_000);
      Value : Word := 0;
      Start : Time;
      Deadline : Time;
   begin
      Start_Order.Mark (Role);
      Start := Clock;
      Deadline := Start + Milliseconds (700);
      delay 0.02;
      delay until Deadline;
      if Near_Data /= null and then Far_Data /= null
        and then Clock >= Deadline and then Start_Order.Correct
      then
         Near_Data (9_999) := 23;
         Far_Data (16_999) := 99;
         Value := Role * 10;
      end if;
      Free (Near_Data);
      Free (Far_Data);
      Input.Publish (Value);
   end Producer;

   task body Auditor is
      Value : Word;
   begin
      Start_Order.Mark (Role);
      Input.Take (Value);
      Acknowledge_Input;
      Audit_Gate.Wait;
      delay 0.02;
      if Value = 20 then
         Put_Line ("task auditor finished");
      else
         Put_Line ("task queue order failed");
      end if;
   end Auditor;

   function Output return Word is
      Value : Word;
   begin
      Result.Take (Value);
      return Value;
   end Output;

   procedure Release_Auditor is
   begin
      Audit_Gate.Open;
   end Release_Auditor;
end Pipeline;
