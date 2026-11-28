# SPDX-License-Identifier: Apache-2.0

file(READ "${INPUT}" data HEX)
string(REGEX REPLACE "(..)" "0x\\1,\n" data "${data}")
file(WRITE "${OUTPUT}" "${data}")
