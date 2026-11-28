/* SPDX-License-Identifier: Apache-2.0 */

static volatile double one = 1.0;
static volatile double two = 2.0;
static volatile double eight = 8.0;
static volatile double hundred = 100.0;
static volatile double angle = 0.5;
static volatile int exponent = -3;

int main(void) {
  double power_of_two = __builtin_exp2(two);
  double natural_log = __builtin_log(two);
  double binary_log = __builtin_log2(eight);
  double decimal_log = __builtin_log10(hundred);
  double sine = __builtin_sin(angle);
  double cosine = __builtin_cos(angle);
  double power = __builtin_pow(two, one);
  double integer_power = __builtin_powi(two, exponent);
  return power_of_two == 4.0 && natural_log > 0.69314 &&
         natural_log < 0.69315 && binary_log == 3.0 && decimal_log == 2.0 &&
         sine > 0.47942 && sine < 0.47943 && cosine > 0.87758 &&
         cosine < 0.87759 && power == 2.0 && integer_power == 0.125;
}
