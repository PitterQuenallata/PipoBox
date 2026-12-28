# Compilación cruzada del motor para Windows x64 desde macOS: clang-cl + lld-link con el SDK y el CRT de xwin.
# Uso: cmake -S engine -B engine/build-win -DCMAKE_TOOLCHAIN_FILE=.../windows-x64.cmake
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR AMD64)

if(DEFINED ENV{PB_LLVM})
    set(PB_LLVM "$ENV{PB_LLVM}")
else()
    set(PB_LLVM /opt/homebrew/opt/llvm/bin)
endif()
get_filename_component(PB_SDK "${CMAKE_CURRENT_LIST_DIR}/../apps/windows/.sdk" ABSOLUTE)

set(CMAKE_C_COMPILER ${PB_LLVM}/clang-cl)
set(CMAKE_CXX_COMPILER ${PB_LLVM}/clang-cl)
set(CMAKE_C_COMPILER_TARGET x86_64-pc-windows-msvc)
set(CMAKE_CXX_COMPILER_TARGET x86_64-pc-windows-msvc)
find_program(PB_LLD lld-link HINTS /opt/homebrew/bin ${PB_LLVM} REQUIRED)
set(CMAKE_LINKER ${PB_LLD})
set(CMAKE_AR ${PB_LLVM}/llvm-lib)
set(CMAKE_RC_COMPILER ${PB_LLVM}/llvm-rc)
set(CMAKE_MT ${PB_LLVM}/llvm-mt)

# CRT estático: el cliente no instala VC++. No hay CRT de depuración en xwin.
set(CMAKE_MSVC_RUNTIME_LIBRARY MultiThreaded)
set(CMAKE_TRY_COMPILE_CONFIGURATION Release)

set(_inc "")
foreach(d crt/include sdk/include/ucrt sdk/include/um sdk/include/shared sdk/include/winrt)
    string(APPEND _inc " /imsvc \"${PB_SDK}/${d}\"")
endforeach()
set(CMAKE_C_FLAGS_INIT "${_inc}")
set(CMAKE_CXX_FLAGS_INIT "${_inc} /EHsc")
set(CMAKE_RC_FLAGS_INIT "/I \"${PB_SDK}/sdk/include/um\" /I \"${PB_SDK}/sdk/include/shared\"")
set(_lib "")
foreach(d crt/lib/x86_64 sdk/lib/um/x86_64 sdk/lib/ucrt/x86_64)
    string(APPEND _lib " /libpath:\"${PB_SDK}/${d}\"")
endforeach()
set(CMAKE_EXE_LINKER_FLAGS_INIT "${_lib}")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "${_lib}")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "${_lib}")

set(CMAKE_FIND_ROOT_PATH "${PB_SDK}")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
