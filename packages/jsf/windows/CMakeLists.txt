# Copyright (C) 2025 moluopro. All rights reserved.
# Github: https://github.com/moluopro

# Flutter Windows plugins are configured through CMake. JSF ships a
# prebuilt x64 DLL so users do not need a local C compiler.
# Notation: arm64 has no prebuilt DLL and is compiled from ../src, see ../NOTATION.md.
cmake_minimum_required(VERSION 3.14)

set(PROJECT_NAME "jsf")
project(${PROJECT_NAME} LANGUAGES NONE)

if(FLUTTER_TARGET_PLATFORM STREQUAL "windows-arm64")
  # QuickJS needs GCC or Clang, so it cannot be part of the MSVC build around it: it is built on the side with llvm-mingw.
  # LLVM_MINGW_ROOT (environment) names an installed copy; without it the pinned release is downloaded into the build folder.
  set(LLVM_MINGW_NAME "llvm-mingw-20261215-ucrt-aarch64")
  set(LLVM_MINGW_ROOT "$ENV{LLVM_MINGW_ROOT}")
  if(LLVM_MINGW_ROOT STREQUAL "")
    set(LLVM_MINGW_ROOT "${CMAKE_CURRENT_BINARY_DIR}/${LLVM_MINGW_NAME}")
    if(NOT EXISTS "${LLVM_MINGW_ROOT}/bin/aarch64-w64-mingw32-clang.exe")
      set(LLVM_MINGW_ARCHIVE "${CMAKE_CURRENT_BINARY_DIR}/${LLVM_MINGW_NAME}.zip")
      file(DOWNLOAD "https://github.com/mstorsjo/llvm-mingw/releases/download/20261215/${LLVM_MINGW_NAME}.zip" "${LLVM_MINGW_ARCHIVE}"
        EXPECTED_HASH SHA256=229e7ee3a76c1a8a1814691508bbd1671976262f7b63b9c260aeac3bad047bc6)
      execute_process(COMMAND ${CMAKE_COMMAND} -E tar xf "${LLVM_MINGW_ARCHIVE}" WORKING_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}"
        COMMAND_ERROR_IS_FATAL ANY)
      file(REMOVE "${LLVM_MINGW_ARCHIVE}")
    endif()
  endif()
  file(TO_CMAKE_PATH "${LLVM_MINGW_ROOT}" LLVM_MINGW_ROOT)

  set(JSF_BUILD_DIR "${CMAKE_CURRENT_BINARY_DIR}/arm64")
  # -static: the DLL must not need the toolchain's runtime DLLs
  execute_process(COMMAND ${CMAKE_COMMAND} -S "${CMAKE_CURRENT_SOURCE_DIR}/../src" -B "${JSF_BUILD_DIR}" -G "MinGW Makefiles"
      "-DCMAKE_MAKE_PROGRAM=${LLVM_MINGW_ROOT}/bin/mingw32-make.exe"
      "-DCMAKE_C_COMPILER=${LLVM_MINGW_ROOT}/bin/aarch64-w64-mingw32-clang.exe"
      -DCMAKE_BUILD_TYPE=Release
      "-DCMAKE_SHARED_LINKER_FLAGS=-static -Wl,--export-all-symbols"
      -DCMAKE_EXE_LINKER_FLAGS=-static
      -DCMAKE_C_STANDARD_LIBRARIES=-lpthread # QuickJS waits with pthreads; after the objects, or a static library is not searched
    COMMAND_ERROR_IS_FATAL ANY)
  execute_process(COMMAND ${CMAKE_COMMAND} --build "${JSF_BUILD_DIR}" --parallel COMMAND_ERROR_IS_FATAL ANY)
  set(JSF_PREBUILT_LIBRARY "${JSF_BUILD_DIR}/jsf.dll")
elseif(DEFINED FLUTTER_TARGET_PLATFORM AND NOT FLUTTER_TARGET_PLATFORM STREQUAL "windows-x64")
  message(FATAL_ERROR "JSF ships a Windows x64 DLL. The selected application architecture is ${FLUTTER_TARGET_PLATFORM}; supply a matching native build before targeting it.")
else()
  set(JSF_PREBUILT_LIBRARY "${CMAKE_CURRENT_SOURCE_DIR}/jsf.dll")
endif()

if(NOT EXISTS "${JSF_PREBUILT_LIBRARY}")
  message(FATAL_ERROR "Missing ${JSF_PREBUILT_LIBRARY}.")
endif()

set(jsf_bundled_libraries
  "${JSF_PREBUILT_LIBRARY}"
)

if(NOT CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  set(jsf_bundled_libraries
    ${jsf_bundled_libraries}
    PARENT_SCOPE
  )
endif()
