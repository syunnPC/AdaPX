// SPDX-License-Identifier: Apache-2.0

#include <stdint.h>

typedef struct {
  uint64_t high;
  uint64_t low;
} Pair;

enum { Add, Subtract, Multiply, Divide };

static const uint64_t sign_bit = UINT64_C(0x8000000000000000);
static const uint64_t infinity = UINT64_C(0x7ff0000000000000);

typedef union {
  double value;
  uint64_t bits;
} Image;

double __adddf3(double, double);
double __muldf3(double, double);
double __divdf3(double, double);
double __fmadf4(double, double, double);

__attribute__((always_inline)) static uint64_t binary(uint64_t a, uint64_t b,
                                                      unsigned operation) {
  double left = ((Image){.bits = a}).value;
  double right = ((Image){.bits = b}).value;
  double result;
  if (operation == Multiply)
    result = __muldf3(left, right);
  else if (operation == Divide)
    result = __divdf3(left, right);
  else
    result = __adddf3(
        left,
        ((Image){.bits = b ^ (operation == Subtract ? sign_bit : 0)}).value);
  return ((Image){.value = result}).bits;
}

static uint64_t fused(uint64_t a, uint64_t b, uint64_t c) {
  return ((Image){.value = __fmadf4(((Image){.bits = a}).value,
                                    ((Image){.bits = b}).value,
                                    ((Image){.bits = c}).value)})
      .bits;
}

static unsigned finite(uint64_t value) {
  return (value & ~sign_bit) < infinity;
}

static Pair negate(Pair value) {
  return (Pair){value.high ^ sign_bit, value.low ^ sign_bit};
}

static Pair normalize(uint64_t a, uint64_t b) {
  uint64_t sum = binary(a, b, Add);
  if (!finite(sum))
    return (Pair){sum, 0};
  uint64_t right = binary(sum, a, Subtract);
  uint64_t left = binary(sum, right, Subtract);
  uint64_t left_error = binary(a, left, Subtract);
  uint64_t right_error = binary(b, right, Subtract);
  return (Pair){sum, binary(left_error, right_error, Add)};
}

static Pair add(Pair a, Pair b) {
  if (!finite(a.high) || !finite(b.high) || !((a.high | b.high) & ~sign_bit))
    return (Pair){binary(a.high, b.high, Add), 0};
  Pair total = normalize(a.high, b.high);
  if (!finite(total.high)) {
    uint64_t tail = binary(a.low, b.low, Add);
    if ((a.high & ~sign_bit) < (b.high & ~sign_bit)) {
      uint64_t swap = a.high;
      a.high = b.high;
      b.high = swap;
    }
    uint64_t high = binary(a.high, binary(b.high, tail, Add), Add);
    if (!finite(high))
      return (Pair){high, 0};
    uint64_t difference = binary(a.high, high, Subtract);
    return (Pair){high, binary(binary(difference, b.high, Add), tail, Add)};
  }
  Pair tail = normalize(a.low, b.low);
  total.low = binary(total.low, tail.high, Add);
  total = normalize(total.high, total.low);
  return normalize(total.high, binary(total.low, tail.low, Add));
}

static Pair multiply(Pair a, Pair b) {
  uint64_t high = binary(a.high, b.high, Multiply);
  if (!finite(high) || !finite(a.high) || !finite(b.high) ||
      !(a.high & ~sign_bit) || !(b.high & ~sign_bit))
    return (Pair){high, 0};

  uint64_t residual = fused(a.high, b.high, high ^ sign_bit);
  uint64_t cross = binary(a.high, b.low, Multiply);
  residual = binary(residual, cross, Add);
  residual = fused(a.low, b.high, residual);
  residual = fused(a.low, b.low, residual);
  if (!((high | residual) & ~sign_bit))
    return (Pair){high, 0};
  return normalize(high, residual);
}

static Pair scale(Pair value, int shift);

static Pair divide(Pair a, Pair b) {
  uint64_t high = binary(a.high, b.high, Divide);
  if (!finite(high) || !finite(a.high) || !finite(b.high) ||
      !(high & ~sign_bit))
    return (Pair){high, 0};
  if ((a.high & ~sign_bit) <= UINT64_C(0x0360000000000000)) {
    a = scale(a, 106);
    b = scale(b, 106);
  }
  uint64_t residual = fused(high ^ sign_bit, b.high, a.high);
  residual = binary(residual, a.low, Add);
  residual = fused(high ^ sign_bit, b.low, residual);
  uint64_t low = binary(residual, b.high, Divide);
  if (!((high | low) & ~sign_bit))
    return (Pair){high, 0};
  return normalize(high, low);
}

static int compare_low(uint64_t left, uint64_t right) {
  if (left == right || !((left | right) & ~sign_bit))
    return 0;
  uint64_t a = left & sign_bit ? ~left : left | sign_bit;
  uint64_t b = right & sign_bit ? ~right : right | sign_bit;
  return a < b ? -1 : 1;
}

static int compare_positive(Pair a, Pair b) {
  if (a.high != b.high)
    return a.high < b.high ? -1 : 1;
  return compare_low(a.low, b.low);
}

static int exponent(uint64_t magnitude) {
  int field = (int)(magnitude >> 52);
  if (field)
    return field - 1023;
  return -1011 - __builtin_clzll(magnitude);
}

static Pair scale(Pair value, int shift) {
  while (shift) {
    int step = shift > 1023 ? 1023 : shift;
    uint64_t factor = (uint64_t)(1023 + step) << 52;
    value.high = binary(value.high, factor, Multiply);
    value.low = binary(value.low, factor, Multiply);
    shift -= step;
  }
  return value;
}

static Pair remainder(Pair a, Pair b) {
  uint64_t a_magnitude = a.high & ~sign_bit;
  uint64_t b_magnitude = b.high & ~sign_bit;
  const uint64_t quiet = UINT64_C(0x0008000000000000);
  if (a_magnitude > infinity)
    return (Pair){a.high | quiet, 0};
  if (b_magnitude > infinity)
    return (Pair){b.high | quiet, 0};
  if (a_magnitude == infinity || !b_magnitude)
    return (Pair){infinity | quiet, 0};
  if (!a_magnitude || b_magnitude == infinity)
    return a;
  unsigned negative = (a.high & sign_bit) != 0;
  if (negative)
    a = negate(a);
  if (b.high & sign_bit)
    b = negate(b);
  int base = exponent(b.high);
  while (compare_positive(a, b) >= 0) {
    int shift = exponent(a.high) - base;
    Pair trial = scale(b, shift);
    if (compare_positive(a, trial) < 0)
      trial = scale(b, shift - 1);
    a = add(a, negate(trial));
  }
  return negative ? negate(a) : a;
}

void __ibm_double_add(Pair *out, const Pair *left, const Pair *right) {
  *out = add(*left, *right);
}

void __ibm_double_sub(Pair *out, const Pair *left, const Pair *right) {
  *out = add(*left, negate(*right));
}

void __ibm_double_mul(Pair *out, const Pair *left, const Pair *right) {
  *out = multiply(*left, *right);
}

void __ibm_double_div(Pair *out, const Pair *left, const Pair *right) {
  *out = divide(*left, *right);
}

void __ibm_double_rem(Pair *out, const Pair *left, const Pair *right) {
  *out = remainder(*left, *right);
}
