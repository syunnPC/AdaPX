/* SPDX-License-Identifier: MIT
 * Copyright © 2005-2020 Rich Felker, et al.
 * Adapted from musl 1.2.5 src/stdio/vfprintf.c.
 * See Licenses/musl-1.2.5/COPYRIGHT. */
#include <float.h>
#include <limits.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>

int putchar(int value);
void *memset(void *dest, int value, size_t size);
void *memcpy(void *dest, const void *source, size_t size);

typedef struct {
  char *next;
  size_t available;
  int serial;
} Output;

#define NL_ARGMAX 9

static int decimal_digit(int ch) { return (unsigned)ch - '0' < 10; }

static size_t bounded_length(const char *text, size_t limit) {
  size_t length = 0;
  while (length < limit && text[length])
    ++length;
  return length;
}

static long double fraction(long double value, int *exponent) {
  if (!value)
    return value;
  while (value >= 0x1p32L) {
    value *= 0x1p-32L;
    *exponent += 32;
  }
  while (value < 0x1p-32L) {
    value *= 0x1p32L;
    *exponent -= 32;
  }
  while (value >= 1) {
    value *= 0.5L;
    ++*exponent;
  }
  while (value < 0.5L) {
    value *= 2;
    --*exponent;
  }
  return value;
}

#define MAX(a, b) ((a) > (b) ? (a) : (b))
#define MIN(a, b) ((a) < (b) ? (a) : (b))

/* Convenient bit representation for modifier flags, which all fall
 * within 31 codepoints of the space character. */

#define ALT_FORM (1U << ('#' - ' '))
#define ZERO_PAD (1U << ('0' - ' '))
#define LEFT_ADJ (1U << ('-' - ' '))
#define PAD_POS (1U << (' ' - ' '))
#define MARK_POS (1U << ('+' - ' '))
#define GROUPED (1U << ('\'' - ' '))

#define FLAGMASK (ALT_FORM | ZERO_PAD | LEFT_ADJ | PAD_POS | MARK_POS | GROUPED)

/* State machine to accept length modifiers + conversion specifiers.
 * Result is 0 on failure, or an argument type to pop on success. */

enum {
  BARE,
  LPRE,
  LLPRE,
  HPRE,
  HHPRE,
  BIGLPRE,
  ZTPRE,
  JPRE,
  STOP,
  PTR,
  INT,
  UINT,
  ULLONG,
  LONG,
  ULONG,
  SHORT,
  USHORT,
  CHAR,
  UCHAR,
  LLONG,
  SIZET,
  IMAX,
  UMAX,
  PDIFF,
  UIPTR,
  DBL,
  LDBL
};

#define S(x) [(x) - 'A']

static const unsigned char states[]['z' - 'A' + 1] = {
    {
        /* 0: bare types */
        S('d') = INT,     S('i') = INT,   S('o') = UINT, S('u') = UINT,
        S('x') = UINT,    S('X') = UINT,  S('e') = DBL,  S('f') = DBL,
        S('g') = DBL,     S('a') = DBL,   S('E') = DBL,  S('F') = DBL,
        S('G') = DBL,     S('A') = DBL,   S('c') = INT,  S('s') = PTR,
        S('p') = UIPTR,   S('n') = PTR,   S('l') = LPRE, S('h') = HPRE,
        S('L') = BIGLPRE, S('z') = ZTPRE, S('j') = JPRE, S('t') = ZTPRE,
    },
    {
        /* 1: l-prefixed */
        S('d') = LONG,
        S('i') = LONG,
        S('o') = ULONG,
        S('u') = ULONG,
        S('x') = ULONG,
        S('X') = ULONG,
        S('e') = DBL,
        S('f') = DBL,
        S('g') = DBL,
        S('a') = DBL,
        S('E') = DBL,
        S('F') = DBL,
        S('G') = DBL,
        S('A') = DBL,
        S('c') = UINT,
        S('s') = PTR,
        S('n') = PTR,
        S('l') = LLPRE,
    },
    {
        /* 2: ll-prefixed */
        S('d') = LLONG,
        S('i') = LLONG,
        S('o') = ULLONG,
        S('u') = ULLONG,
        S('x') = ULLONG,
        S('X') = ULLONG,
        S('n') = PTR,
    },
    {
        /* 3: h-prefixed */
        S('d') = SHORT,
        S('i') = SHORT,
        S('o') = USHORT,
        S('u') = USHORT,
        S('x') = USHORT,
        S('X') = USHORT,
        S('n') = PTR,
        S('h') = HHPRE,
    },
    {
        /* 4: hh-prefixed */
        S('d') = CHAR,
        S('i') = CHAR,
        S('o') = UCHAR,
        S('u') = UCHAR,
        S('x') = UCHAR,
        S('X') = UCHAR,
        S('n') = PTR,
    },
    {
        /* 5: L-prefixed */
        S('e') = LDBL,
        S('f') = LDBL,
        S('g') = LDBL,
        S('a') = LDBL,
        S('E') = LDBL,
        S('F') = LDBL,
        S('G') = LDBL,
        S('A') = LDBL,
        S('n') = PTR,
    },
    {
        /* 6: z- or t-prefixed (assumed to be same size) */
        S('d') = PDIFF,
        S('i') = PDIFF,
        S('o') = SIZET,
        S('u') = SIZET,
        S('x') = SIZET,
        S('X') = SIZET,
        S('n') = PTR,
    },
    {
        /* 7: j-prefixed */
        S('d') = IMAX,
        S('i') = IMAX,
        S('o') = UMAX,
        S('u') = UMAX,
        S('x') = UMAX,
        S('X') = UMAX,
        S('n') = PTR,
    }};

