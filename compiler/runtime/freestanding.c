// SPDX-License-Identifier: Apache-2.0

#include <stddef.h>
#include <stdint.h>

extern uint32_t __adapx_stack_pointer(void) __asm__("__adapx.stack.get");
extern uint32_t near_stack_end(void) __asm__("__adapx.heap.near.base");
extern uint32_t near_end(void) __asm__("__adapx.heap.near.end");
uint32_t __adapx_heap_floor = 65536U;
extern uint32_t __adapx_far_base(void) __asm__("__adapx.heap.far.base");
uint32_t __adapx_far_heap_end;
static uint32_t far_floor __attribute__((section(".adapx.private")));

typedef struct {
  uint32_t length;
  uint32_t allocated;
  uint32_t reserved[2];
} Block;

static Block *block_at(uint32_t offset) { return (Block *)(uintptr_t)offset; }

void *memset(void *destination, int byte, size_t size) {
  unsigned char *out = destination;
  for (size_t i = 0; i < size; ++i)
    out[i] = (unsigned char)byte;
  return destination;
}

void *memcpy(void *destination, const void *source, size_t size) {
  unsigned char *out = destination;
  const unsigned char *in = source;
  for (size_t i = 0; i < size; ++i)
    out[i] = in[i];
  return destination;
}

void *memmove(void *destination, const void *source, size_t size) {
  if ((uintptr_t)destination <= (uintptr_t)source)
    return memcpy(destination, source, size);
  unsigned char *out = destination;
  const unsigned char *in = source;
  while (size) {
    --size;
    out[size] = in[size];
  }
  return destination;
}

int memcmp(const void *left, const void *right, size_t size) {
  const unsigned char *a = left;
  const unsigned char *b = right;
  for (size_t i = 0; i < size; ++i)
    if (a[i] != b[i])
      return (int)a[i] - (int)b[i];
  return 0;
}

size_t strlen(const char *s) {
  size_t size = 0;
  while (s[size])
    ++size;
  return size;
}

extern volatile unsigned char __adapx_serial_tx_flag, __adapx_serial_tx;
extern volatile unsigned char __adapx_serial_rx_flag, __adapx_serial_rx;

int getchar(void) {
  while (!__adapx_serial_rx_flag) {
  }
  int byte = __adapx_serial_rx;
  __adapx_serial_rx_flag = 0;
  return byte;
}

int putchar(int value) {
  unsigned char byte = (unsigned char)value;
  while (__adapx_serial_tx_flag) {
  }
  __adapx_serial_tx = byte;
  __adapx_serial_tx_flag = 1;
  return byte;
}

int puts(const char *text) {
  while (*text)
    putchar((unsigned char)*text++);
  return putchar('\n');
}

static uint32_t arena_floor(int far) {
  return far ? far_floor : __adapx_heap_floor;
}
static void set_floor(int far, uint32_t floor) {
  if (far)
    far_floor = floor;
  else
    __adapx_heap_floor = floor;
}
static void *allocate(uint32_t length, int far, uint32_t limit) {
  uint32_t floor = arena_floor(far);
  for (uint32_t at = floor; at < limit;) {
    Block *block = block_at(at);
    if (!block->allocated && block->length >= length) {
      if (block->length - length >= 32U) {
        Block *tail = block_at(at + length);
        tail->length = block->length - length;
        tail->allocated = 0;
        block->length = length;
      }
      block->allocated = 1;
      return block + 1;
    }
    at += block->length;
  }
  uint32_t bottom = far ? __adapx_far_base() : __adapx_stack_pointer();
  if (!far) {
    uint32_t stack_end = near_stack_end();
    if (bottom < stack_end)
      bottom = stack_end;
  }
  if (bottom > floor || length > floor - bottom)
    return NULL;
  floor -= length;
  set_floor(far, floor);
  Block *block = block_at(floor);
  block->length = length;
  block->allocated = 1;
  return block + 1;
}

void *malloc(size_t bytes) {
  if (bytes > UINT32_MAX - 32U)
    return NULL;
  uint32_t length = ((uint32_t)(bytes ? bytes : 1U) + 31U) & ~15U;
  void *p = allocate(length, 0, near_end());
  if (p || !__adapx_far_heap_end)
    return p;
  if (!far_floor)
    far_floor = __adapx_far_heap_end;
  return allocate(length, 1, __adapx_far_heap_end);
}

