cmake_minimum_required(VERSION 3.20)

# ─── Collect all Core source files ───────────────────────────────────────────
set(CORE_SOURCES
    Networking/TcpServer.cpp
    Networking/TcpClient.cpp
    Capture/MacScreenCapture.mm
    Encoding/VideoToolboxEncoder.cpp
    Input/MacInputInjector.cpp
)

add_library(Core STATIC ${CORE_SOURCES})

target_include_directories(Core PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}      # Core/ itself
    ${CMAKE_SOURCE_DIR}/Protocol     # Protocol/MessageTypes.h
)

target_compile_options(Core PRIVATE -fobjc-arc)

target_link_libraries(Core PUBLIC
    ${APPKIT_LIB}
    ${FOUNDATION_LIB}
    ${COREGRAPHICS_LIB}
    ${COREMEDIA_LIB}
    ${COREVIDEO_LIB}
    ${VIDEOTOOLBOX_LIB}
    ${SCREENCAPTUREKIT_LIB}
)

# ApplicationServices needed for AXIsProcessTrustedWithOptions
find_library(APPSERV_LIB ApplicationServices REQUIRED)
target_link_libraries(Core PUBLIC ${APPSERV_LIB})
