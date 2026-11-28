/* SPDX-License-Identifier: Apache-2.0 */

extern int main(void);
extern void adapx_rt__module__complete(void);

void adapx_module_start(void) {
  main();
  for (;;)
    adapx_rt__module__complete();
}
