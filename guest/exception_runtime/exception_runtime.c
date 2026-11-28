//  SPDX-License-Identifier: Apache-2.0

#include <stddef.h>
#include <stdint.h>

void *malloc(size_t size);
void free(void *pointer);
void *memcpy(void *destination, const void *source, size_t size);

typedef struct {
  uint8_t hidden_from_others;
  char language;
  uint32_t name_length;
  const char *name;
  const void *chain;
  const void *foreign_data;
  const void *raise_hook;
} Exception_Id;

#define EXCEPTION(symbol, name)                                                \
  Exception_Id symbol = {0, 'A', sizeof(name), name, NULL, NULL, NULL}
EXCEPTION(constraint_error, "CONSTRAINT_ERROR");
EXCEPTION(program_error, "PROGRAM_ERROR");
EXCEPTION(storage_error, "STORAGE_ERROR");
EXCEPTION(tasking_error, "TASKING_ERROR");

typedef struct {
  const Exception_Id *id;
  uint32_t length;
  char message[256];
} Occurrence;

typedef struct {
  Occurrence occurrence;
  unsigned claims;
} Flight;

static Flight *current_handler
    __attribute__((section(".adapx.private")));

void *__adapx_pending_exception __attribute__((section(".adapx.private")));
unsigned char __gnat_others_value;
unsigned char __gnat_all_others_value;
unsigned char __gnat_unhandled_others_value;
int gnat_exit_status __attribute__((section(".adapx.private")));

/* The binder calls these around its own elaboration and finalization. */
void __gnat_initialize(uintptr_t startup_data) {
  (void)startup_data;
  __adapx_pending_exception = NULL;
}

/* The tasking profile joins its workers in its own entry point. */
void __gnat_runtime_finalize(void) {}
void __gnat_finalize(void) {}

/* Each process retains an occurrence until its last handler exits. */
static Flight occurrences[8] __attribute__((section(".adapx.private")));
/* Reserve an occurrence for a Storage_Error if the pool is full. */
static Flight exhausted __attribute__((section(".adapx.private")));

static Flight *available_occurrence(void) {
  for (size_t i = 0; i < sizeof(occurrences) / sizeof(occurrences[0]); ++i)
    if (!occurrences[i].occurrence.id)
      return &occurrences[i];
  return NULL;
}

void __gnat_raise_adapx(const Exception_Id *id, uintptr_t message_address,
                        size_t length) {
  const char *message = (const char *)message_address;
  Flight *flight = available_occurrence();
  if (!flight) {
    if (exhausted.occurrence.id)
      __builtin_trap();
    id = &storage_error;
    message = "exception occurrence allocation failed";
    length = sizeof("exception occurrence allocation failed") - 1;
    flight = &exhausted;
  } else if (!id) {
    id = &constraint_error;
    message = "null exception identity";
    length = sizeof("null exception identity") - 1;
  }
  flight->claims = 0;
  flight->occurrence.id = id;
  if (length > sizeof(flight->occurrence.message))
    length = sizeof(flight->occurrence.message);
  flight->occurrence.length = length;
  if (length)
    memcpy(flight->occurrence.message, message, length);
  __adapx_pending_exception = flight;
}

uintptr_t __adapx_ada_name(const Exception_Id *id) {
  return (uintptr_t)(id ? id->name : "");
}

uint32_t __adapx_ada_name_length(const Exception_Id *id) {
  return id ? id->name_length - 1 : 0;
}

int __adapx_ada_match(const Flight *flight, const void *clause) {
  if (!clause || clause == &__gnat_all_others_value ||
      clause == &__gnat_unhandled_others_value)
    return 1;
  if (clause == &__gnat_others_value)
    return !flight->occurrence.id->hidden_from_others;
  return clause == flight->occurrence.id;
}

void *__gnat_begin_handler_v1(Flight *flight) {
  Flight *previous = current_handler;
  current_handler = flight;
  ++flight->claims;
  return previous;
}

void __gnat_end_handler_v1(Flight *flight, Flight *previous,
                           const Flight *propagating) {
  current_handler = previous;
  if (--flight->claims || flight == propagating)
    return;
  flight->occurrence.id = NULL;
}

Occurrence *__adapx_current_occurrence(void) {
  return current_handler ? &current_handler->occurrence : NULL;
}

void __gnat_set_exception_parameter(Occurrence *target, const Flight *source) {
  target->id = source->occurrence.id;
  target->length = source->occurrence.length;
  memcpy(target->message, source->occurrence.message, target->length);
}

void __gnat_reraise_zcx(Flight *flight) { __adapx_pending_exception = flight; }

void __gnat_unhandled_except_handler(const Flight *flight) {
  (void)flight;
  __builtin_trap();
}

