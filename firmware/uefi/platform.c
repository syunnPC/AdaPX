/* SPDX-License-Identifier: Apache-2.0 */

#include "events.h"
#include "protocols.h"
#include "terminal.h"

extern volatile UINT8 __adapx_serial_tx_flag, __adapx_serial_tx;
extern UINT32 adapx_read_process_clock(void);
extern EFI_STATUS EFIAPI UefiMain(EFI_HANDLE, EFI_SYSTEM_TABLE *);

static BOOLEAN exited;
static UINT8 image_handle, input_handle, output_handle;
static EFI_SIMPLE_TEXT_INPUT_PROTOCOL input;
static EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL output;
static EFI_SERIAL_IO_PROTOCOL serial;
static EFI_SIMPLE_TEXT_OUTPUT_MODE mode = {1, 0, 7, 0, 0, TRUE};
static CHAR16 vendor[] = L"AdaPX";

EFI_GUID gEfiSimpleTextInProtocolGuid = EFI_SIMPLE_TEXT_INPUT_PROTOCOL_GUID;
EFI_GUID gEfiSimpleTextOutProtocolGuid = EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL_GUID;
EFI_GUID gEfiSerialIoProtocolGuid = EFI_SERIAL_IO_PROTOCOL_GUID;

static void put(UINT8 value) {
  while (__adapx_serial_tx_flag)
    ;
  __adapx_serial_tx = value;
  __adapx_serial_tx_flag = 1;
}

static void ascii(const char *text) {
  while (*text)
    put((UINT8)*text++);
}

static void decimal(UINTN value) {
  if (value >= 10)
    put((UINT8)('0' + value / 10));
  put((UINT8)('0' + value % 10));
}

static EFI_STATUS EFIAPI input_reset(EFI_SIMPLE_TEXT_INPUT_PROTOCOL *self,
                                     BOOLEAN extended) {
  if (exited)
    return EFI_UNSUPPORTED;
  (void)extended;
  if (self != &input)
    return EFI_INVALID_PARAMETER;
  terminal_reset();
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI read_key(EFI_SIMPLE_TEXT_INPUT_PROTOCOL *self,
                                  EFI_INPUT_KEY *key) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &input || !key)
    return EFI_INVALID_PARAMETER;
  return terminal_read_key(key);
}

static BOOLEAN valid_character(CHAR16 value) {
  return value == '\r' || value == '\n' || value == '\b' ||
         (value >= 32 && value <= 126) || (value >= 0x00a0 && value < 0xd800) ||
         (value >= 0xe000 && value < 0xfffe);
}

static void put_character(CHAR16 value) {
  if (value < 0x80) {
    put((UINT8)value);
    return;
  }
  if (value < 0x800) {
    put((UINT8)(0xc0U | (value >> 6)));
  } else {
    put((UINT8)(0xe0U | (value >> 12)));
    put((UINT8)(0x80U | ((value >> 6) & 0x3fU)));
  }
  put((UINT8)(0x80U | (value & 0x3fU)));
}

static EFI_STATUS EFIAPI test_string(EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *self,
                                     CHAR16 *text) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &output || !text)
    return EFI_INVALID_PARAMETER;
  for (; *text; ++text)
    if (!valid_character(*text))
      return EFI_UNSUPPORTED;
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI output_string(EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *self,
                                       CHAR16 *text) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &output || !text)
    return EFI_INVALID_PARAMETER;
  EFI_STATUS status = EFI_SUCCESS;
  for (; *text; ++text) {
    CHAR16 value = *text;
    if (!valid_character(value)) {
      status = EFI_WARN_UNKNOWN_GLYPH;
      value = '?';
    }
    put_character(value);
    if (value == '\r') {
      mode.CursorColumn = 0;
    } else if (value == '\n') {
      if (mode.CursorRow < 24)
        ++mode.CursorRow;
    } else if (value == '\b') {
      if (mode.CursorColumn > 0)
        --mode.CursorColumn;
    } else if (++mode.CursorColumn == 80) {
      mode.CursorColumn = 0;
      if (mode.CursorRow < 24)
        ++mode.CursorRow;
    }
  }
  return status;
}

