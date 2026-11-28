// SPDX-License-Identifier: Apache-2.0

#include <stdint.h>

#if defined(BINARY_QUAD)
typedef unsigned _BitInt(128) Raw;
typedef unsigned _BitInt(256) Wide;
#define CONSTRAINED __roundbinarytf
#define SQUARE_ROOT __roundsqrttf
#define FUSED __roundfmatf
enum {
  Fraction = 112,
  Exponent = 112,
  Sign = 127,
  Bias = 16383,
  Maximum = 32767,
  WideBits = 256,
  Explicit = 0
};
#elif defined(BINARY_SINGLE)
typedef uint32_t Raw;
typedef uint64_t Wide;
#define CONSTRAINED __roundbinarysf
#define SQUARE_ROOT __roundsqrtsf
#define FUSED __roundfmasf
enum {
  Fraction = 23,
  Exponent = 23,
  Sign = 31,
  Bias = 127,
  Maximum = 255,
  WideBits = 64,
  Explicit = 0
};
#elif defined(BINARY_DOUBLE)
typedef uint64_t Raw;
typedef unsigned _BitInt(128) Wide;
#define CONSTRAINED __roundbinarydf
#define SQUARE_ROOT __roundsqrtdf
#define FUSED __roundfmadf
enum {
  Fraction = 52,
  Exponent = 52,
  Sign = 63,
  Bias = 1023,
  Maximum = 2047,
  WideBits = 128,
  Explicit = 0
};
#elif defined(BINARY_HALF)
typedef uint16_t Raw;
typedef uint32_t Wide;
#define CONSTRAINED __roundbinaryhf
#define SQUARE_ROOT __roundsqrthf
#define FUSED __roundfmahf
enum {
  Fraction = 10,
  Exponent = 10,
  Sign = 15,
  Bias = 15,
  Maximum = 31,
  WideBits = 32,
  Explicit = 0
};
#elif defined(BINARY_BFLOAT)
typedef uint16_t Raw;
typedef uint32_t Wide;
#define CONSTRAINED __roundbinarybf
#define SQUARE_ROOT __roundsqrtbf
#define FUSED __roundfmabf
enum {
  Fraction = 7,
  Exponent = 7,
  Sign = 15,
  Bias = 127,
  Maximum = 255,
  WideBits = 32,
  Explicit = 0
};
#else
typedef unsigned _BitInt(80) Raw;
typedef unsigned _BitInt(128) Wide;
#define BINARY_X87
#define CONSTRAINED __roundbinaryxf
#define SQUARE_ROOT __roundsqrtxf
#define FUSED __roundfmaxf
enum {
  Fraction = 63,
  Exponent = 64,
  Sign = 79,
  Bias = 16383,
  Maximum = 32767,
  WideBits = 128,
  Explicit = 1
};
#endif

enum { Top = Fraction + 3 };
enum { Add, Subtract, Multiply, Divide, Remainder };
enum { NearestEven = 1, Upward = 2, Downward = 3, NearestAway = 4 };
enum {
  Invalid = 1,
  DivideByZero = 2,
  Overflow = 4,
  Underflow = 8,
  Inexact = 16
};

static const Raw sign_bit = (Raw)1 << Sign;
static const Raw hidden = (Raw)1 << Fraction;
static const Raw infinity =
    ((Raw)Maximum << Exponent) | ((Raw)Explicit << Fraction);
static const Raw quiet = (Raw)1 << (Fraction - 1);

static Raw canonical(Raw bits) {
  if (!Explicit)
    return bits;
  unsigned exponent = (unsigned)(bits >> Exponent) & Maximum;
  if (!exponent && (bits & hidden))
    return bits | ((Raw)1 << Exponent);
  if (exponent && !(bits & hidden))
    return (bits & sign_bit) | infinity | quiet;
  return bits;
}

static Wide jam(Wide value, unsigned count) {
  if (count >= WideBits)
    return value != 0;
  if (!count)
    return value;
  return (value >> count) | ((value << (WideBits - count)) != 0);
}

static Wide significand(Raw magnitude, int *exponent) {
  *exponent = (int)(magnitude >> Exponent) - Bias;
  Wide value = (Wide)(magnitude & (hidden - 1));
  if (*exponent != -Bias)
    return value | (Wide)hidden;
  ++*exponent;
  while (value < (Wide)hidden) {
    value <<= 1;
    --*exponent;
  }
  return value;
}

static Raw pack(Wide digits, int exponent, Raw sign, unsigned mode,
                unsigned *flags) {
  if (exponent < 1 - Bias) {
    digits = jam(digits, (unsigned)(1 - Bias - exponent));
    exponent = 1 - Bias;
  }
  const unsigned lost = (unsigned)(digits & 7);
  digits >>= 3;
  if (lost)
    *flags |= Inexact;
  if ((mode == NearestEven && (lost > 4 || (lost == 4 && (digits & 1)))) ||
      (mode == NearestAway && lost >= 4) ||
      (lost && ((mode == Upward && !sign) || (mode == Downward && sign))))
    ++digits;
  if (digits >> (Fraction + 1)) {
    digits >>= 1;
    ++exponent;
  }
  if (exponent >= Maximum - Bias) {
    *flags |= Overflow | Inexact;
    if (mode == NearestEven || mode == NearestAway ||
        (mode == Upward && !sign) || (mode == Downward && sign))
      return sign | infinity;
    return sign | ((Raw)(Maximum - 1) << Exponent) | (((Raw)1 << Exponent) - 1);
  }
  if (digits < (Wide)hidden) {
    if (lost)
      *flags |= Underflow;
    return sign | (Raw)digits;
  }
  Raw fraction = (Raw)digits;
  if (!Explicit)
    fraction &= hidden - 1;
  return (Raw)(sign | ((Raw)(exponent + Bias) << Exponent) | fraction);
}

