/* SPDX-License-Identifier: Apache-2.0 */

/* The first sixteen bytes of the opaque buffer belong to the GDP runtime. */
typedef unsigned int jump_buffer[16];
extern int setjmp(jump_buffer) __attribute__((returns_twice));
extern int _setjmp(jump_buffer) __attribute__((returns_twice));
extern _Noreturn void longjmp(jump_buffer, int);
extern _Noreturn void _longjmp(jump_buffer, int);
extern void *malloc(__SIZE_TYPE__);
extern void free(void *);

static volatile unsigned size = 41000;
static volatile int changed;
static __UINTPTR_TYPE__ nested_address;
static void (*volatile jump_back)(unsigned int *, int) = _longjmp;

__attribute__((noinline)) static void leave(jump_buffer env, int code) {
  volatile unsigned char nested[size];
  nested[size - 1] = 53;
  changed = nested[size - 1];
  const __UINTPTR_TYPE__ address = (__UINTPTR_TYPE__)nested;
  if (code) {
    nested_address = address;
    longjmp(env, code);
  }
  if (nested_address != address || address < 65536U)
    changed = -2;
  jump_back(env, code);
}

__attribute__((noinline)) static void descend(jump_buffer env, int code,
                                              unsigned depth) {
  if (depth)
    descend(env, code, depth - 1);
  else
    leave(env, code);
  changed = -1;
}

__attribute__((noinline)) static int exercise(jump_buffer env, int code) {
  volatile unsigned char enclosing[size];
  enclosing[0] = 17;
  volatile int local = 11;
  if (code) {
    switch (setjmp(env)) {
    case 0:
      local = 31;
      descend(env, code, 3);
      return 0;
    case -72:
      break;
    default:
      return 0;
    }
  } else {
    switch (_setjmp(env)) {
    case 0:
      local = 31;
      descend(env, code, 3);
      return 0;
    case 1:
      break;
    default:
      return 0;
    }
  }
  return local == 31 && changed == 53 && enclosing[0] == 17;
}

int main(void) {
  unsigned int *outer = malloc(69000);
  if (!outer)
    return 1;
  outer[12000] = 74;
  if (!exercise(outer, -72) || !exercise(outer, 0) || outer[12000] != 74)
    return 2;
  free(outer);
  return 0;
}
