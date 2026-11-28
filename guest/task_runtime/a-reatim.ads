--  Public declarations adapted from Ada Reference Manual D.8 on 2026-11-28.
--  AdaPX selects the supported interface and supplies the private types.
--  Amendment 1 terms apply to extensions such as Seconds and Minutes.
--
--  Ada Reference Manual - Language and Standard Libraries
--
--  Copyright © 1992, 1993, 1994, 1995, Intermetrics, Inc.
--
--  This copyright is assigned to the U.S. Government. All rights reserved.
--
--  This document may be copied, in whole or in part, in any form or by any
--  means, as is or with alterations, provided that (1) alterations are
--  clearly marked as alterations and (2) this copyright notice is included
--  unmodified in any copy. Compiled copies of standard library units and
--  examples need not contain this copyright notice so long as the notice is
--  included in all copies of source code and documentation.
--
--  Amendment 1
--
--  Copyright © 2004, 2005, 2006, 2007, AXE Consultants. All Rights Reserved.
--
--  This document may be copied, in whole or in part, in any form or by any
--  means, as is, or with alterations, provided that (1) alterations are
--  clearly marked as alterations and (2) this copyright notice is included
--  unmodified in any copy. Any other use or distribution of this document is
--  prohibited without the prior express permission of AXE.
--
--  You use this document on the condition that you indemnify and hold
--  harmless AXE, its board, officers, agents, and employees, from any and all
--  liability or damages to yourself or your hardware or software, or third
--  parties, including attorneys' fees, court costs, and other related costs
--  and expenses, arising out of your use of this document irrespective of the
--  cause of said liability.
--
--  AXE MAKES THIS DOCUMENT AVAILABLE ON AN "AS IS" BASIS AND MAKES NO
--  WARRANTY, EXPRESS OR IMPLIED, AS TO THE ACCURACY, CAPABILITY, EFFICIENCY
--  MERCHANTABILITY, OR FUNCTIONING OF THIS DOCUMENT. IN NO EVENT WILL AXE BE
--  LIABLE FOR ANY GENERAL, CONSEQUENTIAL, INDIRECT, INCIDENTAL, EXEMPLARY, OR
--  SPECIAL DAMAGES, EVEN IF AXE HAS BEEN ADVISED OF THE POSSIBILITY OF SUCH
--  DAMAGES.

package Ada.Real_Time with Preelaborate is
   type Time is private;
   Time_First : constant Time;
   Time_Last : constant Time;
   Time_Unit : constant := 0.000_01;

   type Time_Span is private;
   Time_Span_First : constant Time_Span;
   Time_Span_Last : constant Time_Span;
   Time_Span_Zero : constant Time_Span;
   Time_Span_Unit : constant Time_Span;
   Tick : constant Time_Span;

   function Clock return Time with Volatile_Function;

   function "+" (Left : Time; Right : Time_Span) return Time;
   function "+" (Left : Time_Span; Right : Time) return Time;
   function "-" (Left : Time; Right : Time_Span) return Time;
   function "-" (Left, Right : Time) return Time_Span;
   function "<" (Left, Right : Time) return Boolean;
   function "<=" (Left, Right : Time) return Boolean;
   function ">" (Left, Right : Time) return Boolean;
   function ">=" (Left, Right : Time) return Boolean;

   function "+" (Left, Right : Time_Span) return Time_Span;
   function "-" (Left, Right : Time_Span) return Time_Span;
   function "-" (Right : Time_Span) return Time_Span;
   function "abs" (Right : Time_Span) return Time_Span;
   function "*" (Left : Time_Span; Right : Integer) return Time_Span;
   function "*" (Left : Integer; Right : Time_Span) return Time_Span;
   function "/" (Left : Time_Span; Right : Integer) return Time_Span;
   function "/" (Left, Right : Time_Span) return Integer;
   function "<" (Left, Right : Time_Span) return Boolean;
   function "<=" (Left, Right : Time_Span) return Boolean;
   function ">" (Left, Right : Time_Span) return Boolean;
   function ">=" (Left, Right : Time_Span) return Boolean;

   function To_Duration (Value : Time_Span) return Duration;
   function To_Time_Span (Value : Duration) return Time_Span;
   function Nanoseconds (Count : Integer) return Time_Span;
   function Microseconds (Count : Integer) return Time_Span;
   function Milliseconds (Count : Integer) return Time_Span;
   function Seconds (Count : Integer) return Time_Span;
   function Minutes (Count : Integer) return Time_Span;

   type Seconds_Count is new Long_Long_Integer;
   procedure Split (T : Time; SC : out Seconds_Count; TS : out Time_Span);
   function Time_Of (SC : Seconds_Count; TS : Time_Span) return Time;

private
   type Time is range 0 .. Long_Long_Integer'Last;
   type Time_Span is new Long_Long_Integer;
   Time_First : constant Time := Time'First;
   Time_Last : constant Time := Time'Last;
   Time_Span_First : constant Time_Span := Time_Span'First;
   Time_Span_Last : constant Time_Span := Time_Span'Last;
   Time_Span_Zero : constant Time_Span := 0;
   Time_Span_Unit : constant Time_Span := 1;
   Tick : constant Time_Span := 1;
   Turns_Per_Second : constant := 100_000;
end Ada.Real_Time;
