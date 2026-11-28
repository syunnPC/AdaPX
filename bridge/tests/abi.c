/* SPDX-License-Identifier: Apache-2.0 */

#include "../adapx.h"
#include <assert.h>
#include <stddef.h>
#include <string.h>

static void store16(uint8_t *p, unsigned v) {
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
}

static void descriptor(uint8_t *p, unsigned base, unsigned bytes,
                       uint8_t type) {
    p[0] = 0x9f;
    store16(p + 1, base);
    p[3] = (uint8_t)(base >> 16);
    store16(p + 4, bytes - 1);
    p[8] = type;
}

static void object_lookup_and_access_descriptor_operations(void) {
    uint8_t ram[384] = {0};
    uint32_t offset, size;
    descriptor(ram + 40, 8, 64, 1);
    descriptor(ram + 24, 88, 32, 1);
    descriptor(ram + 56, 136, 48, 1);
    descriptor(ram + 104, 280, 64, 0x26);
    ram[104 + 6] = 79;
    descriptor(ram + 168, 352, 16, 3);
    assert(adapx_locate_program(ram, sizeof ram, 1, 0x00340021, &offset,
                                &size) == 0);
    assert(offset == 352 && size == 16);
    /* Qualify a context whose sole non-null AD is its own slot zero.
       ZRO_SO; INSPECT_AD stk,stk; NEZ_O; BR_T to a breakpoint. */
    uint8_t area[1024] = {0};
    memcpy(area, ram, sizeof ram);
    descriptor(area + 152, 600, 64, 4);
    area[152 + 6] = 63;
    area[356] = 16; /* initial stack pointer in the instruction header */
    area[602] = 16; /* saved stack pointer in the context */
    area[596] = 0x11;
    area[598] = 0x34;
    const uint8_t instructions[] = {0x10, 0xd1, 0x9d, 0x9c,
                                    0x98, 0x06, 0xec, 0xfc};
    memcpy(area + 360, instructions, sizeof instructions);
    descriptor(area + 168, 352, 8 + sizeof instructions, 3);
    uint32_t pos, why;
    void *state = adapx_create(64);
    const uint32_t addresses[] = {72, 84, 96, 122};
    for (size_t i = 0; i < sizeof addresses / sizeof addresses[0]; i++) {
        assert(adapx_machine_step(state, area, sizeof area, 1, 0x00340021,
                                  0x00340011, &pos, &why) == ADAPX_EXECUTED);
        assert(pos == addresses[i]);
        assert(area[606] == pos && area[607] == 0);
        if (i == 1) {
            assert(area[602] == 20 && area[616] == 0x11 && area[618] == 0x34);
        }
    }
    assert(adapx_machine_step(state, area, sizeof area, 1, 0x00340021,
                              0x00340011, &pos, &why) == ADAPX_BREAKPOINT);
    adapx_destroy(state);

    /* EQL_ACCESS compares indices irrespective of rights. Slot 1 aliases
       slot 0, with delete and write rights added. */
    memcpy(area + 592, area + 596, 4);
    area[594] |= 0x09;
    store16(area + 602, 20);
    store16(area + 616, 4);
    store16(area + 618, 0);
    store16(area + 360, 61 | (11 << 6) | (3 << 10));
    state = adapx_create(64);
    assert(adapx_machine_step(state, area, sizeof area, 1, 0x00340021,
                              0x00340011, &pos, &why) == ADAPX_EXECUTED);
    assert(area[616] == 1 && area[602] == 18);
    adapx_destroy(state);

    /* RESTRICT_RIGHTS removes the write bit only from the selected slot. */
    store16(area + 602, 22);
    store16(area + 616, 4);
    store16(area + 618, 0);
    store16(area + 620, 8);
    store16(area + 360, 41 | (7 << 6) | (3 << 9));
    state = adapx_create(64);
    assert(adapx_machine_step(state, area, sizeof area, 1, 0x00340021,
                              0x00340011, &pos, &why) == ADAPX_EXECUTED);
    assert(area[594] == 0x35 && area[598] == 0x34 && area[602] == 16);
    adapx_destroy(state);
    ram[168 + 8] = 0x43; /* IP-only object */
    assert(adapx_locate_program(ram, sizeof ram, 1, 0x00340021, &offset,
                                &size) != 0);
    ram[168 + 8] = 3;
    assert(adapx_locate_program(ram, 360, 1, 0x00340021, &offset, &size) != 0);
    assert(adapx_locate_program(ram, sizeof ram, 1, 0x00340031, &offset,
                                &size) != 0);
    assert(adapx_locate_program(ram, sizeof ram, 1, 0x00340020, &offset,
                                &size) != 0);
    assert(adapx_locate_program(ram, sizeof ram, 0, 0x00340021, &offset,
                                &size) != 0);
}

