/*********************************************************
* Copyright (C) 2017 Daniel Enriquez (camus_mm@hotmail.com)
* All Rights Reserved
*
* You may use, distribute and modify this code under the
* following terms:
* ** Do not claim that you wrote this software
* ** A mention would be appreciated but not needed
* ** I do not and will not provide support, this software is "as is"
* ** Enjoy, learn and share.
*********************************************************/

#ifndef T800_CONFIG_H
#define T800_CONFIG_H

#if defined(__EMSCRIPTEN__)
#ifndef OS_WEB
#define OS_WEB
#endif
#elif defined(__ANDROID__)
#ifndef OS_ANDROID
#define OS_ANDROID
#endif
#elif defined(__linux__)
#ifndef OS_LINUX
#define OS_LINUX
#endif
#elif defined(__APPLE__) && defined(__MACH__)
#ifndef OS_MAC
#define OS_MAC
#endif
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#ifndef OS_IOS
#define OS_IOS
#endif
#endif
#else
#define OS_WINDOWS
#endif

#ifndef FORCE_LOW_RES_TEXTURES
#define FORCE_LOW_RES_TEXTURES
#endif

#ifndef FORCED_FACTOR
#define FORCED_FACTOR 2
#endif

#ifndef DEBUG_DRIVER
#define DEBUG_DRIVER 0
#endif

#ifndef VDEBUG_NO_LIGHT
#define VDEBUG_NO_LIGHT 0
#endif

#ifndef VDEBUG_SIMPLE_COLOR
#define VDEBUG_SIMPLE_COLOR 0
#endif

#if VDEBUG_SIMPLE_COLOR && VDEBUG_NO_LIGHT
#undef VDEBUG_NO_LIGHT
#define VDEBUG_NO_LIGHT 0
#endif

#define OGLES20 2
#define OGLES30 3
#define OGLES31 4
#define OGL 5

#define GL_DRIVER_SELECTED OGL

#if defined(OS_WEB)
#define USING_WEBGPU_ONLY
#elif GL_DRIVER_SELECTED == OGLES20
	#define USING_OPENGL_ES20
#elif GL_DRIVER_SELECTED == OGLES30
	#define USING_OPENGL_ES30
#elif GL_DRIVER_SELECTED == OGLES31
	#define USING_OPENGL_ES31
#elif GL_DRIVER_SELECTED == OGL
	#define USING_OPENGL
#else
	#define USING_OPENGL // Default GL
#endif

#if defined(OS_LINUX) || defined(OS_MAC)
#undef USING_D3D11
#undef USING_OPENGL
#undef USING_OPENGL_ES20
#undef USING_OPENGL_ES30
#undef USING_OPENGL_ES31
#undef USING_GL_COMMON
#define USING_VULKAN_ONLY
#endif

#if defined(OS_ANDROID)
#undef USING_D3D11
#undef USING_OPENGL
#undef USING_OPENGL_ES20
#undef USING_OPENGL_ES30
#undef USING_OPENGL_ES31
#undef USING_GL_COMMON
#define USING_VULKAN_ONLY
#endif

#if defined(USING_OPENGL_ES20) || defined(USING_OPENGL_ES30)  || defined(USING_OPENGL_ES31) || defined(USING_OPENGL)
	#define USING_GL_COMMON
#endif


#define SDL 1
#define FREEGLUT 2
#define WAYLAND_NATIVE 3


#define WINDOW_MANAGER WAYLAND_NATIVE

#if defined(OS_LINUX) || defined(OS_WEB) || defined(OS_MAC)
#undef WINDOW_MANAGER
#define WINDOW_MANAGER SDL
#endif

#if WINDOW_MANAGER == SDL
#define USING_SDL
#elif WINDOW_MANAGER == FREEGLUT
#define USING_FREEGLUT
#elif WINDOW_MANAGER == WAYLAND_NATIVE
#define USING_WAYLAND_NATIVE
#else
#define USING_SDL
#endif

#ifdef OS_WINDOWS
#undef USING_FREEGLUT
#define USING_SDL
#endif

#ifdef OS_ANDROID
#undef USING_FREEGLUT
#undef USING_WAYLAND_NATIVE
#undef USING_SDL
#endif

//#define USE_HEADLESS 1
//#if USE_HEADLESS
//#define T850_HEADLESS
//#endif

#ifdef OS_WINDOWS
#ifdef T850_HEADLESS
#undef T850_HEADLESS
#endif
#endif
#endif
