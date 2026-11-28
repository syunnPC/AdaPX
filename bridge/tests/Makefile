# SPDX-License-Identifier: Apache-2.0

ifneq ($(CC),cc)
C_CONFIG = -kargs --config=C,,,,$(CC)
endif

.PHONY: all test
all:
	gprbuild -p -s -P abi_tests.gpr $(C_CONFIG)

test: all
	../lib/abi
