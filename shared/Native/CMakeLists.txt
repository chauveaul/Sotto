cmake_minimum_required(VERSION 3.22)
project(sotto_llama LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

set(LLAMA_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../third_party/llama.cpp" CACHE PATH "llama.cpp checkout")
if(NOT EXISTS "${LLAMA_DIR}/CMakeLists.txt")
    message(FATAL_ERROR "llama.cpp not found at ${LLAMA_DIR}")
endif()
option(SOTTO_VULKAN "Linux: also build the Vulkan GPU backend" OFF)

set(LLAMA_BUILD_COMMON OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(LLAMA_CURL OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_LLAMAFILE OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
if(APPLE)
    set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
    set(GGML_METAL ON CACHE BOOL "" FORCE)
    set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "" FORCE)
    set(GGML_ACCELERATE ON CACHE BOOL "" FORCE)
    set(GGML_BLAS ON CACHE BOOL "" FORCE)
    set(GGML_BLAS_VENDOR "Apple" CACHE STRING "" FORCE)
    # Linked in statically, so nothing of it is installed.
    set(SOTTO_EXCLUDE EXCLUDE_FROM_ALL)
else()
    # One CPU backend per processor generation, picked when the model loads: fast on
    # new processors, and still running on old ones.
    set(BUILD_SHARED_LIBS ON CACHE BOOL "" FORCE)
    set(GGML_BACKEND_DL ON CACHE BOOL "" FORCE)
    set(GGML_CPU_ALL_VARIANTS ON CACHE BOOL "" FORCE)
    set(GGML_BLAS OFF CACHE BOOL "" FORCE)
    set(GGML_VULKAN ${SOTTO_VULKAN} CACHE BOOL "" FORCE)
    # The libraries find each other in their own folder.
    set(CMAKE_INSTALL_RPATH "$ORIGIN")
endif()

add_subdirectory("${LLAMA_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/llama_build" ${SOTTO_EXCLUDE})

add_library(sotto_llama SHARED sotto_llama.cpp)
target_include_directories(sotto_llama PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${LLAMA_DIR}/include"
    "${LLAMA_DIR}/ggml/include"
)
target_link_libraries(sotto_llama PRIVATE llama)
if(APPLE)
    set_target_properties(sotto_llama PROPERTIES
        INSTALL_NAME_DIR "@rpath"
        BUILD_WITH_INSTALL_RPATH ON
    )
else()
    target_compile_definitions(sotto_llama PRIVATE SOTTO_LOAD_BACKENDS)
    target_link_libraries(sotto_llama PRIVATE ggml ${CMAKE_DL_LIBS})
    install(TARGETS sotto_llama LIBRARY DESTINATION lib)
endif()
