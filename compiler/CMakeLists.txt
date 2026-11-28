# SPDX-License-Identifier: Apache-2.0

cmake_minimum_required(VERSION 3.20)
project(AdaPXCompiler LANGUAGES C CXX)

find_package(LLVM CONFIG REQUIRED)
if(NOT LLVM_VERSION_MAJOR EQUAL 21)
  message(FATAL_ERROR "AdaPX compiler requires LLVM 21 (found ${LLVM_PACKAGE_VERSION})")
endif()

function(adapx_strict_warnings target)
  if(MSVC)
    target_compile_options(${target} PRIVATE /W4 /WX)
  else()
    target_compile_options(${target} PRIVATE -Wall -Wextra -Wpedantic -Werror
      -Wformat=2 -Wshadow -Wundef -Wconversion -Wsign-conversion)
  endif()
endfunction()

find_program(ADAPX_CLANG NAMES clang HINTS "${LLVM_TOOLS_BINARY_DIR}"
  NO_DEFAULT_PATH REQUIRED)
find_program(ADAPX_LLVM_LINK NAMES llvm-link HINTS "${LLVM_TOOLS_BINARY_DIR}"
  NO_DEFAULT_PATH REQUIRED)
find_program(ADAPX_LLVM_OPT NAMES opt HINTS "${LLVM_TOOLS_BINARY_DIR}"
  NO_DEFAULT_PATH REQUIRED)

set(runtime_dir "${CMAKE_CURRENT_SOURCE_DIR}/runtime")
set(runtime_vendor "${runtime_dir}/compiler_rt")
file(GLOB runtime_headers "${runtime_dir}/*.inc" "${runtime_vendor}/*.h"
  "${runtime_vendor}/*.inc")
set(runtime_objects)
foreach(unit IN ITEMS adddf3 addsf3 divdf3 divsf3 extendsfdf2 muldf3 mulsf3
    truncdfsf2 fixdfdi fixsfdi fixunsdfdi fixunssfdi floatdidf floatdisf
    floatundidf floatundisf extendhfsf2 extendhfdf2 truncsfhf2 truncdfhf2
    truncsfbf2 truncdfbf2 remainder-single remainder-double fma-double
    fma-single fma-half fma-bfloat extended-binary quad-binary
    rounded-single rounded-double rounded-half rounded-bfloat ppc-double rounding)
  set(runtime_warnings -Wall -Wextra -Werror -Wformat=2 -Wshadow)
  if(EXISTS "${runtime_dir}/${unit}.c")
    list(APPEND runtime_warnings -Wpedantic -Wundef -Wconversion -Wsign-conversion)
    set(source "${runtime_dir}/${unit}.c")
  else()
    set(source "${runtime_vendor}/${unit}.c")
  endif()
  file(RELATIVE_PATH source_argument "${CMAKE_CURRENT_SOURCE_DIR}" "${source}")
  set(object "${CMAKE_CURRENT_BINARY_DIR}/${unit}.bc")
  add_custom_command(OUTPUT "${object}"
    COMMAND "${ADAPX_CLANG}" -ffile-compilation-dir=. --target=i386-unknown-none
      -std=c23 -ffreestanding ${runtime_warnings}
      -D__SOFTFP__=1 -fno-unroll-loops -fno-stack-protector -Os
      -isystem runtime/compiler_rt -emit-llvm -c "${source_argument}" -o "${object}"
    DEPENDS "${CMAKE_CURRENT_LIST_FILE}" "${source}" ${runtime_headers}
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
    VERBATIM)
  list(APPEND runtime_objects "${object}")
endforeach()
set(runtime_linked "${CMAKE_CURRENT_BINARY_DIR}/adapx-float-linked.bc")
set(runtime_bitcode "${CMAKE_CURRENT_BINARY_DIR}/adapx-float.bc")
set(runtime_include "${CMAKE_CURRENT_BINARY_DIR}/FloatRuntime.inc")
add_custom_command(OUTPUT "${runtime_include}"
  COMMAND "${ADAPX_LLVM_LINK}" ${runtime_objects} -o "${runtime_linked}"
  COMMAND "${ADAPX_LLVM_OPT}" "-passes=ipsccp,globalopt,instcombine,simplifycfg"
    "${runtime_linked}" -o "${runtime_bitcode}"
  COMMAND "${CMAKE_COMMAND}" "-DINPUT=${runtime_bitcode}"
    "-DOUTPUT=${runtime_include}" -P "${runtime_dir}/embed.cmake"
  DEPENDS ${runtime_objects} "${runtime_dir}/embed.cmake"
  BYPRODUCTS "${runtime_linked}" "${runtime_bitcode}"
  VERBATIM)

