/* SPDX-License-Identifier: Apache-2.0 */

#include "adapx.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
  Table = 136,
  Processor = 3072,
  Program = 4096,
  ProgramLimit = 8192,
  DataSize = 16 * 1024,
  BankSlot = 52,
  BankBytes = 65536,
  DataSlotOffset = (16 + 1) * 4,
  LinkOffset = (18 + 1) * 4,
  MaxSegments = 128,
  DomainStart = 12,
  StorageArrayBytes = 256 * 1024,
  MaxStorageArrays = 10,
};

static uint8_t ram[StorageArrayBytes * MaxStorageArrays];
static uint8_t image[StorageArrayBytes * MaxStorageArrays];

static void store16(uint8_t *p, unsigned value) {
  p[0] = (uint8_t)value;
  p[1] = (uint8_t)(value >> 8);
}

static void store32(uint8_t *p, uint32_t value) {
  store16(p, value);
  store16(p + 2, value >> 16);
}

static unsigned load16(const uint8_t *p) {
  return (unsigned)p[0] | (unsigned)p[1] << 8;
}

static void descriptor(unsigned address, unsigned base, unsigned size,
                       uint8_t kind) {
  ram[address] = 0x9f;
  store16(ram + address + 1, base);
  ram[address + 3] = (uint8_t)(base >> 16);
  store16(ram + address + 4, size - 1);
  ram[address + 8] = kind;
}

static void slot(unsigned fence, unsigned index, uint32_t value) {
  store32(ram + fence - (index + 1) * 4, value);
}

static unsigned aligned(unsigned address) { return (address + 7U) & ~7U; }

