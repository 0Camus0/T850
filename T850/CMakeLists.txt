cmake_minimum_required(VERSION 3.21)

cmake_policy(SET CMP0091 NEW)

project(T850 LANGUAGES C CXX)

if(APPLE)
	enable_language(OBJCXX)
endif()

set(T850_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD ${T850_CXX_STANDARD})
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
if(APPLE)
	set(CMAKE_OBJCXX_STANDARD ${T850_CXX_STANDARD})
	set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)
	set(CMAKE_OBJCXX_EXTENSIONS OFF)
endif()
if(MSVC)
	set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
endif()

option(HEADLESS "HEADLESS" OFF)

if(EMSCRIPTEN)
	include(${CMAKE_CURRENT_SOURCE_DIR}/cmake/WebBuild.cmake)
	return()
endif()

if(ANDROID)
	include(${CMAKE_CURRENT_SOURCE_DIR}/cmake/AndroidBuild.cmake)
	return()
endif()

if(WIN32 AND NOT MSVC)
	message(FATAL_ERROR "T850's Visual Studio parity CMake build requires MSVC.")
endif()

option(T850_PLATFORM_STEAM_DECK "Build the native Linux/Steam Deck Vulkan target" OFF)
option(T850_PLATFORM_MACOS "Build the native macOS SDL/Vulkan (MoltenVK) target" OFF)
option(T850_PLATFORM_IOS "Build the native iOS Metal target" OFF)
option(T850_METAL_NATIVE_ONLY "Build Metal without the HLSL->SPIR-V->MSL translator (no glslang/SPIRV-Cross/Vulkan; Apple platforms)" OFF)
option(T850_IOS_ADHOC_SIGN "Ad-hoc sign the staged iOS app bundle (codesign --sign -)" ON)
set(T850_BUILD_EDITOR_DEFAULT ON)

if(WIN32 AND (CMAKE_VS_PLATFORM_NAME STREQUAL "Win32" OR CMAKE_GENERATOR_PLATFORM STREQUAL "Win32"))
	set(T850_ARCH "x86")
	set(T850_VS_PLATFORM "Win32")
	set(T850_VCPKG_TRIPLET "x86-windows")
	set(T850_VCPKG_STATIC_TRIPLET "x86-windows-static")
elseif(WIN32 AND (CMAKE_VS_PLATFORM_NAME STREQUAL "ARM64" OR CMAKE_GENERATOR_PLATFORM STREQUAL "ARM64" OR CMAKE_SYSTEM_PROCESSOR MATCHES "^(ARM64|aarch64)$"))
	set(T850_ARCH "arm64")
	set(T850_VS_PLATFORM "ARM64")
	set(T850_VCPKG_TRIPLET "arm64-windows")
	set(T850_VCPKG_STATIC_TRIPLET "arm64-windows-static")
elseif(WIN32)
	set(T850_ARCH "x64")
	set(T850_VS_PLATFORM "x64")
	set(T850_VCPKG_TRIPLET "x64-windows")
	set(T850_VCPKG_STATIC_TRIPLET "x64-windows-static")
