cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "tunebag_device_core")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PLUGIN_NAME "tunebag_device_core_plugin")

list(APPEND PLUGIN_SOURCES
  "tunebag_device_core_plugin.cc"
  "../common/python_embed.cc"
  "../common/python_host_bridge.cc"
)

add_library(${PLUGIN_NAME} SHARED
  "${PLUGIN_SOURCES}"
)

apply_standard_settings(${PLUGIN_NAME})

set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../common")

find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

find_package(Python3 3.12 COMPONENTS Development REQUIRED)

target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)
target_link_libraries(${PLUGIN_NAME} PRIVATE Python3::Python)