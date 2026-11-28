// SPDX-License-Identifier: Apache-2.0

#include <stdint.h>

#if defined(REMAINDER_DOUBLE)
typedef uint64_t Bits;
typedef double Real;
#define REMAINDER __moddf3
enum { FractionBits = 52, MaxExponent = 2047 };
#else
typedef uint32_t Bits;
typedef float Real;
#define REMAINDER __modsf3
enum { FractionBits = 23, MaxExponent = 255 };
#endif

typedef union {
  Bits bits;
  Real value;
} Image;

static Real fromBits(Bits bits) { return ((Image){.bits = bits}).value; }

static Bits significand(Bits magnitude, int *exponent) {
  const Bits hidden = (Bits)1 << FractionBits;
  *exponent = (int)(magnitude >> FractionBits);
  Bits fraction = magnitude & (hidden - 1);
  if (*exponent != 0)
    return fraction | hidden;
  *exponent = 1;
  while (fraction < hidden) {
    fraction <<= 1;
    --*exponent;
  }
  return fraction;
}

Real REMAINDER(Real left, Real right) {
  const Bits hidden = (Bits)1 << FractionBits;
  const Bits infinity = (Bits)MaxExponent << FractionBits;
  const Bits signBit = infinity + hidden;
  const Bits quietBit = hidden >> 1;
  const Bits a = ((Image){.value = left}).bits;
  const Bits b = ((Image){.value = right}).bits;
  const Bits sign = a & signBit;
  const Bits ma = a & ~signBit;
  const Bits mb = b & ~signBit;

  if (ma > infinity)
    return fromBits(a | quietBit);
  if (mb > infinity)
    return fromBits(b | quietBit);
  if (ma == infinity || mb == 0)
    return fromBits(infinity | quietBit);
  if (ma < mb)
    return left;
  if (ma == mb)
    return fromBits(sign);

  int exponent, divisorExponent;
  Bits residue = significand(ma, &exponent);
  Bits divisor = significand(mb, &divisorExponent);
  while (exponent > divisorExponent) {
    if (residue >= divisor)
      residue -= divisor;
    if (residue == 0)
      return fromBits(sign);
    residue <<= 1;
    --exponent;
  }
  if (residue >= divisor)
    residue -= divisor;
  if (residue == 0)
    return fromBits(sign);
  while (residue < hidden && exponent > 1) {
    residue <<= 1;
    --exponent;
  }
  if (exponent <= 0)
    return fromBits(sign | (residue >> (1 - exponent)));
  if (residue < hidden)
    return fromBits(sign | residue);
  return fromBits(sign | ((Bits)exponent << FractionBits) |
                  (residue & (hidden - 1)));
}
