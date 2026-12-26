cmake_minimum_required(VERSION 3.16)
project(fcitx5-zword VERSION 0.1.0 LANGUAGES CXX)

# Built separately from build.zig because the addon must use the same C++
# standard library as fcitx5 itself (libstdc++ on most distributions).
#
#   zig build -Doptimize=ReleaseFast -p /usr           # libzword + dictionary
#   cmake -B build -DZWORD_PREFIX=/usr && cmake --build build && sudo cmake --install build

find_package(Fcitx5Core 5.0 REQUIRED)
include(GNUInstallDirs)
include("${FCITX_INSTALL_CMAKECONFIG_DIR}/Fcitx5Utils/Fcitx5CompilerSettings.cmake")

set(ZWORD_PREFIX "${CMAKE_CURRENT_SOURCE_DIR}/../../zig-out" CACHE PATH "Where libzword and zword.h are installed")
find_path(ZWORD_INCLUDE_DIR zword.h HINTS "${ZWORD_PREFIX}/include" REQUIRED)
find_library(ZWORD_LIBRARY NAMES libzword.a zword HINTS "${ZWORD_PREFIX}/lib" REQUIRED)
set(ZWORD_DICT_PATH "${CMAKE_INSTALL_FULL_DATADIR}/zword/zword.dict" CACHE FILEPATH "Installed dictionary path")

add_library(zword-fcitx5 MODULE zword.cpp)
set_target_properties(zword-fcitx5 PROPERTIES PREFIX "")
target_include_directories(zword-fcitx5 PRIVATE "${ZWORD_INCLUDE_DIR}")
target_compile_definitions(zword-fcitx5 PRIVATE ZWORD_DICT_PATH="${ZWORD_DICT_PATH}")
target_link_libraries(zword-fcitx5 PRIVATE Fcitx5::Core "${ZWORD_LIBRARY}")
target_link_options(zword-fcitx5 PRIVATE -Wl,--exclude-libs,ALL)

install(TARGETS zword-fcitx5 DESTINATION "${FCITX_INSTALL_LIBDIR}/fcitx5")
configure_file(zword-addon.conf.in "${CMAKE_CURRENT_BINARY_DIR}/zword.conf" @ONLY)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/zword.conf" DESTINATION "${FCITX_INSTALL_PKGDATADIR}/addon")
install(FILES zword.conf DESTINATION "${FCITX_INSTALL_PKGDATADIR}/inputmethod")

option(ENABLE_TEST "Build the test against fcitx5's test frontend" ON)
if (ENABLE_TEST)
    find_package(Fcitx5Module QUIET COMPONENTS TestFrontend)
endif()
if (ENABLE_TEST AND TARGET Fcitx5::Module::TestFrontend)
    enable_testing()
    # fcitx5's own addons (testfrontend & co.) live next to libFcitx5Core.
    get_target_property(_fcitx_core_lib Fcitx5::Core LOCATION)
    get_filename_component(_fcitx_libdir "${_fcitx_core_lib}" DIRECTORY)
    set(FCITX5_SYSTEM_ADDON_DIR "${_fcitx_libdir}/fcitx5")
    add_executable(zword-fcitx5-test test.cpp)
    target_link_libraries(zword-fcitx5-test PRIVATE Fcitx5::Core Fcitx5::Module::TestFrontend)
    target_compile_definitions(zword-fcitx5-test PRIVATE
        ADDON_BUILD_DIR="${CMAKE_CURRENT_BINARY_DIR}"
        ADDON_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}"
        FCITX5_ADDON_DIR="${FCITX5_SYSTEM_ADDON_DIR}"
        ZWORD_TEST_DICT="${ZWORD_PREFIX}/share/zword/zword.dict")
    add_test(NAME zword-fcitx5 COMMAND zword-fcitx5-test)
endif()
