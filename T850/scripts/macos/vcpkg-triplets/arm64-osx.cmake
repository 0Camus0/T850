set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_CMAKE_SYSTEM_NAME Darwin)
set(VCPKG_OSX_ARCHITECTURES arm64)
# Pin the deployment target so every packaged dylib (notably libvulkan) matches
# the executables' LC_BUILD_VERSION (macOS 14.0) instead of the host OS version.
set(VCPKG_OSX_DEPLOYMENT_TARGET 14.0)
