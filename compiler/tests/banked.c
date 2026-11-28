/* SPDX-License-Identifier: Apache-2.0 */

typedef unsigned char Byte;

static Byte Memory[70000] = {[0] = 7,        [65534] = 0x12, [65535] = 0x34,
                             [65536] = 0x56, [65537] = 0x78, [69999] = 9};
static volatile unsigned Position = 65534;

int main(void) {
  unsigned word;
  Byte *boundary = Memory + Position;
  __builtin_memcpy(&word, boundary, sizeof(word));
  if (word != 0x78563412u)
    return 1;
  word = 0x91a2b3c4u;
  __builtin_memcpy(boundary, &word, sizeof(word));
  if (Memory[65535] != 0xb3 || Memory[65536] != 0xa2)
    return 2;
  return Memory[0] == 7 && Memory[69999] == 9 ? 0 : 3;
}