#define OOB(x) ((unsigned)(x) - 'A' > 'z' - 'A')

union arg {
  uintmax_t i;
  long double f;
  void *p;
};

static void pop_arg(union arg *arg, int type, va_list *ap) {
  switch (type) {
  case PTR:
    arg->p = va_arg(*ap, void *);
    break;
  case INT:
    arg->i = va_arg(*ap, int);
    break;
  case UINT:
    arg->i = va_arg(*ap, unsigned int);
    break;
  case LONG:
    arg->i = va_arg(*ap, long);
    break;
  case ULONG:
    arg->i = va_arg(*ap, unsigned long);
    break;
  case ULLONG:
    arg->i = va_arg(*ap, unsigned long long);
    break;
  case SHORT:
    arg->i = (short)va_arg(*ap, int);
    break;
  case USHORT:
    arg->i = (unsigned short)va_arg(*ap, int);
    break;
  case CHAR:
    arg->i = (signed char)va_arg(*ap, int);
    break;
  case UCHAR:
    arg->i = (unsigned char)va_arg(*ap, int);
    break;
  case LLONG:
    arg->i = va_arg(*ap, long long);
    break;
  case SIZET:
    arg->i = va_arg(*ap, size_t);
    break;
  case IMAX:
    arg->i = va_arg(*ap, intmax_t);
    break;
  case UMAX:
    arg->i = va_arg(*ap, uintmax_t);
    break;
  case PDIFF:
    arg->i = va_arg(*ap, ptrdiff_t);
    break;
  case UIPTR:
    arg->i = (uintptr_t)va_arg(*ap, void *);
    break;
  case DBL:
    arg->f = va_arg(*ap, double);
    break;
  case LDBL:
    arg->f = va_arg(*ap, long double);
  }
}

static void out(Output *f, const char *s, size_t l) {
  if (f->serial) {
    for (size_t i = 0; i < l; ++i)
      putchar((unsigned char)s[i]);
  } else {
    l = MIN(l, f->available);
    if (l) {
      memcpy(f->next, s, l);
      f->next += l;
      f->available -= l;
    }
  }
}

static void pad(Output *f, char c, int w, int l, unsigned fl) {
  char pad[256];
  if (fl & (LEFT_ADJ | ZERO_PAD) || l >= w)
    return;
  l = w - l;
  if (!f->serial) {
    size_t count = MIN((size_t)l, f->available);
    if (count) {
      memset(f->next, c, count);
      f->next += count;
      f->available -= count;
    }
    return;
  }
  memset(pad, c, MIN((size_t)l, sizeof pad));
  for (; l >= (int)sizeof pad; l -= (int)sizeof pad)
    out(f, pad, sizeof pad);
  out(f, pad, l);
}

static const char xdigits[] = {"0123456789ABCDEF"};

static char *fmt_x(uintmax_t x, char *s, int lower) {
  for (; x; x >>= 4)
    *--s = xdigits[(x & 15)] | lower;
  return s;
}

