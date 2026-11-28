# SPDX-License-Identifier: Apache-2.0

# Bit offsets and encoding fields in GDP scan order (LSB first).
   0       ONE_O       stk        # 011011 1 010
  10       EQZ_O       stk, stk   # 100100 111 000
  22       BR_F        stk, done  # 0001 1 0 1101100000 1
  39       ONE_O       stk        # 011011 1 010
  49 done: BREAKPOINT             # 111111
