// SPDX-License-Identifier: Apache-2.0

static volatile int Input = 13;
static int Cleanups;
static int Destroyed;
static bool Rethrown;

struct Guard {
  ~Guard() { ++Cleanups; }
};

struct Origin {
  int Tag;
};

struct Error {
  int Code;
};

struct DeviceError : Origin, Error {
  ~DeviceError() { ++Destroyed; }
};

[[gnu::noinline]] static void readDevice(int Code) {
  Guard Frame;
  if (Code > 10)
    throw DeviceError{{2}, {Code}};
}

[[gnu::noinline]] static void dispatch(int Code) {
  try {
    readDevice(Code);
  } catch (DeviceError &) {
    Rethrown = true;
    throw;
  }
}

extern "C" int main() {
  int Code = 0;
  try {
    dispatch(Input);
  } catch (const Error &Failure) {
    Code = Failure.Code;
  }
  if (Cleanups != 1)
    return 1;
  if (!Rethrown)
    return 3;
  if (Destroyed != 1)
    return 2;
  return Code;
}
