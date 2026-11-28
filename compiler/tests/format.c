/* SPDX-License-Identifier: Apache-2.0 */

#include <stdarg.h>
#include <stddef.h>
int printf(const char *, ...);
int vprintf(const char *, va_list);
int snprintf(char *, size_t, const char *, ...);
int vsnprintf(char *, size_t, const char *, va_list);

struct Reading {
  int channel;
  int values[6];
};

static int detail(char *out, size_t capacity, struct Reading reference,
                  const char *fmt, ...) {
  va_list args;
  va_start(args, fmt);
  struct Reading reading = va_arg(args, struct Reading);
  int count = -1;
  if (reading.channel == reference.channel &&
      reading.values[1] == reference.values[1] &&
      reading.values[5] == reference.values[5])
    count = vsnprintf(out, capacity, fmt, args);
  va_end(args);
  return count;
}

static int log_line(const char *fmt, ...) {
  va_list args;
  va_start(args, fmt);
  int count = vprintf(fmt, args);
  va_end(args);
  return count;
}

int main(void) {
  char title[12];
  int offset;
  const struct Reading reading = {19, {21, 23, 27, 31, 37, -41}};
  int length = detail(title, sizeof(title), reading, "%-5.3s %.2f tail%n",
                      reading, "sensor", 3.125, &offset);
  if (length < 0)
    return 1;
  char sequence[32];
  snprintf(sequence, sizeof(sequence), "%#010llx", 0x1200000abcULL);
  return printf("%s reading='%s' (%d/%d) ", sequence, title, length, offset) <
             0 ||
         log_line("voltage=%+.3f, gain=%a count=%llu ref=%.19Lf\n", 1.375,
                  -0.125, 18446744073709551615ULL, 1.0000000000000000002L) < 0;
}
