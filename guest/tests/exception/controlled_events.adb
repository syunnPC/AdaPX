--  SPDX-License-Identifier: Apache-2.0

with Ada.Finalization;
with Ada.Unchecked_Deallocation;
with AdaPX_RT.Console;

package body Controlled_Events is
   Initialized, Adjusted, Finalized : Natural := 0;
   Sequence, Released : Natural := 0;
   Fail_On_Second : Boolean := False;
   Interrupted : exception;

   type Counted is new Ada.Finalization.Controlled with record
      Item : Natural := 0;
   end record;
   overriding procedure Initialize (Object : in out Counted);
   overriding procedure Adjust (Object : in out Counted);
   overriding procedure Finalize (Object : in out Counted);

   type Guard is new Ada.Finalization.Limited_Controlled with record
      Index : Natural := 0;
   end record;
   overriding procedure Initialize (Object : in out Guard);
   overriding procedure Finalize (Object : in out Guard);

   type Library_Guard is new Ada.Finalization.Limited_Controlled
     with null record;
   overriding procedure Finalize (Object : in out Library_Guard);

   procedure Interrupt_With_Guards with No_Inline;

   overriding procedure Initialize (Object : in out Counted) is
   begin
      Initialized := Initialized + 1;
      Object.Item := Initialized;
   end Initialize;

   overriding procedure Adjust (Object : in out Counted) is
   begin
      Adjusted := Adjusted + 1;
      Object.Item := Object.Item + 10;
   end Adjust;

   overriding procedure Finalize (Object : in out Counted) is
   begin
      Finalized := Finalized + 1;
      Object.Item := 0;
   end Finalize;

   overriding procedure Initialize (Object : in out Guard) is
   begin
      Sequence := Sequence + 1;
      Object.Index := Sequence;
   end Initialize;

   overriding procedure Finalize (Object : in out Guard) is
   begin
      Released := Released * 10 + Object.Index;
      if Fail_On_Second and then Object.Index = 2 then
         raise Interrupted with "finalizer failed";
      end if;
      Object.Index := 0;
   end Finalize;

   overriding procedure Finalize (Object : in out Library_Guard) is
      pragma Unreferenced (Object);
   begin
      AdaPX_RT.Console.Put_Line ("finalized library object");
   end Finalize;

   Library_Object : Library_Guard;
   pragma Unreferenced (Library_Object);

   procedure Interrupt_With_Guards is
      First : Guard;
      Second : Guard;
   begin
      if First.Index /= 1 or else Second.Index /= 2 then
         raise Program_Error with "limited initialization";
      end if;
      raise Interrupted;
   end Interrupt_With_Guards;

   procedure Exercise is
      Caught_Finalizer_Failure : Boolean := False;
   begin
      declare
         Left, Right : Counted;
      begin
         if Right.Item /= 2 then
            raise Program_Error with "missing initialization";
         end if;
         Right := Left;
         if Right.Item /= 11 then
            raise Program_Error with "missing adjustment";
         end if;
      end;
      if Initialized /= 2 or else Adjusted /= 1 or else Finalized /= 3 then
         raise Program_Error with "normal scope lifetime";
      end if;
      AdaPX_RT.Console.Put_Line ("initialized, adjusted and finalized");

      begin
         Interrupt_With_Guards;
      exception
         when Interrupted =>
            if Released /= 21 then
               raise Program_Error with "unwind finalization order";
            end if;
            AdaPX_RT.Console.Put_Line ("finalized during unwinding");
      end;

      Sequence := 0;
      Released := 0;
      Fail_On_Second := True;
      begin
         declare
            First, Second : Guard;
         begin
            if First.Index /= 1 or else Second.Index /= 2 then
               raise Interrupted with "incorrect guard initialization";
            end if;
         end;
      exception
         when Program_Error => Caught_Finalizer_Failure := True;
      end;
      if not Caught_Finalizer_Failure or else Released /= 21 then
         raise Program_Error with "finalization stopped on first failure";
      end if;
      AdaPX_RT.Console.Put_Line ("completed finalization after failure");

      Sequence := 0;
      Released := 0;
      Fail_On_Second := False;
      declare
         type Reference is access Guard;
         procedure Free is new Ada.Unchecked_Deallocation (Guard, Reference);
         First : Reference := new Guard;
         Second : constant Reference := new Guard;
      begin
         if First.Index /= 1 or else Second.Index /= 2 then
            raise Program_Error with "heap object initialization";
         end if;
         Free (First);
         if First /= null or else Released /= 1 then
            raise Program_Error with "explicit deallocation failed";
         end if;
      end;
      if Released /= 12 then
         raise Program_Error with "collection finalization failed";
      end if;
      AdaPX_RT.Console.Put_Line ("finalized heap objects");
   end Exercise;
end Controlled_Events;