static EFI_STATUS EFIAPI query_mode(EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *self,
                                    UINTN selected, UINTN *columns,
                                    UINTN *rows) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &output || !columns || !rows)
    return EFI_INVALID_PARAMETER;
  if (selected != 0)
    return EFI_UNSUPPORTED;
  *columns = 80;
  *rows = 25;
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI clear_screen(EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *self) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &output)
    return EFI_INVALID_PARAMETER;
  ascii("\033[2J\033[H");
  mode.CursorColumn = mode.CursorRow = 0;
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI set_mode(EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *self,
                                  UINTN selected) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &output)
    return EFI_INVALID_PARAMETER;
  return selected == 0 ? clear_screen(self) : EFI_UNSUPPORTED;
}

static EFI_STATUS EFIAPI set_cursor(EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *self,
                                    UINTN column, UINTN row) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &output)
    return EFI_INVALID_PARAMETER;
  if (column >= 80 || row >= 25)
    return EFI_UNSUPPORTED;
  ascii("\033[");
  decimal(row + 1);
  put(';');
  decimal(column + 1);
  put('H');
  mode.CursorColumn = (INT32)column;
  mode.CursorRow = (INT32)row;
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI enable_cursor(EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *self,
                                       BOOLEAN visible) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &output)
    return EFI_INVALID_PARAMETER;
  ascii(visible ? "\033[?25h" : "\033[?25l");
  mode.CursorVisible = visible;
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI set_attribute(EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *self,
                                       UINTN attribute) {
  if (exited)
    return EFI_UNSUPPORTED;
  static const UINT8 ansi[] = {0, 4, 2, 6, 1, 5, 3, 7};
  if (self != &output)
    return EFI_INVALID_PARAMETER;
  if (attribute > 0x7f)
    return EFI_UNSUPPORTED;
  ascii("\033[0;");
  decimal(((attribute & 8) ? 90 : 30) + ansi[attribute & 7]);
  put(';');
  decimal(40 + ansi[(attribute >> 4) & 7]);
  put('m');
  mode.Attribute = (INT32)attribute;
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI output_reset(EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *self,
                                      BOOLEAN extended) {
  if (exited)
    return EFI_UNSUPPORTED;
  (void)extended;
  if (self != &output)
    return EFI_INVALID_PARAMETER;
  set_attribute(self, EFI_LIGHTGRAY);
  enable_cursor(self, TRUE);
  return clear_screen(self);
}

/* The map covers only this data arena. EFI addresses are GDP data offsets
 * in this capability and cannot name system RAM or executable storage. */
#define ARENA_PAGES 4
static UINT8 arena[(ARENA_PAGES + 1) * EFI_PAGE_SIZE];
static UINT32 page_types[ARENA_PAGES];
static UINTN pool_pages[ARENA_PAGES];
static UINTN map_key = 1;

static UINTN arena_base(void) {
  return ((UINTN)arena + EFI_PAGE_MASK) & ~(UINTN)EFI_PAGE_MASK;
}

static BOOLEAN supported_type(EFI_MEMORY_TYPE type) {
  return type == EfiLoaderData || type == EfiBootServicesData;
}

static EFI_STATUS EFIAPI allocate_pages(EFI_ALLOCATE_TYPE policy,
                                        EFI_MEMORY_TYPE type, UINTN pages,
                                        EFI_PHYSICAL_ADDRESS *address) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (!address || !pages || !supported_type(type) ||
      (UINT32)policy >= MaxAllocateType)
    return EFI_INVALID_PARAMETER;
  if (pages > ARENA_PAGES)
    return EFI_OUT_OF_RESOURCES;
  UINTN base = arena_base();
  for (UINTN end = ARENA_PAGES; end >= pages; --end) {
    UINTN first = end - pages;
    UINTN start = base + first * EFI_PAGE_SIZE;
    if ((policy == AllocateAddress && *address != start) ||
        (policy == AllocateMaxAddress &&
         *address < base + end * EFI_PAGE_SIZE - 1))
      continue;
    UINTN i = first;
    while (i < end && !page_types[i])
      ++i;
    if (i != end)
      continue;
    for (i = first; i < end; ++i)
      page_types[i] = type;
    ++map_key;
    *address = start;
    return EFI_SUCCESS;
  }
  return policy == AllocateAddress ? EFI_NOT_FOUND : EFI_OUT_OF_RESOURCES;
}

