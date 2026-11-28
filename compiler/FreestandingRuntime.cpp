// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/Bitcode/BitcodeReader.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Module.h"
#include "llvm/Linker/Linker.h"
#include "llvm/Support/MemoryBufferRef.h"

using namespace llvm;

void adapx::setRuntimeTarget(Module &Runtime, const Module &Guest) {
  Runtime.setDataLayout(Guest.getDataLayout());
  Runtime.setTargetTriple(Guest.getTargetTriple());
  if (Metadata *WChar = Guest.getModuleFlag("wchar_size"))
    Runtime.setModuleFlag(Module::Error, "wchar_size", WChar);
}

namespace {
constexpr unsigned char Runtime32[] = {
#include "GuestRuntime32.inc"
};
constexpr unsigned char Runtime64[] = {
#include "GuestRuntime64.inc"
};
constexpr unsigned char Format32[] = {
#include "FormatRuntime32.inc"
};
constexpr unsigned char Format64[] = {
#include "FormatRuntime64.inc"
};
constexpr unsigned char FormatWin32[] = {
#include "FormatRuntimeWin32.inc"
};
constexpr unsigned char FormatWin64[] = {
#include "FormatRuntimeWin64.inc"
};
constexpr unsigned char FormatMingw64[] = {
#include "FormatRuntimeMingw64.inc"
};
constexpr unsigned char FormatArm64[] = {
#include "FormatRuntimeArm64.inc"
};
constexpr unsigned char FormatArm64Darwin[] = {
#include "FormatRuntimeArm64Darwin.inc"
};
constexpr unsigned char FormatArm64Win[] = {
#include "FormatRuntimeArm64Win.inc"
};
constexpr unsigned char FormatRiscV32[] = {
#include "FormatRuntimeRiscV32.inc"
};
constexpr unsigned char FormatRiscV64[] = {
#include "FormatRuntimeRiscV64.inc"
};
constexpr unsigned char FormatWasm32[] = {
#include "FormatRuntimeWasm32.inc"
};
constexpr unsigned char FormatWasm64[] = {
#include "FormatRuntimeWasm64.inc"
};
constexpr unsigned char Cxx32[] = {
#include "CxxRuntime32.inc"
};
constexpr unsigned char Cxx64[] = {
#include "CxxRuntime64.inc"
};
constexpr unsigned char CxxWin32[] = {
#include "CxxRuntimeWin32.inc"
};
constexpr unsigned char CxxWin64[] = {
#include "CxxRuntimeWin64.inc"
};

Error linkRuntime(Module &M, ArrayRef<uint8_t> Bytes) {
  StringRef Buffer(reinterpret_cast<const char *>(Bytes.data()), Bytes.size());
  auto Runtime = parseBitcodeFile(MemoryBufferRef(Buffer, "adapx-runtime"),
                                  M.getContext());
  if (!Runtime)
    return Runtime.takeError();
  if (GlobalVariable *Width =
          (*Runtime)->getGlobalVariable("__adapx_format_wchar_width")) {
    auto *Flag = mdconst::dyn_extract_or_null<ConstantInt>(
        M.getModuleFlag("wchar_size"));
    unsigned DefaultWidth = M.getTargetTriple().isOSWindows() ? 2U : 4U;
    uint64_t BytesPerChar = Flag ? Flag->getZExtValue() : DefaultWidth;
    if (BytesPerChar != 2 && BytesPerChar != 4)
      return createStringError("unsupported guest wchar_t width");
    Width->setInitializer(
        ConstantInt::get(Width->getValueType(), BytesPerChar));
    Width->setLinkage(GlobalValue::InternalLinkage);
  }
  adapx::setRuntimeTarget(**Runtime, M);
  if (Linker::linkModules(M, std::move(*Runtime),
                          Linker::Flags::LinkOnlyNeeded))
    return createStringError("cannot link the guest runtime");
  return Error::success();
}
} // namespace

Error adapx::linkFormatRuntime(Module &M) {
  for (StringRef Name : {"printf", "vprintf", "snprintf", "vsnprintf"}) {
    Function *F = M.getFunction(Name);
    if (!F || !F->isDeclaration() || F->use_empty())
      continue;
    const Triple &Target = M.getTargetTriple();
    switch (Target.getArch()) {
    case Triple::x86:
      if (Target.isWindowsMSVCEnvironment())
        return linkRuntime(M, FormatWin32);
      return linkRuntime(M, Format32);
    case Triple::x86_64:
      if (Target.isWindowsGNUEnvironment())
        return linkRuntime(M, FormatMingw64);
      if (Target.isOSWindows())
        return linkRuntime(M, FormatWin64);
      return linkRuntime(M, Format64);
    case Triple::aarch64:
      if (Target.isOSDarwin())
        return linkRuntime(M, FormatArm64Darwin);
      if (Target.isOSWindows())
        return linkRuntime(M, FormatArm64Win);
      return linkRuntime(M, FormatArm64);
    case Triple::riscv32:
      return linkRuntime(M, FormatRiscV32);
    case Triple::riscv64:
      return linkRuntime(M, FormatRiscV64);
    case Triple::wasm32:
      return linkRuntime(M, FormatWasm32);
    case Triple::wasm64:
      return linkRuntime(M, FormatWasm64);
    case Triple::UnknownArch:
      if (Target.str().empty()) {
        // Targetless IR uses the GDP stack va_list and the module pointer size.
        if (M.getDataLayout().getPointerSize() == 4)
          return linkRuntime(M, FormatWasm32);
        return linkRuntime(M, FormatWasm64);
      }
      [[fallthrough]];
    default:
      return createStringError("guest printf has no va_list ABI for " +
                               Target.str());
    }
  }
  return Error::success();
}