static void store32(uint8_t *p, uint32_t value) {
    store16(p, value);
    store16(p + 2, value >> 16);
}

static void context_switch(void) {
    uint8_t ram[4096] = {0};
    const uint32_t caller = 0x003c0013, child = 0x003c0023;
    const uint32_t main_code = 0x00340043, sub_code = 0x00340053;
    descriptor(ram + 24, 80, 32, 1);
    descriptor(ram + 40, 8, 64, 1);
    descriptor(ram + 56, 128, 192, 1);
    descriptor(ram + 96, 1728, 64, 6);
    ram[102] = 79;
    descriptor(ram + 144, 512, 128, 4);
    descriptor(ram + 160, 768, 128, 4);
    descriptor(ram + 176, 1000, 2, 2);
    descriptor(ram + 192, 1120, 32, 3);
    descriptor(ram + 208, 1184, 32, 3);
    descriptor(ram + 224, 1400, 96, 5);
    descriptor(ram + 240, 1560, 24, 8);
    ram[150] = ram[166] = 79;
    ram[182] = 31;
    ram[230] = 51;
    ram[246] = 31;
    store32(ram + 1724, 0x003c0071);
    store32(ram + 1528, 0x003c0061);
    store32(ram + 1384, caller);
    store16(ram + 1404, 127);
    store16(ram + 1406, 79);
    store32(ram + 508, caller);
    store32(ram + 496, 0x003c0031);
    store32(ram + 472, child);
    store32(ram + 764, child);
    store32(ram + 732, caller);
    store32(ram + 988, main_code);
    store32(ram + 984, sub_code);
    store16(ram + 1124, 16);
    store16(ram + 1184, 127);
    store16(ram + 1186, 79);
    store16(ram + 1188, 16);
    store16(ram + 514, 22);
    store16(ram + 516, 8);
    store32(ram + 528, 12 * 65536 + 12);
    store16(ram + 532, 4);
    /* Caller: CALL stk,stk then BREAKPOINT. Child: ONE_SO then RET. */
    store32(ram + 1128, 17 | (7 << 6) | (5 << 9) | (63 << 12));
    store16(ram + 1192, 0x90 | (6 << 9));
    {
        uint8_t startup_ram[sizeof ram];
        memcpy(startup_ram, ram, sizeof ram);
        descriptor(startup_ram + 256, 2000, 10, 16);
        store32(startup_ram + 1720, 0x003c0081);
        store16(startup_ram + 1730, 0x140);
        store16(startup_ram + 2002, 1);
        store16(startup_ram + 2004, 1);
        store16(startup_ram + 2006, 1);
        store16(startup_ram + 2008, 1);
        store16(startup_ram + 518, 64);
        uint8_t override_ram[sizeof ram];
        memcpy(override_ram, startup_ram, sizeof ram);
        store16(startup_ram + 1124, 24);
        store16(startup_ram + 514, 24);
        store16(startup_ram + 1128, 0x017c); /* INC_SO stk */
        store16(override_ram + 1188, 24);
        store16(override_ram + 770, 24);
        store16(override_ram + 1194, 0x017c); /* INC_SO stk at bit 80 */
        void *starting_cpu = adapx_create(0);
        uint32_t entry = 0, context = 0, start_ip = 0, detail;
        assert(starting_cpu);
        assert(adapx_start_processor(starting_cpu, startup_ram,
                                     sizeof startup_ram, 2, &entry, &context,
                                     &start_ip, 0) == ADAPX_FAULT);
        assert(adapx_start_processor(starting_cpu, startup_ram,
                                     sizeof startup_ram, 1, &entry, &context,
                                     &start_ip, 0) == ADAPX_EXECUTED);
        assert(entry == main_code && context == caller && start_ip == 64);
        assert(startup_ram[2004] == 0);
        assert(adapx_machine_step(starting_cpu, startup_ram, sizeof startup_ram,
                                  1, 0, 0, &start_ip, &detail) == ADAPX_FAULT);
        assert(start_ip == 64 && detail == ADAPX_STACK_UNDERFLOW);
        adapx_destroy(starting_cpu);

        starting_cpu = adapx_create(0);
        assert(starting_cpu);
        entry = sub_code;
        context = child;
        start_ip = 65537;
        assert(adapx_start_processor(starting_cpu, override_ram,
                                     sizeof override_ram, 1, &entry, &context,
                                     &start_ip, 7) == ADAPX_INVALID);
        assert(override_ram[2004] == 1);
        start_ip = 80;
        assert(adapx_start_processor(starting_cpu, override_ram,
                                     sizeof override_ram, 1, &entry, &context,
                                     &start_ip, 7) == ADAPX_EXECUTED);
        assert(entry == sub_code && context == child && start_ip == 80);
        assert(override_ram[2004] == 0);
        assert(adapx_machine_step(starting_cpu, override_ram,
                                  sizeof override_ram, 1, 0, 0, &start_ip,
                                  &detail) == ADAPX_FAULT);
        assert(start_ip == 80 && detail == ADAPX_STACK_UNDERFLOW);
        adapx_destroy(starting_cpu);
    }
    void *cpu = adapx_create(64);
    uint32_t ip, reason;
    const uint32_t positions[] = {64, 73, 76, 76};
    const uint32_t statuses[] = {ADAPX_EXECUTED, ADAPX_EXECUTED, ADAPX_EXECUTED,
                                 ADAPX_BREAKPOINT};
    for (size_t i = 0; i < 4; ++i) {
        assert(adapx_machine_step(cpu, ram, sizeof ram, 1, main_code, caller,
                                  &ip, &reason) == statuses[i]);
        assert(ip == positions[i]);
    }
    assert(ram[514] == 16 && ram[518] == 76);
    assert(ram[770] == 18 && ram[784] == 1);
    assert(ram[1384] == (uint8_t)caller && ram[1402] == 0);
    adapx_destroy(cpu);
}

