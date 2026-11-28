// SPDX-License-Identifier: Apache-2.0

#include <stddef.h>
#include <stdint.h>

namespace std {
struct nothrow_t {};
extern const nothrow_t nothrow;
enum class align_val_t : size_t {};
class exception {
  const char *message;
  bool owned;

public:
  virtual ~exception() noexcept;
  virtual const char *what() const noexcept;
};
class bad_alloc : public exception {
public:
  ~bad_alloc() noexcept override;
};
using new_handler = void (*)();
new_handler set_new_handler(new_handler) noexcept;
} // namespace std

void *operator new(size_t, const std::nothrow_t &) noexcept;
void *operator new[](size_t, const std::nothrow_t &) noexcept;
void *operator new(size_t, std::align_val_t, const std::nothrow_t &) noexcept;
void *operator new[](size_t, std::align_val_t, const std::nothrow_t &) noexcept;
extern "C" [[noreturn]] void __std_throw_bad_array_new_length();

struct alignas(64) Block {
  int value;
};

static volatile size_t huge = SIZE_MAX;
static unsigned handler_calls;

static void reset_handler() {
  ++handler_calls;
  std::set_new_handler(nullptr);
}

extern "C" int main() {
  int *array = new (std::nothrow) int[2]{4, 7};
  Block *block = new (std::nothrow) Block{13};
  bool aligned = block && (reinterpret_cast<uintptr_t>(block) & 63) == 0;
  if (!array || !aligned || array[1] != 7 || block->value != 13)
    return 1;
  delete[] array;
  delete block;

  if (::operator new[](huge, std::align_val_t{64}, std::nothrow) != nullptr)
    return 2;
  Block *blocks = new (std::nothrow) Block[2]{{17}, {19}};
  if (!blocks || (reinterpret_cast<uintptr_t>(blocks) & 63) != 0 ||
      blocks[1].value != 19)
    return 2;
  delete[] blocks;

  std::set_new_handler(reset_handler);
  unsigned caught = 0;
  try {
    (void)::operator new(huge);
  } catch (const std::bad_alloc &error) {
    const std::exception &base = error;
    if (base.what() != nullptr)
      caught = 1;
  }
  try {
    (void)::operator new[](huge);
  } catch (const std::exception &error) {
    if (error.what() != nullptr)
      caught += 2;
  }
  try {
    __std_throw_bad_array_new_length();
  } catch (std::bad_alloc error) {
    if (error.what() != nullptr)
      caught += 4;
  }
  return caught == 7 && handler_calls == 1 ? 0 : 3;
}