static char *fmt_o(uintmax_t x, char *s) {
  for (; x; x >>= 3)
    *--s = '0' + (x & 7);
  return s;
}

static char *fmt_u(uintmax_t x, char *s) {
  unsigned long y;
  for (; x > ULONG_MAX; x /= 10)
    *--s = '0' + x % 10;
  for (y = x; y; y /= 10)
    *--s = '0' + y % 10;
  return s;
}

/* Do not override this check. The floating point printing code below
 * depends on the float.h constants being right. If they are wrong, it
 * may overflow the stack. */
#if LDBL_MANT_DIG == 53
typedef char
    compiler_defines_long_double_incorrectly[9 - (int)sizeof(long double)];
#endif

static int fmt_fp(Output *f, long double y, int w, int p, unsigned fl, int t) {
  uint32_t
      big[(LDBL_MANT_DIG + 28) / 29 + 1                   // mantissa expansion
          + (LDBL_MAX_EXP + LDBL_MANT_DIG + 28 + 8) / 9]; // exponent expansion
  uint32_t *a, *d, *r, *z;
  int e2 = 0, e, i, j, l;
  char buf[9 + LDBL_MANT_DIG / 4], *s;
  const char *prefix = "-0X+0X 0X-0x+0x 0x";
  int pl;
  char ebuf0[3 * sizeof(int)], *ebuf = &ebuf0[3 * sizeof(int)], *estr;

  pl = 1;
  if (__builtin_signbit(y)) {
    y = -y;
  } else if (fl & MARK_POS) {
    prefix += 3;
  } else if (fl & PAD_POS) {
    prefix += 6;
  } else
    prefix++, pl = 0;

  if (!__builtin_isfinite(y)) {
    char *s = (t & 32) ? "inf" : "INF";
    if (y != y)
      s = (t & 32) ? "nan" : "NAN";
    pad(f, ' ', w, 3 + pl, fl & ~ZERO_PAD);
    out(f, prefix, pl);
    out(f, s, 3);
    pad(f, ' ', w, 3 + pl, fl ^ LEFT_ADJ);
    return MAX(w, 3 + pl);
  }

  y = fraction(y, &e2) * 2;
  if (y)
    e2--;

  if ((t | 32) == 'a') {
    if (t & 32)
      prefix += 9;
    pl += 2;

    if (p >= 0 && p < (LDBL_MANT_DIG + 2) / 4) {
      long double round = 1;
      int shift = LDBL_MANT_DIG - 1 - p * 4;
      while (shift--)
        round *= 2;
      if (*prefix == '-') {
        y = -y;
        y -= round;
        y += round;
        y = -y;
      } else {
        y += round;
        y -= round;
      }
    }

    estr = fmt_u(e2 < 0 ? -e2 : e2, ebuf);
    if (estr == ebuf)
      *--estr = '0';
    *--estr = (e2 < 0 ? '-' : '+');
    *--estr = t + ('p' - 'a');

    s = buf;
    do {
      int x = y;
      *s++ = xdigits[x] | (t & 32);
      y = 16 * (y - x);
      if (s - buf == 1 && (y || p > 0 || (fl & ALT_FORM)))
        *s++ = '.';
    } while (y);

    if (p > INT_MAX - 2 - (ebuf - estr) - pl)
      return -1;
    if (p && s - buf - 2 < p)
      l = (p + 2) + (ebuf - estr);
    else
      l = (s - buf) + (ebuf - estr);

    pad(f, ' ', w, pl + l, fl);
    out(f, prefix, pl);
    pad(f, '0', w, pl + l, fl ^ ZERO_PAD);
    out(f, buf, s - buf);
    pad(f, '0', l - (ebuf - estr) - (s - buf), 0, 0);
    out(f, estr, ebuf - estr);
    pad(f, ' ', w, pl + l, fl ^ LEFT_ADJ);
    return MAX(w, pl + l);
  }
  if (p < 0)
    p = 6;

  if (y)
    y *= 0x1p28, e2 -= 28;

  if (e2 < 0)
    a = r = z = big;
  else
    a = r = z = big + sizeof(big) / sizeof(*big) - LDBL_MANT_DIG - 1;

  do {
    *z = y;
    y = 1000000000 * (y - *z++);
  } while (y);

  while (e2 > 0) {
    uint32_t carry = 0;
    int sh = MIN(29, e2);
    for (d = z - 1; d >= a; d--) {
      uint64_t x = ((uint64_t)*d << sh) + carry;
      *d = x % 1000000000;
      carry = x / 1000000000;
    }
    if (carry)
      *--a = carry;
    while (z > a && !z[-1])
      z--;
    e2 -= sh;
  }
  while (e2 < 0) {
    uint32_t carry = 0, *b;
    int sh = MIN(9, -e2), need = 1 + (p + LDBL_MANT_DIG / 3U + 8) / 9;
    for (d = a; d < z; d++) {
      uint32_t rm = *d & ((1 << sh) - 1);
      *d = (*d >> sh) + carry;
      carry = (1000000000 >> sh) * rm;
    }
    if (!*a)
      a++;
    if (carry)
      *z++ = carry;
    /* Avoid (slow!) computation past requested precision */
    b = (t | 32) == 'f' ? r : a;
    if (z - b > need)
      z = b + need;
    e2 += sh;
  }

  if (a < z)
    for (i = 10, e = 9 * (r - a); *a >= (uint32_t)i; i *= 10, e++)
      ;
  else
    e = 0;

  /* Perform rounding: j is precision after the radix (possibly neg) */
  int64_t places = (int64_t)p - ((t | 32) != 'f') * e - ((t | 32) == 'g' && p);
  j = places > INT_MAX ? INT_MAX : (int)places;
  if (j < 9 * (z - r - 1)) {
    uint32_t x;
    /* Round negative decimal positions toward minus infinity. */
    d = r + 1 + ((j + 9 * LDBL_MAX_EXP) / 9 - LDBL_MAX_EXP);
    j += 9 * LDBL_MAX_EXP;
    j %= 9;
    for (i = 10, j++; j < 9; i *= 10, j++)
      ;
    x = *d % i;

    if (x || d + 1 != z) {
      long double round = 2 / LDBL_EPSILON;
      long double small;
      if ((*d / i & 1) || (i == 1000000000 && d > a && (d[-1] & 1)))
        round += 2;
      if (x < (uint32_t)i / 2)
        small = 0x0.8p0;
      else if (x == (uint32_t)i / 2 && d + 1 == z)
        small = 0x1.0p0;
      else
        small = 0x1.8p0;
      if (pl && *prefix == '-')
        round *= -1, small *= -1;
      *d -= x;
      /* Decide whether to round by probing round+small */
      if (round + small != round) {
        *d = *d + i;
        while (*d > 999999999) {
          *d-- = 0;
          if (d < a)
            *--a = 0;
          (*d)++;
        }
        for (i = 10, e = 9 * (r - a); *a >= (uint32_t)i; i *= 10, e++)
          ;
      }
    }
    if (z > d + 1)
      z = d + 1;
  }
  for (; z > a && !z[-1]; z--)
    ;

  if ((t | 32) == 'g') {
    if (!p)
      p++;
    if (p > e && e >= -4) {
      t--;
      if (e < -1 && p > INT_MAX + e + 1) {
        if (fl & ALT_FORM)
          return -1;
        p = INT_MAX;
      } else
        p -= e + 1;
    } else {
      t -= 2;
      p--;
    }
    if (!(fl & ALT_FORM)) {

      if (z > a && z[-1])
        for (i = 10, j = 0; z[-1] % i == 0; i *= 10, j++)
          ;
      else
        j = 9;
      if ((t | 32) == 'f')
        p = MIN(p, MAX(0, 9 * (z - r - 1) - j));
      else
        p = MIN(p, MAX(0, 9 * (z - r - 1) + e - j));
    }
  }
  if (p > INT_MAX - 1 - (p || (fl & ALT_FORM)))
    return -1;
  l = 1 + p + (p || (fl & ALT_FORM));
  if ((t | 32) == 'f') {
    if (e > INT_MAX - l)
      return -1;
    if (e > 0)
      l += e;
  } else {
    estr = fmt_u(e < 0 ? -e : e, ebuf);
    while (ebuf - estr < 2)
      *--estr = '0';
    *--estr = (e < 0 ? '-' : '+');
    *--estr = t;
    if (ebuf - estr > INT_MAX - l)
      return -1;
    l += ebuf - estr;
  }

  if (l > INT_MAX - pl)
    return -1;
  pad(f, ' ', w, pl + l, fl);
  out(f, prefix, pl);
  pad(f, '0', w, pl + l, fl ^ ZERO_PAD);

  if ((t | 32) == 'f') {
    if (a > r)
      a = r;
    for (d = a; d <= r; d++) {
      char *s = fmt_u(*d, buf + 9);
      if (d != a)
        while (s > buf)
          *--s = '0';
      else if (s == buf + 9)
        *--s = '0';
      out(f, s, buf + 9 - s);
    }
    if (p || (fl & ALT_FORM))
      out(f, ".", 1);
    for (; d < z && p > 0; d++, p -= 9) {
      char *s = fmt_u(*d, buf + 9);
      while (s > buf)
        *--s = '0';
      out(f, s, MIN(9, p));
    }
    pad(f, '0', p, 0, 0);
  } else {
    if (z <= a)
      z = a + 1;
    for (d = a; d < z && p >= 0; d++) {
      char *s = fmt_u(*d, buf + 9);
      if (s == buf + 9)
        *--s = '0';
      if (d != a)
        while (s > buf)
          *--s = '0';
      else {
        out(f, s++, 1);
        if (p > 0 || (fl & ALT_FORM))
          out(f, ".", 1);
      }
      out(f, s, MIN(buf + 9 - s, p));
      p -= buf + 9 - s;
    }
    pad(f, '0', p, 0, 0);
    out(f, estr, ebuf - estr);
  }

  pad(f, ' ', w, pl + l, fl ^ LEFT_ADJ);

  return MAX(w, pl + l);
}

