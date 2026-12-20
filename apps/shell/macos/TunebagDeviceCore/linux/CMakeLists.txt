cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "tunebag_device_core")
project(${PROJECT_NAME} LANGUAGES C CXX)

set(PLUGIN_NAME "tunebag_device_core_plugin")

set(TUNEBAG_CORE_LIB_PATH "$ENV{TUNEBAG_CORE_LIB}")

list(APPEND PLUGIN_SOURCES
  "tunebag_device_core_plugin.cc"
  "lan_discovery_avahi.cc"
  "../common/python_embed.cc"
  "../common/python_host_bridge.cc"
  "../common/rust_host_bridge.cc"
  "../common/device_core_backend.cc"
  "../common/lan_discovery_json.cc"
)

if(TUNEBAG_CORE_LIB_PATH STREQUAL "")
  list(APPEND PLUGIN_SOURCES "../common/rust_host_stubs.c")
endif()

add_library(${PLUGIN_NAME} SHARED
  "${PLUGIN_SOURCES}"
)

apply_standard_settings(${PLUGIN_NAME})

set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
# Host python headers treat Py_* deprecations as errors under -Werror.
target_compile_options(${PLUGIN_NAME} PRIVATE -Wno-deprecated-declarations)

target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../common")

find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)
pkg_check_modules(AVAHI REQUIRED IMPORTED_TARGET avahi-client)

find_package(Python3 3.12 COMPONENTS Development REQUIRED)

target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::AVAHI)
target_link_libraries(${PLUGIN_NAME} PRIVATE Python3::Python)

# List for Flutter's linux plugin bundling (copied into bundle/lib/).
set(tunebag_device_core_bundled_libraries "" PARENT_SCOPE)

if(NOT TUNEBAG_CORE_LIB_PATH STREQUAL "")
  target_link_libraries(${PLUGIN_NAME} PRIVATE "${TUNEBAG_CORE_LIB_PATH}")
  # Keep .so next to the runner via RPATH $ORIGIN
  set_target_properties(${PLUGIN_NAME} PROPERTIES
    BUILD_RPATH "$ORIGIN"
    INSTALL_RPATH "$ORIGIN")
  set(tunebag_device_core_bundled_libraries
    "${TUNEBAG_CORE_LIB_PATH}"
    PARENT_SCOPE)
endif()
