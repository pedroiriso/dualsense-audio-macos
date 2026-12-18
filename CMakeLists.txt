cmake_minimum_required(VERSION 3.24)
project(DualSenseAudio C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_OSX_ARCHITECTURES arm64 CACHE STRING "" FORCE)
# Homebrew's libopus.a is built for macOS 26; linking it into an older target only produces mismatched-version objects.
set(CMAKE_OSX_DEPLOYMENT_TARGET 26.0 CACHE STRING "" FORCE)
add_compile_options(-Wall -Wextra -Wno-unused-parameter)

# Opus is linked statically so the driver bundle has no Homebrew runtime dependency.
find_path(OPUS_INCLUDE_DIR opus.h HINTS /opt/homebrew/opt/opus/include/opus REQUIRED)
find_library(OPUS_STATIC_LIB NAMES libopus.a HINTS /opt/homebrew/opt/opus/lib REQUIRED)

find_library(IOKIT IOKit REQUIRED)
find_library(COREFOUNDATION CoreFoundation REQUIRED)
find_library(COREAUDIO CoreAudio REQUIRED)

# Shared: position-independent shared-memory rings, real-time plug-in port, XPC contract. No IOKit, no Opus.
file(GLOB SHARED_SOURCES CONFIGURE_DEPENDS ${CMAKE_SOURCE_DIR}/src/shared/*.c)
add_library(ds5shared STATIC ${SHARED_SOURCES})
target_include_directories(ds5shared PUBLIC ${CMAKE_SOURCE_DIR}/src/shared ${CMAKE_SOURCE_DIR}/src/engine)
set_target_properties(ds5shared PROPERTIES POSITION_INDEPENDENT_CODE ON)

# Engine: HID link, report protocol, Opus, pacing. Used by the helper daemon and the CLI.
file(GLOB ENGINE_SOURCES CONFIGURE_DEPENDS ${CMAKE_SOURCE_DIR}/src/engine/*.c)
add_library(ds5engine STATIC ${ENGINE_SOURCES})
target_include_directories(ds5engine PUBLIC ${CMAKE_SOURCE_DIR}/src/engine ${OPUS_INCLUDE_DIR})
target_link_libraries(ds5engine PUBLIC ds5shared ${OPUS_STATIC_LIB} ${IOKIT} ${COREFOUNDATION})
set_target_properties(ds5engine PROPERTIES POSITION_INDEPENDENT_CODE ON)

# Root helper daemon owning the DualSense (coreaudiod's _coreaudiod user may not open HID devices).
file(GLOB DAEMON_SOURCES CONFIGURE_DEPENDS ${CMAKE_SOURCE_DIR}/src/daemon/*.c)
add_executable(ds5audiod ${DAEMON_SOURCES})
target_link_libraries(ds5audiod PRIVATE ds5engine)

# CoreAudio HAL AudioServerPlugIn bundle: DualSenseAudio.driver (talks to ds5audiod over XPC + shared memory)
file(GLOB PLUGIN_SOURCES CONFIGURE_DEPENDS ${CMAKE_SOURCE_DIR}/src/plugin/*.c)
add_library(DualSenseAudio MODULE ${PLUGIN_SOURCES})
target_link_libraries(DualSenseAudio PRIVATE ds5shared ${COREAUDIO} ${COREFOUNDATION})
set_target_properties(DualSenseAudio PROPERTIES
    BUNDLE TRUE
    BUNDLE_EXTENSION driver
    MACOSX_BUNDLE_INFO_PLIST ${CMAKE_SOURCE_DIR}/src/plugin/Info.plist.in
    MACOSX_BUNDLE_BUNDLE_NAME DualSenseAudio
    MACOSX_BUNDLE_GUI_IDENTIFIER com.psgrok.DualSenseAudio)
add_custom_command(TARGET DualSenseAudio POST_BUILD
    COMMAND codesign --force --sign - $<TARGET_BUNDLE_DIR:DualSenseAudio>
    VERBATIM)

# Diagnostics CLI driving the same engine without CoreAudio.
file(GLOB CLI_SOURCES CONFIGURE_DEPENDS ${CMAKE_SOURCE_DIR}/src/cli/*.c)
add_executable(ds5audio ${CLI_SOURCES})
target_link_libraries(ds5audio PRIVATE ds5engine)

# Native menu bar controller. Built with the Command Line Tools Swift compiler,
# so the project does not require a full Xcode installation.
add_custom_command(
    OUTPUT "${CMAKE_BINARY_DIR}/DualSense Audio.app/Contents/MacOS/DualSense Audio"
    COMMAND "${CMAKE_SOURCE_DIR}/scripts/build-app.sh"
    DEPENDS "${CMAKE_SOURCE_DIR}/app/DualSenseAudioApp.swift"
            "${CMAKE_SOURCE_DIR}/app/Info.plist"
            "${CMAKE_SOURCE_DIR}/scripts/build-app.sh"
    VERBATIM)
add_custom_target(DualSenseAudioApp ALL
    DEPENDS "${CMAKE_BINARY_DIR}/DualSense Audio.app/Contents/MacOS/DualSense Audio")
