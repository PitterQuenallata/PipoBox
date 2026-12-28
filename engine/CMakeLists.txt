cmake_minimum_required(VERSION 3.22)
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()
set(CMAKE_OSX_DEPLOYMENT_TARGET 14.0 CACHE STRING "")
project(PipoBoxEngine VERSION 0.1.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

include(FetchContent)
FetchContent_Declare(JUCE
    GIT_REPOSITORY https://github.com/juce-framework/JUCE.git
    GIT_TAG e929d107f59a7d14d826236bbe66fcc4ee46fdc8) # 8.0.18-security
FetchContent_MakeAvailable(JUCE)

# Biblioteca compartida: hacia afuera solo se ve la API C de include/pipobox.h.
add_library(pipobox_engine SHARED src/Api.cpp src/Engine.cpp src/Processor.cpp)
set_target_properties(pipobox_engine PROPERTIES OUTPUT_NAME PipoBoxEngine)
if(APPLE)
    enable_language(OBJCXX)
    set_target_properties(pipobox_engine PROPERTIES INSTALL_NAME_DIR "@rpath" BUILD_WITH_INSTALL_NAME_DIR ON)
    target_link_options(pipobox_engine PRIVATE "-Wl,-exported_symbol,_pb_*") # los códecs de JUCE no salen
endif()
target_include_directories(pipobox_engine PUBLIC include PRIVATE src ../vocal-dsp)
target_compile_definitions(pipobox_engine PRIVATE
    PB_BUILDING=1 JUCE_WEB_BROWSER=0 JUCE_USE_CURL=0 JUCE_STANDALONE_APPLICATION=0 JUCE_MODAL_LOOPS_PERMITTED=0)
target_link_libraries(pipobox_engine PRIVATE
    juce::juce_audio_devices juce::juce_audio_formats juce::juce_dsp
    juce::juce_recommended_config_flags)

enable_testing()
add_executable(pipobox_tests tests/tests.cpp)
target_link_libraries(pipobox_tests PRIVATE pipobox_engine)
add_test(NAME motor COMMAND pipobox_tests)
