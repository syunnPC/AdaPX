// SPDX-License-Identifier: Apache-2.0

enum Event {
  CleanUpLocal,
  CatchReference,
  CopyBase,
  CatchValue,
  DestroyBase,
  DestroyDerived
};

static constexpr Event expected[] = {
    CleanUpLocal, CatchReference, CopyBase,   CatchValue,
    DestroyBase,  DestroyDerived, DestroyBase};
static unsigned next_event;
static bool wrong_order;

static void record(Event event) noexcept {
  if (next_event >= sizeof(expected) / sizeof(*expected) ||
      expected[next_event] != event)
    wrong_order = true;
  ++next_event;
}

struct Prefix {
  unsigned int padding = 0;
};

struct Base {
  unsigned int value = 2;
  const Base *address = this;

  Base() = default;
  Base(const Base &source) : value(source.value) { record(CopyBase); }
  ~Base() { record(DestroyBase); }
};

#ifdef ADAPX_VIRTUAL_BASE
struct Derived : Prefix, virtual Base {
#else
struct Derived : Prefix, Base {
#endif
  ~Derived() { record(DestroyDerived); }
};

struct Local {
#ifdef ADAPX_THROW_IN_CLEANUP
  ~Local() noexcept(false) { throw 9; }
#else
  ~Local() { record(CleanUpLocal); }
#endif
};

__declspec(noinline) static void raise_exception() {
  Local cleanup;
  throw Derived();
}

int main() {
#ifdef ADAPX_UNHANDLED
  raise_exception();
#else
  try {
    try {
      raise_exception();
    } catch (const Base &caught) {
      if (caught.address != &caught || caught.value != 2)
        return 2;
      record(CatchReference);
      throw;
    }
  } catch (Base caught) {
    if (caught.address != &caught || caught.value != 2)
      return 2;
    record(CatchValue);
  } catch (...) {
    return 1;
  }
#endif
  return wrong_order || next_event != sizeof(expected) / sizeof(*expected);
}
