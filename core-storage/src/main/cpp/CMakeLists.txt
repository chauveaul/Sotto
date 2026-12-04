cmake_minimum_required(VERSION 3.22.1)
project(sotto_bz2 C)

set(CMAKE_C_STANDARD 11)

add_library(sotto_bz2 SHARED
    sotto_bz2_jni.c
    bzip2/blocksort.c
    bzip2/huffman.c
    bzip2/crctable.c
    bzip2/randtable.c
    bzip2/compress.c
    bzip2/decompress.c
    bzip2/bzlib.c
)

target_include_directories(sotto_bz2 PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/bzip2)
target_compile_options(sotto_bz2 PRIVATE -O3 -fvisibility=hidden -Wno-unused-parameter)
target_link_options(sotto_bz2 PRIVATE -Wl,-z,max-page-size=16384)