elseif(UNIX AND NOT APPLE AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
	set(T850_ARCH "x64")
	set(T850_VS_PLATFORM "SteamDeck")
	set(T850_VCPKG_TRIPLET "x64-linux")
	set(T850_VCPKG_STATIC_TRIPLET "x64-linux")
	set(T850_PLATFORM_STEAM_DECK ON CACHE BOOL "Build the native Linux/Steam Deck Vulkan target" FORCE)
elseif(APPLE AND CMAKE_SYSTEM_NAME STREQUAL "iOS")
	# Native iOS Metal target (device or simulator): always Metal-only and translator-free.
	if(NOT CMAKE_OSX_ARCHITECTURES)
		set(CMAKE_OSX_ARCHITECTURES "arm64" CACHE STRING "iOS architecture" FORCE)
	endif()
	if(NOT CMAKE_OSX_ARCHITECTURES STREQUAL "arm64")
		message(FATAL_ERROR "T850 iOS builds require -DCMAKE_OSX_ARCHITECTURES=arm64 (got '${CMAKE_OSX_ARCHITECTURES}').")
	endif()
	set(T850_ARCH "arm64")
	string(TOLOWER "${CMAKE_OSX_SYSROOT}" T850_IOS_SYSROOT_LOWER)
	if(T850_IOS_SYSROOT_LOWER MATCHES "iphonesimulator")
		set(T850_VS_PLATFORM "iOS-Simulator")
		set(T850_VCPKG_TRIPLET "arm64-ios-simulator")
	else()
		set(T850_VS_PLATFORM "iOS")
		set(T850_VCPKG_TRIPLET "arm64-ios")
	endif()
	set(T850_VCPKG_STATIC_TRIPLET "${T850_VCPKG_TRIPLET}")
	set(T850_PLATFORM_IOS ON CACHE BOOL "Build the native iOS Metal target" FORCE)
	set(T850_PLATFORM_MACOS ON CACHE BOOL "Build the native macOS SDL/Vulkan (MoltenVK) target" FORCE)
	set(T850_METAL_NATIVE_ONLY ON CACHE BOOL "Build Metal without the HLSL->SPIR-V->MSL translator (no glslang/SPIRV-Cross/Vulkan; Apple platforms)" FORCE)
	set(T850_BUILD_EDITOR_DEFAULT OFF)
	set(T850_BUILD_EDITOR OFF CACHE BOOL "Build T8ditor" FORCE)
elseif(APPLE AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(arm64|aarch64)$")
	set(T850_ARCH "arm64")
	# Translator-free macOS builds get their own output dirs so building one configuration
	# never overwrites the other's binary/library with different compile definitions.
	if(T850_METAL_NATIVE_ONLY)
		set(T850_VS_PLATFORM "macOS-NativeOnly")
	else()
		set(T850_VS_PLATFORM "macOS")
	endif()
	set(T850_VCPKG_TRIPLET "arm64-osx")
	set(T850_VCPKG_STATIC_TRIPLET "arm64-osx")
	set(T850_PLATFORM_MACOS ON CACHE BOOL "Build the native macOS SDL/Vulkan (MoltenVK) target" FORCE)
else()
	message(FATAL_ERROR "Unsupported T850 CMake platform. Steam Deck builds require x86_64 Linux, macOS builds require arm64 Apple Silicon; Windows builds require MSVC.")
endif()

if(T850_PLATFORM_STEAM_DECK OR T850_PLATFORM_MACOS)
	set(T850_PLATFORM_SDL_VULKAN ON)
endif()
if(T850_METAL_NATIVE_ONLY AND NOT APPLE)
	# The translator-free mode replaces the Metal fallback path; it is only implemented on Apple.
	message(STATUS "T850_METAL_NATIVE_ONLY is only supported on Apple platforms; ignoring it on ${CMAKE_SYSTEM_NAME}")
	set(T850_METAL_NATIVE_ONLY OFF)
endif()

set(T850_SOURCE_DIR ${CMAKE_CURRENT_SOURCE_DIR})
set(T850_BIN_DIR ${T850_SOURCE_DIR}/bin/${T850_VS_PLATFORM}/$<CONFIG>)
set(T850_LIB_DIR ${T850_SOURCE_DIR}/Lib/$<CONFIG>/${T850_VS_PLATFORM})
set(T850_VCPKG_ROOT ${T850_SOURCE_DIR}/Librerias/vcpkg/installed)
set(T850_VCPKG_SOURCE_DIR ${T850_SOURCE_DIR}/Librerias/vcpkg)
set(T850_VCPKG_STATIC ${T850_VCPKG_ROOT}/${T850_VCPKG_STATIC_TRIPLET})
set(T850_VCPKG_DYNAMIC ${T850_VCPKG_ROOT}/${T850_VCPKG_TRIPLET})
set(T850_SDL3_ROOT ${T850_SOURCE_DIR}/Librerias/SDL3)

set(T850_IOS_INFO_PLIST "")
if(T850_PLATFORM_IOS)
	set(T850_IOS_MIN_VERSION "${CMAKE_OSX_DEPLOYMENT_TARGET}")
	if(NOT T850_IOS_MIN_VERSION)
		set(T850_IOS_MIN_VERSION "17.0")
	endif()
	file(MAKE_DIRECTORY ${CMAKE_BINARY_DIR}/ios)
	configure_file(${T850_SOURCE_DIR}/cmake/ios/Info.plist.in ${CMAKE_BINARY_DIR}/ios/Info.plist @ONLY)
	set(T850_IOS_INFO_PLIST ${CMAKE_BINARY_DIR}/ios/Info.plist)
endif()

option(T850_BUILD_EDITOR "Build T8ditor" ${T850_BUILD_EDITOR_DEFAULT})
option(T850_AUTO_INSTALL_VCPKG_DEPS "Install T850 vcpkg dependencies during CMake configure" ON)
option(T850_BOOTSTRAP_VCPKG "Clone/bootstrap vcpkg when T850_AUTO_INSTALL_VCPKG_DEPS is enabled" ON)
option(T850_RENDER_TRACE "Enable per-frame API render tracer (writes trace.json into dump dir)" OFF)
option(T850_TRACE_GEOMETRY "When tracing, also dump VB/IB/CB raw bytes and shader input layouts (implies T850_RENDER_TRACE)" OFF)
option(T850_VULKAN_VALIDATION "Enable Vulkan validation layers and debug-utils output" OFF)
if(T850_TRACE_GEOMETRY AND NOT T850_RENDER_TRACE)
	message(STATUS "T850_TRACE_GEOMETRY requires T850_RENDER_TRACE; enabling T850_RENDER_TRACE")
	set(T850_RENDER_TRACE ON CACHE BOOL "" FORCE)
endif()

function(t850_execute_process description)
	execute_process(${ARGN} RESULT_VARIABLE T850_PROCESS_RESULT)
	if(NOT T850_PROCESS_RESULT EQUAL 0)
		message(FATAL_ERROR "${description} failed with exit code ${T850_PROCESS_RESULT}")
	endif()
endfunction()

function(t850_ensure_vcpkg)
	if(NOT T850_AUTO_INSTALL_VCPKG_DEPS)
		return()
	endif()
	if(WIN32 AND T850_ARCH STREQUAL "x64")
		t850_execute_process("Pinned Dawn vcpkg bootstrap"
			COMMAND powershell -NoProfile -ExecutionPolicy Bypass -File "${T850_SOURCE_DIR}/scripts/SetupDawn.ps1" -Mode Bootstrap)
	endif()

	if(WIN32)
		set(T850_VCPKG_EXE ${T850_VCPKG_SOURCE_DIR}/vcpkg.exe)
		set(T850_VCPKG_BOOTSTRAP bootstrap-vcpkg.bat)
	else()
		set(T850_VCPKG_EXE ${T850_VCPKG_SOURCE_DIR}/vcpkg)
		set(T850_VCPKG_BOOTSTRAP bootstrap-vcpkg.sh)
	endif()

	if(NOT EXISTS ${T850_VCPKG_EXE})
		if(NOT T850_BOOTSTRAP_VCPKG)
			message(FATAL_ERROR "vcpkg was not found at ${T850_VCPKG_EXE}. Enable T850_BOOTSTRAP_VCPKG or bootstrap vcpkg manually.")
		endif()

		if(NOT EXISTS ${T850_VCPKG_SOURCE_DIR}/${T850_VCPKG_BOOTSTRAP})
			find_package(Git QUIET)
			if(NOT Git_FOUND)
				message(FATAL_ERROR "Git is required to clone vcpkg. Install Git or clone vcpkg to ${T850_VCPKG_SOURCE_DIR} manually.")
			endif()

			file(MAKE_DIRECTORY ${T850_SOURCE_DIR}/Librerias)
			message(STATUS "Cloning vcpkg into ${T850_VCPKG_SOURCE_DIR}")
			t850_execute_process("vcpkg clone"
				COMMAND ${GIT_EXECUTABLE} clone https://github.com/microsoft/vcpkg.git ${T850_VCPKG_SOURCE_DIR})
		endif()

		message(STATUS "Bootstrapping vcpkg")
		if(WIN32)
			t850_execute_process("vcpkg bootstrap"
				COMMAND cmd /C bootstrap-vcpkg.bat -disableMetrics
				WORKING_DIRECTORY ${T850_VCPKG_SOURCE_DIR})
		else()
			t850_execute_process("vcpkg bootstrap"
				COMMAND sh bootstrap-vcpkg.sh -disableMetrics
				WORKING_DIRECTORY ${T850_VCPKG_SOURCE_DIR})
		endif()
	endif()

	if(NOT WIN32)
		if(APPLE AND T850_PLATFORM_IOS)
			# iOS overlay: the imgui port restricts its Metal binding to osx; allow ios, and
			# pin the vcpkg iOS triplets to the iphoneos/iphonesimulator SDKs + min version.
			set(T850_VCPKG_IOS_OVERLAY_DIR ${CMAKE_BINARY_DIR}/vcpkg-ios-overlays)
			file(MAKE_DIRECTORY ${T850_VCPKG_IOS_OVERLAY_DIR})
			file(COPY ${T850_VCPKG_SOURCE_DIR}/ports/imgui DESTINATION ${T850_VCPKG_IOS_OVERLAY_DIR})
			file(READ ${T850_VCPKG_IOS_OVERLAY_DIR}/imgui/vcpkg.json T850_IMGUI_PORT_JSON)
			string(REPLACE "\"supports\": \"osx\"" "\"supports\": \"osx | ios\"" T850_IMGUI_PORT_JSON "${T850_IMGUI_PORT_JSON}")
			file(WRITE ${T850_VCPKG_IOS_OVERLAY_DIR}/imgui/vcpkg.json "${T850_IMGUI_PORT_JSON}")
			set(T850_VCPKG_IOS_TRIPLET_DIR ${CMAKE_BINARY_DIR}/vcpkg-ios-triplets)
			file(MAKE_DIRECTORY ${T850_VCPKG_IOS_TRIPLET_DIR})
			set(T850_IOS_DEPLOYMENT_TARGET "${CMAKE_OSX_DEPLOYMENT_TARGET}")
			if(NOT T850_IOS_DEPLOYMENT_TARGET)
				set(T850_IOS_DEPLOYMENT_TARGET "17.0")
			endif()
			foreach(T850_IOS_TRIPLET arm64-ios arm64-ios-simulator)
				if(T850_IOS_TRIPLET STREQUAL "arm64-ios")
					set(T850_IOS_TRIPLET_SYSROOT "iphoneos")
				else()
					set(T850_IOS_TRIPLET_SYSROOT "iphonesimulator")
				endif()
				file(WRITE ${T850_VCPKG_IOS_TRIPLET_DIR}/${T850_IOS_TRIPLET}.cmake
"set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_CMAKE_SYSTEM_NAME iOS)
set(VCPKG_OSX_SYSROOT ${T850_IOS_TRIPLET_SYSROOT})
set(VCPKG_OSX_DEPLOYMENT_TARGET ${T850_IOS_DEPLOYMENT_TARGET})
")
			endforeach()
			# Classic-mode install per package: manifest mode shares --x-install-root with the
			# macOS/simulator deps and would prune the other triplets from installed/.
			message(STATUS "Installing vcpkg packages for ${T850_ARCH} (${T850_VCPKG_TRIPLET})")
			t850_execute_process("vcpkg install"
				COMMAND ${T850_VCPKG_EXE} install
					--triplet=${T850_VCPKG_TRIPLET}
					--host-triplet=arm64-osx
					--overlay-ports=${T850_VCPKG_IOS_OVERLAY_DIR}
					--overlay-triplets=${T850_VCPKG_IOS_TRIPLET_DIR}
					--no-print-usage
					"draco:${T850_VCPKG_TRIPLET}"
					"joltphysics:${T850_VCPKG_TRIPLET}"
					"recastnavigation:${T850_VCPKG_TRIPLET}"
					"sdl3[core]:${T850_VCPKG_TRIPLET}"
					"imgui[docking-experimental,metal-binding,opengl3-binding,sdl3-binding]:${T850_VCPKG_TRIPLET}"
				WORKING_DIRECTORY ${T850_VCPKG_SOURCE_DIR})
			return()
		elseif(APPLE)
			set(T850_VCPKG_MANIFEST_DIR ${CMAKE_BINARY_DIR}/vcpkg-macos-manifest)
			set(T850_VCPKG_MANIFEST_NAME "t850-macos-deps")
			set(T850_VCPKG_SDL3_FEATURES "\"vulkan\"")
			# Native Metal backend: HLSL -> SPIR-V -> MSL through SPIRV-Cross.
			set(T850_VCPKG_SPIRV_CROSS_DEP "    \"spirv-cross\",\n")
			set(T850_VCPKG_IMGUI_EXTRA_FEATURE ", \"metal-binding\"")
		else()
			set(T850_VCPKG_SPIRV_CROSS_DEP "")
			set(T850_VCPKG_IMGUI_EXTRA_FEATURE "")
			set(T850_VCPKG_MANIFEST_DIR ${CMAKE_BINARY_DIR}/vcpkg-linux-manifest)
			set(T850_VCPKG_MANIFEST_NAME "t850-steamdeck-deps")
			set(T850_VCPKG_SDL3_FEATURES "\"vulkan\", \"wayland\", \"x11\"")
		endif()
		file(MAKE_DIRECTORY ${T850_VCPKG_MANIFEST_DIR})
		set(T850_VCPKG_OVERLAY_ARGS "")
		if(NOT APPLE)
			set(T850_VCPKG_LINUX_OVERLAY_DIR ${CMAKE_BINARY_DIR}/vcpkg-linux-overlays)
			file(MAKE_DIRECTORY ${T850_VCPKG_LINUX_OVERLAY_DIR})
			file(COPY ${T850_VCPKG_SOURCE_DIR}/ports/imgui DESTINATION ${T850_VCPKG_LINUX_OVERLAY_DIR})
			file(READ ${T850_VCPKG_LINUX_OVERLAY_DIR}/imgui/vcpkg.json T850_IMGUI_PORT_JSON)
			string(REPLACE
"        \"sdl3\""
"        {
          \"name\": \"sdl3\",
          \"default-features\": false,
          \"features\": [\"vulkan\", \"wayland\", \"x11\"]
        }"
				T850_IMGUI_PORT_JSON "${T850_IMGUI_PORT_JSON}")
			file(WRITE ${T850_VCPKG_LINUX_OVERLAY_DIR}/imgui/vcpkg.json "${T850_IMGUI_PORT_JSON}")
			set(T850_VCPKG_OVERLAY_ARGS --overlay-ports=${T850_VCPKG_LINUX_OVERLAY_DIR})
		endif()
		set(T850_VCPKG_EDITOR_DEPS "")
		if(T850_BUILD_EDITOR)
			set(T850_VCPKG_EDITOR_DEPS ",\n    \"imguizmo\"")
		endif()
		file(WRITE ${T850_VCPKG_MANIFEST_DIR}/vcpkg.json
"{
  \"name\": \"${T850_VCPKG_MANIFEST_NAME}\",
  \"version-string\": \"0\",
  \"dependencies\": [
    \"draco\",
    \"glslang\",
    \"joltphysics\",
    \"recastnavigation\",
${T850_VCPKG_SPIRV_CROSS_DEP}    \"vulkan-headers\",
    \"vulkan-loader\",
    \"vulkan-memory-allocator\",
    {
      \"name\": \"sdl3\",
      \"default-features\": false,
      \"features\": [${T850_VCPKG_SDL3_FEATURES}]
    },
    {
      \"name\": \"imgui\",
      \"features\": [\"docking-experimental\", \"vulkan-binding\", \"opengl3-binding\", \"sdl3-binding\"${T850_VCPKG_IMGUI_EXTRA_FEATURE}]
    }${T850_VCPKG_EDITOR_DEPS}
  ]
}
")
		message(STATUS "Installing vcpkg packages for ${T850_ARCH} via manifest: ${T850_VCPKG_MANIFEST_DIR}")
		t850_execute_process("vcpkg install"
			COMMAND ${T850_VCPKG_EXE} install
				--x-manifest-root=${T850_VCPKG_MANIFEST_DIR}
				--x-install-root=${T850_VCPKG_SOURCE_DIR}/installed
				${T850_VCPKG_OVERLAY_ARGS}
				--triplet=${T850_VCPKG_STATIC_TRIPLET}
				--host-triplet=${T850_VCPKG_STATIC_TRIPLET}
				--no-print-usage
			WORKING_DIRECTORY ${T850_VCPKG_SOURCE_DIR})
		return()
	endif()

	if(WIN32)
		set(T850_VCPKG_PACKAGE_SPECS
			glew:${T850_VCPKG_STATIC_TRIPLET}
			angle:${T850_VCPKG_TRIPLET}
			draco:${T850_VCPKG_TRIPLET}
			draco:${T850_VCPKG_STATIC_TRIPLET}
			vulkan-headers:${T850_VCPKG_STATIC_TRIPLET}
			vulkan-loader:${T850_VCPKG_STATIC_TRIPLET}
			vulkan-memory-allocator:${T850_VCPKG_STATIC_TRIPLET}
			glslang:${T850_VCPKG_STATIC_TRIPLET})
	else()
		set(T850_VCPKG_PACKAGE_SPECS
			draco:${T850_VCPKG_STATIC_TRIPLET}
			"sdl3[core,wayland,x11]:${T850_VCPKG_STATIC_TRIPLET}"
			vulkan-headers:${T850_VCPKG_STATIC_TRIPLET}
			vulkan-loader:${T850_VCPKG_STATIC_TRIPLET}
			vulkan-memory-allocator:${T850_VCPKG_STATIC_TRIPLET}
			glslang:${T850_VCPKG_STATIC_TRIPLET})
	endif()

	list(APPEND T850_VCPKG_PACKAGE_SPECS
		joltphysics:${T850_VCPKG_STATIC_TRIPLET}
		recastnavigation:${T850_VCPKG_STATIC_TRIPLET})

	set(T850_IMGUI_HEADER ${T850_VCPKG_STATIC}/include/imgui.h)
	set(T850_IMGUI_OPENGL3_HEADER ${T850_VCPKG_STATIC}/include/imgui_impl_opengl3.h)
	set(T850_IMGUI_SDL3_HEADER ${T850_VCPKG_STATIC}/include/imgui_impl_sdl3.h)
	set(T850_IMGUI_VULKAN_HEADER ${T850_VCPKG_STATIC}/include/imgui_impl_vulkan.h)
	set(T850_IMGUI_NEEDS_REINSTALL OFF)
	if(EXISTS ${T850_IMGUI_HEADER})
		set(T850_IMGUI_REQUIRED_HEADERS
			${T850_IMGUI_OPENGL3_HEADER}
			${T850_IMGUI_SDL3_HEADER}
			${T850_IMGUI_VULKAN_HEADER})
		if(WIN32)
			list(APPEND T850_IMGUI_REQUIRED_HEADERS ${T850_VCPKG_STATIC}/include/imgui_impl_dx11.h)
			if(NOT T850_ARCH STREQUAL "x86")
				list(APPEND T850_IMGUI_REQUIRED_HEADERS ${T850_VCPKG_STATIC}/include/imgui_impl_dx12.h)
			endif()
		endif()
		foreach(T850_IMGUI_REQUIRED_HEADER IN LISTS T850_IMGUI_REQUIRED_HEADERS)
			if(NOT EXISTS ${T850_IMGUI_REQUIRED_HEADER})
				set(T850_IMGUI_NEEDS_REINSTALL ON)
			endif()
		endforeach()
	endif()

	if(EXISTS ${T850_IMGUI_HEADER} AND T850_IMGUI_NEEDS_REINSTALL)
		message(STATUS "imgui is installed without required backend features; removing it for feature reinstall")
		t850_execute_process("vcpkg remove imgui"
			COMMAND ${T850_VCPKG_EXE} remove imgui:${T850_VCPKG_STATIC_TRIPLET} --recurse
			WORKING_DIRECTORY ${T850_VCPKG_SOURCE_DIR})
	endif()

	if(WIN32)
		set(T850_IMGUI_FEATURES "docking-experimental,dx11-binding,vulkan-binding,opengl3-binding,sdl3-binding,win32-binding")
		if(NOT T850_ARCH STREQUAL "x86")
			set(T850_IMGUI_FEATURES "docking-experimental,dx11-binding,dx12-binding,vulkan-binding,opengl3-binding,sdl3-binding,win32-binding")
		endif()
		if(T850_ARCH STREQUAL "x64")
			string(APPEND T850_IMGUI_FEATURES ",webgpu-binding")
			list(APPEND T850_VCPKG_PACKAGE_SPECS "dawn[core,d3d12]:${T850_VCPKG_STATIC_TRIPLET}")
		endif()
	else()
		set(T850_IMGUI_FEATURES "docking-experimental,vulkan-binding,opengl3-binding,sdl3-binding")
	endif()

	list(APPEND T850_VCPKG_PACKAGE_SPECS
		"imgui[${T850_IMGUI_FEATURES}]:${T850_VCPKG_STATIC_TRIPLET}")

	if(T850_BUILD_EDITOR)
		list(APPEND T850_VCPKG_PACKAGE_SPECS
			imguizmo:${T850_VCPKG_STATIC_TRIPLET})
	endif()

	message(STATUS "Installing vcpkg packages for ${T850_ARCH}: ${T850_VCPKG_PACKAGE_SPECS}")
	set(T850_VCPKG_INSTALL_ARGS install --recurse)
	if(WIN32 AND T850_ARCH STREQUAL "x64")
		list(APPEND T850_VCPKG_INSTALL_ARGS --overlay-ports=${T850_SOURCE_DIR}/cmake/vcpkg-overlays)
	endif()
	if(EXISTS ${T850_SOURCE_DIR}/ports)
		list(APPEND T850_VCPKG_INSTALL_ARGS --overlay-ports=${T850_SOURCE_DIR}/ports)
	endif()
	list(APPEND T850_VCPKG_INSTALL_ARGS ${T850_VCPKG_PACKAGE_SPECS})
	t850_execute_process("vcpkg install"
		COMMAND ${T850_VCPKG_EXE} ${T850_VCPKG_INSTALL_ARGS}
		WORKING_DIRECTORY ${T850_VCPKG_SOURCE_DIR})
endfunction()

t850_ensure_vcpkg()

list(APPEND CMAKE_PREFIX_PATH ${T850_VCPKG_STATIC})
if(T850_PLATFORM_IOS)
	# CMake's iOS cross-compile mode roots find_package() in the SDK sysroot; add the
	# arm64-ios vcpkg tree so Config packages (Jolt, SDL3, draco, imgui, Recast) resolve.
	list(APPEND CMAKE_FIND_ROOT_PATH ${T850_VCPKG_STATIC})
endif()
set(CMAKE_MAP_IMPORTED_CONFIG_RELWITHDEBINFO Release)
set(CMAKE_MAP_IMPORTED_CONFIG_MINSIZEREL Release)
if(WIN32 AND T850_ARCH STREQUAL "x64")
	set(T850_DAWN_SETUP_MODE Check)
	if(T850_AUTO_INSTALL_VCPKG_DEPS)
		set(T850_DAWN_SETUP_MODE Install)
	endif()
	t850_execute_process("Required Dawn package validation"
		COMMAND powershell -NoProfile -ExecutionPolicy Bypass -File "${T850_SOURCE_DIR}/scripts/SetupDawn.ps1" -Mode ${T850_DAWN_SETUP_MODE})
	find_package(Dawn CONFIG REQUIRED)
endif()
find_package(Jolt CONFIG REQUIRED)
find_package(recastnavigation CONFIG REQUIRED)
if(T850_PLATFORM_SDL_VULKAN)
	if(NOT T850_METAL_NATIVE_ONLY)
		find_package(Vulkan REQUIRED)
		find_package(glslang CONFIG REQUIRED)
	endif()
	find_package(SDL3 CONFIG REQUIRED)
	find_package(draco CONFIG REQUIRED)
	find_package(imgui CONFIG REQUIRED)
	if(TARGET imgui::imgui)
		# vcpkg exports imgui's iOS "-framework OpenGLES" dependency as two list items
		# ("-framework;OpenGLES"), which the Ninja link rule mis-emits as "-framework -framework
		# OpenGLES"; re-join it into the single-string form CMake emits as "-framework OpenGLES".
		get_target_property(T850_IMGUI_LINK_LIBS imgui::imgui INTERFACE_LINK_LIBRARIES)
		if(T850_IMGUI_LINK_LIBS)
			string(REPLACE "-framework;OpenGLES" "-framework OpenGLES" T850_IMGUI_LINK_LIBS "${T850_IMGUI_LINK_LIBS}")
			set_target_properties(imgui::imgui PROPERTIES INTERFACE_LINK_LIBRARIES "${T850_IMGUI_LINK_LIBS}")
		endif()
	endif()
	if(T850_BUILD_EDITOR)
		find_package(imguizmo CONFIG REQUIRED)
	endif()
endif()
set_target_properties(Jolt::Jolt PROPERTIES
	MAP_IMPORTED_CONFIG_RELWITHDEBINFO Release
	MAP_IMPORTED_CONFIG_MINSIZEREL Release)
set_target_properties(
	RecastNavigation::Recast
	RecastNavigation::Detour
	RecastNavigation::DetourCrowd
	RecastNavigation::DetourTileCache
	PROPERTIES
	MAP_IMPORTED_CONFIG_RELWITHDEBINFO Release
	MAP_IMPORTED_CONFIG_MINSIZEREL Release)
set(T850_JOLT_ENABLED ON)
set(T850_RECAST_ENABLED ON)

if(WIN32)
	if(EXISTS ${T850_VCPKG_DYNAMIC}/bin/zlib1.dll)
		set(T850_ZLIB_RUNTIME_DLL ${T850_VCPKG_DYNAMIC}/bin/zlib1.dll)
	elseif(EXISTS ${T850_VCPKG_DYNAMIC}/bin/z.dll)
		set(T850_ZLIB_RUNTIME_DLL ${T850_VCPKG_DYNAMIC}/bin/z.dll)
	else()
		message(FATAL_ERROR "Could not find vcpkg zlib runtime DLL in ${T850_VCPKG_DYNAMIC}/bin")
	endif()
endif()

function(t850_apply_common target)
	set_target_properties(${target} PROPERTIES
		CXX_STANDARD ${T850_CXX_STANDARD}
		CXX_STANDARD_REQUIRED ON
		CXX_EXTENSIONS OFF)

	if(MSVC)
		target_compile_options(${target} PRIVATE /W3 /MP /FS /Zc:preprocessor)
		target_compile_definitions(${target} PRIVATE _CRT_SECURE_NO_WARNINGS GLEW_STATIC)
	else()
		target_compile_options(${target} PRIVATE -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers)
		if(APPLE)
			target_compile_definitions(${target} PRIVATE T850_PLATFORM_MACOS=1)
			if(T850_PLATFORM_IOS)
				target_compile_definitions(${target} PRIVATE T850_PLATFORM_IOS=1)
			endif()
		else()
			target_compile_definitions(${target} PRIVATE T850_STEAM_DECK=1)
		endif()
		if(T850_METAL_NATIVE_ONLY)
			target_compile_definitions(${target} PRIVATE T850_METAL_NATIVE_ONLY=1)
		endif()
	endif()

	if(T850_ARCH STREQUAL "x86")
		target_compile_definitions(${target} PRIVATE WIN32)
	endif()
endfunction()

function(t850_apply_runtime_output target)
	set_target_properties(${target} PROPERTIES
		RUNTIME_OUTPUT_DIRECTORY "${T850_BIN_DIR}"
		RUNTIME_OUTPUT_DIRECTORY_DEBUG "${T850_SOURCE_DIR}/bin/${T850_VS_PLATFORM}/Debug"
		RUNTIME_OUTPUT_DIRECTORY_RELEASE "${T850_SOURCE_DIR}/bin/${T850_VS_PLATFORM}/Release"
		RUNTIME_OUTPUT_DIRECTORY_RELWITHDEBINFO "${T850_SOURCE_DIR}/bin/${T850_VS_PLATFORM}/RelWithDebInfo"
		RUNTIME_OUTPUT_DIRECTORY_MINSIZEREL "${T850_SOURCE_DIR}/bin/${T850_VS_PLATFORM}/MinSizeRel")
endfunction()

function(t850_apply_library_output target)
	set_target_properties(${target} PROPERTIES
		ARCHIVE_OUTPUT_DIRECTORY "${T850_LIB_DIR}"
		ARCHIVE_OUTPUT_DIRECTORY_DEBUG "${T850_SOURCE_DIR}/Lib/Debug/${T850_VS_PLATFORM}"
		ARCHIVE_OUTPUT_DIRECTORY_RELEASE "${T850_SOURCE_DIR}/Lib/Release/${T850_VS_PLATFORM}"
		ARCHIVE_OUTPUT_DIRECTORY_RELWITHDEBINFO "${T850_SOURCE_DIR}/Lib/RelWithDebInfo/${T850_VS_PLATFORM}"
		ARCHIVE_OUTPUT_DIRECTORY_MINSIZEREL "${T850_SOURCE_DIR}/Lib/MinSizeRel/${T850_VS_PLATFORM}")
endfunction()

function(t850_apply_app target)
	t850_apply_common(${target})
	t850_apply_runtime_output(${target})
	target_compile_definitions(${target} PRIVATE _CONSOLE)
	if(T850_PLATFORM_IOS)
		set_target_properties(${target} PROPERTIES
			MACOSX_BUNDLE TRUE
			MACOSX_BUNDLE_INFO_PLIST "${T850_IOS_INFO_PLIST}"
			MACOSX_BUNDLE_BUNDLE_NAME "T850 DayScene"
			MACOSX_BUNDLE_GUI_IDENTIFIER "com.t850.dayscene"
			MACOSX_BUNDLE_SHORT_VERSION_STRING "1.0"
			MACOSX_BUNDLE_BUNDLE_VERSION "1")
	endif()
	target_include_directories(${target} PRIVATE
		${T850_SOURCE_DIR}/Librerias/tinyxml2/include
		${T850_SOURCE_DIR}/DayScene
		${T850_SOURCE_DIR}/Framework
		${T850_SOURCE_DIR}/Framework/include
		${T850_VCPKG_STATIC}/include
		${T850_VCPKG_DYNAMIC}/include
		${T850_SOURCE_DIR}/Librerias/stb/include)
	if(WIN32)
		target_include_directories(${target} PRIVATE ${T850_SOURCE_DIR}/Librerias/SDL3/include)
	endif()
	target_include_directories(${target} SYSTEM PRIVATE
		${T850_SOURCE_DIR}/Librerias/glaze/include)
	if(WIN32)
		if(T850_ARCH STREQUAL "x64")
			target_link_libraries(${target} PRIVATE dawn::webgpu_dawn)
		endif()
		target_link_directories(${target} PRIVATE
			${T850_SOURCE_DIR}/Librerias/tinyxml2/lib
			${T850_SOURCE_DIR}/Librerias/SDL3/lib/${T850_ARCH}
			$<$<CONFIG:Debug>:${T850_VCPKG_STATIC}/debug/lib>
			${T850_VCPKG_STATIC}/lib
			${T850_VCPKG_DYNAMIC}/lib)
		target_link_libraries(${target} PRIVATE
			Framework
			dxguid
			dxgi
			SDL3
			d3d11
			d3dcompiler
			vulkan-1
			${T850_VCPKG_DYNAMIC}/lib/draco.lib
			$<$<CONFIG:Debug>:glslangd>
			$<$<CONFIG:Debug>:SPIRVd>
			$<$<CONFIG:Debug>:glslang-default-resource-limitsd>
			$<$<NOT:$<CONFIG:Debug>>:glslang>
			$<$<NOT:$<CONFIG:Debug>>:SPIRV>
			$<$<NOT:$<CONFIG:Debug>>:glslang-default-resource-limits>)
	else()
		target_link_directories(${target} PRIVATE
			$<$<CONFIG:Debug>:${T850_VCPKG_STATIC}/debug/lib>
			${T850_VCPKG_STATIC}/lib)
		target_link_libraries(${target} PRIVATE
			Framework
			SDL3::SDL3
			draco::draco)
		if(NOT T850_METAL_NATIVE_ONLY)
			target_link_libraries(${target} PRIVATE
				Vulkan::Vulkan
				glslang::glslang
				glslang::SPIRV
				glslang::glslang-default-resource-limits)
		endif()
	endif()
endfunction()

function(t850_stage_runtime target)
	cmake_parse_arguments(ARG "COPY_DRACO" "" "" ${ARGN})

	if(T850_PLATFORM_IOS)
		# iOS app bundles are read-only and self-contained: copy the real assets into
		# DayScene.app/<Asset> instead of symlinking them (as on macOS/Linux).
		foreach(asset Shaders Models Fonts Textures Scenes Layouts)
			add_custom_command(TARGET ${target} POST_BUILD
				COMMAND ${CMAKE_COMMAND} -E copy_directory_if_different
					${T850_SOURCE_DIR}/Assets/${asset}
					$<TARGET_FILE_DIR:${target}>/${asset}
				COMMENT "Staging iOS bundle asset ${asset}"
				VERBATIM)
		endforeach()
		# The iOS bundle ships its own default configuration (not the desktop/Windows
		# launcher state in the source-root config.json); CLI arguments override it.
		add_custom_command(TARGET ${target} POST_BUILD
			COMMAND ${CMAKE_COMMAND} -E copy_if_different ${T850_SOURCE_DIR}/cmake/ios/config.json $<TARGET_FILE_DIR:${target}>
			VERBATIM)
		# Ad-hoc sign the staged bundle so it installs on simulator/device without Xcode.
		# Re-sign with a development identity for on-device deployment:
		#   codesign --force --sign "Apple Development: ..." DayScene.app
		find_program(T850_CODESIGN_EXECUTABLE codesign)
		if(T850_CODESIGN_EXECUTABLE AND T850_IOS_ADHOC_SIGN)
			add_custom_command(TARGET ${target} POST_BUILD
				COMMAND ${T850_CODESIGN_EXECUTABLE} --force --sign - $<TARGET_FILE_DIR:${target}>
				COMMENT "Ad-hoc signing iOS bundle ${target}.app"
				VERBATIM)
		endif()
		return()
	endif()

	foreach(asset Shaders Models Fonts Textures Scenes Layouts)
		add_custom_command(TARGET ${target} POST_BUILD
			COMMAND ${CMAKE_COMMAND}
				-DLINK_PATH=$<TARGET_FILE_DIR:${target}>/${asset}
				-DTARGET_PATH=${T850_SOURCE_DIR}/Assets/${asset}
				-P ${T850_SOURCE_DIR}/cmake/MakeJunction.cmake
			VERBATIM)
	endforeach()

	if(WIN32)
		if(T850_ARCH STREQUAL "x64")
			add_custom_command(TARGET ${target} POST_BUILD
				COMMAND ${CMAKE_COMMAND} -E copy_if_different
					"${T850_VCPKG_STATIC}/$<$<CONFIG:Debug>:debug/>bin/dxcompiler.dll"
					"${T850_VCPKG_STATIC}/$<$<CONFIG:Debug>:debug/>bin/dxil.dll"
					$<TARGET_FILE_DIR:${target}>
				COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:${target}>/licenses"
				VERBATIM)
			foreach(package dawn directx-dxc abseil imgui)
				add_custom_command(TARGET ${target} POST_BUILD
					COMMAND ${CMAKE_COMMAND} -E copy_if_different
						"${T850_VCPKG_STATIC}/share/${package}/copyright"
						"$<TARGET_FILE_DIR:${target}>/licenses/${package}.txt"
					VERBATIM)
			endforeach()
		endif()
		add_custom_command(TARGET ${target} POST_BUILD
			COMMAND ${CMAKE_COMMAND} -E copy_if_different ${T850_SDL3_ROOT}/lib/${T850_ARCH}/SDL3.dll $<TARGET_FILE_DIR:${target}>
			COMMAND ${CMAKE_COMMAND} -E copy_if_different ${T850_VCPKG_DYNAMIC}/bin/libEGL.dll $<TARGET_FILE_DIR:${target}>
			COMMAND ${CMAKE_COMMAND} -E copy_if_different ${T850_VCPKG_DYNAMIC}/bin/libGLESv2.dll $<TARGET_FILE_DIR:${target}>
			COMMAND ${CMAKE_COMMAND} -E copy_if_different ${T850_ZLIB_RUNTIME_DLL} $<TARGET_FILE_DIR:${target}>
			COMMAND ${CMAKE_COMMAND} -E copy_if_different ${T850_SOURCE_DIR}/config.json $<TARGET_FILE_DIR:${target}>
			VERBATIM)
	else()
		add_custom_command(TARGET ${target} POST_BUILD
			COMMAND ${CMAKE_COMMAND} -E copy_if_different ${T850_SOURCE_DIR}/config.json $<TARGET_FILE_DIR:${target}>
			VERBATIM)
	endif()

	if(WIN32 AND ARG_COPY_DRACO)
		add_custom_command(TARGET ${target} POST_BUILD
			COMMAND ${CMAKE_COMMAND} -E copy_if_different ${T850_VCPKG_DYNAMIC}/bin/draco.dll $<TARGET_FILE_DIR:${target}>
			VERBATIM)
	endif()
endfunction()

function(t850_apply_profiler_defines target)
	if(T850_VULKAN_VALIDATION)
		target_compile_definitions(${target} PRIVATE T8_VULKAN_VALIDATION)
	endif()
	if(T850_RENDER_TRACE)
		target_compile_definitions(${target} PRIVATE T850_RENDER_TRACE)
	endif()
	if(T850_TRACE_GEOMETRY)
		target_compile_definitions(${target} PRIVATE T850_TRACE_GEOMETRY)
	endif()
endfunction()

add_subdirectory(Framework)
add_subdirectory(FrameworkImGui)
add_subdirectory(DayScene)

if(T850_BUILD_EDITOR)
	add_subdirectory(T8ditor)
endif()
