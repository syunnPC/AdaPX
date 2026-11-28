// SPDX-License-Identifier: Apache-2.0

#include <stddef.h>
#include <stdint.h>

extern "C" void *malloc(size_t);
extern "C" void free(void *);

#ifdef _MSC_VER
struct ExceptionData {
  const char *Message;
  bool OwnsMessage;
};

extern "C" void __std_exception_copy(const ExceptionData *Source,
                                     ExceptionData *Destination) noexcept {
  *Destination = {Source->Message, false};
  if (!Source->Message || !Source->OwnsMessage)
    return;
  size_t Length = 0;
  while (Source->Message[Length])
    ++Length;
  auto *Copy = static_cast<char *>(malloc(Length + 1));
  if (Copy)
    for (size_t I = 0; I <= Length; ++I)
      Copy[I] = Source->Message[I];
  *Destination = {Copy, Copy != nullptr};
}

extern "C" void __std_exception_destroy(ExceptionData *Data) noexcept {
  if (Data->OwnsMessage)
    free(const_cast<char *>(Data->Message));
  *Data = {nullptr, false};
}
#endif

namespace std {
#ifdef _MSC_VER
class exception {
  ExceptionData Data{nullptr, false};

public:
  exception() noexcept = default;
  explicit exception(const char *Message) noexcept;
  exception(const exception &Other) noexcept;
  exception &operator=(const exception &Other) noexcept;
  virtual ~exception() noexcept;
  virtual const char *what() const noexcept;

protected:
  exception(const char *Message, int) noexcept;
};

class bad_alloc : public exception {
public:
  bad_alloc() noexcept;
  ~bad_alloc() noexcept override;

protected:
  explicit bad_alloc(const char *Message) noexcept;
};

class bad_array_new_length : public bad_alloc {
public:
  bad_array_new_length() noexcept;
  ~bad_array_new_length() noexcept override;
};

static_assert(sizeof(exception) == 3 * sizeof(void *));
static_assert(sizeof(bad_alloc) == sizeof(exception));
static_assert(sizeof(bad_array_new_length) == sizeof(exception));

exception::exception(const char *Message) noexcept {
  ExceptionData Source{Message, true};
  __std_exception_copy(&Source, &Data);
}
exception::exception(const char *Message, int) noexcept
    : Data{Message, false} {}
exception::exception(const exception &Other) noexcept {
  __std_exception_copy(&Other.Data, &Data);
}
exception &exception::operator=(const exception &Other) noexcept {
  if (this != &Other) {
    __std_exception_destroy(&Data);
    __std_exception_copy(&Other.Data, &Data);
  }
  return *this;
}
exception::~exception() noexcept { __std_exception_destroy(&Data); }
const char *exception::what() const noexcept {
  return Data.Message ? Data.Message : "Unknown exception";
}
bad_alloc::bad_alloc() noexcept : exception("bad allocation", 0) {}
bad_alloc::bad_alloc(const char *Message) noexcept : exception(Message, 0) {}
bad_alloc::~bad_alloc() noexcept = default;
bad_array_new_length::bad_array_new_length() noexcept
    : bad_alloc("bad array new length") {}
bad_array_new_length::~bad_array_new_length() noexcept = default;

[[noreturn]] void _Xbad_alloc() { throw bad_alloc(); }
#else
class exception {
public:
  virtual ~exception() noexcept;
  virtual const char *what() const noexcept;
};

class bad_alloc : public exception {
public:
  ~bad_alloc() noexcept override;
  const char *what() const noexcept override;
};

class bad_array_new_length : public bad_alloc {
public:
  ~bad_array_new_length() noexcept override;
  const char *what() const noexcept override;
};

exception::~exception() noexcept = default;
bad_alloc::~bad_alloc() noexcept = default;
bad_array_new_length::~bad_array_new_length() noexcept = default;
const char *exception::what() const noexcept { return "std::exception"; }
const char *bad_alloc::what() const noexcept { return "std::bad_alloc"; }
const char *bad_array_new_length::what() const noexcept {
  return "std::bad_array_new_length";
}
#endif

struct nothrow_t {};
extern const nothrow_t nothrow = {};
enum class align_val_t : size_t {};
using new_handler = void (*)();
static new_handler Handler;

new_handler set_new_handler(new_handler Next) noexcept {
  return __atomic_exchange_n(&Handler, Next, __ATOMIC_ACQ_REL);
}
new_handler get_new_handler() noexcept {
  return __atomic_load_n(&Handler, __ATOMIC_ACQUIRE);
}
using terminate_handler = void (*)();
[[noreturn]] static void stop() noexcept { __builtin_trap(); }
static terminate_handler Terminate = stop;

terminate_handler set_terminate(terminate_handler Next) noexcept {
  return __atomic_exchange_n(&Terminate, Next ? Next : stop, __ATOMIC_ACQ_REL);
}
terminate_handler get_terminate() noexcept {
  return __atomic_load_n(&Terminate, __ATOMIC_ACQUIRE);
}
[[noreturn]] void terminate() noexcept {
  get_terminate()();
  stop();
}
} // namespace std

