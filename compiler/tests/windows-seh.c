/* SPDX-License-Identifier: Apache-2.0 */

void __stdcall RaiseException(unsigned long code, unsigned long flags,
                              unsigned long count,
                              const __UINTPTR_TYPE__ *arguments);
unsigned long _exception_code(void);

static volatile int abnormal_exit;
static volatile unsigned long caught_code;

static __declspec(noinline) void protected_call(unsigned long code) {
  abnormal_exit = -1;
  caught_code = 0;
  __try {
    __try {
      if (code)
        RaiseException(code, 0, 0, 0);
    } __finally {
      abnormal_exit = _abnormal_termination() != 0;
    }
  } __except (_exception_code() == 0xe1230001UL) {
    caught_code = _exception_code();
  }
}

int main(void) {
  protected_call(0xe1230001UL);
  if (abnormal_exit != 1 || caught_code != 0xe1230001UL)
    return 1;
  protected_call(0);
  if (abnormal_exit != 0 || caught_code != 0)
    return 2;
  __try {
    protected_call(0xe1230002UL);
  } __except (1) {
    return abnormal_exit != 1 || caught_code != 0 ||
           _exception_code() != 0xe1230002UL;
  }
  return 3;
}