static void interface_port_round_trip(void) {
    uint8_t ram[1024] = {0};
    const uint32_t port = 0x003c0017, item = 0x003c0021;
    uint32_t message = 0, signal = 0;
    descriptor(ram + 40, 8, 64, 1);
    descriptor(ram + 56, 128, 96, 1);
    descriptor(ram + 144, 512, 22, 7);
    ram[150] = 11;
    descriptor(ram + 160, 640, 8, 0);
    descriptor(ram + 176, 768, 12, 8);
    ram[182] = 35;
    descriptor(ram + 192, 912, 10, 16);
    descriptor(ram + 208, 832, 12, 8);
    ram[214] = 35;
    store32(ram + 732, 0x003c0041);
    store16(ram + 918, 1);
    store16(ram + 920, 2);
    store16(ram + 258, 0x220);
    store16(ram + 516, 16);

    assert(adapx_ip_port(ram, sizeof ram, 256, 0x15, port, 0, 0, 0, 0, &message,
                         &signal) == 0);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x13, port, item, 0, 0, 0,
                         &message, &signal) == 1);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x13, port, item, 0, 0, 0,
                         &message, &signal) == 0);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x15, port, 0, 0, 0, 0, &message,
                         &signal) == 1);
    assert(message == (item | 0x10000) && signal == 65536);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x15, port, 0, 0, 0, 0, &message,
                         &signal) == 0);

    assert(adapx_ip_port(ram, sizeof ram, 256, 0x14, port, 0, 0x003c0031, 0, 0,
                         &message, &signal) == 0);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x13, port, item, 0, 0, 0,
                         &message, &signal) == 1);
    assert(signal == 2 && ram[916] == 1 && (ram[770] & 4) != 0);

    store16(ram + 514, 3);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x13, port, item, 0, 0, 0,
                         &message, &signal) == 1);
    store16(ram + 530, 5);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x15, port, 0, 0, 4, 0, &message,
                         &signal) == 0);
    message = 0;
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x15, port, 0, 0, 5, 0, &message,
                         &signal) == 1);
    assert(message == (item | 0x10000));

    store16(ram + 514, 0);
    store16(ram + 770, 2);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x17, port, 0, 0x003c0033, 5, 0,
                         &message, &signal) == 0);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x13, port, item, 0, 5, 0,
                         &message, &signal) == 1);
    assert(signal == 65536 && (ram[770] & 4) != 0 && ram[768] == 0);

    store16(ram + 770, 0);
    store16(ram + 916, 0);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x14, port, 0, 0x003c0031, 5, 0,
                         &message, &signal) == 0);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x14, port, 0, 0x003c0051, 5, 0,
                         &message, &signal) == 0);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x100, 0, 0, 0x003c0051, 5, 0,
                         &message, &signal) == 1);
    assert(ram[824] == 0);
    assert(adapx_ip_port(ram, sizeof ram, 256, 0x13, port, item, 0, 5, 0,
                         &message, &signal) == 1);
    assert(signal == 2 && (ram[770] & 4) != 0 && (ram[834] & 4) == 0);

    void *cpu = adapx_create(0);
    uint32_t outgoing = 0;
    assert(cpu);
    assert(adapx_exchange_ipc(cpu, 2, 1, &outgoing) == 1);
    assert(outgoing == 65536);
    outgoing = 0;
    assert(adapx_exchange_ipc(cpu, 2, 3, &outgoing) == 0);
    assert(outgoing == 65536);
    assert(adapx_exchange_ipc(cpu, 1, 3, &outgoing) == 1);
    assert(outgoing == 1);
    adapx_destroy(cpu);
}

