//  SPDX-License-Identifier: Apache-2.0

#include <stdint.h>

extern int main(void);
extern uint32_t adapx_process_role(void);
extern void system__tasking__restricted__stages__run_worker(int)
    __attribute__((noreturn));
extern void system__tasking__restricted__stages__finalize_global_tasks(void);

extern uintptr_t __adapx_ada_name(const void *id);
extern uint32_t __adapx_ada_name_length(const void *id);
extern volatile uint8_t __adapx_serial_tx_flag, __adapx_serial_tx;

static void report_byte(uint8_t byte) {
  while (__adapx_serial_tx_flag)
    ;
  __adapx_serial_tx = byte;
  __adapx_serial_tx_flag = 1;
}

void adapx_task_report_failure(uint32_t worker, const void *id) {
  for (const char *text = "task "; *text; ++text)
    report_byte((uint8_t)*text);
  report_byte((uint8_t)('0' + worker));
  report_byte(':');
  report_byte(' ');
  const char *name = (const char *)__adapx_ada_name(id);
  for (uint32_t i = 0; i < __adapx_ada_name_length(id); ++i)
    report_byte((uint8_t)name[i]);
  report_byte('\n');
}

void __gnat_last_chance_handler(uintptr_t source, int line) {
  (void)source;
  (void)line;
  __builtin_trap();
}

void adapx_task_invoke(void (*body)(void *, int), uintptr_t argument) {
  /* GNAT's task body accepts the object and its accessibility level. */
  body((void *)argument, 0);
}

int adapx_task_start(void) {
  uint32_t role = adapx_process_role();
  if (role != 0)
    system__tasking__restricted__stages__run_worker((int)role);

  int status = main();
  system__tasking__restricted__stages__finalize_global_tasks();
  return status;
}

extern void adapx_delay_process(uint16_t ticks);

void adapx_protected_lock(uintptr_t address) {
  volatile int *held = (volatile int *)address;
  for (;;) {
    int expected = 0;
    if (__atomic_compare_exchange_n(held, &expected, 1, 0, __ATOMIC_ACQUIRE,
                                    __ATOMIC_RELAXED))
      return;
    adapx_delay_process(128);
  }
}

void adapx_protected_unlock(uintptr_t address) {
  volatile int *held = (volatile int *)address;
  __atomic_store_n(held, 0, __ATOMIC_RELEASE);
}
