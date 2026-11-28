--  SPDX-License-Identifier: Apache-2.0

package body GDP.Floating_Point
  with SPARK_Mode
is
   type Rounding is (Nearest, Up, Down, Toward_Zero);
   subtype Precision is Positive range 24 .. 64;
   subtype Scale is Integer range -34_000 .. 34_000;
   subtype Rounding_Distance is
     Integer range 1 - Precision'Last .. 63 - Operand_Exponent'First;
   subtype Extended_Exponent is
     Integer range Scale'First - 32_767 .. Scale'Last + 128 + 32_767;

   --  The magnitude is Magnitude * 2**Power. Tail records any nonzero
   --  fraction below its low bit. Producers keep that fraction below the
   --  guard bit at all supported precisions.
   type Exact_Result is record
      Negative  : Boolean := False;
      Magnitude : Unsigned_128 := 0;
      Power     : Scale := 0;
      Tail      : Boolean := False;
   end record;

   function Direction (Mode : Stack_Word) return Rounding
   is (Rounding'Val (Mode / 16#4000#));

   function Highest_Bit (Value : Unsigned_128) return Natural
   with Post => Highest_Bit'Result <= 127;

   function Highest_Bit (Value : Unsigned_128) return Natural is
   begin
      for Bit in reverse 1 .. 127 loop
         if Shift_Right (Value, Bit) /= 0 then
            return Bit;
         end if;
      end loop;
      return 0;
   end Highest_Bit;

   function Exact (Value : Number) return Exact_Result
   is ((Value.Negative,
        Unsigned_128 (Value.Significand),
        Value.Exponent - 63,
        False));

   function Sum (A, B : Number; Mode : Rounding) return Exact_Result;

   function Sum (A, B : Number; Mode : Rounding) return Exact_Result is
      A_High    : constant Boolean :=
        A.Exponent > B.Exponent
        or else (A.Exponent = B.Exponent
                 and then A.Significand >= B.Significand);
      High      : constant Number := (if A_High then A else B);
      Low       : constant Number := (if A_High then B else A);
      Distance  : constant Natural :=
        Natural'Max (0, High.Exponent - Low.Exponent);
      High_Bits : constant Unsigned_128 :=
        Shift_Left (Unsigned_128 (High.Significand), 63);
      Low_Bits  : constant Unsigned_128 :=
        Shift_Left (Unsigned_128 (Low.Significand), 63);
      Aligned   : constant Unsigned_128 := Shift_Right (Low_Bits, Distance);
      Tail      : constant Boolean :=
        Shift_Left (Aligned, Distance) /= Low_Bits;
      Magnitude : Unsigned_128;
   begin
      if A.Significand = 0 and then B.Significand = 0 then
         return
           (Negative =>
              (if A.Negative = B.Negative then A.Negative else Mode = Down),
            others   => <>);
      elsif A.Significand = 0 then
         return Exact (B);
      elsif B.Significand = 0 then
         return Exact (A);
      end if;

      if A.Negative = B.Negative then
         Magnitude := High_Bits + Aligned;
      else
         --  Borrow from the low bit so the remaining tail is positive.
         Magnitude := High_Bits - Aligned - (if Tail then 1 else 0);
      end if;

      return
        ((if Magnitude = 0 and then not Tail
          then Mode = Down
          else High.Negative),
         Magnitude,
         High.Exponent - 126,
         Tail);
   end Sum;

   function Product (A, B : Number) return Exact_Result
   is ((A.Negative xor B.Negative,
        Unsigned_128 (A.Significand) * Unsigned_128 (B.Significand),
        A.Exponent + B.Exponent - 126,
        False));

   function Quotient (A, B : Number) return Exact_Result
   with Pre => A.Significand >= 2**63;

   function Quotient (A, B : Number) return Exact_Result is
      --  Choose the scale so a nonzero numerator gives 65 quotient bits.
      Divisor : constant Unsigned_128 := Unsigned_128 (A.Significand);
      Bits    : constant Unsigned_128 :=
        Shift_Left (Unsigned_128 (B.Significand), 64);
      Whole   : constant Unsigned_128 := Bits / Divisor;
      Rest    : constant Unsigned_128 := Bits mod Divisor;
   begin
      if B.Significand >= A.Significand then
         return
           (A.Negative xor B.Negative,
            Whole,
            B.Exponent - A.Exponent - 64,
            Rest /= 0);
      end if;

      return
        (A.Negative xor B.Negative,
         2 * Whole + (2 * Rest) / Divisor,
         B.Exponent - A.Exponent - 65,
         (2 * Rest) mod Divisor /= 0);
   end Quotient;

   function Partial_Remainder (A, B : Number) return Exact_Result
   with Pre => A.Significand >= 2**63;

   function Partial_Remainder (A, B : Number) return Exact_Result is
      Difference  : constant Integer := B.Exponent - A.Exponent;
      First_Digit : constant Integer :=
        Difference - (if B.Significand < A.Significand then 1 else 0);
      --  Process at most 64 quotient bits, keeping the unprocessed scale.
      Remaining   : constant Natural := Natural'Max (0, First_Digit - 63);
   begin
      if B.Significand = 0 or else First_Digit < 0 then
         return Exact (B);
      end if;

      return
        (B.Negative,
         Shift_Left
           (Unsigned_128 (B.Significand),
            Natural'Max (0, Difference - Remaining))
         mod Unsigned_128 (A.Significand),
         A.Exponent + Remaining - 63,
         False);
   end Partial_Remainder;

   function Square_Root (A : Number) return Exact_Result;

   function Square_Root (A : Number) return Exact_Result is
      Radicand : Unsigned_128 :=
        Shift_Left (Unsigned_128 (A.Significand), 63 + A.Exponent mod 2);
      Root     : Unsigned_128 := 0;
      Trial    : Unsigned_128;
      Guard    : Unsigned_128;
   begin
      if A.Significand = 0 then
         return (Negative => A.Negative, others => <>);
      end if;

      --  Accept or reject each root bit, consuming two radicand bits.
      for Pair in reverse 0 .. 63 loop
         Trial := (Root + 2**(2 * Pair));
         Root := Shift_Right (Root, 1);
         if Radicand >= Trial then
            Radicand := Radicand - Trial;
            Root := Root + 2**(2 * Pair);
         end if;
      end loop;

      --  (Root + 1/2)**2 lies strictly between Root**2 + Root
      --  and Root**2 + Root + 1, so an integer radicand cannot tie.
      Guard := (if Radicand > Root then 1 else 0);
      return
        (False,
         2 * Root + Guard,
         (A.Exponent - A.Exponent mod 2) / 2 - 64,
         Radicand /= 0);
   end Square_Root;

   procedure Round
     (Value     : Exact_Result;
      Drop      : Rounding_Distance;
      Mode      : Rounding;
      Magnitude : out Unsigned_128;
      Inexact   : out Boolean);

   procedure Round
     (Value     : Exact_Result;
      Drop      : Rounding_Distance;
      Mode      : Rounding;
      Magnitude : out Unsigned_128;
      Inexact   : out Boolean)
   is
      Guard, Sticky, Increment : Boolean;
      Count                    : constant Natural := Natural'Max (0, Drop);
      Low                      : constant Natural := Natural'Max (0, Drop - 1);
   begin
      if Drop <= 0 then
         Magnitude := Shift_Left (Value.Magnitude, Natural'Max (0, -Drop));
         Guard := False;
         Sticky := Value.Tail;
      else
         Magnitude := Shift_Right (Value.Magnitude, Count);
         Guard := (Shift_Right (Value.Magnitude, Low) and 1) /= 0;
         Sticky :=
           Value.Tail
           or else Shift_Left (Shift_Right (Value.Magnitude, Low), Low)
                   /= Value.Magnitude;
      end if;
      Inexact := Guard or else Sticky;
      Increment :=
        (case Mode is
           when Nearest     =>
             Guard and then (Sticky or else (Magnitude and 1) /= 0),
           when Up          => Inexact and then not Value.Negative,
           when Down        => Inexact and then Value.Negative,
           when Toward_Zero => False);
      if Increment then
         Magnitude := Magnitude + 1;
      end if;
   end Round;

   function Extended
     (Significand       : Unsigned_64;
      Exponent          : Extended_Exponent;
      Negative, Inexact : Boolean) return Exceptional_Result
   is (Significand,
       Stack_Word'Mod ((Exponent + 16_383) mod 32_768)
       or (if Negative then 16#8000# else 0),
       Inexact);

   function Unrounded (Source : Exact_Result; Top : Natural) return Unsigned_64
   is (Unsigned_64'Mod
         (if Top > 63
          then Shift_Right (Source.Magnitude, Top - 63)
          else Shift_Left (Source.Magnitude, 63 - Top)))
   with Pre => Top <= 127;

   procedure Pack
     (Source        : Exact_Result;
      Format        : Encoding;
      Bits          : Precision;
      Mode          : Rounding;
      Inexact_Fault : Boolean;
      Value         : out Number;
      Exceptional   : out Exceptional_Result;
      Result        : out Step_Result)
   with
     Pre  => Format in Temporary_Real | Real | Short_Real,
     Post =>
       (if Result = Executed and then Value.Significand /= 0
        then Value.Exponent >= -16_383);

   procedure Pack
     (Source        : Exact_Result;
      Format        : Encoding;
      Bits          : Precision;
      Mode          : Rounding;
      Inexact_Fault : Boolean;
      Value         : out Number;
      Exceptional   : out Exceptional_Result;
      Result        : out Step_Result)
   is
      Top           : constant Natural := Highest_Bit (Source.Magnitude);
      True_Exponent : constant Integer := Source.Power + Top;
      Exponent      : Integer := True_Exponent;
      Maximum       : constant Integer :=
        (case Format is
           when Short_Real => 127,
           when Real       => 1_023,
           when others     => 16_383);
      Magnitude     : Unsigned_128;
      Inexact       : Boolean;
   begin
      Value := (Negative => Source.Negative, others => <>);
      Exceptional := (others => <>);
      Result := Executed;
      if Source.Magnitude = 0 then
         return;
      end if;

      Round (Source, Top + 1 - Bits, Mode, Magnitude, Inexact);
      if Magnitude >= 2**Bits then
         Exponent := Exponent + 1;
         Magnitude := Shift_Right (Magnitude, 1);
      end if;

      if Exponent > Maximum or else True_Exponent < 1 - Maximum then
         Result :=
           (if Exponent > Maximum
            then Floating_Point_Overflow
            else Floating_Point_Underflow);
         if Format = Temporary_Real then
            Exceptional :=
              Extended
                (Shift_Left (Unsigned_64'Mod (Magnitude), 64 - Bits),
                 Exponent
                 + (if Result = Floating_Point_Overflow
                    then -32_767
                    else 32_767),
                 Source.Negative,
                 Inexact);
         else
            Exceptional :=
              Extended
                (Unrounded (Source, Top),
                 True_Exponent,
                 Source.Negative,
                 Inexact);
         end if;
      elsif Inexact_Fault and then Inexact then
         Result := Floating_Point_Inexact;
         Exceptional :=
           Extended
             (Unrounded (Source, Top), True_Exponent, Source.Negative, True);
      else
         Value.Exponent := Exponent;
         Value.Significand :=
           (if Format = Temporary_Real
            then Shift_Left (Unsigned_64'Mod (Magnitude), 64 - Bits)
            else Unsigned_64'Mod (Magnitude) and (2**(Bits - 1) - 1));
      end if;
   end Pack;

   procedure Calculate
     (Op            : Operation;
      A, B          : Number;
      Mode          : Stack_Word;
      Inexact_Fault : Boolean;
      Value         : out Number;
      Exceptional   : out Exceptional_Result;
      Result        : out Step_Result)
   is
      Direction_Mode : constant Rounding := Direction (Mode);
      Bits           : constant Precision :=
        (case (Mode / 16#1000#) mod 4 is
           when 1      => 53,
           when 2      => 24,
           when others => 64);
      Source         : Exact_Result;
      Opposite       : Number := A;
   begin
      case Op is
         when Add         =>
            Source := Sum (A, B, Direction_Mode);

         when Subtract    =>
            Opposite.Negative := not Opposite.Negative;
            Source := Sum (Opposite, B, Direction_Mode);

         when Multiply    =>
            Source := Product (A, B);

         when Divide      =>
            Source := Quotient (A, B);

         when Remainder   =>
            Source := Partial_Remainder (A, B);

         when Square_Root =>
            if A.Negative and then A.Significand /= 0 then
               Value := (others => <>);
               Exceptional := (others => <>);
               Result := Floating_Point_Domain_Error;
               return;
            end if;
            Source := Square_Root (A);
      end case;

      Pack
        (Source,
         Temporary_Real,
         (if Op = Remainder then 64 else Bits),
         Direction_Mode,
         Inexact_Fault,
         Value,
         Exceptional,
         Result);
   end Calculate;

   procedure Convert
     (Source        : Number;
      Format        : Encoding;
      Mode          : Stack_Word;
      Inexact_Fault : Boolean;
      Value         : out Number;
      Exceptional   : out Exceptional_Result;
      Result        : out Step_Result)
   is
      Direction_Mode : constant Rounding := Direction (Mode);
      Magnitude      : Unsigned_128;
      Inexact        : Boolean;
      Limit          : constant Unsigned_128 :=
        (if Format = Ordinal
         then 2**32 - 1
         elsif Source.Negative
         then 2**31
         else 2**31 - 1);
   begin
      if Format in Real | Short_Real then
         Pack
           (Exact (Source),
            Format,
            (if Format = Real then 53 else 24),
            Direction_Mode,
            Inexact_Fault,
            Value,
            Exceptional,
            Result);
         return;
      end if;

      Value := (others => <>);
      Exceptional := (others => <>);
      Result := Executed;
      if Source.Significand = 0 then
         return;
      elsif Format = Ordinal and then Source.Negative then
         Result := Floating_Point_Domain_Error;
         return;
      end if;

      if Source.Exponent > 31 then
         Magnitude := Limit + 1;
         Inexact := False;
      else
         Round
           (Exact (Source),
            63 - Source.Exponent,
            Direction_Mode,
            Magnitude,
            Inexact);
      end if;

      if Magnitude > Limit then
         Result :=
           (if Format = Ordinal then Ordinal_Overflow else Integer_Overflow);
         Exceptional :=
           Extended
             (Source.Significand, Source.Exponent, Source.Negative, Inexact);
      elsif Inexact_Fault and then Inexact then
         Result := Floating_Point_Inexact;
         Exceptional :=
           Extended
             (Source.Significand, Source.Exponent, Source.Negative, True);
      else
         Value.Significand :=
           (if Source.Negative
            then -Unsigned_64'Mod (Magnitude)
            else Unsigned_64'Mod (Magnitude));
      end if;
   end Convert;
end GDP.Floating_Point;
