# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(openair LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "OpenAir")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd4100)
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the hook/build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

# ciadpi, xray, usque and the engine go to bin/ next to the app. The first build downloads them
# (tools/fetch_helpers); after that the engine is recompiled whenever its Dart code changes.
set(ROOT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/..")
set(HELPERS_DIR "${ROOT_DIR}/build/helpers/windows")
if(NOT EXISTS "${HELPERS_DIR}/xray.exe" OR NOT EXISTS "${HELPERS_DIR}/ciadpi.exe" OR NOT EXISTS "${HELPERS_DIR}/wintun.dll"
   OR NOT EXISTS "${HELPERS_DIR}/WinDivert.dll" OR NOT EXISTS "${HELPERS_DIR}/usque.exe")
  message(STATUS "Fetching ciadpi and xray")
  execute_process(COMMAND powershell -NoProfile -ExecutionPolicy Bypass -File "${ROOT_DIR}/tools/fetch_helpers.ps1" RESULT_VARIABLE FETCH_RESULT)
  if(NOT FETCH_RESULT EQUAL 0)
    message(FATAL_ERROR "Could not fetch ciadpi and xray; see the error above, or run tools/fetch_helpers.ps1 yourself")
  endif()
endif()

include("${CMAKE_CURRENT_SOURCE_DIR}/flutter/ephemeral/generated_config.cmake")
# dart.exe itself: the dart.bat wrapper would end the build step's script after its first command
find_program(DART_EXE NAMES dart.exe HINTS "${FLUTTER_ROOT}/bin/cache/dart-sdk/bin" NO_DEFAULT_PATH REQUIRED)
file(GLOB_RECURSE ENGINE_SOURCES "${ROOT_DIR}/engine/lib/*.dart" "${ROOT_DIR}/engine/bin/*.dart")
set(ENGINE_EXE "${HELPERS_DIR}/openair-engine.exe")
add_custom_command(
  OUTPUT "${ENGINE_EXE}"
  COMMAND "${DART_EXE}" pub get
  COMMAND "${DART_EXE}" compile exe bin/openair_engine.dart -o "${ENGINE_EXE}"
  WORKING_DIRECTORY "${ROOT_DIR}/engine"
  DEPENDS ${ENGINE_SOURCES} "${ROOT_DIR}/engine/pubspec.yaml"
  COMMENT "Compiling the OpenAir engine"
  VERBATIM)
add_custom_target(openair_engine ALL DEPENDS "${ENGINE_EXE}")
add_dependencies(${BINARY_NAME} openair_engine)

# openair-divert: Unblock's packet-level half, built against the WinDivert SDK fetched above.
enable_language(C)
set(WINDIVERT_SDK "${ROOT_DIR}/build/helpers/src/windivert/WinDivert-2.2.2-A")
add_executable(openair_divert "${ROOT_DIR}/divert/windows.c")
target_include_directories(openair_divert PRIVATE "${WINDIVERT_SDK}/include")
target_link_libraries(openair_divert PRIVATE "${WINDIVERT_SDK}/x64/WinDivert.lib" ws2_32)
set_target_properties(openair_divert PROPERTIES OUTPUT_NAME "openair-divert")
add_dependencies(${BINARY_NAME} openair_divert)
install(TARGETS openair_divert RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}/bin" COMPONENT Runtime)
install(DIRECTORY "${HELPERS_DIR}/" DESTINATION "${CMAKE_INSTALL_PREFIX}/bin"
  USE_SOURCE_PERMISSIONS COMPONENT Runtime)