static int encode_utf8(char bytes[4], uint32_t code) {
  if (code < 0x80) {
    bytes[0] = (char)code;
    return 1;
  }
  if (code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff))
    return -1;
  unsigned length = code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
  for (unsigned i = length - 1; i > 0; --i) {
    bytes[i] = (char)(0x80 | (code & 63));
    code >>= 6;
  }
  bytes[0] = (char)(((0xffU << (8 - length)) & 0xff) | code);
  return (int)length;
}

extern const unsigned char __adapx_format_wchar_width;

static uint32_t wide_scalar(const unsigned char **cursor) {
  uint32_t scalar;
  if (__adapx_format_wchar_width == 2) {
    uint16_t unit;
    memcpy(&unit, *cursor, sizeof(unit));
    *cursor += sizeof(unit);
    scalar = unit;
    if (unit >= 0xd800 && unit <= 0xdbff) {
      uint16_t low;
      memcpy(&low, *cursor, sizeof(low));
      if (low >= 0xdc00 && low <= 0xdfff) {
        *cursor += sizeof(low);
        scalar = 0x10000U + ((uint32_t)(unit - 0xd800) << 10) +
                 (uint32_t)(low - 0xdc00);
      }
    }
  } else {
    memcpy(&scalar, *cursor, sizeof(scalar));
    *cursor += sizeof(scalar);
  }
  return scalar;
}

