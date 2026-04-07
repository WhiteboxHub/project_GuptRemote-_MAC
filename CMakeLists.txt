cmake_minimum_required(VERSION 3.20)
project(GuptRemoteMac VERSION 1.0.0 LANGUAGES CXX OBJCXX)

# ─── Language & Platform ──────────────────────────────────────────────────────
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_STANDARD 17)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)

# macOS 12+ required for ScreenCaptureKit
set(CMAKE_OSX_DEPLOYMENT_TARGET "12.0" CACHE STRING "Minimum macOS version")

# Build type
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

# ─── Compiler Flags ───────────────────────────────────────────────────────────
set(CMAKE_CXX_FLAGS_RELEASE "-O2 -DNDEBUG")
set(CMAKE_CXX_FLAGS_DEBUG   "-O0 -g -DDEBUG")

add_compile_options(-Wall -Wextra -Wpedantic)

# ─── Framework Paths (macOS system) ───────────────────────────────────────────
find_library(APPKIT_LIB          AppKit          REQUIRED)
find_library(FOUNDATION_LIB      Foundation      REQUIRED)
find_library(COREGRAPHICS_LIB    CoreGraphics    REQUIRED)
find_library(COREMEDIA_LIB       CoreMedia       REQUIRED)
find_library(COREVIDEO_LIB       CoreVideo       REQUIRED)
find_library(VIDEOTOOLBOX_LIB    VideoToolbox    REQUIRED)
find_library(METAL_LIB           Metal           REQUIRED)
find_library(METALKIT_LIB        MetalKit        REQUIRED)
find_library(SCREENCAPTUREKIT_LIB ScreenCaptureKit REQUIRED)
find_library(CARBON_LIB          Carbon          REQUIRED)

# ─── Core Library ─────────────────────────────────────────────────────────────
# All reusable components live in Core/; both targets link against it.
add_subdirectory(Core)

# ─── Targets ──────────────────────────────────────────────────────────────────
add_subdirectory(HostAgent)
add_subdirectory(ClientViewer)
