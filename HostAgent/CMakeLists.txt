cmake_minimum_required(VERSION 3.20)

set(HOST_SOURCES main.mm)

add_executable(HostAgent MACOSX_BUNDLE ${HOST_SOURCES})

set_target_properties(HostAgent PROPERTIES
    BUNDLE                              YES
    MACOSX_BUNDLE_BUNDLE_NAME           "GuptRemoteHost"
    MACOSX_BUNDLE_GUI_IDENTIFIER        "com.gupt.remote.host"
    MACOSX_BUNDLE_BUNDLE_VERSION        "1.0"
    MACOSX_BUNDLE_SHORT_VERSION_STRING  "1.0"
    # Entitlements are required for ScreenCaptureKit in sandboxed context
    # For development builds with Xcode, add com.apple.security.screen-recording
    XCODE_ATTRIBUTE_CODE_SIGN_ENTITLEMENTS
        "${CMAKE_CURRENT_SOURCE_DIR}/HostAgent.entitlements"
)

target_include_directories(HostAgent PRIVATE
    ${CMAKE_SOURCE_DIR}/Core
    ${CMAKE_SOURCE_DIR}/Protocol
)

target_compile_options(HostAgent PRIVATE -fobjc-arc)

target_link_libraries(HostAgent PRIVATE
    Core
    ${APPKIT_LIB}
    ${FOUNDATION_LIB}
    ${COREGRAPHICS_LIB}
    ${SCREENCAPTUREKIT_LIB}
    ${VIDEOTOOLBOX_LIB}
    ${COREMEDIA_LIB}
    ${COREVIDEO_LIB}
    ${CARBON_LIB}
)