static EFI_STATUS EFIAPI free_pages(EFI_PHYSICAL_ADDRESS address, UINTN pages) {
  if (exited)
    return EFI_UNSUPPORTED;
  UINTN base = arena_base();
  if (!pages || (address & EFI_PAGE_MASK))
    return EFI_INVALID_PARAMETER;
  if (address < base || address >= base + ARENA_PAGES * EFI_PAGE_SIZE)
    return EFI_NOT_FOUND;
  UINTN first = ((UINTN)address - base) / EFI_PAGE_SIZE;
  if (pages > ARENA_PAGES - first)
    return EFI_NOT_FOUND;
  for (UINTN i = first; i < first + pages; ++i)
    if (!page_types[i] || pool_pages[i])
      return EFI_NOT_FOUND;
  for (UINTN i = first; i < first + pages; ++i)
    page_types[i] = 0;
  ++map_key;
  return EFI_SUCCESS;
}

typedef struct {
  UINT32 span;
  BOOLEAN used;
  UINT8 reserved[3];
} POOL_BLOCK;

static POOL_BLOCK *pool_at(UINTN page, UINTN offset) {
  return (POOL_BLOCK *)(arena_base() + page * EFI_PAGE_SIZE + offset);
}

static VOID *take_pool_block(UINTN page, UINTN needed) {
  UINTN length = pool_pages[page] * EFI_PAGE_SIZE;
  for (UINTN at = 0; at < length;) {
    POOL_BLOCK *block = pool_at(page, at);
    if (!block->used && block->span >= needed) {
      if (block->span - needed >= sizeof(*block) + 8) {
        POOL_BLOCK *tail = pool_at(page, at + needed);
        tail->span = (UINT32)(block->span - needed);
        tail->used = FALSE;
        block->span = (UINT32)needed;
      }
      block->used = TRUE;
      return block + 1;
    }
    at += block->span;
  }
  return NULL;
}

EFI_STATUS EFIAPI uefi_allocate_pool(EFI_MEMORY_TYPE type, UINTN size,
                                     VOID **buffer) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (!buffer || !supported_type(type))
    return EFI_INVALID_PARAMETER;
  if (size > ARENA_PAGES * EFI_PAGE_SIZE - sizeof(POOL_BLOCK))
    return EFI_OUT_OF_RESOURCES;
  UINTN needed = sizeof(POOL_BLOCK) + (((size ? size : 1) + 7) & ~(UINTN)7);
  for (UINTN i = 0; i < ARENA_PAGES; ++i) {
    if (page_types[i] == (UINT32)type && pool_pages[i] &&
        pool_pages[i] != MAX_UINTN) {
      *buffer = take_pool_block(i, needed);
      if (*buffer)
        return EFI_SUCCESS;
    }
  }
  UINTN pages = EFI_SIZE_TO_PAGES(needed);
  EFI_PHYSICAL_ADDRESS address;
  EFI_STATUS status = allocate_pages(AllocateAnyPages, type, pages, &address);
  if (EFI_ERROR(status))
    return status;
  UINTN first = ((UINTN)address - arena_base()) / EFI_PAGE_SIZE;
  pool_pages[first] = pages;
  for (UINTN i = 1; i < pages; ++i)
    pool_pages[first + i] = MAX_UINTN;
  POOL_BLOCK *block = pool_at(first, 0);
  block->span = (UINT32)(pages * EFI_PAGE_SIZE);
  block->used = FALSE;
  *buffer = take_pool_block(first, needed);
  return EFI_SUCCESS;
}

