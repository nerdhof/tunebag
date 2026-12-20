cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "tunebag_device_core")
project(${PROJECT_NAME} LANGUAGES C CXX)

set(PLUGIN_NAME "tunebag_device_core_plugin")

set(TUNEBAG_CORE_LIB_PATH "$ENV{TUNEBAG_CORE_LIB}")

list(APPEND PLUGIN_SOURCES
  "tunebag_device_core_plugin.cpp"
  "tunebag_device_core_plugin_c_api.cpp"
  "lan_discovery_dnssd.cpp"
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
target_compile_definitions(${PLUGIN_NAME} PRIVATE
  FLUTTER_PLUGIN_IMPL
  _CRT_SECURE_NO_WARNINGS
  _WINSOCK_DEPRECATED_NO_WARNINGS)

target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../common")

find_package(Python3 3.12 COMPONENTS Development REQUIRED)

target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin)
target_link_libraries(${PLUGIN_NAME} PRIVATE Python3::Python)
target_link_libraries(${PLUGIN_NAME} PRIVATE dnsapi)

# Bundled next to the runner (.exe); Flutter copies listed DLLs into Release/.
set(tunebag_device_core_bundled_libraries "" PARENT_SCOPE)

if(NOT TUNEBAG_CORE_LIB_PATH STREQUAL "")
  # TUNEBAG_CORE_LIB is the import lib (.lib / .dll.a) when available; runtime DLL via TUNEBAG_CORE_DLL.
  target_link_libraries(${PLUGIN_NAME} PRIVATE "${TUNEBAG_CORE_LIB_PATH}")
  set(TUNEBAG_CORE_DLL_PATH "$ENV{TUNEBAG_CORE_DLL}")
  if(TUNEBAG_CORE_DLL_PATH STREQUAL "")
    # Same stem as the link path with .dll, or the link path if it already is a DLL.
    get_filename_component(_core_ext "${TUNEBAG_CORE_LIB_PATH}" EXT)
    if(_core_ext STREQUAL ".dll")
      set(TUNEBAG_CORE_DLL_PATH "${TUNEBAG_CORE_LIB_PATH}")
    else()
      get_filename_component(_core_dir "${TUNEBAG_CORE_LIB_PATH}" DIRECTORY)
      set(TUNEBAG_CORE_DLL_PATH "${_core_dir}/tunebag_core.dll")
    endif()
  endif()
  if(EXISTS "${TUNEBAG_CORE_DLL_PATH}")
    set(tunebag_device_core_bundled_libraries
      "${TUNEBAG_CORE_DLL_PATH}"
      PARENT_SCOPE)
  endif()
endif()