void free(void *pointer) {
  if (!pointer)
    return;
  int far = (uintptr_t)pointer >= 65536U;
  uint32_t limit = far ? __adapx_far_heap_end : near_end();
  uint32_t floor = arena_floor(far);
  ((Block *)pointer)[-1].allocated = 0;
  for (uint32_t at = floor; at < limit;) {
    Block *block = block_at(at);
    uint32_t end = at + block->length;
    if (!block->allocated) {
      while (end < limit && !block_at(end)->allocated)
        end += block_at(end)->length;
      block->length = end - at;
      if (at == floor) {
        floor = end;
        set_floor(far, end);
      }
    }
    at = end;
  }
}

void *calloc(size_t count, size_t size) {
  if (size && count > UINT32_MAX / size)
    return NULL;
  void *p = malloc(count * size);
  return p ? memset(p, 0, count * size) : NULL;
}

void *realloc(void *p, size_t size) {
  if (!p)
    return malloc(size);
  if (!size) {
    free(p);
    return NULL;
  }
  size_t old = ((Block *)p)[-1].length - sizeof(Block);
  if (size <= old)
    return p;
  void *next = malloc(size);
  if (next) {
    memcpy(next, p, old);
    free(p);
  }
  return next;
}

typedef struct Exception Exception;
struct Exception {
  _Alignas(16) void *type;
  void *adjusted;
  void (*destroy)(void *);
  Exception *previous;
  uint32_t handlers;
  uint32_t rethrown;
};

static Exception *caught_exception __attribute__((section(".adapx.private")));
typedef struct WinThrowInfo WinThrowInfo;
typedef struct WinException WinException;
struct WinException {
  _Alignas(16) uint32_t signature;
  uint32_t handlers;
  const WinThrowInfo *info;
  WinException *previous;
};

static union {
  struct {
    Exception header;
    unsigned char payload[64];
  } cxx;
  struct {
    WinException header;
    unsigned char payload[64];
  } windows;
} emergency_exception __attribute__((section(".adapx.private")));
static int emergency_used __attribute__((section(".adapx.private")));
void *__adapx_pending_exception;

static void *allocate_exception(size_t header_size, size_t size) {
  if (size > SIZE_MAX - header_size)
    __builtin_trap();
  void *record = calloc(1, header_size + size);
  if (record)
    return record;
  if (header_size + size > sizeof(emergency_exception) || emergency_used)
    __builtin_trap();
  emergency_used = 1;
  memset(&emergency_exception, 0, sizeof(emergency_exception));
  return &emergency_exception;
}

static void free_exception(void *record) {
  if (record == &emergency_exception)
    emergency_used = 0;
  else
    free(record);
}

void *__cxa_allocate_exception(size_t size) {
  Exception *header = allocate_exception(sizeof(*header), size);
  return header + 1;
}

void __cxa_free_exception(void *payload) {
  free_exception((Exception *)payload - 1);
}

void __adapx_raise(void *payload, void *type, void (*destroy)(void *)) {
  Exception *header = (Exception *)payload - 1;
  header->type = type;
  header->adjusted = payload;
  header->destroy = destroy;
  __adapx_pending_exception = payload;
}

typedef struct {
  const void *vptr;
  const char *name;
} TypeInfo;

typedef struct {
  const TypeInfo *type;
  intptr_t flags;
} Base;

typedef struct {
  TypeInfo info;
  uint32_t flags;
  uint32_t count;
  Base bases[];
} Multiple;

typedef struct {
  TypeInfo info;
  const TypeInfo *base;
} Single;

void *const class_table[3] __asm__("_ZTVN10__cxxabiv117__class_type_infoE") = {
    0};
void *const
    single_table[3] __asm__("_ZTVN10__cxxabiv120__si_class_type_infoE") = {0};
void *const multiple_table[3] __asm__(
    "_ZTVN10__cxxabiv121__vmi_class_type_infoE") = {0};

void *const
    pointer_table[3] __asm__("_ZTVN10__cxxabiv119__pointer_type_infoE") = {0};
void *const fundamental_table[3] __asm__(
    "_ZTVN10__cxxabiv123__fundamental_type_infoE") = {0};

typedef struct {
  TypeInfo info;
  uint32_t flags;
  const TypeInfo *target;
} PointerType;

typedef struct {
  unsigned char *address;
  int accessible;
  int ambiguous;
} Match;

