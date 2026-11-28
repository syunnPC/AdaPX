--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT.Console; use AdaPX_RT.Console;
with AdaPX_RT.Processes; use AdaPX_RT.Processes;
package body Tasks is
   protected Gate is
      procedure Open;
      entry Wait;
   private
      Ready : Boolean := False;
   end Gate;
   protected body Gate is
      procedure Open is
      begin
         Ready := True;
      end Open;
      entry Wait when Ready is
      begin
         raise Program_Error with "entry";
      end Wait;
   end Gate;
   Failure : exception;
   task Failing_Worker;
   task Checking_Worker;
   task body Failing_Worker is
      Limit : constant Integer := Integer'Last - Integer (Role);
      Result : Integer with Volatile;
      pragma Unreferenced (Result);
   begin
      begin
         Result := Limit + 3;
      exception
         when Constraint_Error =>
            raise Failure;
      end;
   end Failing_Worker;
   task body Checking_Worker is
      subtype Small is Integer range 3 .. 5;
      Source : constant Integer := Integer (Role);
      Item : Small with Volatile;
      pragma Unreferenced (Item);
   begin
      begin
         Item := Source;
      exception
         when Constraint_Error =>
            begin
               Gate.Wait;
            exception
               when Program_Error =>
                  Put_Line ("task handled both exceptions");
            end;
      end;
   end Checking_Worker;
   procedure Release is
   begin
      Gate.Open;
   end Release;
end Tasks;