set(math_dir "${runtime_dir}/openlibm")
file(GLOB math_headers "${math_dir}/*.h")
set(math_objects)
foreach(unit IN ITEMS e_exp s_exp2 e_log e_log2 e_log10 s_sin s_cos e_pow
    k_sin k_cos e_rem_pio2 k_rem_pio2 s_scalbn s_floor s_fabs power-integer)
  set(source "runtime/openlibm/${unit}.c")
  set(math_warnings -Wall -Wextra -Werror)
  if(unit STREQUAL "power-integer")
    set(source "runtime/${unit}.c")
    set(math_warnings -Wall -Wextra -Werror -Wpedantic -Wshadow -Wconversion)
  endif()
  set(object "${CMAKE_CURRENT_BINARY_DIR}/math-${unit}.bc")
  add_custom_command(OUTPUT "${object}"
    COMMAND "${ADAPX_CLANG}" -ffile-compilation-dir=. --target=i386-unknown-none -std=c23 -ffreestanding
      -mlong-double-64 -fno-math-errno -ffp-contract=off -fwrapv
      -fno-unroll-loops -fno-vectorize -fno-slp-vectorize -fno-stack-protector
      ${math_warnings} -Os -isystem runtime/openlibm -emit-llvm -c
      "${source}" -o "${object}"
    DEPENDS "${CMAKE_CURRENT_LIST_FILE}" "${CMAKE_CURRENT_SOURCE_DIR}/${source}"
      ${math_headers}
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
    VERBATIM)
  list(APPEND math_objects "${object}")
endforeach()
set(math_bc "${CMAKE_CURRENT_BINARY_DIR}/MathRuntime.bc")
set(math_include "${CMAKE_CURRENT_BINARY_DIR}/MathRuntime.inc")
add_custom_command(OUTPUT "${math_include}"
  COMMAND "${ADAPX_LLVM_LINK}" ${math_objects} -o "${math_bc}"
  COMMAND "${CMAKE_COMMAND}" "-DINPUT=${math_bc}" "-DOUTPUT=${math_include}"
    -P "${runtime_dir}/embed.cmake"
  DEPENDS ${math_objects} "${runtime_dir}/embed.cmake"
  BYPRODUCTS "${math_bc}"
  VERBATIM)

function(adapx_format_runtime abi triple)
  set(format_bc "${CMAKE_CURRENT_BINARY_DIR}/FormatRuntime${abi}.bc")
  set(format_inc "${CMAKE_CURRENT_BINARY_DIR}/FormatRuntime${abi}.inc")
  add_custom_command(OUTPUT "${format_inc}"
    COMMAND "${ADAPX_CLANG}" -ffile-compilation-dir=. --target=${triple}
      -std=c11 -ffreestanding -fno-builtin -fno-unroll-loops -fno-vectorize
      -fno-slp-vectorize -Os -Wall -Wextra -Wpedantic -Werror -Wformat=2 -Wundef
      -emit-llvm -c runtime/format.c -o "${format_bc}"
    COMMAND "${CMAKE_COMMAND}" "-DINPUT=${format_bc}" "-DOUTPUT=${format_inc}"
      -P "${runtime_dir}/embed.cmake"
    DEPENDS "${CMAKE_CURRENT_LIST_FILE}" "${runtime_dir}/format.c"
      "${runtime_dir}/embed.cmake"
    BYPRODUCTS "${format_bc}" WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}" VERBATIM)
  set(guest_includes ${guest_includes} "${format_inc}" PARENT_SCOPE)
endfunction()

adapx_format_runtime(32 i386-unknown-none-elf)
adapx_format_runtime(64 x86_64-unknown-none-elf)
adapx_format_runtime(Win32 i686-pc-windows-msvc)
adapx_format_runtime(Win64 x86_64-pc-windows-msvc)
adapx_format_runtime(Mingw64 x86_64-w64-windows-gnu)
adapx_format_runtime(Arm64 aarch64-none-elf)
adapx_format_runtime(Arm64Darwin aarch64-apple-darwin)
adapx_format_runtime(Arm64Win aarch64-pc-windows-msvc)
adapx_format_runtime(RiscV32 riscv32-unknown-elf)
adapx_format_runtime(RiscV64 riscv64-unknown-elf)
adapx_format_runtime(Wasm32 wasm32-unknown-unknown)
adapx_format_runtime(Wasm64 wasm64-unknown-unknown)