static int getint(char **s) {
  int i;
  for (i = 0; decimal_digit(**s); (*s)++) {
    if (i < 0 || i > INT_MAX / 10 || **s - '0' > INT_MAX - 10 * i)
      i = -1;
    else
      i = 10 * i + (**s - '0');
  }
  return i;
}

static int printf_core(Output *f, const char *fmt, va_list *ap,
                       union arg *nl_arg, int *nl_type) {
  char *a, *z, *s = (char *)fmt;
  unsigned l10n = 0, fl;
  int w, p, xp;
  union arg arg;
  int argpos;
  unsigned st, ps;
  int cnt = 0, l = 0;
  size_t i;
  char buf[sizeof(uintmax_t) * 3];
  const char *prefix;
  int t, pl;
  const unsigned char *ws;
  char mb[4];

  for (;;) {
    /* This error is only specified for snprintf, but since it's
     * unspecified for other forms, do the same. Stop immediately
     * on overflow; otherwise %n could produce wrong results. */
    if (l > INT_MAX - cnt)
      goto overflow;

    cnt += l;
    if (!*s)
      break;

    /* Handle literal text and %% format specifiers */
    for (a = s; *s && *s != '%'; s++)
      ;
    for (z = s; s[0] == '%' && s[1] == '%'; z++, s += 2)
      ;
    if (z - a > INT_MAX - cnt)
      goto overflow;
    l = z - a;
    if (f)
      out(f, a, l);
    if (l)
      continue;

    if ((s[1] >= '1' && s[1] <= '9') && s[2] == '$') {
      l10n = 1;
      argpos = s[1] - '0';
      s += 3;
    } else {
      argpos = -1;
      s++;
    }

    for (fl = 0; (unsigned)*s - ' ' < 32 && (FLAGMASK & (1U << (*s - ' ')));
         s++)
      fl |= 1U << (*s - ' ');

    if (*s == '*') {
      if ((s[1] >= '1' && s[1] <= '9') && s[2] == '$') {
        l10n = 1;
        int position = s[1] - '0';
        if (!f) {
          if (nl_type[position] && nl_type[position] != INT)
            goto inval;
          nl_type[position] = INT;
          w = 0;
        } else {
          if (nl_type[position] != INT)
            goto inval;
          w = (int)nl_arg[position].i;
        }
        s += 3;
      } else if (!l10n) {
        w = f ? va_arg(*ap, int) : 0;
        s++;
      } else
        goto inval;
      if (w == INT_MIN)
        goto overflow;
      if (w < 0)
        fl |= LEFT_ADJ, w = -w;
    } else if ((w = getint(&s)) < 0)
      goto overflow;

    if (*s == '.' && s[1] == '*') {
      if ((s[2] >= '1' && s[2] <= '9') && s[3] == '$') {
        int position = s[2] - '0';
        if (!f) {
          if (nl_type[position] && nl_type[position] != INT)
            goto inval;
          nl_type[position] = INT;
          p = 0;
        } else {
          if (nl_type[position] != INT)
            goto inval;
          p = (int)nl_arg[position].i;
        }
        s += 4;
      } else if (!l10n) {
        p = f ? va_arg(*ap, int) : 0;
        s += 2;
      } else
        goto inval;
      xp = (p >= 0);
    } else if (*s == '.') {
      s++;
      p = getint(&s);
      xp = 1;
    } else {
      p = -1;
      xp = 0;
    }

    st = 0;
    do {
      if (OOB(*s))
        goto inval;
      ps = st;
      st = states[st] S(*s++);
    } while (st - 1 < STOP);
    if (!st)
      goto inval;

    if (argpos >= 0) {
      if (!f) {
        if (nl_type[argpos] && nl_type[argpos] != (int)st)
          goto inval;
        nl_type[argpos] = (int)st;
      } else {
        if (nl_type[argpos] != (int)st)
          goto inval;
        arg = nl_arg[argpos];
      }
    } else if (l10n)
      goto inval;
    else if (f)
      pop_arg(&arg, st, ap);
    else
      return 0;

    if (!f)
      continue;

    z = buf + sizeof(buf);
    prefix = "-+   0X0x";
    pl = 0;
    t = s[-1];

    if (ps && (t & 15) == 3)
      t &= ~32;

    /* - and 0 flags are mutually exclusive */
    if (fl & LEFT_ADJ)
      fl &= ~ZERO_PAD;

    switch (t) {
    case 'n':
      switch (ps) {
      case BARE:
        *(int *)arg.p = cnt;
        break;
      case LPRE:
        *(long *)arg.p = cnt;
        break;
      case LLPRE:
        *(long long *)arg.p = cnt;
        break;
      case HPRE:
        *(short *)arg.p = cnt;
        break;
      case HHPRE:
        *(signed char *)arg.p = cnt;
        break;
      case ZTPRE:
        *(ptrdiff_t *)arg.p = cnt;
        break;
      case JPRE:
        *(intmax_t *)arg.p = cnt;
        break;
      }
      continue;
    case 'p':
      p = MAX(p, 2 * (int)sizeof(void *));
      t = 'x';
      fl |= ALT_FORM;
    case 'x':
    case 'X':
      a = fmt_x(arg.i, z, t & 32);
      if (arg.i && (fl & ALT_FORM))
        prefix += (t >> 4), pl = 2;
      goto integral;
    case 'o':
      a = fmt_o(arg.i, z);
      if ((fl & ALT_FORM) && p < z - a + 1)
        p = z - a + 1;
      goto integral;
    case 'd':
    case 'i':
      pl = 1;
      if (arg.i > INTMAX_MAX) {
        arg.i = -arg.i;
      } else if (fl & MARK_POS) {
        prefix++;
      } else if (fl & PAD_POS) {
        prefix += 2;
      } else
        pl = 0;
    case 'u':
      a = fmt_u(arg.i, z);
    integral:
      if (xp && p < 0)
        goto overflow;
      if (xp)
        fl &= ~ZERO_PAD;
      if (!arg.i && !p) {
        a = z;
        break;
      }
      p = MAX(p, z - a + !arg.i);
      break;

    case 'c':
      *(a = z - (p = 1)) = arg.i;
      fl &= ~ZERO_PAD;
      break;
    case 's':
      a = arg.p ? arg.p : "(null)";
      z = a + bounded_length(a, p < 0 ? INT_MAX : p);
      if (p < 0 && *z)
        goto overflow;
      p = z - a;
      fl &= ~ZERO_PAD;
      break;
    case 'C':
      l = encode_utf8(mb, (uint32_t)arg.i);
      if (l < 0)
        return -1;
      z = (a = mb) + l;
      p = l;
      fl &= ~ZERO_PAD;
      break;
    case 'S':
      ws = arg.p;
      for (i = 0; i < (size_t)p;) {
        uint32_t scalar = wide_scalar(&ws);
        if (!scalar)
          break;
        l = encode_utf8(mb, scalar);
        if (l < 0)
          return -1;
        if ((size_t)l > (size_t)p - i)
          break;
        i += (size_t)l;
      }
      if (i > INT_MAX)
        goto overflow;
      p = (int)i;
      pad(f, ' ', w, p, fl);
      ws = arg.p;
      for (i = 0; i < (size_t)p; i += (size_t)l) {
        l = encode_utf8(mb, wide_scalar(&ws));
        out(f, mb, (size_t)l);
      }
      pad(f, ' ', w, p, fl ^ LEFT_ADJ);
      l = w > p ? w : p;
      continue;
    case 'e':
    case 'f':
    case 'g':
    case 'a':
    case 'E':
    case 'F':
    case 'G':
    case 'A':
      if (xp && p < 0)
        goto overflow;
      l = fmt_fp(f, arg.f, w, p, fl, t);
      if (l < 0)
        goto overflow;
      continue;
    }

    if (p < z - a)
      p = z - a;
    if (p > INT_MAX - pl)
      goto overflow;
    if (w < pl + p)
      w = pl + p;
    if (w > INT_MAX - cnt)
      goto overflow;

    pad(f, ' ', w, pl + p, fl);
    out(f, prefix, pl);
    pad(f, '0', w, pl + p, fl ^ ZERO_PAD);
    pad(f, '0', p, z - a, 0);
    out(f, a, z - a);
    pad(f, ' ', w, pl + p, fl ^ LEFT_ADJ);

    l = w;
  }

  if (f)
    return cnt;
  if (!l10n)
    return 0;

  for (i = 1; i <= NL_ARGMAX && nl_type[i]; i++)
    pop_arg(nl_arg + i, nl_type[i], ap);
  for (; i <= NL_ARGMAX && !nl_type[i]; i++)
    ;
  if (i <= NL_ARGMAX)
    goto inval;
  return 1;

inval:
overflow:
  return -1;
}

static int format(Output *output, const char *fmt, va_list ap) {
  va_list copy;
  int types[NL_ARGMAX + 1] = {0};
  union arg arguments[NL_ARGMAX + 1];
  va_copy(copy, ap);
  int result = printf_core(NULL, fmt, &copy, arguments, types);
  if (result >= 0)
    result = printf_core(output, fmt, &copy, arguments, types);
  va_end(copy);
  return result;
}

int vprintf(const char *restrict fmt, va_list ap) {
  Output output = {.serial = 1};
  return format(&output, fmt, ap);
}

int printf(const char *restrict fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  int result = vprintf(fmt, ap);
  va_end(ap);
  return result;
}

int vsnprintf(char *restrict buffer, size_t size, const char *restrict fmt,
              va_list ap) {
  Output output = {.next = buffer, .available = size ? size - 1 : 0};
  int result = format(&output, fmt, ap);
  if (size)
    *output.next = '\0';
  return result;
}

int snprintf(char *restrict buffer, size_t size, const char *restrict fmt,
             ...) {
  va_list ap;
  va_start(ap, fmt);
  int result = vsnprintf(buffer, size, fmt, ap);
  va_end(ap);
  return result;
}
