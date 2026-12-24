cmake_minimum_required(VERSION 3.22.1)
project(orion_compositor C CXX)

# The native compositor's GPU image sources:
# AImageReader windows for Flutter's frame and the passthrough, bound to GL
# only once the producer's fence has signalled.
add_library(orion_compositor SHARED hw_image_source_jni.cc)
target_compile_options(orion_compositor PRIVATE -O2 -fno-exceptions)
target_link_libraries(orion_compositor android mediandk EGL GLESv2 log)