static int read_program(const char *path, unsigned ram_size, unsigned *data) {
  FILE *file = fopen(path, "rb");
  if (!file) {
    perror(path);
    return 0;
  }
  size_t size = fread(image, 1, ram_size, file);
  int ok = !ferror(file) && size >= 9;
  if (size == ram_size && fgetc(file) != EOF)
    ok = 0;
  if (fclose(file))
    ok = 0;
  if (!ok)
    return 0;

  static const uint8_t magic[] = {0, 0, 'A', 'P', 'X', '4', '3', '2'};
  unsigned segments = 1;
  unsigned links = 0;
  unsigned lengths[MaxSegments];
  unsigned offset = 0;
  unsigned data_size = DataSize;
  unsigned data_image = 0;
  unsigned bank_bytes = 0;
  unsigned local_bytes = 0;
  unsigned heap_start = 0, heap_field = 0;
  unsigned atomic_object = 0;
  if (memcmp(image, magic, sizeof magic) == 0) {
    if (size < 12)
      return 0;
    unsigned fields = 8;
    unsigned flags = load16(image + fields);
    if (!flags) {
      if (size < 26 || (load16(image + 10) != 1 && load16(image + 10) != 2))
        return 0;
      bank_bytes = load16(image + 14) | (load16(image + 16) << 16);
      local_bytes = load16(image + 18) | (load16(image + 20) << 16);
      if (!bank_bytes || bank_bytes > ram_size || local_bytes > BankBytes)
        return 0;
      fields = 22;
      if (load16(image + 10) == 2) {
        if (size < 32)
          return 0;
        heap_start = load16(image + 22) | (load16(image + 24) << 16);
        heap_field = load16(image + 26);
        fields = 28;
      }
      flags = load16(image + fields);
    }
    if (flags & 0xa000U)
      return 0;
    data_image = flags & 0x4000U;
    atomic_object = flags & 0x1000U;
    segments = flags & 0x0fffU;
    links = load16(image + fields + 2);
    unsigned header = fields + (data_image ? 6U : 4U);
    if (segments == 0 || segments > MaxSegments ||
        (links == 0) != (segments == 1) || links % 4 != 0 ||
        header + segments * 2 > size)
      return 0;
    if (data_image)
      data_size = load16(image + fields + 4) + 1;
    for (unsigned i = 0; i < segments; ++i)
      lengths[i] = load16(image + header + i * 2);
    offset = header + segments * 2;
  } else {
    if (size > ProgramLimit)
      return 0;
    lengths[0] = (unsigned)size;
  }

  if (offset + 8 > size)
    return 0;
  unsigned access_length = load16(image + offset + 2) + 1;
  unsigned stack = load16(image + offset + 4);
  unsigned context_length = load16(image + offset) + 1;
  unsigned entries = segments + 6;
  unsigned carrier_slot = entries;
  unsigned process_slot = entries + 1;
  unsigned lock_slot = entries + 2;
  if (atomic_object)
    entries += 3;
  unsigned bank_slot = entries;
  unsigned banks = (bank_bytes + BankBytes - 1) / BankBytes;
  entries += banks;
  unsigned current = Program;
  unsigned domain_slot = 4;
  unsigned links_slot = 5;
  unsigned data_slot = 3;
  unsigned serial_slot = 6;
  unsigned context_slot = 1;
  unsigned program_slot = 2;

  descriptor(24, 88, 32, 1);
  descriptor(40, 8, 64, 1);
  descriptor(56, Table, 16 * entries, 1);
  descriptor(104, Processor, 64, 0x26);
  ram[110] = 79;
  for (unsigned i = 0; i < segments; ++i) {
    unsigned length = lengths[i];
    if (length < 9 || length > ProgramLimit || length > size - offset ||
        length > ram_size - current)
      return 0;
    unsigned index = i == 0 ? program_slot : 6 + i;
    descriptor(Table + index * 16, current, length, 3);
    memcpy(ram + current, image + offset, length);
    offset += length;
    current = aligned(current + length);
  }
  if (links > size - offset || links > ram_size - current)
    return 0;
  unsigned payload = (unsigned)size - offset - links;
  if (!banks)
    local_bytes = payload;
  if (local_bytes > (data_image ? data_size : 0U) || local_bytes > payload ||
      payload - local_bytes > bank_bytes)
    return 0;
  unsigned target = current;
  memcpy(ram + target, image + offset, links);
  current = aligned(target + links);

  unsigned serial = current;
  *data = serial + 8;
  unsigned domain_length = (DomainStart + segments) * 4;
  unsigned domain = *data + data_size + domain_length;
  unsigned lock = domain + 8;
  unsigned carrier = aligned(lock + 8 + 36);
  unsigned process = carrier + 72;
  unsigned last_object = atomic_object ? process + 96 : lock;
  unsigned bank_base = aligned(last_object);
  if (heap_field) {
    unsigned fixed = aligned(bank_base + access_length) + context_length;
    if (fixed > ram_size || heap_field + 4 > data_size)
      return 0;
    unsigned available = (ram_size - fixed) & ~15U;
    if (bank_bytes > available)
      bank_bytes = available;
    if (bank_bytes < heap_start)
      return 0;
  }
  unsigned context = aligned(bank_base + bank_bytes + access_length);
  if (access_length < DataSlotOffset || access_length > 1024 || stack < 16 ||
      stack > context_length || context >= ram_size ||
      context_length > ram_size - context)
    return 0;
  descriptor(Table + context_slot * 16, context, context_length, 4);
  store16(ram + Table + context_slot * 16 + 6, access_length - 1);
  descriptor(Table + data_slot * 16, *data, data_size, 0);
  descriptor(Table + serial_slot * 16, serial, 4, 0);
  descriptor(Table + domain_slot * 16, domain, 1, 2);
  store16(ram + Table + domain_slot * 16 + 6, domain_length - 1);
  slot(context, 0, 0x003c0011);
  slot(context, 3, 0x003e004f);
  slot(context, 16, 0x003c0031);
  if (access_length >= 72)
    slot(context, 17, 0x003c0061);
  if (atomic_object) {
    if (access_length < 164)
      return 0;
    descriptor(Table + carrier_slot * 16, carrier, 72, 8);
    store16(ram + Table + carrier_slot * 16 + 6, 35);
    descriptor(Table + process_slot * 16, process, 96, 5);
    descriptor(Table + lock_slot * 16, lock, 2, 0);
    slot(Processor, 0, 0x003e000f | (carrier_slot << 4));
    slot(carrier, 7, 0x003e000f | (process_slot << 4));
    slot(context, 40, 0x003c0001 | (lock_slot << 4));
    store16(ram + process + 32, 4);
  }
  if (links != 0) {
    if (access_length < LinkOffset)
      return 0;
    descriptor(Table + links_slot * 16, target, links, 0);
    slot(context, 18, 0x00340051);
    for (unsigned i = 0; i < segments; ++i) {
      unsigned index = i == 0 ? program_slot : 6 + i;
      slot(domain, DomainStart + i, 0x00340003 | (index << 4));
    }
  }
  store16(ram + context + 2, stack);
  if (banks && access_length < (BankSlot + banks) * 4)
    return 0;
  for (unsigned i = 0; i < banks; ++i) {
    if (i * BankBytes >= bank_bytes)
      break;
    unsigned length = bank_bytes - i * BankBytes;
    unsigned index = bank_slot + i;
    descriptor(Table + index * 16, bank_base + i * BankBytes,
               length > BankBytes ? BankBytes : length, 0);
    slot(context, BankSlot + i, 0x003c0001 | (index << 4));
  }
  memcpy(ram + *data, image + offset + links, local_bytes);
  if (heap_field)
    store32(ram + *data + heap_field,
            bank_bytes > heap_start ? 0x100000U + bank_bytes : 0);
  memcpy(ram + bank_base, image + offset + links + local_bytes,
         payload - local_bytes);
  memset(ram + *data, 0xa5, 4);
  return 1;
}