int main(void) {
    object_lookup_and_access_descriptor_operations();
    context_switch();
    interface_port_round_trip();
    uint32_t ip = 123, detail = 123;
    uint8_t byte = 0;
    assert(!adapx_create(65537));
    void *cpu = adapx_create(5);
    assert(cpu);
    assert(adapx_step(NULL, &byte, 1, &ip, &detail) == ADAPX_INVALID);
    assert(adapx_step(cpu, NULL, 1, &ip, &detail) == ADAPX_INVALID);
    const uint8_t oversized[8193] = {0};
    assert(adapx_step(cpu, oversized, sizeof oversized, &ip, &detail) ==
           ADAPX_INVALID);
    assert(adapx_step(cpu, &byte, 1, NULL, &detail) == ADAPX_INVALID);
    assert(adapx_step(cpu, NULL, 0, &ip, &detail) == ADAPX_TRUNCATED);
    assert(ip == 5);
    /* Relative BR +0 begins at bit 5. The full encoding ends at bit 22. */
    const uint8_t loop[] = {0xc0, 0x04, 0};
    assert(adapx_step(cpu, loop, 2, &ip, &detail) == ADAPX_TRUNCATED);
    assert(ip == 5);
    assert(adapx_step(cpu, loop, sizeof loop, &ip, &detail) == ADAPX_EXECUTED);
    assert(ip == 5);

    adapx_destroy(cpu);
    adapx_destroy(NULL);
    return 0;
}