uintptr_t __gnat_malloc(size_t size) {
  void *pointer = malloc(size);
  if (!pointer)
    __gnat_raise_adapx(&storage_error, (uintptr_t)"heap exhausted",
                       sizeof("heap exhausted") - 1);
  return (uintptr_t)pointer;
}

void __gnat_free(uintptr_t pointer) { free((void *)pointer); }

/* The guest heap aligns allocations to sixteen bytes. */
uintptr_t __adapx_pool_allocate(size_t size, size_t alignment) {
  if (alignment <= 16)
    return (uintptr_t)malloc(size);
  if (size > SIZE_MAX - alignment - sizeof(uintptr_t))
    return 0;
  uintptr_t base = (uintptr_t)malloc(size + alignment + sizeof(uintptr_t));
  if (!base)
    return 0;
  uintptr_t storage = base + sizeof(uintptr_t);
  storage = (storage + alignment - 1) / alignment * alignment;
  ((uintptr_t *)storage)[-1] = base;
  return storage;
}

void __adapx_pool_free(uintptr_t storage, size_t alignment) {
  if (storage && alignment > 16)
    storage = ((uintptr_t *)storage)[-1];
  free((void *)storage);
}

#define CHECK(symbol, category, reason, id)                                    \
  void __gnat_rcheck_##category##_##symbol(uintptr_t file, int line) {         \
    (void)file;                                                                \
    (void)line;                                                                \
    __gnat_raise_adapx(&id, (uintptr_t)reason, sizeof(reason) - 1);            \
  }

#define CE(symbol, reason) CHECK(symbol, CE, reason, constraint_error)
CE(Access_Check, "access check failed")
CE(Null_Access_Parameter, "null access parameter")
CE(Discriminant_Check, "discriminant check failed")
CE(Divide_By_Zero, "divide by zero")
CE(Explicit_Raise, "explicit raise")
CE(Index_Check, "index check failed")
CE(Invalid_Data, "invalid data")
CE(Length_Check, "length check failed")
CE(Null_Exception_Id, "null exception identity")
CE(Null_Not_Allowed, "null not allowed")
CE(Overflow_Check, "overflow check failed")
CE(Partition_Check, "partition check failed")
CE(Range_Check, "range check failed")
CE(Tag_Check, "tag check failed")
#undef CE

#define PE(symbol, reason) CHECK(symbol, PE, reason, program_error)
PE(Abstract_Type_Component, "abstract type component")
PE(Access_Before_Elaboration, "access before elaboration")
PE(Accessibility_Check, "accessibility check failed")
PE(Address_Of_Intrinsic, "address of intrinsic")
PE(Aliased_Parameters, "aliased parameters")
PE(All_Guards_Closed, "all guards closed")
PE(Bad_Predicated_Generic_Type, "invalid predicated generic type")
PE(Build_In_Place_Mismatch, "build-in-place mismatch")
PE(Current_Task_In_Entry_Body, "current task in entry body")
PE(Duplicated_Entry_Address, "duplicated entry address")
PE(Explicit_Raise, "explicit raise")
PE(Finalize_Raised_Exception, "finalization raised an exception")
PE(Implicit_Return, "implicit return")
PE(Misaligned_Address_Value, "misaligned address")
PE(Missing_Return, "missing return")
PE(Non_Transportable_Actual, "non-transportable actual")
PE(Overlaid_Controlled_Object, "overlaid controlled object")
PE(Potentially_Blocking_Operation, "potentially blocking operation")
PE(Raise_Check, "raise check failed")
PE(Stubbed_Subprogram_Called, "stubbed subprogram called")
PE(Unchecked_Union_Restriction, "unchecked union restriction")
PE(Stream_Operation_Not_Allowed, "stream operation not allowed")
#undef PE

#define SE(symbol, reason) CHECK(symbol, SE, reason, storage_error)
SE(Empty_Storage_Pool, "empty storage pool")
SE(Explicit_Raise, "explicit raise")
SE(Infinite_Recursion, "infinite recursion")
SE(Object_Too_Large, "object too large")
#undef SE

void __gnat_rcheck_CE_Access_Check_ext(uintptr_t file, int line, int column) {
  (void)column;
  __gnat_rcheck_CE_Access_Check(file, line);
}

#define EXTENDED(symbol)                                                       \
  void __gnat_rcheck_CE_##symbol##_ext(uintptr_t file, int line, int column,   \
                                       int value, int first, int last) {       \
    (void)column;                                                              \
    (void)value;                                                               \
    (void)first;                                                               \
    (void)last;                                                                \
    __gnat_rcheck_CE_##symbol(file, line);                                     \
  }
EXTENDED(Index_Check)
EXTENDED(Invalid_Data)
EXTENDED(Range_Check)
#undef EXTENDED
