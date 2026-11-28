/* SPDX-License-Identifier: Apache-2.0 */

#pragma STDC FENV_ACCESS ON

static volatile double positive_half = 1.5;
static volatile double negative_small = -0.25;
static volatile double negative_wide = -2.75;
static volatile double infinity = __builtin_inf();

int main(void) {
  __builtin_set_flt_rounds(3);
  double down = __builtin_rint(positive_half);
  double nearby = __builtin_nearbyint(negative_small);
  double ceiling = __builtin_ceil(negative_wide);
  double floor = __builtin_floor(negative_wide);
  double truncated = __builtin_trunc(negative_wide);
  double away = __builtin_round(positive_half);
  double even = __builtin_roundeven(positive_half);
  double minimum = __builtin_fmin(0.0, negative_wide);
  long rounded_long = __builtin_lround(negative_wide);
  long long rounded_long_long = __builtin_llrint(negative_wide);
  __builtin_set_flt_rounds(2);
  double up = __builtin_rint(positive_half);
  int classes = __builtin_isnormal(positive_half) &&
                __builtin_isfinite(negative_small) && __builtin_isinf(infinity);
  return down == 1.0 && nearby == -1.0 && ceiling == -2.0 && floor == -3.0 &&
         truncated == -2.0 && away == 2.0 && even == 2.0 && minimum == -2.75 &&
         rounded_long == -3 && rounded_long_long == -3 && up == 2.0 && classes;
}
