/* SPDX-License-Identifier: Apache-2.0 */

#include "terminal.h"
#include "events.h"
#include <Protocol/SimpleTextInEx.h>

extern volatile UINT8 __adapx_serial_rx_flag, __adapx_serial_rx;
extern UINT32 adapx_read_process_clock(void);

typedef struct {
  char suffix[5];
  UINT16 scan;
} KEY_SEQUENCE;

static const KEY_SEQUENCE keys[] = {
    {"[A", SCAN_UP},    {"[B", SCAN_DOWN},     {"[C", SCAN_RIGHT},
    {"[D", SCAN_LEFT},  {"OA", SCAN_UP},       {"OB", SCAN_DOWN},
    {"OC", SCAN_RIGHT}, {"OD", SCAN_LEFT},     {"[H", SCAN_HOME},
    {"[F", SCAN_END},   {"OH", SCAN_HOME},     {"OF", SCAN_END},
    {"[1~", SCAN_HOME}, {"[2~", SCAN_INSERT},  {"[3~", SCAN_DELETE},
    {"[4~", SCAN_END},  {"[5~", SCAN_PAGE_UP}, {"[6~", SCAN_PAGE_DOWN},
    {"[7~", SCAN_HOME}, {"[8~", SCAN_END},     {"OP", SCAN_F1},
    {"OQ", SCAN_F2},    {"OR", SCAN_F3},       {"OS", SCAN_F4},
    {"[11~", SCAN_F1},  {"[12~", SCAN_F2},     {"[13~", SCAN_F3},
    {"[14~", SCAN_F4},  {"[15~", SCAN_F5},     {"[17~", SCAN_F6},
    {"[18~", SCAN_F7},  {"[19~", SCAN_F8},     {"[20~", SCAN_F9},
    {"[21~", SCAN_F10}, {"[23~", SCAN_F11},    {"[24~", SCAN_F12}};

/* Preserve raw bytes until a console or serial consumer takes them. */
static UINT8 pending[sizeof(keys[0].suffix)];
static UINTN count, key_bytes;
static EFI_INPUT_KEY decoded;
static UINT32 started;
#define SEQUENCE_TIMEOUT_TICKS 200000U

static BOOLEAN receive(UINT8 *value) {
  if (!__adapx_serial_rx_flag)
    return FALSE;
  *value = __adapx_serial_rx;
  __adapx_serial_rx_flag = 0;
  return TRUE;
}

static void consume(UINTN bytes) {
  count -= bytes;
  __builtin_memmove(pending, pending + bytes, count);
  key_bytes = 0;
  if (count && (pending[0] == 27 || pending[0] >= 0x80))
    started = adapx_read_process_clock();
  uefi_clear_key_event();
}

void terminal_reset(void) {
  __adapx_serial_rx_flag = 0;
  consume(count);
}

BOOLEAN terminal_bytes_ready(void) { return count || __adapx_serial_rx_flag; }

BOOLEAN terminal_read_byte(UINT8 *value) {
  if (count) {
    *value = pending[0];
    consume(1);
    return TRUE;
  }
  return receive(value);
}

static BOOLEAN decode_utf8(void) {
  UINT8 lead = pending[0];
  UINTN width = lead < 0xe0 ? 2U : lead < 0xf0 ? 3U : 4U;
  UINT32 code = lead & (0x7fU >> width);
  UINTN used = 1;
  if (lead >= 0xc2 && lead <= 0xf4) {
    while (used < width) {
      if (used == count) {
        if (adapx_read_process_clock() - started < SEQUENCE_TIMEOUT_TICKS)
          return FALSE;
        break;
      }
      UINT8 byte = pending[used];
      if ((byte & 0xc0) != 0x80 ||
          (used == 1 &&
           ((lead == 0xe0 && byte < 0xa0) || (lead == 0xed && byte >= 0xa0) ||
            (lead == 0xf0 && byte < 0x90) || (lead == 0xf4 && byte >= 0x90))))
        break;
      code = (code << 6) | (byte & 0x3fU);
      ++used;
    }
  }
  decoded = (EFI_INPUT_KEY){SCAN_NULL, used == width && code <= 0xffffU
                                           ? (CHAR16)code
                                           : (CHAR16)0xfffd};
  key_bytes = used;
  return TRUE;
}

static BOOLEAN decode(void) {
  if (pending[0] >= 0x80)
    return decode_utf8();
  if (pending[0] == 27) {
    BOOLEAN prefix = FALSE;
    for (UINTN i = 0; i < sizeof(keys) / sizeof(keys[0]); ++i) {
      UINTN length = count - 1;
      if (__builtin_memcmp(pending + 1, keys[i].suffix, length))
        continue;
      if (!keys[i].suffix[length]) {
        decoded = (EFI_INPUT_KEY){keys[i].scan, 0};
        key_bytes = count;
        return TRUE;
      }
      prefix = TRUE;
    }
    if (prefix && count < sizeof(pending) &&
        adapx_read_process_clock() - started < SEQUENCE_TIMEOUT_TICKS)
      return FALSE;
    decoded = (EFI_INPUT_KEY){SCAN_ESC, 0};
  } else {
    UINT8 byte = pending[0];
    decoded = (EFI_INPUT_KEY){SCAN_NULL, byte == '\n'  ? '\r'
                                         : byte == 127 ? '\b'
                                                       : byte};
  }
  key_bytes = 1;
  return TRUE;
}

BOOLEAN terminal_key_ready(void) {
  if (key_bytes)
    return TRUE;
  if (!count) {
    if (!receive(pending))
      return FALSE;
    ++count;
    if (pending[0] == 27 || pending[0] >= 0x80)
      started = adapx_read_process_clock();
  }
  while (!decode()) {
    if (!receive(pending + count))
      return FALSE;
    ++count;
  }
  return TRUE;
}

EFI_STATUS terminal_read_key(EFI_INPUT_KEY *key) {
  if (!terminal_key_ready())
    return EFI_NOT_READY;
  *key = decoded;
  consume(key_bytes);
  return EFI_SUCCESS;
}
