# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "openair")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "app.openair.openair")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the hook/build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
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
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# ciadpi, xray, usque and the engine go to bin/ next to the app. The first build downloads them
# (tools/fetch_helpers); after that the engine is recompiled whenever its Dart code changes.
set(ROOT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/..")
set(HELPERS_DIR "${ROOT_DIR}/build/helpers/linux")
if(NOT EXISTS "${HELPERS_DIR}/xray" OR NOT EXISTS "${HELPERS_DIR}/ciadpi" OR NOT EXISTS "${HELPERS_DIR}/usque")
  message(STATUS "Fetching ciadpi and xray")
  execute_process(COMMAND sh "${ROOT_DIR}/tools/fetch_helpers.sh" linux RESULT_VARIABLE FETCH_RESULT)
  if(NOT FETCH_RESULT EQUAL 0)
    message(FATAL_ERROR "Could not fetch ciadpi and xray; see the error above, or run tools/fetch_helpers.sh linux yourself")
  endif()
endif()

include("${CMAKE_CURRENT_SOURCE_DIR}/flutter/ephemeral/generated_config.cmake")
find_program(DART_EXE NAMES dart dart.bat HINTS "${FLUTTER_ROOT}/bin" REQUIRED)
file(GLOB_RECURSE ENGINE_SOURCES "${ROOT_DIR}/engine/lib/*.dart" "${ROOT_DIR}/engine/bin/*.dart")
set(ENGINE_EXE "${HELPERS_DIR}/openair-engine")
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
install(DIRECTORY "${HELPERS_DIR}/" DESTINATION "${CMAKE_INSTALL_PREFIX}/bin"
  USE_SOURCE_PERMISSIONS COMPONENT Runtime)

# openair-divert: Unblock's packet-level half (NFQUEUE), plain C with no libraries beyond libc and pthreads.
enable_language(C)
add_executable(openair_divert "${ROOT_DIR}/divert/linux.c")
set_target_properties(openair_divert PROPERTIES OUTPUT_NAME "openair-divert" C_STANDARD 11)
find_package(Threads REQUIRED)
target_link_libraries(openair_divert PRIVATE Threads::Threads)
add_dependencies(${BINARY_NAME} openair_divert)
install(TARGETS openair_divert RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}/bin" COMPONENT Runtime)

# install.sh puts the bundle in ~/.local/opt/openair and adds the launcher and icon to the app menu
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/packaging/app.openair.openair.desktop" "${ROOT_DIR}/assets/icon/openair.png"
  DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
install(PROGRAMS "${CMAKE_CURRENT_SOURCE_DIR}/packaging/install.sh" DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