foreach(bits IN ITEMS 32 64)
  if(bits EQUAL 32)
    set(runtime_arch i386)
  else()
    set(runtime_arch x86_64)
  endif()
  set(guest_bc "${CMAKE_CURRENT_BINARY_DIR}/GuestRuntime${bits}.bc")
  set(guest_inc "${CMAKE_CURRENT_BINARY_DIR}/GuestRuntime${bits}.inc")
  add_custom_command(OUTPUT "${guest_inc}"
    COMMAND "${ADAPX_CLANG}" -ffile-compilation-dir=. --target=${runtime_arch}-unknown-none-elf
      -std=c11 -ffreestanding -fno-builtin -fno-unroll-loops -fno-vectorize
      -fno-slp-vectorize -Os -Wall -Wextra -Wpedantic -Werror
      -Wformat=2 -Wshadow -Wundef -Wconversion -Wsign-conversion
      -emit-llvm -c runtime/freestanding.c -o "${guest_bc}"
    COMMAND "${CMAKE_COMMAND}" "-DINPUT=${guest_bc}" "-DOUTPUT=${guest_inc}"
      -P "${runtime_dir}/embed.cmake"
    DEPENDS "${CMAKE_CURRENT_LIST_FILE}" "${runtime_dir}/freestanding.c"
      "${runtime_dir}/embed.cmake"
    BYPRODUCTS "${guest_bc}" WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}" VERBATIM)
  list(APPEND guest_includes "${guest_inc}")
  set(cxx_bc "${CMAKE_CURRENT_BINARY_DIR}/CxxRuntime${bits}.bc")
  set(cxx_inc "${CMAKE_CURRENT_BINARY_DIR}/CxxRuntime${bits}.inc")
  add_custom_command(OUTPUT "${cxx_inc}"
    COMMAND "${ADAPX_CLANG}" -ffile-compilation-dir=. --target=${runtime_arch}-unknown-none-elf
      -std=c++17 -ffreestanding -fexceptions -fno-builtin -fno-unroll-loops
      -Os -Wall -Wextra -Wpedantic -Werror -Wformat=2 -Wshadow -Wundef
      -Wconversion -Wsign-conversion -emit-llvm -c runtime/new.cpp -o "${cxx_bc}"
    COMMAND "${CMAKE_COMMAND}" "-DINPUT=${cxx_bc}" "-DOUTPUT=${cxx_inc}"
      -P "${runtime_dir}/embed.cmake"
    DEPENDS "${CMAKE_CURRENT_LIST_FILE}" "${runtime_dir}/new.cpp"
      "${runtime_dir}/embed.cmake"
    BYPRODUCTS "${cxx_bc}" WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}" VERBATIM)
  list(APPEND guest_includes "${cxx_inc}")
  set(win_cxx_bc "${CMAKE_CURRENT_BINARY_DIR}/CxxRuntimeWin${bits}.bc")
  set(win_cxx_inc "${CMAKE_CURRENT_BINARY_DIR}/CxxRuntimeWin${bits}.inc")
  add_custom_command(OUTPUT "${win_cxx_inc}"
    COMMAND "${ADAPX_CLANG}" -ffile-compilation-dir=. --target=${runtime_arch}-pc-windows-msvc
      -std=c++17 -ffreestanding -fexceptions -fsized-deallocation -fno-rtti -fno-builtin
      -fno-unroll-loops -Os -Wall -Wextra -Wpedantic -Werror -Wformat=2
      -Wshadow -Wundef -Wconversion -Wsign-conversion
      -emit-llvm -c runtime/new.cpp -o "${win_cxx_bc}"
    COMMAND "${CMAKE_COMMAND}" "-DINPUT=${win_cxx_bc}" "-DOUTPUT=${win_cxx_inc}"
      -P "${runtime_dir}/embed.cmake"
    DEPENDS "${CMAKE_CURRENT_LIST_FILE}" "${runtime_dir}/new.cpp"
      "${runtime_dir}/embed.cmake"
    BYPRODUCTS "${win_cxx_bc}" WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}" VERBATIM)
  list(APPEND guest_includes "${win_cxx_inc}")
endforeach()

include(GDPMnemonics.cmake)