EFI_STATUS EFIAPI uefi_free_pool(VOID *buffer) {
  if (exited)
    return EFI_UNSUPPORTED;
  UINTN base = arena_base(), address = (UINTN)buffer;
  if (address < base || address >= base + ARENA_PAGES * EFI_PAGE_SIZE)
    return EFI_INVALID_PARAMETER;
  UINTN first = (address - base) / EFI_PAGE_SIZE;
  while (pool_pages[first] == MAX_UINTN)
    --first;
  UINTN pages = pool_pages[first], length = pages * EFI_PAGE_SIZE;
  POOL_BLOCK *previous = NULL;
  for (UINTN at = 0; at < length;) {
    POOL_BLOCK *block = pool_at(first, at);
    UINTN next = at + block->span;
    if (block->used && block + 1 == buffer) {
      block->used = FALSE;
      if (next < length && !pool_at(first, next)->used)
        block->span += pool_at(first, next)->span;
      if (previous && !previous->used) {
        previous->span += block->span;
        block = previous;
      }
      if (block->span == length) {
        for (UINTN i = 0; i < pages; ++i)
          pool_pages[first + i] = 0;
        return free_pages(base + first * EFI_PAGE_SIZE, pages);
      }
      return EFI_SUCCESS;
    }
    previous = block;
    at = next;
  }
  return EFI_INVALID_PARAMETER;
}

static EFI_STATUS EFIAPI memory_map(UINTN *size, EFI_MEMORY_DESCRIPTOR *map,
                                    UINTN *key, UINTN *stride,
                                    UINT32 *version) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (!size || !key || !stride || !version)
    return EFI_INVALID_PARAMETER;
  UINTN count = 1;
  for (UINTN i = 1; i < ARENA_PAGES; ++i)
    if (page_types[i] != page_types[i - 1])
      ++count;
  UINTN capacity = *size;
  *stride = sizeof(*map);
  *version = EFI_MEMORY_DESCRIPTOR_VERSION;
  *size = count * sizeof(*map);
  if (capacity < *size)
    return EFI_BUFFER_TOO_SMALL;
  if (!map)
    return EFI_INVALID_PARAMETER;
  *key = map_key;
  for (UINTN start = 0; start < ARENA_PAGES; ++map) {
    UINTN end = start + 1;
    while (end < ARENA_PAGES && page_types[end] == page_types[start])
      ++end;
    *map = (EFI_MEMORY_DESCRIPTOR){0};
    map->Type = page_types[start] ? page_types[start] : EfiConventionalMemory;
    map->PhysicalStart = arena_base() + start * EFI_PAGE_SIZE;
    map->NumberOfPages = end - start;
    map->Attribute = EFI_MEMORY_XP;
    start = end;
  }
  return EFI_SUCCESS;
}

static void detach_boot_services(void);

static EFI_STATUS EFIAPI exit_boot_services(EFI_HANDLE handle, UINTN key) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (handle != &image_handle || key != map_key)
    return EFI_INVALID_PARAMETER;
  uefi_events_exit();
  detach_boot_services();
  exited = TRUE;
  return EFI_SUCCESS;
}

/* The GDP process clock counts 10 microseconds per tick. */
static UINT32 delay_ticks(UINT32 microseconds) {
  return microseconds / 10 + (microseconds % 10 != 0);
}

static EFI_STATUS EFIAPI stall(UINTN microseconds) {
  if (exited)
    return EFI_UNSUPPORTED;
  UINT32 ticks = delay_ticks(microseconds);
  if (ticks) {
    UINT32 start = adapx_read_process_clock();
    while (adapx_read_process_clock() - start < ticks)
      uefi_poll_events();
  }
  return EFI_SUCCESS;
}

#define DEFAULT_SERIAL_TIMEOUT 1000000U
#define NOMINAL_SERIAL_BAUD 9600U

/* AP programs the USART for 8N1 and divides the nominal 1.2288 MHz clock
 * by 8 in the PIT and 16 in the USART. GDP cannot read the PIT jumpers. */
static EFI_SERIAL_IO_MODE serial_mode = {.ControlMask =
                                             EFI_SERIAL_INPUT_BUFFER_EMPTY,
                                         .Timeout = DEFAULT_SERIAL_TIMEOUT,
                                         .ReceiveFifoDepth = 1,
                                         .DataBits = 8,
                                         .Parity = NoParity,
                                         .StopBits = OneStopBit};