static void find_base(const TypeInfo *type, const TypeInfo *wanted,
                      unsigned char *object, int accessible, int null_object,
                      Match *match) {
  if (type == wanted) {
    if (match->address && match->address != object)
      match->ambiguous = 1;
    match->address = object;
    match->accessible |= accessible;
  } else if (type->vptr == single_table + 2) {
    find_base(((const Single *)type)->base, wanted, object, accessible,
              null_object, match);
  } else if (type->vptr == multiple_table + 2) {
    const Multiple *multiple = (const Multiple *)type;
    for (uint32_t i = 0; i < multiple->count; ++i) {
      const Base *base = &multiple->bases[i];
      intptr_t offset = base->flags >> 8;
      unsigned char *parent = object;
      if ((base->flags & 1) && null_object) {
        parent = (unsigned char *)(uintptr_t)base->type;
        offset = 0;
      } else if (base->flags & 1)
        offset =
            *(const intptr_t *)(*(const unsigned char *const *)object + offset);
      find_base(base->type, wanted, parent + offset,
                accessible && (base->flags & 2), null_object, match);
    }
  }
}

int __adapx_match(void *payload, const TypeInfo *wanted) {
  Exception *header = (Exception *)payload - 1;
  Match match = {0};
  const TypeInfo *type = header->type;
  int pointer = type->vptr == pointer_table + 2;
  unsigned char *object = pointer ? *(unsigned char **)payload : payload;
  if (!wanted || wanted == type) {
    header->adjusted = object;
    return 1;
  }
  if (pointer) {
    if (wanted->vptr != pointer_table + 2)
      return 0;
    const PointerType *from = (const PointerType *)type;
    const PointerType *to = (const PointerType *)wanted;
    if (from->flags & ~to->flags)
      return 0;
    type = from->target;
    wanted = to->target;
    if ((wanted->vptr == fundamental_table + 2 && wanted->name[0] == 'v' &&
         !wanted->name[1]) ||
        wanted == type) {
      header->adjusted = object;
      return 1;
    }
  }
  find_base(type, wanted, object ? object : (unsigned char *)(uintptr_t)type, 1,
            !object, &match);
  if (match.accessible && !match.ambiguous) {
    header->adjusted = object ? match.address : NULL;
    return 1;
  }
  return 0;
}

_Noreturn void terminate_guest(void) __asm__("_ZSt9terminatev");
_Noreturn void terminate_guest(void) { __builtin_trap(); }

void *__cxa_begin_catch(void *payload) {
  Exception *header = (Exception *)payload - 1;
  if (header != caught_exception) {
    header->previous = caught_exception;
    caught_exception = header;
  }
  header->rethrown = 0;
  ++header->handlers;
  return header->adjusted;
}

void *__cxa_get_exception_ptr(void *payload) {
  return ((Exception *)payload)[-1].adjusted;
}

void __adapx_rethrow(void) {
  if (!caught_exception)
    __builtin_trap();
  caught_exception->rethrown = 1;
  __adapx_pending_exception = caught_exception + 1;
}

void __cxa_end_catch(void) {
  Exception *header = caught_exception;
  if (!header || !header->handlers)
    __builtin_trap();
  if (--header->handlers)
    return;
  caught_exception = header->previous;
  if (!header->rethrown) {
    if (header->destroy)
      header->destroy(header + 1);
    __cxa_free_exception(header + 1);
  }
}

typedef struct StackAllocation {
  struct StackAllocation *previous;
} StackAllocation;

static StackAllocation *stack_allocations
    __attribute__((section(".adapx.private")));

void *__adapx_frame_mark(void) { return stack_allocations; }

void *__adapx_frame_alloc(uint32_t count, uint32_t stride, uint32_t alignment) {
  const size_t overhead = sizeof(StackAllocation) + (size_t)(alignment - 1);
  if (stride && count > (UINT32_MAX - overhead) / stride)
    __builtin_trap();
  StackAllocation *node = malloc((size_t)count * stride + overhead);
  if (!node)
    __builtin_trap();
  node->previous = stack_allocations;
  stack_allocations = node;
  uintptr_t mask = (uintptr_t)alignment - 1;
  return (void *)(((uintptr_t)(node + 1) + mask) & ~mask);
}

void __adapx_frame_release(void *mark) {
  while (stack_allocations != mark) {
    StackAllocation *node = stack_allocations;
    stack_allocations = node->previous;
    free(node);
  }
}