int main(int argc, char **argv) {
  if (argc != 4 && argc != 5) {
    fprintf(stderr, "expected instruction object, result width and value, and "
                    "optional storage-array count\n");
    return EXIT_FAILURE;
  }
  unsigned ram_size = StorageArrayBytes;
  unsigned step_limit = 2000000;
  if (argc == 5) {
    char *end;
    unsigned long arrays = strtoul(argv[4], &end, 10);
    if (*end || arrays == 0 || arrays > MaxStorageArrays)
      return EXIT_FAILURE;
    ram_size *= (unsigned)arrays;
    step_limit *= (unsigned)arrays;
  }
  unsigned data;
  if (!read_program(argv[1], ram_size, &data)) {
    fprintf(stderr, "cannot read an instruction object from %s\n", argv[1]);
    return EXIT_FAILURE;
  }

  int expect_fault = strcmp(argv[2], "fault") == 0;
  unsigned width = (unsigned)strtoul(argv[2], NULL, 10);
  uint32_t expected = (uint32_t)strtoul(argv[3], NULL, 10);
  if (!expect_fault && width != 1 && width != 2 && width != 4)
    return EXIT_FAILURE;

  void *state = adapx_create(64);
  if (!state)
    return EXIT_FAILURE;
  uint32_t status = ADAPX_EXECUTED;
  uint32_t ip = 64, detail = 0;
  for (unsigned step = 0; step < step_limit && status == ADAPX_EXECUTED; ++step)
    status = adapx_machine_step(state, ram, ram_size, 1, 0x00340021, 0x003c0011,
                                &ip, &detail);
  adapx_destroy(state);
  if (expect_fault && status == ADAPX_FAULT && detail == expected)
    return EXIT_SUCCESS;
  if (expect_fault && status == ADAPX_BREAKPOINT) {
    fprintf(stderr, "expected fault detail %" PRIu32 ", reached breakpoint\n",
            expected);
    return EXIT_FAILURE;
  }
  if (status != ADAPX_BREAKPOINT) {
    fprintf(stderr,
            "machine status %" PRIu32 " at bit %" PRIu32 " with detail %" PRIu32
            "\n",
            status, ip, detail);
    return EXIT_FAILURE;
  }

  for (unsigned i = 0; i < width; ++i) {
    unsigned byte = (expected >> (8 * i)) & 0xff;
    if (ram[data + i] != byte) {
      fprintf(stderr, "result byte %u: expected %02x, got %02x\n", i, byte,
              (unsigned)ram[data + i]);
      return EXIT_FAILURE;
    }
  }
  return EXIT_SUCCESS;
}
