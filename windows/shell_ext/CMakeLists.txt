cmake_minimum_required(VERSION 3.14)
project(OmniForgeShellExt LANGUAGES CXX)

add_library(OmniForgeShellExt SHARED
  "class_ids.h"
  "dll.cpp"
  "explorer_command.cpp"
  "explorer_command.h"
  "thumbnail_provider.cpp"
  "thumbnail_provider.h"
  "util.cpp"
  "util.h"
)

target_compile_features(OmniForgeShellExt PRIVATE cxx_std_17)
target_compile_definitions(OmniForgeShellExt PRIVATE
  "_WIN32_WINNT=0x0A00"
  "WINVER=0x0A00"
  "UNICODE"
  "_UNICODE"
  "NOMINMAX"
  "_HAS_EXCEPTIONS=0"
)
if(MSVC)
  target_compile_options(OmniForgeShellExt PRIVATE /W4 /WX /wd4100 /utf-8 /EHsc)
  target_link_options(OmniForgeShellExt PRIVATE
    "/DEF:${CMAKE_CURRENT_SOURCE_DIR}/shell_ext.def")
endif()
target_link_libraries(OmniForgeShellExt PRIVATE
  "advapi32.lib"
  "gdi32.lib"
  "ole32.lib"
  "shell32.lib"
  "shlwapi.lib"
  "user32.lib"
  "uuid.lib"
  "windowscodecs.lib"
)
set_target_properties(OmniForgeShellExt PROPERTIES
  OUTPUT_NAME "OmniForgeShellExt"
  PREFIX ""
)
