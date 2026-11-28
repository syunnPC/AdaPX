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
 * $FreeBSD: src/lib/msun/src/openlibm.h,v 1.82 2011/11/12 19:55:48 theraven Exp $
 */

/* AdaPX adaptation of OpenLibm include/openlibm_math.h for guest symbols. */

#ifndef ADAPX_OPENLIBM_MATH_H
#define ADAPX_OPENLIBM_MATH_H

#define __ieee754_exp __adapx_math_exp
#define exp2 __adapx_math_exp2
#define __ieee754_log __adapx_math_log
#define __ieee754_log2 __adapx_math_log2
#define __ieee754_log10 __adapx_math_log10
#define sin __adapx_math_sin
#define cos __adapx_math_cos
#define __ieee754_pow __adapx_math_pow

#define fabs __adapx_math_fabs
#define floor __adapx_math_floor
#define scalbn __adapx_math_scalbn
#define sqrt __builtin_sqrt
#define copysign __builtin_copysign

double fabs(double);
double floor(double);
double scalbn(double, int);

#endif
