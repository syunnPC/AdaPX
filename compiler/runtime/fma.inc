// SPDX-License-Identifier: Apache-2.0

#include <stdint.h>

#if defined(FMA_DOUBLE)
typedef uint64_t Bits;
typedef unsigned _BitInt(128) Wide;
typedef double Real;
#define FUSED __fmadf4
enum {
  Fraction = 52,
  MaxExponent = 2047,
  Bias = 1023,
  WideBits = 128,
  Top = 120
};
#elif defined(FMA_SINGLE)
typedef uint32_t Bits;
typedef uint64_t Wide;
typedef float Real;
#define FUSED __fmasf4
enum { Fraction = 23, MaxExponent = 255, Bias = 127, WideBits = 64, Top = 60 };
#elif defined(FMA_HALF)
typedef uint16_t Bits;
typedef uint32_t Wide;
typedef uint16_t Real;
#define FUSED __fmahf4
enum { Fraction = 10, MaxExponent = 31, Bias = 15, WideBits = 32, Top = 29 };
#else
typedef uint16_t Bits;
typedef uint32_t Wide;
typedef uint16_t Real;
#define FUSED __fmabf4
enum { Fraction = 7, MaxExponent = 255, Bias = 127, WideBits = 32, Top = 29 };
#endif

typedef union {
  Bits bits;
  Real value;
} Image;

static Real fromBits(Bits bits) { return ((Image){.bits = bits}).value; }

static Bits mantissa(Bits magnitude, int *exponent) {
  const Bits hidden = (Bits)1 << Fraction;
  *exponent = (int)(magnitude >> Fraction) - Bias;
  Bits fraction = magnitude & (Bits)(hidden - 1);
  if (*exponent != -Bias)
    return fraction | hidden;
  ++*exponent;
  while (fraction < hidden) {
    fraction = (Bits)(fraction << 1);
    --*exponent;
  }
  return fraction;
}

static Wide shiftRightJam(Wide value, unsigned distance) {
  if (distance >= WideBits)
    return value != 0;
  if (distance == 0)
    return value;
  return (value >> distance) | ((value << (WideBits - distance)) != 0);
}

static Bits roundBits(Wide magnitude, int exponent, Bits sign) {
  const Bits hidden = (Bits)1 << Fraction;
  const int minimum = 1 - Bias;
  if (exponent < minimum) {
    magnitude = shiftRightJam(magnitude, (unsigned)(minimum - exponent));
    exponent = minimum;
  }

  const unsigned discard = Top - Fraction;
  const Wide halfway = (Wide)1 << (discard - 1);
  Wide tail = magnitude & ((halfway << 1) - 1);
  Bits digits = (Bits)(magnitude >> discard);
  if (tail > halfway || (tail == halfway && (digits & 1) != 0))
    ++digits;
  if (digits >= 2 * (uint64_t)hidden) {
    digits >>= 1;
    ++exponent;
  }
  if (exponent >= MaxExponent - Bias)
    return sign | (Bits)((Bits)MaxExponent << Fraction);
  if (digits < hidden)
    return sign | digits;
  return sign | (Bits)((Bits)(exponent + Bias) << Fraction) |
         (Bits)(digits & (Bits)(hidden - 1));
}

Real FUSED(Real left, Real right, Real addend) {
  const Bits hidden = (Bits)1 << Fraction;
  const Bits infinity = (Bits)MaxExponent << Fraction;
  const Bits signBit = (Bits)(infinity + hidden);
  const Bits quiet = hidden >> 1;
  Bits leftRaw = ((Image){.value = left}).bits;
  Bits rightRaw = ((Image){.value = right}).bits;
  Bits addRaw = ((Image){.value = addend}).bits;
  Bits a = leftRaw & (Bits)~signBit;
  Bits b = rightRaw & (Bits)~signBit;
  Bits c = addRaw & (Bits)~signBit;
  Bits productSign = (leftRaw ^ rightRaw) & signBit;
  Bits addSign = addRaw & signBit;

  if (a > infinity)
    return fromBits(leftRaw | quiet);
  if (b > infinity)
    return fromBits(rightRaw | quiet);
  if (c > infinity)
    return fromBits(addRaw | quiet);
  if (a == infinity || b == infinity) {
    if (!a || !b || (c == infinity && productSign != addSign))
      return fromBits(infinity | quiet);
    return fromBits(infinity | productSign);
  }
  if (c == infinity)
    return addend;
  if (!a || !b)
    return c ? addend : fromBits(productSign & addSign);

  int expA, expB;
  Wide sigA = mantissa(a, &expA);
  Wide sigB = mantissa(b, &expB);
  Wide product = sigA * sigB;
  int exponent = expA + expB;
  unsigned productTop = 2 * Fraction;
  if ((product >> (productTop + 1)) != 0) {
    ++productTop;
    ++exponent;
  }
  product <<= Top - productTop;
  if (!c)
    return fromBits(roundBits(product, exponent, productSign));

  int expC;
  Wide sum = (Wide)mantissa(c, &expC) << (Top - Fraction);
  if (exponent > expC) {
    sum = shiftRightJam(sum, (unsigned)(exponent - expC));
  } else if (exponent < expC) {
    product = shiftRightJam(product, (unsigned)(expC - exponent));
    exponent = expC;
  }
  Bits sign = productSign;
  if (productSign == addSign) {
    sum += product;
    if ((sum >> (Top + 1)) != 0) {
      sum = shiftRightJam(sum, 1);
      ++exponent;
    }
  } else {
    if (sum > product) {
      sum -= product;
      sign = addSign;
    } else {
      sum = product - sum;
    }
    if (!sum)
      return fromBits(0);
    while ((sum >> Top) == 0) {
      sum <<= 1;
      --exponent;
    }
  }
  return fromBits(roundBits(sum, exponent, sign));
}
