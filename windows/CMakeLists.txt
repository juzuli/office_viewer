# The Flutter tooling requires that developers have a version of Visual Studio
# installed that includes CMake 3.14 or later. You should not increase this
# version, as doing so will cause the plugin to fail to compile for some
# customers of the plugin.
cmake_minimum_required(VERSION 3.14)

# Project-level configuration.
set(PROJECT_NAME "office_viewer")
project(${PROJECT_NAME} LANGUAGES CXX)

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# This value is used when generating builds using this plugin, so it must
# not be changed
set(PLUGIN_NAME "office_viewer_plugin")

# The PDF render backend: Windows.Data.Pdf through C++/WinRT, behind the
# Pigeon channel generated from pigeons/pdf_api.dart.
list(APPEND PLUGIN_SOURCES
  "office_viewer_plugin.cpp"
  "office_viewer_plugin.h"
  "pdf_api.g.cpp"
  "pdf_api.g.h"
  "win_pdf_backend.cpp"
  "win_pdf_backend.h"
)

# Define the plugin library target. Its name must not be changed (see comment
# on PLUGIN_NAME above).
add_library(${PLUGIN_NAME} SHARED
  "include/office_viewer/office_viewer_plugin_c_api.h"
  "office_viewer_plugin_c_api.cpp"
  ${PLUGIN_SOURCES}
)

# Apply a standard set of build settings that are configured in the
# application-level CMakeLists.txt.
apply_standard_settings(${PLUGIN_NAME})

# C++/WinRT needs C++20: below it, it falls back to <experimental/coroutine>,
# which current MSVC rejects (STL1011). The standard settings ask for C++17;
# CMake builds with the higher of the two.
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_20)

# The standard settings treat warnings as errors; the WinRT headers and the
# generated Pigeon code are not warning-clean at /W4.
target_compile_options(${PLUGIN_NAME} PRIVATE /WX- /wd4100 /wd4244 /wd4267)

# Symbols are hidden by default to reduce the chance of accidental conflicts
# between plugins. This should not be removed; any symbols that should be
# exported should be explicitly exported with the FLUTTER_PLUGIN_EXPORT macro.
set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

# Source include directories and library dependencies.
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}")
# windowsapp: the WinRT (Windows.Data.Pdf, Windows.Graphics.Imaging) runtime.
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin
  windowsapp)

# List of absolute paths to libraries that should be bundled with the plugin.
set(office_viewer_bundled_libraries
  ""
  PARENT_SCOPE
)
