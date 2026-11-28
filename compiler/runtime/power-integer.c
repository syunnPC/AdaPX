// SPDX-License-Identifier: Apache-2.0

#include <stdint.h>

double __adapx_math_powi(double base, int64_t exponent) {
  uint64_t magnitude = (uint64_t)exponent;
  if (exponent < 0) {
    magnitude = 0 - magnitude;
    base = 1.0 / base;
  }
  double result = 1.0;
  while (magnitude) {
    if (magnitude & 1)
      result *= base;
    magnitude >>= 1;
    if (magnitude)
      base *= base;
  }
  return result;
}
