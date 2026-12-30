project(FrameworkImGui LANGUAGES CXX)

add_library(FrameworkImGui STATIC
  src/ImGuiSystem.cpp
  src/ImGuiRendererBackend.cpp
  src/ImGuiD3D11Backend.cpp
  src/ImGuiD3D12Backend.cpp
  src/ImGuiOpenGLBackend.cpp
  src/ImGuiWebGPUBackend.cpp
  src/DevGuiContext.cpp
  src/RagdollEditorGui.cpp)

if(NOT EMSCRIPTEN AND NOT T850_METAL_NATIVE_ONLY)
  target_sources(FrameworkImGui PRIVATE src/ImGuiVulkanBackend.cpp)
endif()
if(APPLE)
  target_sources(FrameworkImGui PRIVATE src/ImGuiMetalBackend.mm)
  set_source_files_properties(src/ImGuiMetalBackend.mm PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
endif()

t850_apply_common(FrameworkImGui)
t850_apply_library_output(FrameworkImGui)

set_target_properties(FrameworkImGui PROPERTIES DEBUG_POSTFIX d)
target_compile_definitions(FrameworkImGui PRIVATE _LIB)

target_include_directories(FrameworkImGui PUBLIC
  ${CMAKE_CURRENT_SOURCE_DIR}/include
  ${T850_SOURCE_DIR}/Framework
  ${T850_SOURCE_DIR}/Framework/include
  ${T850_VCPKG_STATIC}/include
  ${T850_VCPKG_DYNAMIC}/include)

if(WIN32)
  target_include_directories(FrameworkImGui PUBLIC ${T850_SOURCE_DIR}/Librerias/SDL3/include)
  target_link_libraries(FrameworkImGui PUBLIC
    Framework
    $<$<CONFIG:Debug>:imguid>
    $<$<NOT:$<CONFIG:Debug>>:imgui>)
else()
  target_link_libraries(FrameworkImGui PUBLIC
    Framework
    imgui::imgui)
endif()

install(TARGETS FrameworkImGui DESTINATION Lib)