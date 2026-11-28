--  SPDX-License-Identifier: Apache-2.0

with Ada.Unchecked_Conversion;

package body Ada.Real_Time is
   type Half is mod 2 ** 16;
   type Word is mod 2 ** 32;
   function Read_Clock (Offset : Half) return Word
     with Import, Convention => C, Volatile_Function,
          External_Name => "adapx_read_scheduler_clock";

   Ticks_Per_Duration : constant := Integer (Duration'Small / Time_Unit);
   type Duration_Units is range -(2 ** 31) .. 2 ** 31 - 1;
   function Encode is new Ada.Unchecked_Conversion (Duration, Duration_Units);
   function Decode is new Ada.Unchecked_Conversion (Duration_Units, Duration);

   function Clock return Time is
      High, Low, Next : Word;
   begin
      High := Read_Clock (4);
      loop
         Low := Read_Clock (0);
         Next := Read_Clock (4);
         exit when Next = High;
         High := Next;
      end loop;
      return Time (Long_Long_Integer (High) * 2 ** 32
                   + Long_Long_Integer (Low));
   end Clock;

   function "+" (Left : Time; Right : Time_Span) return Time is
     (Time (Long_Long_Integer (Left) + Long_Long_Integer (Right)));
   function "+" (Left : Time_Span; Right : Time) return Time is
     (Right + Left);
   function "-" (Left : Time; Right : Time_Span) return Time is
     (Time (Long_Long_Integer (Left) - Long_Long_Integer (Right)));
   function "-" (Left, Right : Time) return Time_Span is
     (Time_Span (Long_Long_Integer (Left) - Long_Long_Integer (Right)));
   function "<" (Left, Right : Time) return Boolean is
     (Long_Long_Integer (Left) < Long_Long_Integer (Right));
   function "<=" (Left, Right : Time) return Boolean is
     (Long_Long_Integer (Left) <= Long_Long_Integer (Right));
   function ">" (Left, Right : Time) return Boolean is (Right < Left);
   function ">=" (Left, Right : Time) return Boolean is (Right <= Left);

   function "+" (Left, Right : Time_Span) return Time_Span is
     (Time_Span (Long_Long_Integer (Left) + Long_Long_Integer (Right)));
   function "-" (Left, Right : Time_Span) return Time_Span is
     (Time_Span (Long_Long_Integer (Left) - Long_Long_Integer (Right)));
   function "-" (Right : Time_Span) return Time_Span is
     (Time_Span (-Long_Long_Integer (Right)));
   function "abs" (Right : Time_Span) return Time_Span is
     (Time_Span (abs Long_Long_Integer (Right)));
   function "*" (Left : Time_Span; Right : Integer) return Time_Span is
     (Time_Span (Long_Long_Integer (Left) * Long_Long_Integer (Right)));
   function "*" (Left : Integer; Right : Time_Span) return Time_Span is
     (Right * Left);
   function "/" (Left : Time_Span; Right : Integer) return Time_Span is
     (Time_Span (Long_Long_Integer (Left) / Long_Long_Integer (Right)));
   function "/" (Left, Right : Time_Span) return Integer is
     (Integer (Long_Long_Integer (Left) / Long_Long_Integer (Right)));
   function "<" (Left, Right : Time_Span) return Boolean is
     (Long_Long_Integer (Left) < Long_Long_Integer (Right));
   function "<=" (Left, Right : Time_Span) return Boolean is
     (Long_Long_Integer (Left) <= Long_Long_Integer (Right));
   function ">" (Left, Right : Time_Span) return Boolean is (Right < Left);
   function ">=" (Left, Right : Time_Span) return Boolean is (Right <= Left);

   function To_Duration (Value : Time_Span) return Duration is
      Count : constant Long_Long_Integer := Long_Long_Integer (Value);
      Rounded : constant Long_Long_Integer :=
        Count / Ticks_Per_Duration
        + (if Count rem Ticks_Per_Duration >= Ticks_Per_Duration / 2 then 1
           elsif Count rem Ticks_Per_Duration <= -Ticks_Per_Duration / 2
             then -1
           else 0);
   begin
      if Rounded not in Long_Long_Integer (Duration_Units'First)
                         .. Long_Long_Integer (Duration_Units'Last)
      then
         raise Constraint_Error;
      end if;
      return Decode (Duration_Units (Rounded));
   end To_Duration;

   function To_Time_Span (Value : Duration) return Time_Span is
     (Time_Span (Long_Long_Integer (Encode (Value))
                 * Ticks_Per_Duration));

   function Nanoseconds (Count : Integer) return Time_Span is
     (Time_Span (Long_Long_Integer (Count) / 10_000));
   function Microseconds (Count : Integer) return Time_Span is
     (Time_Span (Long_Long_Integer (Count) / 10));
   function Milliseconds (Count : Integer) return Time_Span is
     (Time_Span (Long_Long_Integer (Count) * 100));
   function Seconds (Count : Integer) return Time_Span is
     (Time_Span (Long_Long_Integer (Count) * Turns_Per_Second));
   function Minutes (Count : Integer) return Time_Span is
     (Time_Span (Long_Long_Integer (Count) * (60 * Turns_Per_Second)));

   procedure Split (T : Time; SC : out Seconds_Count; TS : out Time_Span) is
   begin
      SC := Seconds_Count (Long_Long_Integer (T) / Turns_Per_Second);
      TS := Time_Span (Long_Long_Integer (T) mod Turns_Per_Second);
   end Split;

   function Time_Of (SC : Seconds_Count; TS : Time_Span) return Time is
     (Time (Long_Long_Integer (SC) * Turns_Per_Second) + TS);
end Ada.Real_Time;
