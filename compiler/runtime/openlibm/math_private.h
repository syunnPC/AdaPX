/* SPDX-License-Identifier: SunPro */

/*
 * ====================================================
 * Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
 *
 * Developed at SunPro, a Sun Microsystems, Inc. business.
 * Permission to use, copy, modify, and distribute this
 * software is freely granted, provided that this notice
 * is preserved.
 * ====================================================
 */

/*
 * from: @(#)fdlibm.h 5.1 93/09/24
 * $FreeBSD: src/lib/msun/src/math_private.h,v 1.34 2011/10/21 06:27:56 das Exp $
 */

/* AdaPX adaptation of OpenLibm src/math_private.h using unsigned IEEE words. */

#ifndef ADAPX_OPENLIBM_MATH_PRIVATE_H
#define ADAPX_OPENLIBM_MATH_PRIVATE_H

#include "cdefs-compat.h"
#include <stdint.h>

#define __ieee754_rem_pio2 __adapx_math_rem_pio2
#define __kernel_rem_pio2 __adapx_math_kernel_rem_pio2
#define __kernel_sin __adapx_math_kernel_sin
#define __kernel_cos __adapx_math_kernel_cos

typedef uint32_t u_int32_t;

typedef union {
  uint64_t bits;
  double value;
} adapx_double_image;

static inline uint64_t adapx_double_bits(double value) {
  return ((adapx_double_image){.value = value}).bits;
}

static inline double adapx_double_from_bits(uint64_t bits) {
  return ((adapx_double_image){.bits = bits}).value;
}

#define EXTRACT_WORDS(high, low, input)                                        \
  do {                                                                         \
    uint64_t word = adapx_double_bits(input);                                  \
    (high) = (uint32_t)(word >> 32);                                           \
    (low) = (uint32_t)word;                                                    \
  } while (0)

#define GET_HIGH_WORD(high, input) ((high) = adapx_double_bits(input) >> 32)
#define GET_LOW_WORD(low, input) ((low) = (uint32_t)adapx_double_bits(input))
#define INSERT_WORDS(output, high, low)                                        \
  ((output) = adapx_double_from_bits((uint64_t)(uint32_t)(high) << 32 |        \
                                     (uint32_t)(low)))
#define SET_HIGH_WORD(output, high)                                            \
  INSERT_WORDS(output, high, adapx_double_bits(output))
#define SET_LOW_WORD(output, low)                                              \
  INSERT_WORDS(output, adapx_double_bits(output) >> 32, low)

#define STRICT_ASSIGN(type, output, input) ((output) = (type)(input))

int __ieee754_rem_pio2(double, double *);
int __kernel_rem_pio2(double *, double *, int, int, int);
double __kernel_sin(double, double, int);
double __kernel_cos(double, double);

#endif
