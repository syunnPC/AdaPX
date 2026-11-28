# SPDX-License-Identifier: Apache-2.0

# Reuse the GDP operator table, including short opcode encodings.
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${CMAKE_CURRENT_SOURCE_DIR}/../core/src/gdp_operators.adb"
  "${CMAKE_CURRENT_SOURCE_DIR}/../core/src/gdp_operators.ads")
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/../core/src/gdp_operators.ads" gdp_spec)
string(REGEX MATCH "type Operator_Id is[ 
	]+\\(([^)]+)\\)" unused "${gdp_spec}")
string(REGEX MATCHALL "[A-Za-z_][A-Za-z_0-9]*" gdp_operators "${CMAKE_MATCH_1}")
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/../core/src/gdp_operators.adb" gdp_source)
string(REGEX REPLACE "[ \n\r\t]+" " " gdp_source "${gdp_source}")
string(REGEX MATCH "Opcodes :[^;]+;" gdp_opcodes "${gdp_source}")
string(REGEX MATCHALL "[A-Za-z_]+[A-Za-z_0-9]* => \\((2#[01]+#|0), [0-9]+\\)"
  gdp_opcodes "${gdp_opcodes}")
foreach(row IN LISTS gdp_opcodes)
  string(REGEX MATCH "^([A-Za-z_0-9]+) => \\((2#([01]+)#|0), ([0-9]+)\\)" unused "${row}")
  set(name "${CMAKE_MATCH_1}")
  set(opcode "${CMAKE_MATCH_3}")
  set(length "${CMAKE_MATCH_4}")
  if(opcode STREQUAL "")
    set(opcode "0")
  endif()
  set("gdp_opcode_${name}" "0b${opcode}, ${length}")
endforeach()
string(REGEX MATCHALL
  "\\(\\(2#[01]+#, [46], [0-3], \\[[0-9, ]+\\], (True|False)\\), [A-Za-z_0-9]+, [A-Za-z_0-9]+\\)"
  gdp_classes "${gdp_source}")
set(gdp_rows "")
set(gdp_listed "")
foreach(row IN LISTS gdp_classes)
  string(REGEX MATCH
    "^\\(\\(2#([01]+)#, ([46]), ([0-3]), \\[[0-9, ]+\\], (True|False)\\), ([A-Za-z_0-9]+), ([A-Za-z_0-9]+)"
    unused "${row}")
  set(class "${CMAKE_MATCH_1}")
  set(class_bits "${CMAKE_MATCH_2}")
  set(order "${CMAKE_MATCH_3}")
  set(first "${CMAKE_MATCH_5}")
  set(last "${CMAKE_MATCH_6}")
  list(FIND gdp_operators "${first}" start)
  list(FIND gdp_operators "${last}" end)
  if(start LESS 0 OR end LESS start)
    message(FATAL_ERROR "Could not read GDP operator class ${first}..${last}")
  endif()
  foreach(index RANGE "${start}" "${end}")
    list(GET gdp_operators "${index}" name)
    string(REGEX MATCH "when ${name} +=> return \"([A-Z0-9_]+)\""
      mnemonic "${gdp_source}")
    if(mnemonic STREQUAL "" OR NOT DEFINED gdp_opcode_${name})
      message(FATAL_ERROR "Incomplete GDP instruction definition for ${name}")
    endif()
    if(name IN_LIST gdp_listed)
      message(FATAL_ERROR "Multiple GDP classes cover ${name}")
    endif()
    list(APPEND gdp_listed "${name}")
    string(APPEND gdp_rows "  {${class_bits}, 0b${class}, ${gdp_opcode_${name}}, ${order}, \"${CMAKE_MATCH_1}\"},\n")
  endforeach()
endforeach()
list(LENGTH gdp_operators gdp_count)
list(LENGTH gdp_listed gdp_read)
math(EXPR gdp_expected "${gdp_count} - 1")
if(NOT gdp_read EQUAL gdp_expected)
  message(FATAL_ERROR "Incomplete GDP operator classes")
endif()
file(CONFIGURE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/GDPMnemonics.inc"
  CONTENT "${gdp_rows}" @ONLY)
