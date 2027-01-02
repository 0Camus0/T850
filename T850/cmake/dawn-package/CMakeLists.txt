cmake_minimum_required(VERSION 3.21)
cmake_policy(SET CMP0091 NEW)
project(T850DawnPackage LANGUAGES CXX)
enable_testing()
add_executable(ShaderPreprocessorProbe PreprocessorProbe.cpp ../../Framework/src/utils/ShaderPreprocessor.cpp
  ../../Librerias/simplecpp/simplecpp.cpp)
target_include_directories(ShaderPreprocessorProbe PRIVATE ../../Framework/include ../../Librerias/simplecpp)
target_compile_features(ShaderPreprocessorProbe PRIVATE cxx_std_17)
target_compile_definitions(ShaderPreprocessorProbe PRIVATE _CRT_SECURE_NO_WARNINGS)
add_test(NAME ShaderPreprocessor COMMAND ShaderPreprocessorProbe)
option(T850_PREPROCESSOR_ONLY "Build portable shader preprocessing tests without Dawn" OFF)
if(T850_PREPROCESSOR_ONLY)
  return()
endif()
if(NOT MSVC OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
  message(FATAL_ERROR "T850 Dawn package probe requires 64-bit Windows MSVC (x64 or ARM64).")
endif()
if(NOT T850_DAWN_PACKAGE_ROOT)
  message(FATAL_ERROR "T850_DAWN_PACKAGE_ROOT is required.")
endif()
list(PREPEND CMAKE_PREFIX_PATH "${T850_DAWN_PACKAGE_ROOT}")
find_package(Dawn CONFIG REQUIRED)
add_executable(DawnSurfaceProbe SurfaceProbe.cpp ../../Framework/src/video/webgpu/WebGPUContext.cpp
  ../../Framework/src/utils/ShaderDiskCache.cpp ../../Framework/src/utils/ResourceLocator.cpp
  ../../Framework/src/utils/Log.cpp ../../Framework/src/debug/RuntimeTelemetry.cpp
  ../../Framework/src/core/Config.cpp)
target_include_directories(DawnSurfaceProbe PRIVATE ../../Framework/include ../../Framework "${CMAKE_CURRENT_BINARY_DIR}")
target_link_libraries(DawnSurfaceProbe PRIVATE dawn::webgpu_dawn user32)
target_compile_options(DawnSurfaceProbe PRIVATE /Zc:preprocessor)
target_compile_definitions(DawnSurfaceProbe PRIVATE T850_ENABLE_PROFILING=0)
add_executable(DawnPackageProbe Probe.cpp)
target_link_libraries(DawnPackageProbe PRIVATE dawn::webgpu_dawn)
add_executable(DawnMSBuildProbe Probe.cpp)
target_include_directories(DawnMSBuildProbe PRIVATE "${T850_DAWN_PACKAGE_ROOT}/include")
set_target_properties(DawnMSBuildProbe PROPERTIES
  VS_USER_PROPS "${CMAKE_CURRENT_BINARY_DIR}/Dawn.$(Configuration).props")
find_package(glslang CONFIG REQUIRED)
add_executable(DawnShaderProbe ShaderProbe.cpp ../../Framework/src/video/webgpu/WebGPUShaderCompiler.cpp
  ../../Framework/src/utils/ShaderDiskCache.cpp ../../Framework/src/utils/ResourceLocator.cpp
  ../../Framework/src/utils/Log.cpp)
target_sources(DawnShaderProbe PRIVATE ShaderNumerics.cpp ../../Framework/src/utils/ShaderPreprocessor.cpp
  ../../Librerias/simplecpp/simplecpp.cpp)
target_include_directories(DawnShaderProbe PRIVATE ../../Librerias/simplecpp)
target_compile_definitions(DawnShaderProbe PRIVATE _CRT_SECURE_NO_WARNINGS)
set_source_files_properties(ShaderNumerics.cpp PROPERTIES COMPILE_DEFINITIONS NOMINMAX)
target_include_directories(DawnShaderProbe PRIVATE ../../Framework/include ../../Framework
  ../../Librerias/glaze/include "${CMAKE_CURRENT_BINARY_DIR}")
target_compile_options(DawnShaderProbe PRIVATE /Zc:preprocessor)
target_link_libraries(DawnShaderProbe PRIVATE dawn::webgpu_dawn glslang::glslang
  glslang::SPIRV glslang::glslang-default-resource-limits d3dcompiler d3d11 dxgi)
foreach(target DawnPackageProbe DawnMSBuildProbe DawnShaderProbe DawnSurfaceProbe)
  set_target_properties(${target} PROPERTIES
    CXX_STANDARD 23
    CXX_STANDARD_REQUIRED YES
    MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
  add_custom_command(TARGET ${target} POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
      "${T850_DAWN_PACKAGE_ROOT}/$<$<CONFIG:Debug>:debug/>bin/dxcompiler.dll"
      "${T850_DAWN_PACKAGE_ROOT}/$<$<CONFIG:Debug>:debug/>bin/dxil.dll"
      "$<TARGET_FILE_DIR:${target}>"
    VERBATIM)
endforeach()

set(shader_directory "${CMAKE_CURRENT_SOURCE_DIR}/../../Assets/Shaders")
set(process_cache "${CMAKE_CURRENT_BINARY_DIR}/ctest-process-cache-$<CONFIG>")
add_test(NAME DawnShaderFlows COMMAND DawnShaderProbe "${shader_directory}"
  "${CMAKE_CURRENT_BINARY_DIR}/ctest-flow-cache-$<CONFIG>" flow-test)
set_tests_properties(DawnShaderFlows PROPERTIES TIMEOUT 120)
add_test(NAME DawnComputeV1 COMMAND DawnShaderProbe "${shader_directory}"
  "${CMAKE_CURRENT_BINARY_DIR}/ctest-compute-v1-cache-$<CONFIG>" compute-v1)
set_tests_properties(DawnComputeV1 PROPERTIES TIMEOUT 120)
add_test(NAME DawnShaderDefaultFlow COMMAND DawnShaderProbe "${shader_directory}"
  "${CMAKE_CURRENT_BINARY_DIR}/ctest-default-flow-cache-$<CONFIG>")
set_tests_properties(DawnShaderDefaultFlow PROPERTIES TIMEOUT 120)
add_test(NAME DawnShaderCache COMMAND DawnShaderProbe "${shader_directory}"
  "${CMAKE_CURRENT_BINARY_DIR}/ctest-cache" test)
set(T850_DAWN_PROBE_PARTS 4 CACHE STRING "Number of parallel parts for the shader permutation probe tests")
if(NOT T850_DAWN_PROBE_PARTS MATCHES "^[1-9][0-9]*$")
  message(FATAL_ERROR "T850_DAWN_PROBE_PARTS must be a positive integer, got '${T850_DAWN_PROBE_PARTS}'.")
endif()
if(T850_DAWN_PROBE_PARTS GREATER 64)
  message(FATAL_ERROR "T850_DAWN_PROBE_PARTS must be at most 64, got ${T850_DAWN_PROBE_PARTS}.")
endif()
add_test(NAME WgslVertexPermutationsRunStart COMMAND DawnShaderProbe "${shader_directory}"
  "${CMAKE_CURRENT_BINARY_DIR}/ctest-vertex-$<CONFIG>" partition-run-start)
set_tests_properties(WgslVertexPermutationsRunStart PROPERTIES FIXTURES_SETUP VertexPartitionRun TIMEOUT 120)
add_test(NAME WgslRecordedPermutationsRunStart COMMAND DawnShaderProbe "${shader_directory}"
  "${CMAKE_CURRENT_BINARY_DIR}/ctest-corpus-$<CONFIG>" partition-run-start)
set_tests_properties(WgslRecordedPermutationsRunStart PROPERTIES FIXTURES_SETUP CorpusPartitionRun TIMEOUT 120)
set(vertex_part_tests "")
set(corpus_part_tests "")
foreach(part RANGE 1 ${T850_DAWN_PROBE_PARTS})
  add_test(NAME WgslVertexPermutationsPart${part} COMMAND DawnShaderProbe "${shader_directory}"
    "${CMAKE_CURRENT_BINARY_DIR}/ctest-vertex-$<CONFIG>/part${part}" permutations ${part} ${T850_DAWN_PROBE_PARTS})
  set_tests_properties(WgslVertexPermutationsPart${part} PROPERTIES TIMEOUT 900 FIXTURES_REQUIRED VertexPartitionRun)
  list(APPEND vertex_part_tests WgslVertexPermutationsPart${part})
  add_test(NAME WgslRecordedPermutationsPart${part} COMMAND DawnShaderProbe "${shader_directory}"
    "${CMAKE_CURRENT_BINARY_DIR}/ctest-corpus-$<CONFIG>/part${part}" corpus ${part} ${T850_DAWN_PROBE_PARTS})
  set_tests_properties(WgslRecordedPermutationsPart${part} PROPERTIES TIMEOUT 900 FIXTURES_REQUIRED CorpusPartitionRun)
  list(APPEND corpus_part_tests WgslRecordedPermutationsPart${part})
endforeach()
# 900 s is more than twice the slowest expected part on the 4-core GitHub runners:
# ARM64 Debug WgslRecordedPermutations ~970 s before split/dedup, ~160-200 s per part
# after (~300 s worst with observed variance); x64 Debug ~524 s before, ~75-100 s per
# part; Release is lower in both jobs. The fixture setup tests write a random run id to a
# run-start marker before any part runs; each part reads that id at its start and writes
# run=<id> into its result file, and each Sum test checks every result carries the
# marker's run id and the counts add up.
add_test(NAME WgslVertexPermutationsSum COMMAND DawnShaderProbe "${shader_directory}"
  "${CMAKE_CURRENT_BINARY_DIR}/ctest-vertex-$<CONFIG>" permutations-sum ${T850_DAWN_PROBE_PARTS})
set_tests_properties(WgslVertexPermutationsSum PROPERTIES TIMEOUT 120)
set_property(TEST WgslVertexPermutationsSum PROPERTY DEPENDS ${vertex_part_tests})
add_test(NAME WgslRecordedPermutationsSum COMMAND DawnShaderProbe "${shader_directory}"
  "${CMAKE_CURRENT_BINARY_DIR}/ctest-corpus-$<CONFIG>" corpus-sum ${T850_DAWN_PROBE_PARTS})
set_tests_properties(WgslRecordedPermutationsSum PROPERTIES TIMEOUT 120)
set_property(TEST WgslRecordedPermutationsSum PROPERTY DEPENDS ${corpus_part_tests})
add_test(NAME WgslPartitionStaleResult COMMAND DawnShaderProbe "${shader_directory}"
  "${CMAKE_CURRENT_BINARY_DIR}/ctest-partition-stale-$<CONFIG>" partition-stale-test)
set_tests_properties(WgslPartitionStaleResult PROPERTIES TIMEOUT 120)
option(T850_SHADER_GPU_TESTS "Run hardware HLSL/WGSL differential tests" OFF)
if(T850_SHADER_GPU_TESTS)
  add_test(NAME DawnSurfaceLifecycle COMMAND DawnSurfaceProbe)
  set_tests_properties(DawnSurfaceLifecycle PROPERTIES TIMEOUT 120 LABELS GPU)
  add_test(NAME WgslGpuNumerics COMMAND DawnShaderProbe "${shader_directory}"
    "${CMAKE_CURRENT_BINARY_DIR}/ctest-gpu-cache" gpu)
  set_tests_properties(WgslGpuNumerics PROPERTIES TIMEOUT 180 LABELS GPU)
endif()
add_test(NAME DawnShaderCacheReset COMMAND ${CMAKE_COMMAND} -E rm -rf "${process_cache}")
set_tests_properties(DawnShaderCacheReset PROPERTIES FIXTURES_SETUP EmptyShaderCache)
add_test(NAME DawnShaderCold COMMAND DawnShaderProbe "${shader_directory}" "${process_cache}" cold)
set_tests_properties(DawnShaderCold PROPERTIES FIXTURES_REQUIRED EmptyShaderCache FIXTURES_SETUP WarmShaderCache)
set_property(TEST DawnShaderCold PROPERTY DEPENDS DawnShaderCacheReset)
add_test(NAME DawnShaderWarm COMMAND DawnShaderProbe "${shader_directory}" "${process_cache}" warm)
set_tests_properties(DawnShaderWarm PROPERTIES FIXTURES_REQUIRED WarmShaderCache)
set_property(TEST DawnShaderWarm PROPERTY DEPENDS DawnShaderCold)
set_tests_properties(DawnShaderCache DawnShaderCold DawnShaderWarm PROPERTIES TIMEOUT 120)