add_executable(adapx-llc
  main.cpp
  AggregateLegalization.cpp
  AtomicLegalization.cpp
  BankLegalization.cpp
  CallArguments.cpp
  CallLegalization.cpp
  DispatchLegalization.cpp
  DoubleDoubleLegalization.cpp
  EndianLegalization.cpp
  ExceptionLowering.cpp
  WindowsEH.cpp
  ExtendedFloatLegalization.cpp
  FPConversionLegalization.cpp
  FPEnvironmentLegalization.cpp
  FloatLegalization.cpp
  FloatOperations.cpp
  FreestandingRuntime.cpp
  GDPAssembly.cpp
  GDPEmitter.cpp
  GCLegalization.cpp
  InlineAssembly.cpp
  IntegerLegalization.cpp
  Legalization.cpp
  Lowering.cpp
  MathRuntime.cpp
  NonlocalLegalization.cpp
  ScalableVectorLegalization.cpp
  SegmentLinker.cpp
  StackLegalization.cpp
  TailCalls.cpp
  VariadicLowering.cpp
  VectorLegalization.cpp
  ${guest_includes}
  "${math_include}"
  "${runtime_include}")
target_include_directories(adapx-llc PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
set_target_properties(adapx-llc PROPERTIES
  BUILD_RPATH_USE_ORIGIN ON
  CXX_EXTENSIONS OFF)
target_compile_features(adapx-llc PRIVATE cxx_std_17)
target_include_directories(adapx-llc SYSTEM PRIVATE ${LLVM_INCLUDE_DIRS})
if(MSVC)
  target_link_options(adapx-llc PRIVATE "/PDBALTPATH:%_PDB%")
endif()
if(CMAKE_CXX_COMPILER_ID STREQUAL "MSVC")
  set(path_map /pathmap:)
elseif(MSVC)
  set(path_map /clang:-ffile-prefix-map=)
else()
  set(path_map -ffile-prefix-map=)
endif()
target_compile_options(adapx-llc PRIVATE
  "${path_map}${CMAKE_CURRENT_SOURCE_DIR}=compiler"
  "${path_map}${CMAKE_CURRENT_BINARY_DIR}=compiler/build")
foreach(llvm_include_dir IN LISTS LLVM_INCLUDE_DIRS)
  target_compile_options(adapx-llc PRIVATE "${path_map}${llvm_include_dir}=llvm/include")
endforeach()
separate_arguments(llvm_definitions NATIVE_COMMAND "${LLVM_DEFINITIONS}")
target_compile_options(adapx-llc PRIVATE ${llvm_definitions})
if(TARGET LLVM)
  target_link_libraries(adapx-llc PRIVATE LLVM)
else()
  llvm_map_components_to_libnames(llvm_libraries BitReader CodeGen Core Coroutines IRReader Linker Passes ScalarOpts Support TransformUtils)
  target_link_libraries(adapx-llc PRIVATE ${llvm_libraries})
endif()
adapx_strict_warnings(adapx-llc)

include(CTest)
if(BUILD_TESTING)
  find_program(GPRBUILD NAMES gprbuild REQUIRED)
  find_program(LLVM_AS NAMES llvm-as HINTS "${LLVM_TOOLS_BINARY_DIR}"
    NO_DEFAULT_PATH REQUIRED)

  set(gpr_test_build "${CMAKE_CURRENT_BINARY_DIR}/gpr")
  set(test_runner
    "${gpr_test_build}/bridge/lib/adapx-compiler-test-runner${CMAKE_EXECUTABLE_SUFFIX}")
  add_custom_target(adapx-compiler-test-runner ALL
    COMMAND "${GPRBUILD}" -p -s -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/runner.gpr"
      "--relocate-build-tree=${gpr_test_build}"
      "--root-dir=${CMAKE_CURRENT_SOURCE_DIR}/.."
      -cargs "-fdebug-prefix-map=${gpr_test_build}=compiler/build/gpr"
    BYPRODUCTS "${test_runner}"
    VERBATIM)

  add_test(NAME adapx-compiler-end-to-end
    COMMAND "${CMAKE_COMMAND}"
      "-DCOMPILER=$<TARGET_FILE:adapx-llc>"
      "-DRUNNER=${test_runner}"
      "-DCLANG=${ADAPX_CLANG}"
      "-DLLVM_AS=${LLVM_AS}"
      "-DSOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}/tests"
      "-DTEST_DIR=${CMAKE_CURRENT_BINARY_DIR}/test-output"
      -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/check.cmake")
endif()