Error adapx::linkCxxRuntime(Module &M) {
  const Triple &Target = M.getTargetTriple();
  const bool Microsoft =
      Target.isOSWindows() && Target.isWindowsMSVCEnvironment();
  for (const GlobalValue &G : M.global_values()) {
    if (!G.isDeclaration() || G.use_empty())
      continue;
    StringRef Name = G.getName();
    if (Microsoft) {
      if (Name.starts_with("??2@") || Name.starts_with("??3@") ||
          Name.starts_with("??_U@") || Name.starts_with("??_V@") ||
          Name.starts_with("?nothrow@std@@") ||
          Name.starts_with("?set_new_handler@std@@") ||
          Name.starts_with("?get_new_handler@std@@") ||
          Name.starts_with("?set_terminate@std@@") ||
          Name.starts_with("?get_terminate@std@@") ||
          Name.starts_with("?terminate@std@@") ||
          Name.starts_with("?_Xbad_alloc@std@@") ||
          Name == "__std_throw_bad_array_new_length" ||
          Name == "__std_exception_copy" || Name == "__std_exception_destroy" ||
          (Name.starts_with("?") &&
           (Name.contains("bad_alloc@std@@") ||
            Name.contains("bad_array_new_length@std@@") ||
            Name.contains("exception@std@@")))) {
        if (Target.getArch() == Triple::x86)
          return linkRuntime(M, CxxWin32);
        if (Target.getArch() == Triple::x86_64)
          return linkRuntime(M, CxxWin64);
        return createStringError(
            "guest MSVC allocation runtime is unavailable for " + Target.str());
      }
      continue;
    }
    if (Name.starts_with("_Zn") || Name.starts_with("_Zd") ||
        Name == "__cxa_throw_bad_array_new_length" ||
        Name == "_ZSt9terminatev" || Name == "_ZSt13set_terminatePFvvE" ||
        Name == "_ZSt13get_terminatev" ||
        Name == "_ZSt15set_new_handlerPFvvE" ||
        Name == "_ZSt15get_new_handlerv" || Name == "_ZSt7nothrow" ||
        Name == "_ZTISt9bad_alloc" || Name == "_ZTISt20bad_array_new_length" ||
        Name == "_ZTISt9exception")
      return linkRuntime(M, M.getDataLayout().getPointerSize() == 8
                                ? ArrayRef<uint8_t>(Cxx64)
                                : ArrayRef<uint8_t>(Cxx32));
  }
  return Error::success();
}

Error adapx::linkGuestRuntime(Module &M) {
  bool Needed = false;
  for (StringRef Name : {"atexit",
                         "exit",
                         "abort",
                         "__cxa_atexit",
                         "__cxa_finalize",
                         "__cxa_guard_acquire",
                         "__cxa_guard_release",
                         "__cxa_guard_abort",
                         "malloc",
                         "free",
                         "calloc",
                         "realloc",
                         "memset",
                         "memcpy",
                         "memmove",
                         "memcmp",
                         "strlen",
                         "getchar",
                         "putchar",
                         "puts",
                         "__adapx_raise",
                         "__adapx_rethrow",
                         "__adapx_match",
                         "__adapx_win_throw",
                         "__adapx_win_throw_owned",
                         "__adapx_win_allocate",
                         "__adapx_win_match",
                         "__adapx_seh_raise",
                         "__adapx_seh_record",
                         "__adapx_win_begin",
                         "__adapx_win_end",
                         "__cxa_allocate_exception",
                         "__cxa_free_exception",
                         "__cxa_begin_catch",
                         "__cxa_end_catch",
                         "__cxa_get_exception_ptr",
                         "__adapx_frame_alloc",
                         "__adapx_frame_mark",
                         "__adapx_frame_release"}) {
    if (Function *F = M.getFunction(Name);
        F && F->isDeclaration() && !F->use_empty()) {
      Needed = true;
      break;
    }
  }
  if (!Needed)
    return Error::success();
  const bool Wide = M.getDataLayout().getPointerSize() == 8;
  ArrayRef<uint8_t> Bytes =
      Wide ? ArrayRef<uint8_t>(Runtime64) : ArrayRef<uint8_t>(Runtime32);
  return linkRuntime(M, Bytes);
}