/* Clang's Microsoft exception descriptors use image-relative references on
   Win64. The compiler converts both layouts to these native pointer records. */
typedef struct {
  uint32_t flags;
  const void *type;
  int32_t member_offset;
  int32_t vbptr_offset;
  int32_t vbtable_offset;
  uint32_t size;
  void *copy;
} WinCatchType;

struct WinThrowInfo {
  uint32_t flags;
  void (*destroy)(void *);
  uint32_t count;
  const WinCatchType *types;
};

enum {
  WinSignature = 0x57454833,
  WinQualifications = 7,
  WinReference = 8,
  WinSimple = 1,
  WinReferenceOnly = 2,
  WinVirtualBase = 4
};

typedef struct {
  uint32_t signature;
  uint32_t code;
} SehException;

enum { SehSignature = 0x53454831 };

void __adapx_seh_raise(uint32_t code, uint32_t flags, uint32_t count,
                       const uintptr_t *arguments) {
  (void)arguments;
  if ((flags & ~1U) || count)
    __builtin_trap();
  SehException *exception = malloc(sizeof(*exception));
  if (!exception)
    __builtin_trap();
  exception->signature = SehSignature;
  exception->code = code;
  __adapx_pending_exception = exception;
}

const uint32_t *__adapx_seh_record(const SehException *exception) {
  uint32_t signature;
  memcpy(&signature, exception, sizeof(signature));
  return signature == SehSignature ? &exception->code : NULL;
}

static WinException *win_handler __attribute__((section(".adapx.private")));

void *__adapx_win_allocate(uint32_t size) {
  WinException *exception = allocate_exception(sizeof(*exception), size);
  return exception + 1;
}

void __adapx_win_throw_owned(void *object, const WinThrowInfo *info) {
  WinException *exception = (WinException *)object - 1;
  exception->signature = WinSignature;
  exception->handlers = 0;
  exception->info = info;
  exception->previous = NULL;
  __adapx_pending_exception = exception;
}

void __adapx_win_throw(const void *object, const WinThrowInfo *info) {
  if (!info && !object) {
    if (!win_handler)
      __builtin_trap();
    __adapx_pending_exception = win_handler;
    return;
  }
  if (!object || !info || !info->count)
    __builtin_trap();
  uint32_t size = info->types[0].size;
  void *copy = __adapx_win_allocate(size);
  memcpy(copy, object, size);
  __adapx_win_throw_owned(copy, info);
}

const WinCatchType *__adapx_win_match(const WinException *exception,
                                      const void *type,
                                      uint32_t handler_flags) {
  if (!exception)
    return NULL;
  uint32_t signature;
  memcpy(&signature, exception, sizeof(signature));
  if (signature != WinSignature)
    return NULL;
  const WinThrowInfo *info = exception->info;
  if (!type)
    return info->types;
  if ((info->flags & WinQualifications & ~handler_flags) != 0)
    return NULL;
  for (uint32_t i = 0; i < info->count; ++i) {
    const WinCatchType *candidate = &info->types[i];
    if (candidate->type == type && (!(candidate->flags & WinReferenceOnly) ||
                                    (handler_flags & WinReference)))
      return candidate;
  }
  return NULL;
}

static unsigned char *win_adjust(unsigned char *object,
                                 const WinCatchType *type) {
  if (type->vbptr_offset >= 0) {
    unsigned char *vbase;
    int32_t adjustment;
    memcpy(&vbase, object + type->vbptr_offset, sizeof(vbase));
    memcpy(&adjustment, vbase + type->vbtable_offset, sizeof(adjustment));
    object += type->vbptr_offset + adjustment;
  }
  return object + type->member_offset;
}

static void win_copy_pointer(void *target, const void *object,
                             const WinCatchType *type) {
  unsigned char *address;
  memcpy(&address, object, sizeof(address));
  if (address)
    address = win_adjust(address, type);
  memcpy(target, &address, sizeof(address));
}