static EFI_STATUS EFIAPI serial_reset(EFI_SERIAL_IO_PROTOCOL *self) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &serial)
    return EFI_INVALID_PARAMETER;
  serial_mode.Timeout = DEFAULT_SERIAL_TIMEOUT;
  terminal_reset();
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI serial_set_attributes(
    EFI_SERIAL_IO_PROTOCOL *self, UINT64 baud, UINT32 depth, UINT32 timeout,
    EFI_PARITY_TYPE parity, UINT8 bits, EFI_STOP_BITS_TYPE stop) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &serial || (baud && baud != NOMINAL_SERIAL_BAUD) || depth > 1 ||
      (parity != DefaultParity && parity != NoParity) || (bits && bits != 8) ||
      (stop != DefaultStopBits && stop != OneStopBit))
    return EFI_INVALID_PARAMETER;
  serial_mode.Timeout = timeout ? timeout : DEFAULT_SERIAL_TIMEOUT;
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI serial_set_control(EFI_SERIAL_IO_PROTOCOL *self,
                                            UINT32 control) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &serial)
    return EFI_INVALID_PARAMETER;
  return control ? EFI_UNSUPPORTED : EFI_SUCCESS;
}

static EFI_STATUS EFIAPI serial_get_control(EFI_SERIAL_IO_PROTOCOL *self,
                                            UINT32 *control) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &serial || !control)
    return EFI_INVALID_PARAMETER;
  *control = terminal_bytes_ready() ? 0 : EFI_SERIAL_INPUT_BUFFER_EMPTY;
  return EFI_SUCCESS;
}

static EFI_STATUS serial_transfer(EFI_SERIAL_IO_PROTOCOL *self, UINTN *size,
                                  VOID *buffer, BOOLEAN writing) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (self != &serial || !size || (*size && !buffer))
    return EFI_INVALID_PARAMETER;
  UINTN requested = *size;
  UINT8 *data = buffer;
  UINT32 ticks = delay_ticks(serial_mode.Timeout);
  *size = 0;
  while (*size < requested) {
    UINT32 start = adapx_read_process_clock();
    while (writing ? __adapx_serial_tx_flag != 0
                   : !terminal_read_byte(&data[*size])) {
      if (adapx_read_process_clock() - start >= ticks)
        return EFI_TIMEOUT;
      uefi_poll_events();
    }
    if (writing) {
      __adapx_serial_tx = data[*size];
      __adapx_serial_tx_flag = 1;
    }
    ++*size;
  }
  return EFI_SUCCESS;
}

static EFI_STATUS EFIAPI serial_read(EFI_SERIAL_IO_PROTOCOL *self, UINTN *size,
                                     VOID *buffer) {
  return serial_transfer(self, size, buffer, FALSE);
}

static EFI_STATUS EFIAPI serial_write(EFI_SERIAL_IO_PROTOCOL *self, UINTN *size,
                                      VOID *buffer) {
  return serial_transfer(self, size, buffer, TRUE);
}

static EFI_SERIAL_IO_PROTOCOL serial = {.Revision =
                                            EFI_SERIAL_IO_PROTOCOL_REVISION,
                                        .Reset = serial_reset,
                                        .SetAttributes = serial_set_attributes,
                                        .SetControl = serial_set_control,
                                        .GetControl = serial_get_control,
                                        .Write = serial_write,
                                        .Read = serial_read,
                                        .Mode = &serial_mode};

static EFI_STATUS EFIAPI crc32(VOID *data, UINTN size, UINT32 *result) {
  if (exited)
    return EFI_UNSUPPORTED;
  if (!data || !size || !result)
    return EFI_INVALID_PARAMETER;
  const UINT8 *bytes = data;
  UINT32 crc = 0xffffffff;
  for (UINTN i = 0; i < size; ++i) {
    crc ^= bytes[i];
    for (UINTN bit = 0; bit < 8; ++bit)
      crc = (crc >> 1) ^ ((crc & 1) ? 0xedb88320U : 0);
  }
  *result = ~crc;
  return EFI_SUCCESS;
}

