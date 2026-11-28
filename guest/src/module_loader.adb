--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;           use AdaPX_RT;
with AdaPX_RT.Console;   use AdaPX_RT.Console;
with AdaPX_RT.Module_Control; use AdaPX_RT.Module_Control;
with AdaPX_RT.Processes;      use AdaPX_RT.Processes;

package body Module_Loader with SPARK_Mode is
   type Byte is mod 2 ** 8;
   Max_Code : constant := 8_192;
   Max_Data : constant := 65_536;
   Legacy_Data : constant := 16_384;
   Max_Targets : constant := 4_096;
   Max_Segments : constant := 8;
   First_Segment : constant := 12;
   subtype Segment_Index is Word range 1 .. Max_Segments;
   subtype Code_Length is Word range 9 .. Max_Code;
   type Segment_Lengths is array (Segment_Index) of Code_Length;
   Module_AP : constant := 104;
   Code : array (Word range 0 .. Max_Code - 1) of Byte := [others => 0];
   Frame_Started, Frame_Ended : Boolean := False;

   Resource : constant Selector := 4 * 64;
   Code_Config : constant Word := 4 * 65;
   Context_Config : constant Word := 4 * 66;
   Domain : constant Selector := 4 * 67;
   Process : constant Selector := 4 * 68;
   Carrier : constant Selector := 4 * 69;
   Data : constant Selector := 4 * 70;
   Done_Port : constant Selector := 4 * 71;
   Fault_Port : constant Selector := 4 * 72;
   Completion : constant Selector := 4 * 73;
   Code_Slot : constant Selector := 74;
   Context_Slot : constant Selector := 75;
   Code_AD : constant Selector := Code_Slot * 4;
   Context_AD : constant Selector := Context_Slot * 4;
   Dispatch_Port : constant Selector := 4 * 24;

   function Nibble return Word with Side_Effects;
   function Nibble return Word is
      Input : Word;
   begin
      if Frame_Ended then
         return No_Message;
      end if;
      for Attempt in 1 .. 1_000_000 loop
         Input := Try_Read;
         if Input not in No_Input | Character'Pos (' ')
           | Character'Pos (ASCII.LF) | Character'Pos (ASCII.CR)
           | Character'Pos (ASCII.HT)
         then
            Frame_Started := True;
         end if;
         case Input is
            when Character'Pos ('0') .. Character'Pos ('9') =>
               return Input - Character'Pos ('0');
            when Character'Pos ('a') .. Character'Pos ('f') =>
               return 10 + Input - Character'Pos ('a');
            when Character'Pos ('A') .. Character'Pos ('F') =>
               return 10 + Input - Character'Pos ('A');
            when Character'Pos (ASCII.LF) =>
               if Frame_Started then
                  Frame_Ended := True;
                  return No_Message;
               end if;
            when No_Input | Character'Pos (' ') | Character'Pos (ASCII.CR)
               | Character'Pos (ASCII.HT) =>
               null;
            when others =>
               return No_Message;
         end case;
      end loop;
      return No_Message;
   end Nibble;

   procedure Discard_Remainder with Always_Terminates => False;
   procedure Discard_Remainder is
      Input : Word;
   begin
      if not Frame_Started or else Frame_Ended then
         return;
      end if;
      loop
         Input := Try_Read;
         exit when Input = Character'Pos (ASCII.LF);
      end loop;
      Frame_Ended := True;
   end Discard_Remainder;

   subtype Hex_Count is Positive range 1 .. 4;
   function Hex (Count : Hex_Count) return Word with Side_Effects;
   function Hex (Count : Hex_Count) return Word is
      Value : Word := 0;
      Next : Word;
   begin
      for Position in 1 .. Count loop
         Next := Nibble;
         if Next > 15 then
            return No_Message;
         end if;
         Value := Value * 16 + Next;
      end loop;
      return Value;
   end Hex;

   function Half (Start : Word) return Word
     with Pre => Start < Max_Code - 1;
   function Half (Start : Word) return Word is
     (Word (Code (Start)) + 256 * Word (Code (Start + 1)));

   function Rounded (Length : Word) return Word;
   function Rounded (Length : Word) return Word is (((Length + 7) / 8) * 8);

   function Arena_Capacity return Word with Side_Effects;
   function Arena_Capacity return Word is
      Start, Limit : Word;
   begin
      Enter (1, Resource);
      Copy (4 * 4 + 1, Code_AD);
      Enter (1, 4 * 3);
      Start := Load (Code_Slot, 8);
      Limit := Load (Code_Slot, 12);
      Clear (Code_AD);
      return Limit - Start;
   end Arena_Capacity;

   procedure Read_Code (Length : Word; Sum : in out Word;
                        Success : out Boolean)
     with Pre => Length in 9 .. Max_Code;
   procedure Read_Code (Length : Word; Sum : in out Word;
                        Success : out Boolean)
   is
      Next : Word;
   begin
      Success := False;
      for Position in Word range 0 .. Length - 1 loop
         Next := Hex (2);
         if Next > 255 then
            return;
         end if;
         Code (Position) := Byte (Next);
         Sum := (Sum + Next) mod 65_536;
      end loop;
      Success := True;
   end Read_Code;

   procedure Install_Code (Length : Word; Segment : Segment_Index)
     with Pre => Length in 9 .. Max_Code;
   procedure Install_Code (Length : Word; Segment : Segment_Index) is
      Padded : constant Word := ((Length + 3) / 4) * 4;
      Target : constant Selector := 4 * (First_Segment +
                                         Selector (Segment) - 1) + 1;
      Position : Word := 0;
      Value : Word;
   begin
      Create (Resource, Code_Config + Word (Code_AD) * 2 ** 16,
              Padded + 65_535);
      while Position < Padded loop
         Value := 0;
         for Byte_Index in reverse Word range 0 .. 3 loop
            Value := Value * 256;
            if Position + Byte_Index < Length then
               Value := Value + Word (Code (Position + Byte_Index));
            end if;
         end loop;
         Store (Code_Slot, Selector (Position), Value);
         Position := Position + 4;
      end loop;
      Enter (1, Domain);
      Copy (Code_AD, Target);
      Restrict (2 ** 19, Target);
      if Segment = 1 then
         Copy (Target, 4 * 2 + 1);
      end if;
      Enter (1, 4 * 3);
      Clear (Code_AD);
   end Install_Code;

   procedure Install_Context (Context_Size, Initial_SP, Data_Size : Word)
     with Pre => Context_Size in 16 .. 1_024
       and Initial_SP in 16 .. Context_Size and Data_Size in 4 .. Max_Data;
   procedure Install_Context (Context_Size, Initial_SP, Data_Size : Word) is
   begin
      Create (Resource, Context_Config + Word (Context_AD) * 2 ** 16,
              (Module_AP - 1) * 2 ** 16 + Context_Size - 1);
      Allocate (Resource, Data, Data_Size + 65_535);
      Store (Context_Slot, 0, Initial_SP * 2 ** 16);
      Store (Context_Slot, 4, 64 * 2 ** 16 + 8);
      Enter (2, Context_AD);
      Enter (3, Process);
      Enter (1, Resource);
      Copy (Context_AD, 2);
      Copy (Data, 4 * 1 + 2);
      Copy (4 * 5 + 1, 4 * 3 + 2);
      Copy (4 * 5 + 1, 4 * 5 + 2);
      Copy (Data, 4 * 16 + 2);
      Copy (4 * 17, 4 * 17 + 2);
      Copy (Completion, 4 * 20 + 2);
      Copy (Context_AD, 4 * 3 + 3);
      Copy (Data, 4 * 4 + 3);
      Enter (1, 4 * 3);
      Enter (2, 4 * 2);
      Enter (3, 4 * 2);
   end Install_Context;

   procedure Read_Targets (Bytes, Count : Word;
                           Lengths : Segment_Lengths;
                           Sum : in out Word; Success : out Boolean)
     with Pre => Bytes in 4 .. Max_Targets and Bytes mod 4 = 0
       and Count in Segment_Index;
   procedure Read_Targets (Bytes, Count : Word;
                           Lengths : Segment_Lengths;
                           Sum : in out Word; Success : out Boolean)
   is
      Next, Value, Selected, Segment, Bit, Scale : Word;
   begin
      Success := False;
      Allocate (Resource, Code_AD, Bytes + 65_535);
      for Entry_Index in Word range 0 .. Bytes / 4 - 1 loop
         Value := 0;
         Scale := 1;
         for Byte_Index in Word range 0 .. 3 loop
            Next := Hex (2);
            if Next > 255 then
               return;
            end if;
            Sum := (Sum + Next) mod 65_536;
            Value := Value + Next * Scale;
            Scale := Scale * 256;
         end loop;
         Selected := Value mod 65_536;
         Bit := Value / 65_536;
         if Selected mod 4 /= 0
           or else Selected / 4 not in First_Segment
                                      .. First_Segment + Count - 1
         then
            return;
         end if;
         Segment := Selected / 4 - First_Segment + 1;
         if Bit < 64 or else Bit >= Lengths (Segment) * 8 then
            return;
         end if;
         Store (Code_Slot, Selector (4 * Entry_Index), Value);
      end loop;

      Enter (2, Context_AD);
      Copy (Code_AD, 4 * 18 + 2);
      Restrict (2 ** 19, 4 * 18 + 2);
      Enter (2, 4 * 2);
      Clear (Code_AD);
      Success := True;
   end Read_Targets;

   procedure Load_Initial_Data (Length : Word; Sum : in out Word;
                                Success : out Boolean)
     with Pre => Length <= Max_Data;
   procedure Load_Initial_Data (Length : Word; Sum : in out Word;
                                Success : out Boolean)
   is
      Next : Word;
      Value : Word := 0;
      Scale : Word := 1;
   begin
      Success := False;
      if Length > 0 then
         for Position in Word range 0 .. Length - 1 loop
            Next := Hex (2);
            if Next > 255 then
               return;
            end if;
            Sum := (Sum + Next) mod 65_536;
            Value := Value + Next * Scale;
            if Position mod 4 = 3 or else Position + 1 = Length then
               Store (Data / 4, Selector (Position - Position mod 4), Value);
               Value := 0;
               Scale := 1;
            else
               Scale := Scale * 256;
            end if;
         end loop;
      end if;
      Success := True;
   end Load_Initial_Data;

   procedure Unload with Global => (In_Out => Machine_Image);
   procedure Unload is
      Start, Limit : Word;
   begin
      --  The supervisor owns the last external aliases after dequeue.
      Enter (1, Domain);
      Clear (4 * 2 + 1);
      for Segment in Segment_Index loop
         Clear (4 * (First_Segment + Selector (Segment) - 1) + 1);
      end loop;
      Enter (2, Context_AD);
      Clear (2);
      Clear (4 * 18 + 2);
      Enter (3, Process);
      Clear (4 * 3 + 3);
      Clear (4 * 4 + 3);
      Enter (3, Carrier);
      Clear (4 * 3 + 3);
      Clear (4 * 6 + 3);
      Enter (2, 4 * 2);
      Enter (3, 4 * 2);
      Clear (Code_AD);
      Clear (Context_AD);
      Clear (Data);

      Enter (1, Resource);
      Copy (4 * 3 + 1, Code_AD);
      Copy (4 * 4 + 1, Context_AD);
      Copy (4 * 6 + 1, Data);
      Start := Load (Context_Slot, 8);
      Limit := Load (Context_Slot, 12);
      Store (Code_Slot, 0, 16#0010_0004#);
      for Slot in Word range 1 .. Max_Segments + 2 loop
         Store (Code_Slot, Selector (16 * Slot), (Slot + 1) * 2 ** 20);
      end loop;
      Store (Code_Slot, 16 * (Max_Segments + 3), 0);
      Store (Context_Slot, 16, Start);
      Store (Context_Slot, 20, Limit);
      Store (Data / 4, 0, 16#24#);
      Clear (Code_AD);
      Clear (Context_AD);
      Clear (Data);
      Enter (1, 4 * 3);

      Store (Process / 4, 20, 9);
      Store (Process / 4, 24, 16#FFFF_0000#);
      Store (Process / 4, 28, Word'Last);
      Store (Carrier / 4, 0, 9 * 2 ** 16);
      Store (Carrier / 4, 16, 0);
   end Unload;

   procedure Run is
      Length, Data_Length, Low, Sum, Expected, Candidate : Word;
      Count : Word := 1;
      Data_Size : Word := Legacy_Data;
      Targets : Word := 0;
      Lengths : Segment_Lengths := [others => Code_Length'First];
      Context_Size, Initial_SP : Word := 0;
      Access_Size, Constants : Word := 0;
      Charge : Word := 0;
      Capacity : Word;
      Result : Status;
      Valid : Boolean;
   begin
      Frame_Started := False;
      Frame_Ended := False;
      Put_Line ("Send hex code length, data length, bytes, and byte sum.");
      Length := Hex (4);
      Data_Length := Hex (4);
      if Length = 65_535 then
         Low := Hex (4);
         if Data_Length <= 1 and Low <= 65_535 then
            Data_Length := Data_Length * 65_536 + Low;
         else
            Data_Length := No_Message;
         end if;
         Count := Hex (4);
         Data_Size := Hex (4);
         Targets := Hex (4);
         if Data_Size <= 65_535 then
            Data_Size := Data_Size + 1;
         end if;
      end if;

      if Count not in Segment_Index
        or else Data_Size not in 4 .. Max_Data
        or else Data_Length > Data_Size
        or else Targets > Max_Targets or else Targets mod 4 /= 0
        or else (Count = 1) /= (Targets = 0)
      then
         Discard_Remainder;
         Put_Line ("invalid module length");
         return;
      end if;

      for Segment in Word range 1 .. Count loop
         if Length = 65_535 then
            Candidate := Hex (4);
         else
            Candidate := Length;
         end if;
         if Candidate not in Code_Length then
            Discard_Remainder;
            Put_Line ("invalid module length");
            return;
         end if;
         Lengths (Segment) := Candidate;
         Charge := Charge + 8 + Rounded (Lengths (Segment));
      end loop;
      if Targets /= 0 then
         Charge := Charge + 8 + Rounded (Targets);
      end if;
      Charge := Charge + 16 + Rounded (Data_Size) + Module_AP;
      Sum := 0;
      for Segment in Word range 1 .. Count loop
         pragma Loop_Invariant (Context_Size <= 1_024);
         Read_Code (Lengths (Segment), Sum, Valid);
         if not Valid then
            Discard_Remainder;
            if Segment /= 1 then
               Unload;
            end if;
            Put_Line ("invalid module byte");
            return;
         end if;
         if Segment = 1 then
            Context_Size := Half (0) + 1;
            Access_Size := Half (2) + 1;
            Initial_SP := Half (4);
            Constants := Half (6);
            if Context_Size not in 16 .. 1_024
              or else Access_Size not in 84 .. Module_AP
              or else Constants /= 0 or else Initial_SP mod 2 /= 0
              or else Initial_SP not in 16 .. Context_Size
            then
               Discard_Remainder;
               Put_Line ("invalid module header");
               return;
            end if;
            Capacity := Arena_Capacity;
            if Charge + Rounded (Context_Size) > Capacity then
               Discard_Remainder;
               Put_Line ("module exceeds available storage");
               return;
            end if;
            Install_Context (Context_Size, Initial_SP, Rounded (Data_Size));
         elsif Half (0) + 1 /= Context_Size
           or else Half (2) + 1 /= Access_Size
           or else Half (4) /= Initial_SP or else Half (6) /= Constants
         then
            Discard_Remainder;
            Unload;
            Put_Line ("invalid module header");
            return;
         end if;
         Install_Code (Lengths (Segment), Segment);
      end loop;

      if Targets /= 0 then
         Read_Targets (Targets, Count, Lengths, Sum, Valid);
         if not Valid then
            Discard_Remainder;
            Unload;
            Put_Line ("invalid module branch table");
            return;
         end if;
      end if;
      Load_Initial_Data (Data_Length, Sum, Valid);
      Expected := Hex (4);
      Discard_Remainder;
      if not Valid or else Sum /= Expected then
         Unload;
         Put_Line ("invalid module data or checksum");
         return;
      end if;

      Result := Try_Send (Dispatch_Port, Carrier);
      if Result = 0 then
         Unload;
         Put_Line ("module dispatch busy");
         return;
      end if;
      loop
         Result := Try_Receive (Fault_Port);
         if Result /= 0 then
            Unload;
            Put_Line ("module fault");
            return;
         end if;
         Result := Try_Receive (Done_Port);
         if Result /= 0 then
            Unload;
            Put_Line ("module completed");
            return;
         end if;
         Delay_Process (8_192);
      end loop;
   end Run;
end Module_Loader;
