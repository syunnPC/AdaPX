/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_H
#define ADAPX_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum adapx_status {
    ADAPX_EXECUTED,
    ADAPX_TRUNCATED,
    ADAPX_UNSUPPORTED,
    ADAPX_INVALID,
    ADAPX_FAULT,
    ADAPX_BREAKPOINT,
    ADAPX_INTERNAL,
    ADAPX_PROCESSOR_IDLE
};

enum adapx_fault {
    ADAPX_BRANCH_RANGE = 1,
    ADAPX_STACK_UNDERFLOW,
    ADAPX_STACK_OVERFLOW,
    ADAPX_ORDINAL_OVERFLOW,
    ADAPX_IP_OVERFLOW,
    ADAPX_INTEGER_OVERFLOW,
    ADAPX_DIVISION_BY_ZERO,
    ADAPX_CHARACTER_OVERFLOW,
    ADAPX_FLOAT_DOMAIN,
    ADAPX_OBJECT_FAULT,
    ADAPX_INTEGER_UNDERFLOW,
    ADAPX_FLOAT_OVERFLOW,
    ADAPX_FLOAT_UNDERFLOW,
    ADAPX_FLOAT_INEXACT
};

/* Decode sequentially, writing an ASCII mnemonic and a trailing NUL. */
uint32_t adapx_inspect(const uint8_t *data, uint32_t length, uint32_t ip,
                       uint32_t *next_ip, char *name, uint32_t capacity);

/* Step against central RAM, resolving instruction and context objects. */
uint32_t adapx_machine_step(void *state, uint8_t *ram, uint32_t length,
                            uint32_t processor_id, uint32_t entry_ad,
                            uint32_t context_ad, uint32_t *ip,
                            uint32_t *detail);

/* Deliver a posted local START IPC and return the active entry, context, and IP.
   Override masks 1, 2, and 4 select entry_ad, context_ad, and ip. */
uint32_t adapx_start_processor(void *state, uint8_t *ram, uint32_t length,
                               uint32_t processor_id, uint32_t *entry_ad,
                               uint32_t *context_ad, uint32_t *ip,
                               uint32_t overrides);

/* Route an IPC between the GDP and an external processor. A value of 0x10000
   means no signal. Return 1 when incoming was accepted. */
uint32_t adapx_exchange_ipc(void *state, uint32_t external_id,
                            uint32_t incoming, uint32_t *outgoing);

/* Execute an Interface Processor port command against central RAM.
   Internal command 0x100 cancels a carrier queued on a port.
   Return 1 on completion, 0 when unavailable or queued, or 0x10000 plus a fault code.
   signal is 0x10000 when no processor needs an IPC. */
uint32_t adapx_ip_port(uint8_t *ram, uint32_t length, uint32_t processor_base,
                       uint32_t opcode, uint32_t port_ad, uint32_t message_ad,
                       uint32_t carrier_ad, uint32_t clock,
                       uint32_t destination_ad, uint32_t *message,
                       uint32_t *signal);
uint32_t adapx_port_clock(void *state);
void adapx_set_external_rmw(void *state, uint32_t busy);

/* Inspect the initial OTD at physical 8 and qualify a diagnostic entry.
   On success base/size name a byte range within ram, for adapx_step. */
uint32_t adapx_locate_program(const uint8_t *ram, uint32_t length,
                              uint32_t processor_id, uint32_t entry_ad,
                              uint32_t *base, uint32_t *size);

/* initial_ip is a bit offset. NULL indicates invalid IP or allocation failure. */
void *adapx_create(uint32_t initial_ip);

/* Call once per live handle. Passing NULL is allowed. */
void adapx_destroy(void *state);
uint32_t adapx_active_program(void *state);

/* Serialize calls for each handle. data spans length bytes (0..8192).
   ip and detail must be separate writable words. For a valid call ip receives
   the current bit offset, and detail is an adapx_fault when status is FAULT. */
uint32_t adapx_step(void *state, const uint8_t *data, uint32_t length,
                    uint32_t *ip, uint32_t *detail);

#ifdef __cplusplus
}
#endif
#endif