void __adapx_win_begin(WinException *exception, const WinCatchType *type,
                       uint32_t flags, void *target, void *temporary) {
  unsigned char *object = (unsigned char *)(exception + 1);
  if (exception != win_handler) {
    exception->previous = win_handler;
    win_handler = exception;
  }
  ++exception->handlers;
  if (!target)
    return;
  int adjust_pointer = (type->flags & WinSimple) != 0 &&
                       type->size == sizeof(void *) &&
                       (type->member_offset || type->vbptr_offset >= 0);
  if ((flags & WinReference) != 0) {
    void *address;
    if (adjust_pointer) {
      win_copy_pointer(temporary, object, type);
      address = temporary;
    } else {
      address = win_adjust(object, type);
    }
    memcpy(target, &address, sizeof(address));
  } else if ((type->flags & WinSimple) != 0) {
    if (adjust_pointer)
      win_copy_pointer(target, object, type);
    else
      memcpy(target, object, type->size);
  } else {
    object = win_adjust(object, type);
    if (!type->copy) {
      memcpy(target, object, type->size);
    } else if ((type->flags & WinVirtualBase) != 0) {
      ((void (*)(void *, void *, int))type->copy)(target, object, 1);
    } else {
      ((void (*)(void *, void *))type->copy)(target, object);
    }
    if (__adapx_pending_exception)
      __builtin_trap();
  }
}

void __adapx_win_end(const WinException *propagating) {
  WinException *exception = win_handler;
  if (!exception || !exception->handlers)
    __builtin_trap();
  if (--exception->handlers)
    return;
  win_handler = exception->previous;
  if (exception != propagating) {
    if (exception->info->destroy)
      exception->info->destroy(exception + 1);
    if (__adapx_pending_exception)
      __builtin_trap();
    free_exception(exception);
  }
}

typedef struct ExitFunction {
  struct ExitFunction *next;
  void (*plain)(void);
  void (*destroy)(void *);
  void *argument;
  void *dso;
  int dynamic;
} ExitFunction;

#define PRIVATE_DATA __attribute__((section(".adapx.private")))
static ExitFunction initial_exit_functions[32] PRIVATE_DATA;
static size_t used_exit_functions PRIVATE_DATA;
static ExitFunction *exit_functions PRIVATE_DATA;
void *__dso_handle = &__dso_handle;

static int register_exit_function(void (*plain)(void), void (*destroy)(void *),
                                  void *argument, void *dso) {
  ExitFunction *entry;
  if (used_exit_functions < 32) {
    entry = &initial_exit_functions[used_exit_functions++];
    entry->dynamic = 0;
  } else {
    entry = malloc(sizeof(*entry));
    if (!entry)
      return -1;
    entry->dynamic = 1;
  }
  entry->plain = plain;
  entry->destroy = destroy;
  entry->argument = argument;
  entry->dso = dso;
  entry->next = exit_functions;
  exit_functions = entry;
  return 0;
}

int atexit(void (*callback)(void)) {
  return register_exit_function(callback, 0, 0, &__dso_handle);
}

int __cxa_atexit(void (*destroy)(void *), void *argument, void *dso) {
  return register_exit_function(0, destroy, argument, dso);
}

void __cxa_finalize(void *dso) {
  for (;;) {
    ExitFunction **link = &exit_functions;
    while (*link && dso && (*link)->dso != dso)
      link = &(*link)->next;
    ExitFunction *entry = *link;
    if (!entry)
      return;
    *link = entry->next;
    if (entry->plain)
      entry->plain();
    else
      entry->destroy(entry->argument);
    if (entry->dynamic)
      free(entry);
  }
}

int __cxa_guard_acquire(unsigned char *guard) {
  while (!__atomic_load_n(guard, __ATOMIC_ACQUIRE)) {
    if (!__atomic_exchange_n(guard + 1, 1, __ATOMIC_ACQUIRE)) {
      if (!__atomic_load_n(guard, __ATOMIC_ACQUIRE))
        return 1;
      __atomic_store_n(guard + 1, 0, __ATOMIC_RELEASE);
    }
  }
  return 0;
}

void __cxa_guard_release(unsigned char *guard) {
  __atomic_store_n(guard, 1, __ATOMIC_RELEASE);
  __atomic_store_n(guard + 1, 0, __ATOMIC_RELEASE);
}

void __cxa_guard_abort(unsigned char *guard) {
  __atomic_store_n(guard + 1, 0, __ATOMIC_RELEASE);
}

extern void __adapx_run_exit_handlers(void);
extern _Noreturn void _Exit(int);

_Noreturn void exit(int status) {
  __adapx_run_exit_handlers();
  _Exit(status);
}

_Noreturn void abort(void) { __builtin_trap(); }
