--  SPDX-License-Identifier: Apache-2.0

with Interfaces; use Interfaces;

private package GDP.Floating_Point
  with SPARK_Mode
is
   subtype Operand_Exponent is Integer range -16_446 .. 16_383;
   Zero_Exponent : constant Operand_Exponent := Operand_Exponent'First;

   type Number is record
      Negative    : Boolean := False;
      Exponent    : Operand_Exponent := Zero_Exponent;
      Significand : Unsigned_64 := 0;
   end record;

   type Exceptional_Result is record
      Significand       : Unsigned_64 := 0;
      Sign_And_Exponent : Stack_Word := 0;
      Inexact           : Boolean := False;
   end record;

   type Operation is (Add, Subtract, Multiply, Divide, Remainder, Square_Root);
   type Encoding is
     (Temporary_Real, Real, Short_Real, Ordinal, Signed_Integer);

   procedure Calculate
     (Op            : Operation;
      A, B          : Number;
      Mode          : Stack_Word;
      Inexact_Fault : Boolean;
      Value         : out Number;
      Exceptional   : out Exceptional_Result;
      Result        : out Step_Result)
   with
     Pre  =>
       (if Op in Divide | Remainder then A.Significand >= 2**63)
       and then (A.Significand = 0 or else A.Significand >= 2**63)
       and then (B.Significand = 0 or else B.Significand >= 2**63),
     Post =>
       (if Result = Executed and then Value.Significand /= 0
        then Value.Exponent >= -16_383);

   --  Significand returns the packed fraction for short real and real,
   --  or the complete two's-complement/ordinal word for discrete formats.
   procedure Convert
     (Source        : Number;
      Format        : Encoding;
      Mode          : Stack_Word;
      Inexact_Fault : Boolean;
      Value         : out Number;
      Exceptional   : out Exceptional_Result;
      Result        : out Step_Result)
   with
     Pre =>
       Format /= Temporary_Real
       and then (Source.Significand = 0 or else Source.Significand >= 2**63);
end GDP.Floating_Point;
