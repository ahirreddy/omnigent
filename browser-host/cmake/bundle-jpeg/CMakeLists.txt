# Build the Mac bundle's JPEG and its notices under the bundle build directory.
cmake_minimum_required(VERSION 3.21)
project(browser_host_bundle_jpeg NONE)
include(ExternalProject)
if(POLICY CMP0135)
  cmake_policy(SET CMP0135 NEW)
endif()

set(jpeg_version 3.2.1)
ExternalProject_Add(bundle_jpeg
  URL "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/${jpeg_version}/libjpeg-turbo-${jpeg_version}.tar.gz"
  URL_HASH SHA256=c27ad72a68da151177929aa969ae773a2da5ac2af9ce946079314fdac8cece7f
  INSTALL_DIR "${CMAKE_BINARY_DIR}/stage"
  CMAKE_ARGS
    "-DCMAKE_INSTALL_PREFIX=<INSTALL_DIR>" -DCMAKE_INSTALL_LIBDIR=lib
    "-DCMAKE_OSX_DEPLOYMENT_TARGET=${CMAKE_OSX_DEPLOYMENT_TARGET}"
    "-DCMAKE_OSX_ARCHITECTURES=${CMAKE_OSX_ARCHITECTURES}"
    -DCMAKE_BUILD_TYPE=Release -DENABLE_SHARED=OFF -DENABLE_STATIC=ON
    -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF)
