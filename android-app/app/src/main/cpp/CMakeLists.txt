cmake_minimum_required(VERSION 3.22.1)

project(mobilecore_llama_bridge)

# Android instrumentation uses the debug variant, but G2D performance data
# must exercise production-equivalent optimized kernels rather than ggml -O0.
set(CMAKE_C_FLAGS_DEBUG "-O3 -g0 -DNDEBUG")
set(CMAKE_CXX_FLAGS_DEBUG "-O3 -g0 -DNDEBUG")

set(LLAMA_CPP_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../../../third_party/llama.cpp")

option(MOBILECORE_ENABLE_KLEIDIAI "Enable Arm KleidiAI CPU kernels on arm64-v8a when source/toolchain is available" ON)
option(MOBILECORE_ENABLE_VULKAN "Enable Vulkan GPU backend when Vulkan SDK/NDK shader tools are available" OFF)
set(MOBILECORE_KLEIDIAI_SRC "" CACHE PATH "Optional local path to pre-fetched Arm KleidiAI source tree")

set(MOBILECORE_KLEIDIAI_ACTIVE OFF)
if(MOBILECORE_ENABLE_KLEIDIAI AND ANDROID_ABI STREQUAL "arm64-v8a" AND EXISTS "${LLAMA_CPP_ROOT}/ggml/src/ggml-cpu/kleidiai/CMakeLists.txt")
    set(_KLEIDIAI_LOCAL_DIR "")
    if(MOBILECORE_KLEIDIAI_SRC AND EXISTS "${MOBILECORE_KLEIDIAI_SRC}/CMakeLists.txt")
        set(_KLEIDIAI_LOCAL_DIR "${MOBILECORE_KLEIDIAI_SRC}")
    elseif(EXISTS "${CMAKE_CURRENT_LIST_DIR}/../../../../third_party/kleidiai/CMakeLists.txt")
        set(_KLEIDIAI_LOCAL_DIR "${CMAKE_CURRENT_LIST_DIR}/../../../../third_party/kleidiai")
    elseif(DEFINED ENV{MOBILECORE_KLEIDIAI_SRC} AND EXISTS "$ENV{MOBILECORE_KLEIDIAI_SRC}/CMakeLists.txt")
        set(_KLEIDIAI_LOCAL_DIR "$ENV{MOBILECORE_KLEIDIAI_SRC}")
    endif()

    if(_KLEIDIAI_LOCAL_DIR)
        set(FETCHCONTENT_SOURCE_DIR_KLEIDIAI "${_KLEIDIAI_LOCAL_DIR}" CACHE PATH "" FORCE)
        set(MOBILECORE_KLEIDIAI_ACTIVE ON)
        message(STATUS "MobileCore: Arm KleidiAI enabled using local source ${_KLEIDIAI_LOCAL_DIR}")
    elseif(DEFINED ENV{MOBILECORE_ALLOW_KLEIDIAI_FETCH} AND "$ENV{MOBILECORE_ALLOW_KLEIDIAI_FETCH}" STREQUAL "1")
        set(MOBILECORE_KLEIDIAI_ACTIVE ON)
        message(STATUS "MobileCore: Arm KleidiAI enabled (FetchContent download allowed)")
    else()
        message(STATUS "MobileCore: Arm KleidiAI source not found locally (third_party/kleidiai or MOBILECORE_KLEIDIAI_SRC); falling back cleanly to standard arm64-v8a CPU kernels. Set MOBILECORE_ALLOW_KLEIDIAI_FETCH=1 to fetch v1.32.0 via CMake.")
    endif()
else()
    message(STATUS "MobileCore: Arm KleidiAI disabled (MOBILECORE_ENABLE_KLEIDIAI=${MOBILECORE_ENABLE_KLEIDIAI}, ANDROID_ABI=${ANDROID_ABI})")
endif()

set(MOBILECORE_VULKAN_ACTIVE OFF)
if(MOBILECORE_ENABLE_VULKAN)
    find_package(Vulkan QUIET)
    find_program(MOBILECORE_GLSLC_BIN glslc
        HINTS
        "${ANDROID_NDK}/shader-tools/darwin-x86_64"
        "${ANDROID_NDK}/shader-tools/darwin-arm64"
        "${ANDROID_NDK}/shader-tools/linux-x86_64"
    )
    if(Vulkan_FOUND AND MOBILECORE_GLSLC_BIN)
        set(MOBILECORE_VULKAN_ACTIVE ON)
        message(STATUS "MobileCore: Vulkan GPU backend enabled (glslc=${MOBILECORE_GLSLC_BIN})")
    else()
        message(WARNING "MobileCore: MOBILECORE_ENABLE_VULKAN=ON requested, but Vulkan_FOUND=${Vulkan_FOUND} or glslc=${MOBILECORE_GLSLC_BIN} is unavailable; falling back cleanly to CPU.")
    endif()
endif()

set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_COMMON OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_APP OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_UI OFF CACHE BOOL "" FORCE)
set(LLAMA_ALL_WARNINGS OFF CACHE BOOL "" FORCE)
set(LLAMA_ALL_WARNINGS_3RD_PARTY OFF CACHE BOOL "" FORCE)
set(GGML_ALL_WARNINGS OFF CACHE BOOL "" FORCE)
set(GGML_ALL_WARNINGS_3RD_PARTY OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_BLAS OFF CACHE BOOL "" FORCE)
set(GGML_ACCELERATE OFF CACHE BOOL "" FORCE)
set(GGML_METAL OFF CACHE BOOL "" FORCE)
set(GGML_VULKAN ${MOBILECORE_VULKAN_ACTIVE} CACHE BOOL "" FORCE)
set(GGML_CPU_KLEIDIAI ${MOBILECORE_KLEIDIAI_ACTIVE} CACHE BOOL "" FORCE)
set(MTMD_VIDEO OFF CACHE BOOL "" FORCE)
set(LLAMA_INSTALL_VERSION "0.0.0")