static void *allocate(size_t Size, size_t Alignment) {
  for (;;) {
    if (Alignment <= 16) {
      if (void *Ptr = malloc(Size))
        return Ptr;
    } else if (Alignment <= SIZE_MAX - sizeof(void *) &&
               Size <= SIZE_MAX - Alignment - sizeof(void *)) {
      if (void *Base = malloc(Size + Alignment + sizeof(void *))) {
        uintptr_t Start = reinterpret_cast<uintptr_t>(Base) + sizeof(void *);
        uintptr_t Aligned = (Start + Alignment - 1) & ~(Alignment - 1);
        auto **Ptr = reinterpret_cast<void **>(Aligned);
        Ptr[-1] = Base;
        return Ptr;
      }
    }
    if (auto Handler = std::get_new_handler())
      Handler();
    else
      throw std::bad_alloc();
  }
}

#define REPLACEABLE __attribute__((weak))

REPLACEABLE void *operator new(size_t Size) { return allocate(Size, 16); }
REPLACEABLE void *operator new[](size_t Size) { return ::operator new(Size); }
REPLACEABLE void operator delete(void *Ptr) noexcept { free(Ptr); }
REPLACEABLE void operator delete[](void *Ptr) noexcept {
  ::operator delete(Ptr);
}
REPLACEABLE void operator delete(void *Ptr, size_t) noexcept {
  ::operator delete(Ptr);
}
REPLACEABLE void operator delete[](void *Ptr, size_t) noexcept {
  ::operator delete[](Ptr);
}

REPLACEABLE void *operator new(size_t Size, std::align_val_t Alignment) {
  return allocate(Size, static_cast<size_t>(Alignment));
}
REPLACEABLE void *operator new[](size_t Size, std::align_val_t Alignment) {
  return ::operator new(Size, Alignment);
}
REPLACEABLE void operator delete(void *Ptr,
                                 std::align_val_t Alignment) noexcept {
  if (Ptr && static_cast<size_t>(Alignment) > 16)
    Ptr = static_cast<void **>(Ptr)[-1];
  free(Ptr);
}
REPLACEABLE void operator delete[](void *Ptr,
                                   std::align_val_t Alignment) noexcept {
  ::operator delete(Ptr, Alignment);
}
REPLACEABLE void operator delete(void *Ptr, size_t,
                                 std::align_val_t Alignment) noexcept {
  ::operator delete(Ptr, Alignment);
}
REPLACEABLE void operator delete[](void *Ptr, size_t,
                                   std::align_val_t Alignment) noexcept {
  ::operator delete[](Ptr, Alignment);
}

REPLACEABLE void *operator new(size_t Size, const std::nothrow_t &) noexcept {
  try {
    return ::operator new(Size);
  } catch (...) {
    return nullptr;
  }
}
REPLACEABLE void *operator new[](size_t Size, const std::nothrow_t &) noexcept {
  try {
    return ::operator new[](Size);
  } catch (...) {
    return nullptr;
  }
}
REPLACEABLE void *operator new(size_t Size, std::align_val_t Alignment,
                               const std::nothrow_t &) noexcept {
  try {
    return ::operator new(Size, Alignment);
  } catch (...) {
    return nullptr;
  }
}
REPLACEABLE void *operator new[](size_t Size, std::align_val_t Alignment,
                                 const std::nothrow_t &) noexcept {
  try {
    return ::operator new[](Size, Alignment);
  } catch (...) {
    return nullptr;
  }
}
REPLACEABLE void operator delete(void *Ptr, const std::nothrow_t &) noexcept {
  ::operator delete(Ptr);
}
REPLACEABLE void operator delete[](void *Ptr, const std::nothrow_t &) noexcept {
  ::operator delete[](Ptr);
}
REPLACEABLE void operator delete(void *Ptr, std::align_val_t Alignment,
                                 const std::nothrow_t &) noexcept {
  ::operator delete(Ptr, Alignment);
}
REPLACEABLE void operator delete[](void *Ptr, std::align_val_t Alignment,
                                   const std::nothrow_t &) noexcept {
  ::operator delete[](Ptr, Alignment);
}

#ifdef _MSC_VER
extern "C" [[noreturn]] void __std_throw_bad_array_new_length() {
#else
extern "C" void __cxa_throw_bad_array_new_length() {
#endif
  throw std::bad_array_new_length();
}
