--  SPDX-License-Identifier: Apache-2.0

with Ada.Exceptions;
with AdaPX_RT.Console;
with Controlled_Events;

procedure Exception_Main is
   Fault : exception;

   procedure Raise_Fault with No_Inline;
   procedure Clean_Up with No_Inline;
   function Temporary return String with No_Inline;
   procedure Raise_After_Evaluation (Text : String) with No_Inline;

   procedure Raise_Fault is
   begin
      raise Fault with "payload";
   end Raise_Fault;

   procedure Clean_Up is
   begin
      Raise_Fault;
   exception
      when others =>
         AdaPX_RT.Console.Put_Line ("cleaned up");
         raise;
   end Clean_Up;

   function Temporary return String is
      Length : Positive with Volatile;
   begin
      Length := 256;
      return [1 .. Length => 'X'];
   end Temporary;

   procedure Raise_After_Evaluation (Text : String) is
   begin
      if Text'Length = 256 then
         raise Fault;
      end if;
      raise Program_Error with "wrong temporary size";
   end Raise_After_Evaluation;

   type Small_Range is range 1 .. 3;
   Value : Integer with Volatile;
   Result : Small_Range with Volatile;
begin
   begin
      Clean_Up;
   exception
      when Occurrence : Fault =>
         AdaPX_RT.Console.Put_Line
           (Ada.Exceptions.Exception_Message (Occurrence));
         AdaPX_RT.Console.Put_Line
           (Ada.Exceptions.Exception_Name (Occurrence));
   end;

   begin
      Value := 7;
      Result := Small_Range (Value);
      if Result = Small_Range'First then
         AdaPX_RT.Console.Put_Line ("unexpected first value");
      else
         AdaPX_RT.Console.Put_Line ("missing check");
      end if;
   exception
      when Constraint_Error =>
         AdaPX_RT.Console.Put_Line ("caught range check");
   end;

   --  Twenty results would overflow the secondary stack without the
   --  compiler-generated cleanup on the exception path.
   for J in 1 .. 20 loop
      begin
         Raise_After_Evaluation (Temporary);
      exception
         when Fault => null;
      end;
   end loop;
   AdaPX_RT.Console.Put_Line ("released temporary strings");
   Controlled_Events.Exercise;
end Exception_Main;