add_subdirectory("${LLAMA_CPP_ROOT}" "${CMAKE_CURRENT_BINARY_DIR}/llama.cpp")

# Build libmtmd itself without registering its desktop CLI/debug executables as
# Android native outputs. Android Gradle otherwise attempts to compile those
# tools, which depend on llama-common and are not part of the app runtime.
set(MTMD_ROOT "${LLAMA_CPP_ROOT}/tools/mtmd")
file(GLOB MTMD_MODEL_SOURCES CONFIGURE_DEPENDS "${MTMD_ROOT}/models/*.cpp")
add_library(
    mtmd
    STATIC
    "${MTMD_ROOT}/mtmd.cpp"
    "${MTMD_ROOT}/mtmd-audio.cpp"
    "${MTMD_ROOT}/mtmd-image.cpp"
    "${MTMD_ROOT}/mtmd-helper.cpp"
    "${MTMD_ROOT}/mtmd-helper-gen.cpp"
    "${MTMD_ROOT}/mtmd-model.cpp"
    "${MTMD_ROOT}/mtmd-subcontext.cpp"
    "${MTMD_ROOT}/mtmd-graph.cpp"
    "${LLAMA_CPP_ROOT}/vendor/hash/hash.cpp"
    "${LLAMA_CPP_ROOT}/vendor/hash/sha256/sha256.c"
    ${MTMD_MODEL_SOURCES}
)
set_target_properties(mtmd PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_compile_features(mtmd PRIVATE cxx_std_17)
target_include_directories(
    mtmd
    PUBLIC "${MTMD_ROOT}"
    PRIVATE "${LLAMA_CPP_ROOT}" "${LLAMA_CPP_ROOT}/vendor" "${LLAMA_CPP_ROOT}/vendor/hash"
)
find_package(Threads REQUIRED)
target_link_libraries(mtmd PUBLIC ggml llama PRIVATE Threads::Threads)
target_compile_options(mtmd PRIVATE -Wno-cast-qual -Wno-missing-prototypes)

add_library(
    mobilecore_llama
    SHARED
    mobilecore_llama_bridge.cpp
)

target_compile_features(mobilecore_llama PRIVATE cxx_std_17)
target_compile_definitions(
    mobilecore_llama
    PRIVATE
    MOBILECORE_USE_LLAMA_CPP=1
    MOBILECORE_KLEIDIAI_COMPILED=$<IF:$<BOOL:${MOBILECORE_KLEIDIAI_ACTIVE}>,1,0>
    MOBILECORE_VULKAN_COMPILED=$<IF:$<BOOL:${MOBILECORE_VULKAN_ACTIVE}>,1,0>
)
target_include_directories(
    mobilecore_llama
    PRIVATE
    "${LLAMA_CPP_ROOT}/tools/mtmd"
)

find_library(log-lib log)

target_link_libraries(
    mobilecore_llama
    llama
    mtmd
    ${log-lib}
)
