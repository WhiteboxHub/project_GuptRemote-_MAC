cmake_minimum_required(VERSION 3.20)

set(CLIENT_SOURCES main.mm)

add_executable(ClientViewer MACOSX_BUNDLE ${CLIENT_SOURCES})

set_target_properties(ClientViewer PROPERTIES
    BUNDLE                              YES
    MACOSX_BUNDLE_BUNDLE_NAME           "GuptRemoteClient"
    MACOSX_BUNDLE_GUI_IDENTIFIER        "com.gupt.remote.client"
    MACOSX_BUNDLE_BUNDLE_VERSION        "1.0"
    MACOSX_BUNDLE_SHORT_VERSION_STRING  "1.0"
)

target_include_directories(ClientViewer PRIVATE
    ${CMAKE_SOURCE_DIR}/Core
    ${CMAKE_SOURCE_DIR}/Protocol
)

target_compile_options(ClientViewer PRIVATE -fobjc-arc)

target_link_libraries(ClientViewer PRIVATE
    Core
    ${APPKIT_LIB}
    ${FOUNDATION_LIB}
    ${METAL_LIB}
    ${METALKIT_LIB}
    ${VIDEOTOOLBOX_LIB}
    ${COREMEDIA_LIB}
    ${COREVIDEO_LIB}
    ${COREGRAPHICS_LIB}
    ${CARBON_LIB}
)
