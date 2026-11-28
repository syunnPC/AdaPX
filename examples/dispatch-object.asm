# SPDX-License-Identifier: Apache-2.0

# GDP Release 3.2. Context DP = 128, AP = 64, initial SP = 16.
 64       ONE_SO          stk
 73       DELAY_PRCS      stk       # dispatch this process again after one tick
 82       READ_PRCS_CLOCK stk
 92       NEZ_O           stk, stk
104       BR_T            stk, done
121 fail: BR              fail
138 done: BREAKPOINT
