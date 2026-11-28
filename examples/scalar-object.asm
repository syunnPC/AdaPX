# SPDX-License-Identifier: Apache-2.0

# GDP Release 3.2. Header lengths store byte counts minus one.
# Context DP = 528 bytes, AP = 68 bytes, initial SP = 16, local constants DAI = 0.
# The diagnostic AP installs a writable data object in ENV0 slot 16.
 64       ONE_C    [ENV0:16 + 3]
 93       MOV_C    [ENV0:16 + 3], stk
123       BR_T     stk, done
140       ZRO_O    stk
149 done: BREAKPOINT