static void EFIAPI copy_mem(VOID *destination, VOID *source, UINTN size) {
  if (exited)
    return;
  UINT8 *out = destination;
  UINT8 *in = source;
  if ((UINTN)out <= (UINTN)in) {
    for (UINTN i = 0; i < size; ++i)
      out[i] = in[i];
  } else {
    while (size) {
      --size;
      out[size] = in[size];
    }
  }
}

static void EFIAPI set_mem(VOID *destination, UINTN size, UINT8 value) {
  if (exited)
    return;
  UINT8 *out = destination;
  for (UINTN i = 0; i < size; ++i)
    out[i] = value;
}

static EFI_SIMPLE_TEXT_INPUT_PROTOCOL input = {.Reset = input_reset,
                                               .ReadKeyStroke = read_key};

static EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL output = {.Reset = output_reset,
                                                 .OutputString = output_string,
                                                 .TestString = test_string,
                                                 .QueryMode = query_mode,
                                                 .SetMode = set_mode,
                                                 .SetAttribute = set_attribute,
                                                 .ClearScreen = clear_screen,
                                                 .SetCursorPosition =
                                                     set_cursor,
                                                 .EnableCursor = enable_cursor,
                                                 .Mode = &mode};

/* Applications receive the implemented boot-time interfaces in the EFI layout.
 */
static EFI_BOOT_SERVICES boot = {.Hdr = {EFI_BOOT_SERVICES_SIGNATURE,
                                         EFI_2_00_SYSTEM_TABLE_REVISION,
                                         sizeof(EFI_BOOT_SERVICES), 0, 0},
                                 .AllocatePages = allocate_pages,
                                 .FreePages = free_pages,
                                 .GetMemoryMap = memory_map,
                                 .ExitBootServices = exit_boot_services,
                                 .AllocatePool = uefi_allocate_pool,
                                 .FreePool = uefi_free_pool,
                                 .RaiseTPL = uefi_raise_tpl,
                                 .RestoreTPL = uefi_restore_tpl,
                                 .CreateEvent = uefi_create_event,
                                 .SetTimer = uefi_set_timer,
                                 .WaitForEvent = uefi_wait_for_event,
                                 .SignalEvent = uefi_signal_event,
                                 .CloseEvent = uefi_close_event,
                                 .Stall = stall,
                                 .CheckEvent = uefi_check_event,
                                 .CalculateCrc32 = crc32,
                                 .CopyMem = copy_mem,
                                 .SetMem = set_mem};

static EFI_SYSTEM_TABLE system_table = {.Hdr = {EFI_SYSTEM_TABLE_SIGNATURE,
                                                EFI_2_00_SYSTEM_TABLE_REVISION,
                                                sizeof(EFI_SYSTEM_TABLE), 0, 0},
                                        .FirmwareVendor = vendor,
                                        .FirmwareRevision = 1,
                                        .ConsoleInHandle = &input_handle,
                                        .ConIn = &input,
                                        .ConsoleOutHandle = &output_handle,
                                        .ConOut = &output,
                                        .StandardErrorHandle = &output_handle,
                                        .StdErr = &output,
                                        .BootServices = &boot};

static void detach_boot_services(void) {
  system_table.ConsoleInHandle = NULL;
  system_table.ConIn = NULL;
  system_table.ConsoleOutHandle = NULL;
  system_table.ConOut = NULL;
  system_table.StandardErrorHandle = NULL;
  system_table.StdErr = NULL;
  system_table.BootServices = NULL;
  system_table.Hdr.CRC32 = 0;
  crc32(&system_table, sizeof(system_table), &system_table.Hdr.CRC32);
}

int main(void) {
  uefi_init_protocols(&system_table, &image_handle, &serial, &exited);
  input.WaitForKey = uefi_key_event;
  crc32(&boot, sizeof(boot), &boot.Hdr.CRC32);
  crc32(&system_table, sizeof(system_table), &system_table.Hdr.CRC32);
  return (int)UefiMain(&image_handle, &system_table);
}