static Raw calculate(Raw left, Raw right, unsigned operation, unsigned mode,
                     unsigned *flags) {
  Raw a = canonical(left);
  Raw b = canonical(right);
  if (operation == Subtract)
    b ^= sign_bit;
  Raw a_mag = a & ~sign_bit;
  Raw b_mag = b & ~sign_bit;
  Raw sign = (a ^ b) & sign_bit;
  if ((a_mag > infinity && !(a & quiet)) || (b_mag > infinity && !(b & quiet)))
    *flags |= Invalid;
  if (a_mag > infinity)
    return a | quiet;
  if (b_mag > infinity)
    return b | quiet;

  if (operation == Add || operation == Subtract) {
    if (a_mag == infinity) {
      if (b_mag == infinity && sign) {
        *flags |= Invalid;
        return infinity | quiet;
      }
      return a;
    }
    if (b_mag == infinity || !a_mag) {
      if (!a_mag && !b_mag)
        return mode == Downward ? (a | b) : (a & b);
      return b;
    }
    if (!b_mag)
      return a;
  } else if (operation == Multiply) {
    if (a_mag == infinity || b_mag == infinity) {
      if (!a_mag || !b_mag) {
        *flags |= Invalid;
        return infinity | quiet;
      }
      return infinity | sign;
    }
    if (!a_mag || !b_mag)
      return sign;
  } else if (operation == Divide) {
    if ((a_mag == infinity && b_mag == infinity) || (!a_mag && !b_mag)) {
      *flags |= Invalid;
      return infinity | quiet;
    }
    if (a_mag == infinity)
      return infinity | sign;
    if (!b_mag) {
      *flags |= DivideByZero;
      return infinity | sign;
    }
    if (!a_mag || b_mag == infinity)
      return sign;
  } else {
    if (a_mag == infinity || !b_mag) {
      *flags |= Invalid;
      return infinity | quiet;
    }
    if (a_mag <= b_mag)
      return a_mag == b_mag ? a & sign_bit : a;
  }

  int ea, eb;
  Wide sa = significand(a_mag, &ea);
  Wide sb = significand(b_mag, &eb);
  if (operation == Multiply) {
    Wide product = sa * sb;
    unsigned shift = 2 * Fraction - Top;
    if (product >> (2 * Fraction + 1))
      ++shift;
    return pack(jam(product, shift),
                ea + eb + (int)(shift - (2 * Fraction - Top)), sign, mode,
                flags);
  }
  if (operation == Divide) {
    int exponent = ea - eb;
    if (sa < sb) {
      sa <<= 1;
      --exponent;
    }
    Wide quotient = 0;
    for (unsigned bit = 0; bit <= Top; ++bit) {
      quotient <<= 1;
      if (sa >= sb) {
        sa -= sb;
        quotient |= 1;
      }
      sa <<= 1;
    }
    return pack(quotient | (sa != 0), exponent, sign, mode, flags);
  }
  if (operation == Remainder) {
    while (ea > eb) {
      if (sa >= sb)
        sa -= sb;
      if (!sa)
        return a & sign_bit;
      sa <<= 1;
      --ea;
    }
    if (sa >= sb)
      sa -= sb;
    if (!sa)
      return a & sign_bit;
    while (sa < (Wide)hidden) {
      sa <<= 1;
      --ea;
    }
    return pack(sa << 3, ea, a & sign_bit, mode, flags);
  }

  sa <<= 3;
  sb <<= 3;
  Raw result_sign = a & sign_bit;
  if (a_mag < b_mag) {
    Wide temporary = sa;
    sa = sb;
    sb = temporary;
    int saved_exponent = ea;
    ea = eb;
    eb = saved_exponent;
    result_sign = b & sign_bit;
  }
  sb = jam(sb, (unsigned)(ea - eb));
  if (!sign) {
    sa += sb;
    if (sa >> (Top + 1)) {
      sa = jam(sa, 1);
      ++ea;
    }
  } else {
    sa -= sb;
    if (!sa)
      return mode == Downward ? sign_bit : 0;
    while (!(sa >> Top)) {
      sa <<= 1;
      --ea;
    }
  }
  return pack(sa, ea, result_sign, mode, flags);
}

void SQUARE_ROOT(Raw *result, const Raw *input, unsigned mode,
                 unsigned *flags) {
  Raw raw = canonical(*input);
  Raw magnitude = raw & (Raw)~sign_bit;
  if (magnitude > infinity) {
    if (!(raw & quiet))
      *flags |= Invalid;
    *result = (Raw)(raw | quiet);
    return;
  }
  if (magnitude && (raw & sign_bit)) {
    *flags |= Invalid;
    *result = (Raw)(infinity | quiet);
    return;
  }
  if (!magnitude || magnitude == infinity) {
    *result = raw;
    return;
  }

  int exponent;
  Wide digits = significand(magnitude, &exponent);
  if (exponent % 2) {
    digits <<= 1;
    --exponent;
  }
  Wide root = 0;
  Wide remainder = 0;
  for (int pair = Top; pair >= 0; --pair) {
    int source = 2 * pair - (Fraction + 6);
    Wide bits = 0;
    if (source >= 0)
      bits = (digits >> source) & 3;
    else if (source == -1)
      bits = (digits & 1) << 1;
    remainder = (remainder << 2) | bits;
    Wide trial = (root << 2) | 1;
    root <<= 1;
    if (remainder >= trial) {
      remainder -= trial;
      root |= 1;
    }
  }
  *result = pack(root | (remainder != 0), exponent / 2, 0, mode, flags);
}

#ifdef BINARY_X87
typedef unsigned _BitInt(160) Product;
enum { ProductBits = 160 };
#else
typedef Wide Product;
enum { ProductBits = WideBits };
#endif

static Product productJam(Product value, unsigned count) {
  if (count >= ProductBits)
    return value != 0;
  if (!count)
    return value;
  return (value >> count) | ((value << (ProductBits - count)) != 0);
}

void FUSED(Raw *result, const Raw *left, const Raw *right, const Raw *addend,
           unsigned mode, unsigned *flags) {
  Raw a = canonical(*left);
  Raw b = canonical(*right);
  Raw c = canonical(*addend);
  Raw am = a & (Raw)~sign_bit;
  Raw bm = b & (Raw)~sign_bit;
  Raw cm = c & (Raw)~sign_bit;
  Raw sign = (a ^ b) & sign_bit;
  Raw c_sign = c & sign_bit;

  if ((am > infinity && !(a & quiet)) || (bm > infinity && !(b & quiet)) ||
      (cm > infinity && !(c & quiet)))
    *flags |= Invalid;
  if (am > infinity || bm > infinity || cm > infinity) {
    *result = (Raw)((am > infinity ? a : bm > infinity ? b : c) | quiet);
    return;
  }
  if (am == infinity || bm == infinity) {
    if (!am || !bm || (cm == infinity && sign != c_sign)) {
      *flags |= Invalid;
      *result = (Raw)(infinity | quiet);
    } else {
      *result = (Raw)(sign | infinity);
    }
    return;
  }
  if (cm == infinity || ((!am || !bm) && cm)) {
    *result = c;
    return;
  }
  if (!am || !bm) {
    *result = mode == Downward ? (Raw)(sign | c_sign) : (Raw)(sign & c_sign);
    return;
  }

  enum { ProductTop = ProductBits - 3 };
  int ea, eb;
  Product product = (Product)significand(am, &ea);
  product *= (Product)significand(bm, &eb);
  int exponent = ea + eb;
  unsigned height = 2 * Fraction;
  if (product >> (height + 1)) {
    ++height;
    ++exponent;
  }
  product <<= ProductTop - height;
  if (cm) {
    int ec;
    Product extra = (Product)significand(cm, &ec) << (ProductTop - Fraction);
    if (exponent < ec) {
      product = productJam(product, (unsigned)(ec - exponent));
      exponent = ec;
    } else {
      extra = productJam(extra, (unsigned)(exponent - ec));
    }
    if (sign == c_sign) {
      product += extra;
      if (product >> (ProductTop + 1)) {
        product = productJam(product, 1);
        ++exponent;
      }
    } else {
      if (extra > product) {
        product = extra - product;
        sign = c_sign;
      } else {
        product -= extra;
      }
      if (!product) {
        *result = mode == Downward ? sign_bit : 0;
        return;
      }
      while (!(product >> ProductTop)) {
        product <<= 1;
        --exponent;
      }
    }
  }
  *result = pack((Wide)productJam(product, ProductTop - Top), exponent, sign,
                 mode, flags);
}

void CONSTRAINED(Raw *result, const Raw *left, const Raw *right,
                 unsigned operation, unsigned mode, unsigned *flags) {
  *result = calculate(*left, *right, operation, mode, flags);
}

#ifdef BINARY_QUAD
void __binarytf4(Raw *result, const Raw *left, const Raw *right,
                 unsigned operation) {
  unsigned ignored = 0;
  *result = calculate(*left, *right, operation, NearestEven, &ignored);
}
#endif

#ifdef BINARY_X87
typedef union {
  Raw bits;
  long double real;
} Image;

long double __binaryxf4(long double left, long double right,
                        unsigned operation) {
  unsigned ignored = 0;
  Raw a = ((Image){.real = left}).bits;
  Raw b = ((Image){.real = right}).bits;
  return ((Image){.bits = calculate(a, b, operation, NearestEven, &ignored)})
      .real;
}
#endif
