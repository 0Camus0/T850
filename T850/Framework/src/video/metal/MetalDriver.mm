/*********************************************************
* T850 Engine — Metal Backend
* MetalDriver.mm: native Metal driver (device, frame lifecycle, RTs,
* textures, buffers, shaders/pipelines, draws, readback).
*********************************************************/

#include <pch.h>
#include <video/metal/MetalDriver.h>

#if defined(OS_MAC)

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <SDL3/SDL.h>
#include <SDL3/SDL_metal.h>

#include <utils/Log.h>
#include <utils/cil.h>
#include <utils/ResourceLocator.h>
#include <utils/RuntimeProfile.h>
#include <core/Config.h>
#include <debug/Profiler.h>
#include <debug/RuntimeTelemetry.h>
#include <debug/RenderTrace.h>
#if T850_ENABLE_GPU_PROFILING
#include <debug/GpuTimestampProfiler.h>
#endif

#include <algorithm>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <fstream>
#include <limits>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace t850 {

extern Device*        T8Device;
extern DeviceContext* T8DeviceContext;

using MTLDeviceRef = id<MTLDevice>;
using MTLBufferRef = id<MTLBuffer>;
using MTLTextureRef = id<MTLTexture>;
using MTLSamplerStateRef = id<MTLSamplerState>;
using MTLCommandBufferRef = id<MTLCommandBuffer>;
using MTLRenderEncoderRef = id<MTLRenderCommandEncoder>;
using MTLBlitEncoderRef = id<MTLBlitCommandEncoder>;

// ══════════════════════════════════════════════════════
//  Small helpers
// ══════════════════════════════════════════════════════

// Remembers which resources the live encoder already marked with useResource.
class EncoderResourceSet {
public:
  void Reset() { ++m_generation; m_count = 0; }
  // Returns true when the resource still has to be marked for this usage. A full table only
  // costs a repeated call.
  bool Add(const void* resource, uint32_t usage) {
    uint32_t i = (static_cast<uint32_t>(reinterpret_cast<uintptr_t>(resource) >> 4) * 2654435761u) & (kSize - 1);
    for (uint32_t probe = 0; probe < kMaxProbes; ++probe, i = (i + 1) & (kSize - 1)) {
      Entry& e = m_entries[i];
      if (e.generation != m_generation) {
        if (m_count >= kSize * 3 / 4) return true;
        e = {resource, m_generation, usage};
        ++m_count;
        return true;
      }
      if (e.resource == resource) {
        if ((e.usage & usage) == usage) return false;
        e.usage |= usage;
        return true;
      }
    }
    return true;
  }

private:
  static constexpr uint32_t kSize = 512;  // power of two
  static constexpr uint32_t kMaxProbes = 16;
  struct Entry { const void* resource = nullptr; uint32_t generation = 0; uint32_t usage = 0; };
  Entry m_entries[kSize];
  uint32_t m_generation = 1;
  uint32_t m_count = 0;
};

static inline uint32_t MetalAlignUp(uint32_t v, uint32_t a) { return (v + a - 1u) & ~(a - 1u); }
static inline void* RetainObj(id obj) { return obj ? (__bridge_retained void*)obj : nullptr; }
static inline void ReleaseObj(void*& p) {
  if (p) { id obj = (__bridge_transfer id)p; (void)obj; p = nullptr; }
}
static inline id<MTLBuffer> AsBuf(void* p) { return (__bridge id<MTLBuffer>)p; }
static inline id<MTLTexture> AsTex(void* p) { return (__bridge id<MTLTexture>)p; }
static inline id<MTLSamplerState> AsSampler(void* p) { return (__bridge id<MTLSamplerState>)p; }

static uint32_t CalculateFullMipCount(uint32_t width, uint32_t height) {
  uint32_t levels = 1;
  while (width > 1 || height > 1) {
    width = width > 1 ? (width >> 1) : 1;
    height = height > 1 ? (height >> 1) : 1;
    ++levels;
  }
  return levels;
}

// CPU mip chain generator mirroring VulkanTexture.cpp (alpha-weighted for RGBA, box filter otherwise).
static void GenerateMipChain8(const unsigned char* src, uint32_t width, uint32_t height,
                              uint32_t faceCount, uint32_t bytesPerPixel,
                              std::vector<unsigned char>& outData) {
  const uint32_t mipCount = CalculateFullMipCount(width, height);
  size_t totalBytes = 0;
  for (uint32_t face = 0; face < faceCount; ++face) {
    uint32_t mipW = width, mipH = height;
    for (uint32_t mip = 0; mip < mipCount; ++mip) {
      totalBytes += static_cast<size_t>(mipW) * mipH * bytesPerPixel;
      mipW = mipW > 1 ? (mipW >> 1) : 1;
      mipH = mipH > 1 ? (mipH >> 1) : 1;
    }
  }
  outData.assign(totalBytes, 0);
  size_t dstOffset = 0;
  const size_t baseFaceBytes = static_cast<size_t>(width) * height * bytesPerPixel;
  for (uint32_t face = 0; face < faceCount; ++face) {
    uint32_t prevW = width, prevH = height;
    const unsigned char* prev = src + static_cast<size_t>(face) * baseFaceBytes;
    size_t prevOffset = dstOffset;
    memcpy(outData.data() + dstOffset, prev, baseFaceBytes);
    dstOffset += baseFaceBytes;
    for (uint32_t mip = 1; mip < mipCount; ++mip) {
      uint32_t mipW = prevW > 1 ? (prevW >> 1) : 1;
      uint32_t mipH = prevH > 1 ? (prevH >> 1) : 1;
      unsigned char* dst = outData.data() + dstOffset;
      const unsigned char* srcMip = outData.data() + prevOffset;
      for (uint32_t y = 0; y < mipH; ++y) {
        for (uint32_t x = 0; x < mipW; ++x) {
          uint32_t sx0 = x * 2, sy0 = y * 2;
          uint32_t sx1 = (sx0 + 1 < prevW) ? sx0 + 1 : sx0;
          uint32_t sy1 = (sy0 + 1 < prevH) ? sy0 + 1 : sy0;
          size_t d = (static_cast<size_t>(y) * mipW + x) * bytesPerPixel;
          size_t i00 = (static_cast<size_t>(sy0) * prevW + sx0) * bytesPerPixel;
          size_t i10 = (static_cast<size_t>(sy0) * prevW + sx1) * bytesPerPixel;
          size_t i01 = (static_cast<size_t>(sy1) * prevW + sx0) * bytesPerPixel;
          size_t i11 = (static_cast<size_t>(sy1) * prevW + sx1) * bytesPerPixel;
          if (bytesPerPixel == 4) {
            uint32_t a00 = srcMip[i00 + 3], a10 = srcMip[i10 + 3], a01 = srcMip[i01 + 3], a11 = srcMip[i11 + 3];
            uint32_t aSum = a00 + a10 + a01 + a11;
            dst[d + 3] = static_cast<unsigned char>((aSum + 2) / 4);
            if (aSum > 0) {
              for (uint32_t c = 0; c < 3; ++c) {
                uint32_t w = srcMip[i00 + c] * a00 + srcMip[i10 + c] * a10 + srcMip[i01 + c] * a01 + srcMip[i11 + c] * a11;
                dst[d + c] = static_cast<unsigned char>((w + aSum / 2) / aSum);
              }
            } else { dst[d] = dst[d + 1] = dst[d + 2] = 0; }
          } else {
            for (uint32_t c = 0; c < bytesPerPixel; ++c) {
              uint32_t acc = srcMip[i00 + c] + srcMip[i10 + c] + srcMip[i01 + c] + srcMip[i11 + c];
              dst[d + c] = static_cast<unsigned char>((acc + 2) / 4);
            }
          }
        }
      }
      prevOffset = dstOffset;
      prevW = mipW; prevH = mipH;
      dstOffset += static_cast<size_t>(mipW) * mipH * bytesPerPixel;
    }
  }
}

static inline float HalfToFloat(uint16_t h) {
  uint32_t sign = (h >> 15) & 1, exp = (h >> 10) & 0x1F, mant = h & 0x3FF;
  if (exp == 0) return sign ? -0.0f : 0.0f;
  if (exp == 31) return sign ? -1e30f : 1e30f;
  float f = ((float)mant / 1024.0f + 1.0f) * ldexpf(1.0f, (int)exp - 15);
  return sign ? -f : f;
}

// IEEE 754 binary16 conversion (round-to-nearest-even; inf and NaN preserved).
static inline uint16_t FloatToHalf(float value) {
  uint32_t bits = 0;
  std::memcpy(&bits, &value, sizeof(bits));
  const uint32_t sign = (bits >> 16) & 0x8000u;
  const uint32_t exponent = (bits >> 23) & 0xFFu;
  const uint32_t mantissa = bits & 0x7FFFFFu;
  if (exponent == 0xFFu) {
    if (mantissa != 0) return static_cast<uint16_t>(sign | 0x7E00u | (mantissa >> 13));
    return static_cast<uint16_t>(sign | 0x7C00u);
  }
  const int32_t halfExp = static_cast<int32_t>(exponent) - 127 + 15;
  if (halfExp >= 31) return static_cast<uint16_t>(sign | 0x7C00u);
  if (halfExp <= 0) {
    if (halfExp < -10) return static_cast<uint16_t>(sign);
    const uint32_t m = mantissa | 0x800000u;
    const uint32_t shift = static_cast<uint32_t>(14 - halfExp);
    uint32_t half = m >> shift;
    const uint32_t rem = m & ((1u << shift) - 1u);
    const uint32_t halfway = 1u << (shift - 1u);
    if (rem > halfway || (rem == halfway && (half & 1u))) ++half;
    return static_cast<uint16_t>(sign | half);
  }
  uint32_t half = (static_cast<uint32_t>(halfExp) << 10) | (mantissa >> 13);
  const uint32_t rem = mantissa & 0x1FFFu;
  if (rem > 0x1000u || (rem == 0x1000u && (half & 1u))) ++half;
  return static_cast<uint16_t>(sign | half);
}

static inline uint32_t MipExtent(uint32_t base, uint32_t mip) {
  return std::max(1u, base >> std::min(mip, 31u));
}

static bool MetalEnvFlag(const char* name) {
  const char* value = std::getenv(name);
  return value && value[0] != '\0' && std::strcmp(value, "0") != 0;
}

// Frames in flight: two keep the GPU busy in every scene measured, and a third only adds a frame
// of delay between input and picture. T850_METAL_FRAMES=1|2|3 overrides it at driver start.
static uint32_t MetalEnvFramesInFlight() {
  const char* value = std::getenv("T850_METAL_FRAMES");
  if (value && value[0] >= '1' && value[0] <= '3' && value[1] == '\0') return (uint32_t)(value[0] - '0');
  return 2u;
}

// Layout of a texture payload copied into the shared upload staging buffer:
// faces (outer) -> mips -> rows, rows tightly packed with rowBytes. For BC
// textures the rows are block rows (4x4 blocks) laid out block-row-major,
// matching DecompressDXTToRGBA and the DDS/KTX payload layout.
struct MetalTexUploadLayout {
  uint32_t width = 0;
  uint32_t height = 0;
  uint32_t mipCount = 1;
  uint32_t faces = 1;
  uint32_t bytesPerUnit = 0;  // bytes per pixel (uncompressed) or per 4x4 block (compressed)
  bool compressed = false;
};

static inline void MetalTexMipExtent(const MetalTexUploadLayout& layout, uint32_t mip,
                                     uint32_t& mw, uint32_t& mh, uint32_t& rowBytes,
                                     uint32_t& rows, uint32_t& imageBytes) {
  mw = MipExtent(layout.width, mip);
  mh = MipExtent(layout.height, mip);
  if (layout.compressed) {
    const uint32_t columns = (mw + 3u) / 4u;
    rows = (mh + 3u) / 4u;
    rowBytes = columns * layout.bytesPerUnit;
  } else {
    rows = mh;
    rowBytes = mw * layout.bytesPerUnit;
  }
  imageBytes = rowBytes * rows;
}

// Mirrors the validation in DecompressDXTToRGBA so the direct BC path accepts
// exactly the payloads the CPU fallback would accept (face-major, mip-major,
// block rows row-major, total encoded bytes within `sourceBytes`).
static bool ValidateBCPayload(const unsigned char* source, size_t sourceBytes,
                              uint32_t width, uint32_t height, uint32_t mipCount,
                              uint32_t faceCount, unsigned int properties) {
  const unsigned int format = properties & (CIL_DXT1 | CIL_DXT3 | CIL_DXT5);
  if (!source || !width || !height || !mipCount || mipCount > 32 ||
      (faceCount != 1 && faceCount != 6) ||
      (format != CIL_DXT1 && format != CIL_DXT3 && format != CIL_DXT5)) return false;
  const size_t blockBytes = format == CIL_DXT1 ? 8 : 16;
  size_t totalSource = 0;
  for (uint32_t mip = 0; mip < mipCount; ++mip) {
    const uint32_t mw = MipExtent(width, mip);
    const uint32_t mh = MipExtent(height, mip);
    const size_t columns = (static_cast<size_t>(mw) + 3) / 4;
    const size_t rows = (static_cast<size_t>(mh) + 3) / 4;
    if (mw > std::numeric_limits<size_t>::max() / mh / 4 / faceCount ||
        columns > std::numeric_limits<size_t>::max() / rows / blockBytes / faceCount) return false;
    const size_t encoded = columns * rows * blockBytes * faceCount;
    if (encoded > sourceBytes - totalSource) return false;
    totalSource += encoded;
  }
  return true;
}

static uint32_t PixelFormatFromBaseRT(int fmt) {
  switch (fmt) {
    case BaseRT::RGB8:
    case BaseRT::RGBA8:   return (uint32_t)MTLPixelFormatRGBA8Unorm;
    case BaseRT::RGBA16F: return (uint32_t)MTLPixelFormatRGBA16Float;
    case BaseRT::RGBA32F: return (uint32_t)MTLPixelFormatRGBA32Float;
    case BaseRT::F16:     return (uint32_t)MTLPixelFormatR16Float;
    case BaseRT::R8:      return (uint32_t)MTLPixelFormatR8Unorm;
    case BaseRT::F32:     return (uint32_t)MTLPixelFormatR32Float;
    case BaseRT::BGRA8:   return (uint32_t)MTLPixelFormatBGRA8Unorm;
    default:              return (uint32_t)MTLPixelFormatRGBA8Unorm;
  }
}

static uint32_t BytesPerPixelForMTLFormat(uint32_t pf) {
  switch ((MTLPixelFormat)pf) {
    case MTLPixelFormatR8Unorm: return 1;
    case MTLPixelFormatR16Float: return 2;
    case MTLPixelFormatR32Float:
    case MTLPixelFormatDepth32Float: return 4;
    case MTLPixelFormatRGBA16Float: return 8;
    case MTLPixelFormatRGBA32Float: return 16;
    case MTLPixelFormatRGBA8Unorm:
    case MTLPixelFormatRGBA8Unorm_sRGB:
    case MTLPixelFormatBGRA8Unorm:
    case MTLPixelFormatBGRA8Unorm_sRGB: return 4;
    default: return 0;
  }
}

static const char* MTLFormatName(uint32_t pf) {
  switch ((MTLPixelFormat)pf) {
    case MTLPixelFormatRGBA8Unorm: return "RGBA8Unorm";
    case MTLPixelFormatBGRA8Unorm: return "BGRA8Unorm";
    case MTLPixelFormatRGBA16Float: return "RGBA16Float";
    case MTLPixelFormatRGBA32Float: return "RGBA32Float";
    case MTLPixelFormatR8Unorm: return "R8Unorm";
    case MTLPixelFormatR16Float: return "R16Float";
    case MTLPixelFormatR32Float: return "R32Float";
    case MTLPixelFormatDepth32Float: return "Depth32Float";
    case MTLPixelFormatBC1_RGBA: return "BC1_RGBA";
    case MTLPixelFormatBC2_RGBA: return "BC2_RGBA";
    case MTLPixelFormatBC3_RGBA: return "BC3_RGBA";
    default: return "Unknown";
  }
}

// Bytes per pixel of one colour attachment (kept in sync with the RuntimeProfile format table;
// depth is not counted).
static uint32_t ColorBytesPerPixelForBaseRT(int fmt) {
  switch (fmt) {
    case BaseRT::R8:      return 1;
    case BaseRT::F16:     return 2;
    case BaseRT::F32:     return 4;
    case BaseRT::RGB8:    return 4;   // Metal has no RGB8 format; maps to RGBA8
    case BaseRT::BGR8:    return 4;
    case BaseRT::RGBA8:   return 4;
    case BaseRT::BGRA8:   return 4;
    case BaseRT::RGBA16F: return 8;
    case BaseRT::RGBA32F: return 16;
    default:              return 0;
  }
}

// Device capability snapshot from the Apple GPU-family table + MTLDevice properties.
// Filled once in QueryMetalDeviceLimits() and used for the target limit check and the
// one-time texture-format policy resolution in InitDriver.
struct MetalDeviceLimits {
  ProfileGpuLimits limits;  // available limits (Apple family table + device properties)
  uint32_t appleFamily = 1; // highest supported MTLGPUFamilyAppleN (1 = Apple1/unknown)
  bool supportsApple7 = false;
  bool supportsBCTextureCompression = false;
  bool supports32BitFloatFiltering = false;
};

static MetalDeviceLimits QueryMetalDeviceLimits(id<MTLDevice> device) {
  MetalDeviceLimits out;
  if (!device) return out;
  uint32_t family = 1;
  if ([device supportsFamily:MTLGPUFamilyApple9]) family = 9;
  else if ([device supportsFamily:MTLGPUFamilyApple8]) family = 8;
  else if ([device supportsFamily:MTLGPUFamilyApple7]) family = 7;
  else if ([device supportsFamily:MTLGPUFamilyApple6]) family = 6;
  else if ([device supportsFamily:MTLGPUFamilyApple5]) family = 5;
  else if ([device supportsFamily:MTLGPUFamilyApple4]) family = 4;
  else if ([device supportsFamily:MTLGPUFamilyApple3]) family = 3;
  else if ([device supportsFamily:MTLGPUFamilyApple2]) family = 2;
  out.appleFamily = family;

  // Metal Feature Set Tables (23 Oct 2026, pp. 7-8). Apple1 uses the Apple2 row;
  // "no limit" buffers per stage is UINT32_MAX. maxArgumentBufferSamplerCount is NOT
  // the per-stage limit and is not used.
  uint32_t samplers = 16;
  uint32_t textures = 31;
  uint32_t buffers = 31;
  uint32_t colorBytesPerPixel = 32;
  switch (family) {
    case 6:
      samplers = 128; textures = 1048576; buffers = UINT32_MAX; colorBytesPerPixel = 64; break;
    case 7:
    case 8:
      samplers = 996; textures = 1048576; buffers = UINT32_MAX; colorBytesPerPixel = 128; break;
    case 9:
      samplers = 500000; textures = 1048576; buffers = UINT32_MAX; colorBytesPerPixel = 128; break;
    case 4:
    case 5:
      samplers = 16; textures = 96; buffers = 96; colorBytesPerPixel = 64; break;
    case 1:
    case 2:
    case 3:
    default:
      break;  // Apple2/3 row (and Apple1): 16 / 31 / 31 / 32
  }
  out.limits.argumentBufferTier = (device.argumentBuffersSupport == MTLArgumentBuffersTier2) ? 2u : 1u;
  out.limits.maxColorAttachments = 8;
  out.limits.maxColorBytesPerPixel = colorBytesPerPixel;
  out.limits.maxSamplersPerStage = samplers;
  out.limits.maxTexturesPerStage = textures;
  out.limits.maxBuffersPerStage = buffers;
  out.limits.maxThreadgroupMemoryBytes = (uint32_t)device.maxThreadgroupMemoryLength;
  out.limits.maxBufferLengthBytes = (uint64_t)device.maxBufferLength;
  out.supportsApple7 = family >= 7 || [device supportsFamily:MTLGPUFamilyApple7];
  out.supportsBCTextureCompression = device.supportsBCTextureCompression ? true : false;
  out.supports32BitFloatFiltering = device.supports32BitFloatFiltering ? true : false;
  return out;
}

// Build the PSO cache key (mirrors VulkanPipelineKey: program + state + layout).
struct MetalPSOKey {
  ShaderProgramKey program;
  uint8_t blend = 0;
  uint8_t depth = 0;
  uint8_t cull = 0;
  uint8_t topology = 0;
  uint32_t vertexStride = 0;
  RenderTargetLayout layout;
  bool operator==(const MetalPSOKey& o) const {
    return program == o.program && blend == o.blend && depth == o.depth && cull == o.cull &&
           topology == o.topology && vertexStride == o.vertexStride && layout == o.layout;
  }
};
struct MetalPSOKeyHash {
  size_t operator()(const MetalPSOKey& k) const {
    size_t h = ShaderProgramKeyHash()(k.program);
    auto mix = [&h](size_t v) { h ^= v + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2); };
    mix(k.blend); mix(k.depth); mix(k.cull); mix(k.topology); mix(k.vertexStride);
    mix(k.layout.colorCount); mix((size_t)k.layout.depthFormat); mix(k.layout.surface ? 1 : 0);
    for (unsigned i = 0; i < k.layout.colorCount && i < 8; ++i) mix((size_t)k.layout.colorFormats[i]);
    return h;
  }
};

struct ReadbackResult {
  bool ok = false;
  std::vector<uint8_t> bytes;
};

// Shared device-failure latch. Completion handlers may run off the render thread, so access
// is mutex-protected; the shared_ptr also keeps the state alive if a handler outlives the driver.
struct MetalFailureState {
  std::mutex mutex;
  bool failed = false;
  std::string reason;
};

static const char* MetalErrorText(NSError* error) {
  if (!error) return "unknown";
  const char* text = [[error localizedDescription] UTF8String];
  return text ? text : "unknown";
}

// Records the first GPU failure and logs it once. Later failures are ignored for the latch/log
// (the first failure is the diagnosis; avoids per-frame spam from a broken command buffer).
static bool RecordMetalFailure(const std::shared_ptr<MetalFailureState>& state,
                               const std::string& reason) {
  if (!state) return false;
  bool first = false;
  {
    std::lock_guard<std::mutex> lock(state->mutex);
    if (!state->failed) {
      state->failed = true;
      state->reason = reason;
      first = true;
    }
  }
  if (first) T8_LOG_ERROR("[Metal] GPU command buffer error: %s", reason.c_str());
  return first;
}

// Blit a w x h region of `tex` (mip 0, slice 0) into a shared buffer and wait for completion.
static ReadbackResult ReadTextureRegion(id<MTLDevice> dev, id<MTLCommandQueue> q, id<MTLTexture> tex,
                                        uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t bpp,
                                        const std::shared_ptr<MetalFailureState>& failureState) {
  ReadbackResult r;
  if (!dev || !q || !tex || w == 0 || h == 0 || bpp == 0) return r;
  const uint32_t rowPitch = MetalAlignUp(w * bpp, 256);
  const uint32_t total = rowPitch * h;
  id<MTLBuffer> buf = [dev newBufferWithLength:total options:MTLResourceStorageModeShared];
  if (!buf) return r;
  id<MTLCommandBuffer> cb = [q commandBuffer];
  id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
  [blit copyFromTexture:tex sourceSlice:0 sourceLevel:0
           sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(w, h, 1)
               toBuffer:buf destinationOffset:0
        destinationBytesPerRow:rowPitch destinationBytesPerImage:total];
  [blit endEncoding];
  [cb commit];
  [cb waitUntilCompleted];
  if (cb.status == MTLCommandBufferStatusError) {
    RecordMetalFailure(failureState, std::string("ReadTextureRegion: ") + MetalErrorText(cb.error));
    return r;
  }
  r.bytes.resize((size_t)w * h * bpp);
  const uint8_t* src = (const uint8_t*)buf.contents;
  for (uint32_t row = 0; row < h; ++row)
    memcpy(r.bytes.data() + (size_t)row * w * bpp, src + (size_t)row * rowPitch, (size_t)w * bpp);
  r.ok = true;
  return r;
}

// ══════════════════════════════════════════════════════
//  Driver implementation state
// ══════════════════════════════════════════════════════

struct MetalDriver::Impl {
  MetalDriver* drv = nullptr;
  __strong id<MTLDevice> device = nil;
  __strong id<MTLCommandQueue> queue = nil;
  __strong CAMetalLayer* layer = nil;
  SDL_MetalView metalView = nullptr;
  SDL_Window* window = nullptr;

  // Frame / encoder state
  __strong id<MTLCommandBuffer> cmd = nil;
  __strong id<MTLCommandBuffer> lastCommandBuffer = nil;  // most recent committed frame CB
  __strong id<CAMetalDrawable> drawable = nil;
  __strong id<MTLTexture> depthTexture = nil;             // backbuffer depth (Depth32Float)
  __strong id<MTLTexture> fallbackColor = nil;            // offscreen stand-in for the drawable
  __strong id<MTLRenderCommandEncoder> encoder = nil;
  __strong MTLRenderPassDescriptor* passDesc = nil;
  bool encoderIsBackbuffer = false;
  bool backbufferHasContent = false;
  bool frameStarted = false;
  bool frameUsesSwapchain = true;
  int encoderRT = -1;
  uint64_t frameCounter = 0;
  std::shared_ptr<MetalFailureState> failureState = std::make_shared<MetalFailureState>();
  bool ringOverflowLogged = false;
  bool argEncodeFailureLogged = false;
  bool shaderMissingLogged = false;

  // Active pipeline target and resolved Metal policy (set once in InitDriver).
  ProfileTargetDesc activeTarget;
  ProfileGpuLimits availableLimits;   // device-available limits (Apple family table)
  bool bcDirect = false;              // BC1/2/3 uploaded directly (no CPU decompress)
  bool floatCubeHalf = false;         // IBL float cube maps use RGBA16F instead of RGBA32F
  bool whiteBorder = false;           // CLAMP_TO_BORDER uses ClampToBorderColor+OpaqueWhite

  // slot = frameCounter % framesInFlight. The layer still has three drawables, so the frame being
  // displayed never holds up the two in flight.
  static constexpr uint32_t kMaxFramesInFlight = 3;
  uint32_t framesInFlight = 2;  // set by MetalEnvFramesInFlight at driver start
  // Ring capacity per slot. Largest use measured per frame: 3.71 MB of constants (scene 6) and
  // 1.19 MB of arguments (T8ditor), before unchanged constants and argument blocks were reused.
  static constexpr uint32_t kConstRingSize = 16u * 1024u * 1024u;
  // Zeroed region at constRing offset 0 used for unbound UBO slots (covers the largest cbuffer,
  // the 16.6 KB skinned mesh ConstantBuffer).
  static constexpr uint32_t kDummyCBSliceSize = 32u * 1024u;
  static constexpr uint32_t kArgRingSize = 4u * 1024u * 1024u;

  // Per-slot frame state. A slot is reused only after its previous command buffer completed;
  // its ring memory and CPU-written resources are versioned per slot so no write can touch
  // memory a live frame reads.
  struct FrameSlot {
    __strong id<MTLCommandBuffer> submittedCB = nil;  // last committed CB for this slot
    uint64_t submittedSerial = 0;
    // Wait/reuse generation: bumped when WaitSlotCompletion retires this slot (BeginFrame,
    // WaitAllSlots, ring-slot reuse), never by a mid-frame flush. Asynchronous compute readback
    // tickets record it at request time and are delivered only after it advances.
    uint64_t waitSerial = 0;
    std::vector<void*> transients;  // retained until submittedCB completed (void* = __bridge_retained)
    std::vector<Buffer*> retired;   // released after submittedCB completed
    __strong id<MTLBuffer> constRing = nil;
    __strong id<MTLBuffer> argRing = nil;
    uint32_t constRingCapacity = 0;
    uint32_t argRingCapacity = 0;
    uint32_t constRingOffset = 0;
    uint32_t argRingOffset = 0;
  };
  std::array<FrameSlot, kMaxFramesInFlight> slots;
  uint32_t currentSlot = 0;
  bool frameSlotWaited = false;  // WaitForFrameSlot already retired this frame's slot
  // Resources created between CompleteFrame and the next BeginFrame (dynamic updates in
  // OnUpdate); merged into the next slot once its previous command buffer completed.
  std::vector<void*> preFrameTransient;
  std::vector<Buffer*> preFrameRetired;
  uint32_t constRingPeak = 0;
  uint32_t argRingPeak = 0;

  // Pending bindings
  struct PendingCB { uint32_t offset = 0; uint32_t size = 256; };  // offset 0 = dummy CB slice
  PendingCB pendingCBs[MetalShader::kMaxCBufferSlots];
  struct PendingTex {
    __strong id<MTLTexture> texture = nil;
    __strong id<MTLSamplerState> sampler = nil;
    bool bound = false;
  };
  PendingTex pendingTextures[MetalShader::kMaxTextureSlots];
  // HLSL sampler register state s0..s15 (graphics): Set(slot N) / SetSampler(M) write here;
  // cleared per frame. Native graphics sampler args bind these registers.
  static constexpr int kMaxSamplerRegisters = 16;
  __strong id<MTLSamplerState> pendingSamplers[kMaxSamplerRegisters] = {};
  __strong id<MTLBuffer> pendingVB = nil;
  uint32_t pendingVBOffset = 0;
  uint32_t pendingVBStride = 0;
  __strong id<MTLBuffer> pendingIB = nil;
  uint32_t pendingIBOffset = 0;
  bool pendingIB16 = false;

  // Render state
  BlendStates currentBlend = BLEND_DEFAULT;
  DepthStencilStates currentDepth = DEPTH_DEFAULT;
  FaceCulling currentCull = FRONT_FACES;
  MTLPrimitiveType currentTopology = MTLPrimitiveTypeTriangle;
  MTLViewport viewport = { 0, 0, 0, 0, 0.0, 1.0 };
  MTLScissorRect scissor = { 0, 0, 0, 0 };
  MTLViewport driverViewport = { 0, 0, 0, 0, 0.0, 1.0 };
  MTLScissorRect driverScissor = { 0, 0, 0, 0 };
  uint64_t cbSerial = 0;
  uint64_t completedCbSerial = 0;
  uint64_t lastCommittedSerial = 0;

  // Dummy / default resources
  __strong id<MTLTexture> dummy2D = nil;
  __strong id<MTLTexture> dummyCube = nil;
  __strong id<MTLSamplerState> nearestSampler = nil;
  __strong id<MTLSamplerState> linearSampler = nil;
  __strong id<MTLSamplerState> compareSampler = nil;
  __strong id<MTLBuffer> dummyBuffer = nil;
  __strong id<MTLDepthStencilState> depthStates[4] = { nil, nil, nil, nil };
  bool passHasDepth = false;

  // State already set on the live render encoder, so unchanged state is not set again.
  struct EncoderState {
    const void* pipeline = nullptr;
    const void* depth = nullptr;
    int cull = -1;  // -1: cull, winding and fill mode not set yet
    bool viewportSet = false;
    MTLViewport viewport{};
    MTLScissorRect scissor{};
    const void* vertexBuffer = nullptr;
    uint32_t vertexOffset = 0;
    int argIndex[2] = {-1, -1};  // [0] vertex, [1] fragment
    uint32_t argOffset[2] = {0, 0};
  };
  EncoderState encoderState;
  EncoderResourceSet encoderResources;
  // Ring offsets and resource addresses remembered by constant buffers and argument caches are
  // valid within one epoch: a new frame or a released resource starts the next one.
  uint64_t bindingEpoch = 1;
  uint32_t programTargetId = 0;  // GetShaderProgramTargetId of activeTarget, 0 = not computed

  // For a new encoder, or when other code (ImGui) may have changed the live one.
  void InvalidateEncoderState() {
    encoderState = EncoderState{};
    encoderResources.Reset();
  }
  void UseResource(id<MTLResource> resource, MTLResourceUsage usage) {
    if (encoderResources.Add((__bridge const void*)resource, (uint32_t)usage))
      [encoder useResource:resource usage:usage];
  }

  // PSO cache: void* = __bridge_retained id<MTLRenderPipelineState>
  std::unordered_map<MetalPSOKey, void*, MetalPSOKeyHash> psoCache;
  // Negative cache: pipeline keys whose creation failed (avoid recompiling/logging each draw).
  std::unordered_set<MetalPSOKey, MetalPSOKeyHash> psoFailures;
  uint64_t psoHits = 0, psoMisses = 0, psoEvictions = 0;

  int uploadBatchDepth = 0;
  std::function<void()> prePresentOverlayCallback;

  // Batched texture uploads (private sampled textures): one shared staging MTLBuffer
  // bump allocator and one pending blit command buffer. Flushed (committed without
  // waiting) when a batch ends, a chunk fills, a frame starts/completes, or before
  // readbacks/shutdown; the same queue preserves commit order for later GPU reads.
  static constexpr uint32_t kUploadChunkSize = 16u * 1024u * 1024u;
  static constexpr uint32_t kUploadRegionAlign = 256u;
  __strong id<MTLCommandBuffer> uploadCmd = nil;
  __strong id<MTLCommandBuffer> lastUploadCmd = nil;
  __strong id<MTLBlitCommandEncoder> uploadBlit = nil;
  __strong id<MTLBuffer> uploadStaging = nil;
  NSUInteger uploadStagingCapacity = 0;
  NSUInteger uploadStagingOffset = 0;

  // ── Encoder helpers ──
  bool StartNewCmd() {
    if (!queue) return false;
    cmd = [queue commandBuffer];
    if (!cmd) return false;
    cmd.label = @"T850 Frame";
    ++cbSerial;
    return true;
  }

  bool EnsureCmd() {
    if (!cmd) return StartNewCmd();
    return cmd != nil;
  }

  void EndEncoder() {
    if (encoder) {
      [encoder endEncoding];
      encoder = nil;
    }
    passDesc = nil;
    encoderIsBackbuffer = false;
    encoderRT = -1;
  }

  void RecordGpuError(const char* operation, NSError* error) {
    RecordMetalFailure(failureState, std::string(operation) + ": " + MetalErrorText(error));
  }

  void AddFailureHandler(id<MTLCommandBuffer> cb, const char* operation) {
    if (!cb) return;
    auto state = failureState;
    [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
      if (completed && completed.status == MTLCommandBufferStatusError)
        RecordMetalFailure(state, std::string(operation) + ": " + MetalErrorText(completed.error));
    }];
  }

  // ── Per-slot frame state helpers ──
  uint32_t NextSlotIndex() const { return (uint32_t)(frameCounter % framesInFlight); }
  uint32_t ResourceSlotIndex() const { return frameStarted ? currentSlot : NextSlotIndex(); }
  FrameSlot& ResourceSlot() { return slots[ResourceSlotIndex()]; }

  void ReleaseSlotPayload(FrameSlot& s) {
    for (void*& p : s.transients) ReleaseObj(p);
    s.transients.clear();
    for (Buffer* b : s.retired) if (b) b->release();
    s.retired.clear();
  }

  // Waits the slot's last committed command buffer and releases its frame-owned payload.
  // No-op when the slot has no pending command buffer. Retiring the slot advances its
  // wait/reuse generation, which is the only event that releases readback tickets recorded in it.
  void WaitSlotCompletion(uint32_t slotIndex, const char* operation) {
    FrameSlot& s = slots[slotIndex];
    if (!s.submittedCB) return;
    id<MTLCommandBuffer> cb = s.submittedCB;
    s.submittedCB = nil;
    const uint64_t serial = s.submittedSerial;
    s.submittedSerial = 0;
    [cb waitUntilCompleted];
    ++s.waitSerial;
    if (cb.status == MTLCommandBufferStatusError) RecordGpuError(operation, cb.error);
    if (serial > completedCbSerial) completedCbSerial = serial;
    ReleaseSlotPayload(s);
  }

  // Drains every in-flight slot. Keeps the payload of the frame currently being recorded.
  void WaitAllSlots(const char* operation) {
    for (uint32_t i = 0; i < framesInFlight; ++i) {
      WaitSlotCompletion(i, operation);
      if (!(frameStarted && i == currentSlot)) ReleaseSlotPayload(slots[i]);
    }
  }

  void ReleasePreFrameResources() {
    for (void*& p : preFrameTransient) ReleaseObj(p);
    preFrameTransient.clear();
    for (Buffer* b : preFrameRetired) if (b) b->release();
    preFrameRetired.clear();
  }

  // A ring write outside a recording frame targets the next slot's ring; make sure its
  // previous command buffer completed before the CPU touches that memory.
  void EnsureRingSlotWritable() {
    if (frameStarted) return;
    const uint32_t slotIndex = NextSlotIndex();
    WaitSlotCompletion(slotIndex, "Ring slot wait");
    ReleaseSlotPayload(slots[slotIndex]);
  }

  // Size of the attachment bound to the live encoder, for clamping the
  // scissor at encoder time. No encoder -> no size: do not guess from
  // drv->width/height or the previous RT, the next target may be larger
  // (e.g. a shadow map), and ApplyViewportScissor re-clamps on each pass.
  bool CurrentEncoderAttachmentSize(uint32_t& outW, uint32_t& outH) const {
    if (!encoder) return false;
    if (encoderIsBackbuffer) {
      if (drawable && drawable.texture) {
        outW = (uint32_t)drawable.texture.width; outH = (uint32_t)drawable.texture.height;
        return outW > 0 && outH > 0;
      }
      if (fallbackColor) {
        outW = (uint32_t)fallbackColor.width; outH = (uint32_t)fallbackColor.height;
        return outW > 0 && outH > 0;
      }
      return false;
    }
    if (encoderRT >= 0 && drv && encoderRT < (int)drv->RTs.size() && drv->RTs[encoderRT]) {
      MetalRT* rt = static_cast<MetalRT*>(drv->RTs[encoderRT]);
      outW = (uint32_t)std::max(rt->w, 0); outH = (uint32_t)std::max(rt->h, 0);
      return outW > 0 && outH > 0;
    }
    return false;
  }

  // Intersect a scissor rect with [0, tw) x [0, th): the scissor bounds
  // rule is x+width <= pass width and y+height <= pass height. A zero
  // width/height is accepted by MTL_DEBUG_LAYER, so a rect that ends up
  // empty stays {0,0,0,0} and must not become full-screen. Only the scissor
  // is clamped anywhere in this driver: a viewport is a scale+offset and
  // Metal accepts {-32,-32,128,128} on a 64x64 target, cropping correctly,
  // so clamping it would squash the image instead of cropping it.
  static MTLScissorRect ClampScissorRect(MTLScissorRect r, uint32_t tw, uint32_t th) {
    if (tw == 0 || th == 0) return { 0, 0, 0, 0 };
    const int64_t x1 = std::max<int64_t>((int64_t)r.x, 0);
    const int64_t y1 = std::max<int64_t>((int64_t)r.y, 0);
    const int64_t x2 = std::min<int64_t>((int64_t)r.x + (int64_t)r.width, (int64_t)tw);
    const int64_t y2 = std::min<int64_t>((int64_t)r.y + (int64_t)r.height, (int64_t)th);
    if (x2 <= x1 || y2 <= y1) return { 0, 0, 0, 0 };
    return { (NSUInteger)x1, (NSUInteger)y1, (NSUInteger)(x2 - x1), (NSUInteger)(y2 - y1) };
  }

  // Derive the stored scissor from (x, y, w, h) as SetViewport originally
  // did: negative origins clamp to 0 and the width/height shrink accordingly
  // (no huge NSUInteger wrap, no full width kept). No upper-bound clamp
  // here -- that is done on a local copy in ApplyViewportScissor against
  // the live attachment, so a rect stored before a larger target is not
  // permanently shrunk.
  static MTLScissorRect ScissorFromRect(float x, float y, float w, float h) {
    const double x1 = std::max((double)x, 0.0);
    const double y1 = std::max((double)y, 0.0);
    const double x2 = (double)x + (double)w;
    const double y2 = (double)y + (double)h;
    if (x2 <= x1 || y2 <= y1) return { 0, 0, 0, 0 };
    return { (NSUInteger)x1, (NSUInteger)y1, (NSUInteger)(x2 - x1), (NSUInteger)(y2 - y1) };
  }

  // Reset every tracked viewport/scissor (encoder state and the driver-level
  // copy restored by StartBackbufferPass) to the full backbuffer target.
  void ResetViewportScissorToFull(uint32_t w, uint32_t h) {
    if (w == 0 || h == 0) return;
    viewport = { 0.0, 0.0, (double)w, (double)h, 0.0, 1.0 };
    scissor = { 0, 0, (NSUInteger)w, (NSUInteger)h };
    driverViewport = viewport;
    driverScissor = scissor;
  }

  void ApplyViewportScissor() {
    if (!encoder) return;
    // Pass the viewport through exactly as requested. Clamp only a local
    // copy of the scissor for this encoder call and write nothing back:
    // writing the clamped values into viewport/scissor/driver* would let
    // one small pass permanently shrink state for the next larger target.
    MTLScissorRect encoderScissor = scissor;
    uint32_t tw = 0, th = 0;
    if (CurrentEncoderAttachmentSize(tw, th)) encoderScissor = ClampScissorRect(scissor, tw, th);
    if (encoderState.viewportSet &&
        std::memcmp(&encoderState.viewport, &viewport, sizeof(viewport)) == 0 &&
        std::memcmp(&encoderState.scissor, &encoderScissor, sizeof(encoderScissor)) == 0)
      return;
    encoderState.viewportSet = true;
    encoderState.viewport = viewport;
    encoderState.scissor = encoderScissor;
    [encoder setViewport:viewport];
    [encoder setScissorRect:encoderScissor];
  }

  bool EnsureDepthTexture(uint32_t w, uint32_t h) {
    if (depthTexture && depthTexture.width == w && depthTexture.height == h) return true;
    depthTexture = nil;
    if (!device || w == 0 || h == 0) return false;
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                               width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModePrivate;
    depthTexture = [device newTextureWithDescriptor:d];
    return depthTexture != nil;
  }

  bool EnsureFallbackColor(uint32_t w, uint32_t h) {
    if (fallbackColor && fallbackColor.width == w && fallbackColor.height == h) return true;
    fallbackColor = nil;
    if (!device || w == 0 || h == 0) return false;
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                               width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModePrivate;
    fallbackColor = [device newTextureWithDescriptor:d];
    return fallbackColor != nil;
  }

  // Start the backbuffer pass. preserve=false clears color to (r,g,b,a) and depth to 0.0.
  bool StartBackbufferPass(bool preserve, float r, float g, float b, float a) {
    if (!EnsureCmd()) return false;
    EndEncoder();
    id<MTLTexture> colorTex = nil;
    if (drawable) {
      colorTex = drawable.texture;
    } else {
      uint32_t w = (uint32_t)(drv->width > 0 ? drv->width : 1);
      uint32_t h = (uint32_t)(drv->height > 0 ? drv->height : 1);
      if (EnsureFallbackColor(w, h)) colorTex = fallbackColor;
    }
    if (!colorTex) return false;
    EnsureDepthTexture((uint32_t)colorTex.width, (uint32_t)colorTex.height);
    MTLRenderPassDescriptor* desc = [MTLRenderPassDescriptor renderPassDescriptor];
    desc.colorAttachments[0].texture = colorTex;
    desc.colorAttachments[0].loadAction = preserve ? MTLLoadActionLoad : MTLLoadActionClear;
    desc.colorAttachments[0].storeAction = MTLStoreActionStore;
    desc.colorAttachments[0].clearColor = MTLClearColorMake(r, g, b, a);
    if (depthTexture) {
      desc.depthAttachment.texture = depthTexture;
      desc.depthAttachment.loadAction = preserve ? MTLLoadActionLoad : MTLLoadActionClear;
      desc.depthAttachment.storeAction = MTLStoreActionStore;
      desc.depthAttachment.clearDepth = 0.0;
    }
#if T850_ENABLE_GPU_PROFILING
    if (drv) drv->ConfigureMetalRenderPassForTimestamps((__bridge void*)desc);
#endif
    encoder = [cmd renderCommandEncoderWithDescriptor:desc];
    if (!encoder) return false;
    InvalidateEncoderState();
    passDesc = desc;
    encoderIsBackbuffer = true;
    encoderRT = -1;
    passHasDepth = (depthTexture != nil);
    backbufferHasContent = true;
    // Backbuffer passes use the driver-level viewport/scissor (mirrors Vulkan's m_viewport),
    // which SetViewport()/SetScissorRect() update and which stays valid across RT passes.
    viewport = driverViewport;
    scissor = driverScissor;
    ApplyViewportScissor();
    return true;
  }

  // Start an RT pass. preserve=false clears all color attachments to (r,g,b,a) and depth to 0.0.
  // resetViewport=true sets the encoder viewport/scissor to the full RT rect (explicit RT::Set /
  // RT::SetLoad / ClearWithColor, matching VulkanRT::SetInternal); reopen paths keep the
  // tracked viewport/scissor so mid-pass state survives a flushed command buffer.
  bool StartRTPass(MetalRT* rt, bool preserve, float r = 0.0f, float g = 0.0f, float b = 0.0f,
                   float a = 0.0f, bool resetViewport = false) {
    if (!rt || !EnsureCmd()) return false;
    EndEncoder();
    MTLRenderPassDescriptor* desc = [MTLRenderPassDescriptor renderPassDescriptor];
    const int n = std::min(rt->number_RT, (int)rt->vColorTexturesMTL.size());
    for (int i = 0; i < n; ++i) {
      desc.colorAttachments[i].texture = AsTex(rt->vColorTexturesMTL[i]);
      desc.colorAttachments[i].loadAction = preserve ? MTLLoadActionLoad : MTLLoadActionClear;
      desc.colorAttachments[i].storeAction = MTLStoreActionStore;
      desc.colorAttachments[i].clearColor = MTLClearColorMake(r, g, b, a);
    }
    if (rt->m_depthTexture) {
      desc.depthAttachment.texture = AsTex(rt->m_depthTexture);
      desc.depthAttachment.loadAction = preserve ? MTLLoadActionLoad : MTLLoadActionClear;
      desc.depthAttachment.storeAction = MTLStoreActionStore;
      desc.depthAttachment.clearDepth = 0.0;
    }
#if T850_ENABLE_GPU_PROFILING
    if (drv) drv->ConfigureMetalRenderPassForTimestamps((__bridge void*)desc);
#endif
    encoder = [cmd renderCommandEncoderWithDescriptor:desc];
    if (!encoder) return false;
    InvalidateEncoderState();
    passDesc = desc;
    encoderIsBackbuffer = false;
    encoderRT = drv->CurrentRT;
    passHasDepth = (rt->m_depthTexture != nil);
    if (resetViewport) {
      viewport = { 0.0, 0.0, (double)rt->w, (double)rt->h, 0.0, 1.0 };
      scissor = { 0, 0, (NSUInteger)rt->w, (NSUInteger)rt->h };
    }
    ApplyViewportScissor();
    return true;
  }

  bool EnsureRenderEncoder() {
    if (encoder) return true;
    if (!frameStarted) drv->BeginFrame(BaseDriver::FrameTargetMode::Swapchain);
    if (drv->CurrentRT >= 0 && drv->CurrentRT < (int)drv->RTs.size() && drv->RTs[drv->CurrentRT]) {
      return StartRTPass(static_cast<MetalRT*>(drv->RTs[drv->CurrentRT]), true);
    }
    return EnsureBackbuffer();
  }

  bool EnsureBackbuffer() {
    if (encoder) return true;
    if (!frameStarted) drv->BeginFrame(BaseDriver::FrameTargetMode::Swapchain);
    drv->EnsureBackbufferDrawable();
    return StartBackbufferPass(backbufferHasContent, 0.227f, 0.227f, 0.227f, 1.0f);
  }

  // ── Ring allocation ──
  MetalRingAlloc AllocRing(id<MTLBuffer> ring, uint32_t& offset, uint32_t cap, uint32_t size, const void* data, void** outCpu) {
    MetalRingAlloc a;
    if (!ring) return a;
    const uint32_t aligned = MetalAlignUp(std::max(size, 1u), 256u);
    if (offset + aligned > cap) {
      RuntimeTelemetry::RecordRingOverflow();
      if (!ringOverflowLogged) {
        ringOverflowLogged = true;
        T8_LOG_ERROR("[Metal] Ring overflow: offset=%u size=%u cap=%u", offset, aligned, cap);
      } else {
        T8_LOG_TRACE("[Metal] Ring overflow: offset=%u size=%u cap=%u", offset, aligned, cap);
      }
      return a;
    }
    uint8_t* dst = (uint8_t*)ring.contents + offset;
    if (data) memcpy(dst, data, size);
    a.offset = offset;
    a.size = aligned;
    a.valid = true;
    if (outCpu) *outCpu = dst;
    offset += aligned;
    return a;
  }

  MetalRingAlloc AllocateConstantRing(const void* data, uint32_t size, void** outCpu) {
    EnsureRingSlotWritable();
    FrameSlot& slot = ResourceSlot();
    MetalRingAlloc a = AllocRing(slot.constRing, slot.constRingOffset, slot.constRingCapacity, size, data, outCpu);
    if (a.valid) {
      if (slot.constRingOffset > constRingPeak) constRingPeak = slot.constRingOffset;
    }
    return a;
  }

  MetalRingAlloc AllocateArgRing(uint32_t size, void** outCpu) {
    EnsureRingSlotWritable();
    FrameSlot& slot = ResourceSlot();
    MetalRingAlloc a = AllocRing(slot.argRing, slot.argRingOffset, slot.argRingCapacity, size, nullptr, outCpu);
    if (a.valid) {
      if (slot.argRingOffset > argRingPeak) argRingPeak = slot.argRingOffset;
    }
    return a;
  }

  void* CreateTransientBuffer(const void* data, uint32_t size) {
    if (!device || size == 0) return nullptr;
    id<MTLBuffer> buf = [device newBufferWithLength:size options:MTLResourceStorageModeShared];
    if (!buf) return nullptr;
    if (data) memcpy(buf.contents, data, size);
    void* retained = RetainObj(buf);
    if (frameStarted) slots[currentSlot].transients.push_back(retained);
    else preFrameTransient.push_back(retained);
    return retained;
  }

  // ── Batched texture uploads ──
  // Ends the pending blit encoder and commits its command buffer without waiting. The
  // staging chunk is retained by a completion handler until the GPU copy finishes.
  void FlushTextureUploads() {
    if (uploadBlit) {
      [uploadBlit endEncoding];
      uploadBlit = nil;
    }
    if (uploadCmd) {
      id<MTLCommandBuffer> cb = uploadCmd;
      uploadCmd = nil;
      id<MTLBuffer> held = uploadStaging;
      auto state = failureState;
      [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        (void)held;
        if (completed.status == MTLCommandBufferStatusError)
          RecordMetalFailure(state, std::string("Texture upload: ") + MetalErrorText(completed.error));
      }];
      [cb commit];
      lastUploadCmd = cb;
    }
    uploadStaging = nil;
    uploadStagingCapacity = 0;
    uploadStagingOffset = 0;
  }

  // Reserve `bytes` of staging space (256-byte aligned) and return the CPU pointer
  // inside the current chunk's MTLBuffer. Flushes and replaces the chunk when full.
  bool BeginTextureUpload(uint64_t bytes, uint8_t** outCpu, NSUInteger* outOffset) {
    if (!device || !queue) return false;
    const NSUInteger needed = (NSUInteger)((bytes + kUploadRegionAlign - 1u) &
                                           ~(uint64_t)(kUploadRegionAlign - 1u));
    if (!uploadStaging || uploadStagingOffset + needed > uploadStagingCapacity) {
      if (uploadBlit || uploadCmd) FlushTextureUploads();
      const NSUInteger capacity = std::max<NSUInteger>((NSUInteger)kUploadChunkSize, needed);
      uploadStaging = [device newBufferWithLength:capacity options:MTLResourceStorageModeShared];
      if (!uploadStaging) {
        uploadStagingCapacity = 0;
        uploadStagingOffset = 0;
        T8_LOG_ERROR("[Metal] Texture upload staging buffer allocation failed (%lu bytes)", (unsigned long)capacity);
        return false;
      }
      uploadStagingCapacity = capacity;
      uploadStagingOffset = 0;
    }
    if (!uploadCmd) {
      uploadCmd = [queue commandBuffer];
      if (!uploadCmd) return false;
      uploadCmd.label = @"T850 Texture Uploads";
    }
    if (!uploadBlit) {
      uploadBlit = [uploadCmd blitCommandEncoder];
      if (!uploadBlit) { uploadCmd = nil; return false; }
    }
    *outOffset = uploadStagingOffset;
    *outCpu = (uint8_t*)uploadStaging.contents + uploadStagingOffset;
    return true;
  }

  // Copy `source` (face-major, mip-major, tight rows) into the shared staging buffer and
  // record one blit per face/mip into the pending upload encoder. Copies immediately so
  // the caller's input buffer may be temporary. `sourceBytes` = 0 skips the size check.
  bool UploadTextureData(id<MTLTexture> tex, const MetalTexUploadLayout& layout,
                         const uint8_t* source, size_t sourceBytes, const char* label) {
    if (!tex || !source) return false;
    uint64_t total = 0;
    uint64_t sourceTotal = 0;
    for (uint32_t face = 0; face < layout.faces; ++face) {
      for (uint32_t mip = 0; mip < layout.mipCount; ++mip) {
        uint32_t mw, mh, rowBytes, rows, imageBytes;
        MetalTexMipExtent(layout, mip, mw, mh, rowBytes, rows, imageBytes);
        total = (total + kUploadRegionAlign - 1u) & ~(uint64_t)(kUploadRegionAlign - 1u);
        total += imageBytes;
        sourceTotal += imageBytes;
      }
    }
    total = (total + kUploadRegionAlign - 1u) & ~(uint64_t)(kUploadRegionAlign - 1u);
    if (sourceBytes != 0 && sourceTotal > sourceBytes) {
      T8_LOG_ERROR("[Metal] Texture upload source too small (%zu < %llu bytes, %s)",
                   sourceBytes, (unsigned long long)sourceTotal, label ? label : "");
      return false;
    }
    uint8_t* baseCpu = nullptr;
    NSUInteger baseOffset = 0;
    if (!BeginTextureUpload(total, &baseCpu, &baseOffset)) return false;
    size_t srcOffset = 0;
    NSUInteger rel = 0;
    for (uint32_t face = 0; face < layout.faces; ++face) {
      for (uint32_t mip = 0; mip < layout.mipCount; ++mip) {
        uint32_t mw, mh, rowBytes, rows, imageBytes;
        MetalTexMipExtent(layout, mip, mw, mh, rowBytes, rows, imageBytes);
        rel = (rel + kUploadRegionAlign - 1u) & ~(NSUInteger)(kUploadRegionAlign - 1u);
        std::memcpy(baseCpu + rel, source + srcOffset, imageBytes);
        [uploadBlit copyFromBuffer:uploadStaging
                      sourceOffset:(baseOffset + rel)
                 sourceBytesPerRow:rowBytes
               sourceBytesPerImage:imageBytes
                        sourceSize:MTLSizeMake(mw, mh, 1)
                         toTexture:tex
                  destinationSlice:face
                  destinationLevel:mip
                 destinationOrigin:MTLOriginMake(0, 0, 0)];
        rel += imageBytes;
        srcOffset += imageBytes;
      }
    }
    uploadStagingOffset += (NSUInteger)total;
    return true;
  }

  void ClearPipelineCache() {
    encoderState.pipeline = nullptr;
    for (auto& e : psoCache) { void* p = e.second; ReleaseObj(p); }
    psoEvictions += psoCache.size();
    psoCache.clear();
    psoFailures.clear();
  }

  void ResetPendingForFrame() {
    FrameSlot& slot = slots[currentSlot];
    slot.constRingOffset = kDummyCBSliceSize;  // reserve zeroed dummy CB slice at offset 0
    slot.argRingOffset = 0;
    ++bindingEpoch;
    for (int i = 0; i < MetalShader::kMaxCBufferSlots; ++i) pendingCBs[i] = PendingCB{0, kDummyCBSliceSize};
    for (int i = 0; i < MetalShader::kMaxTextureSlots; ++i) {
      pendingTextures[i].texture = nil;
      pendingTextures[i].sampler = nil;
      pendingTextures[i].bound = false;
    }
    for (int i = 0; i < kMaxSamplerRegisters; ++i) pendingSamplers[i] = nil;
    pendingVB = nil; pendingVBOffset = 0; pendingVBStride = 0;
    pendingIB = nil; pendingIBOffset = 0; pendingIB16 = false;
    currentTopology = MTLPrimitiveTypeTriangle;
    pendingVBStride = 0;
    backbufferHasContent = false;
    encoderIsBackbuffer = false;
    encoderRT = -1;
    ringOverflowLogged = false;
    argEncodeFailureLogged = false;
  }

  id<MTLDepthStencilState> GetDepthState(BaseDriver::DepthStencilStates st);
  bool EnsureDummyResources();
  bool CreatePipelineFor(MetalShader* shader, id<MTLRenderPipelineState>* outPSO, const MetalPSOKey& key);
  id<MTLRenderPipelineState> GetOrCreatePipeline(MetalShader* shader);
  id<MTLSamplerState> CompareSampler();
  void LogSamplerFallback(MetalShader* shader, int stage, int samplerRegister, MetalShader::SamplerFallback kind);
  void PrepareStageArgs(MetalShader::StageArgCache& cache, const metal::StageResult& stage);
  bool EncodeStageArgs(MetalShader* shader, bool vertexStage);
  void ReopenCurrentPass();
};

#if T850_ENABLE_GPU_PROFILING
namespace {

// One timestamp sample pair per command encoder. Apple GPUs support stage-boundary
// counter sampling through pass sample-buffer attachments (the encoder-level
// sampleCountersInBuffer method is unavailable on Apple family 9/M5), so each render or
// compute encoder attaches a start/end pair from its pass descriptor. Timestamps are GPU
// nanoseconds from the MTLCommonCounterSetTimestamp counter set.
constexpr uint32_t kMetalTimestampSamplesPerBatch = 4096; // max shared timestamp buffer (32768 B)
// Metal does not map regions to a fixed query pool: encoder timestamps use their own
// sample slots, so it can track more regions per frame than the query-pool backends.
constexpr uint32_t kMetalTimestampMaxRegions = 1024;

struct MetalTimestampCompletion {
  std::atomic<bool> done{false};
  bool success = false;
  double gpuStart = 0.0;
  double gpuEnd = 0.0;
};

struct MetalTimestampRegionCapture {
  uint32_t firstStartSample = 0;
  uint32_t lastEndSample = 0;
  bool sampled = false;
};

class MetalGpuTimestampBackend final : public GpuTimestampBackend {
public:
  const char* Name() const override { return "metal"; }
  const char* TimestampSource() const override {
    return m_useCounterBuffer ? "counter-sample-buffer" : "command-buffer";
  }

  bool Init(BaseDriver* driver, std::size_t capacity) override {
    if (!driver || driver->m_currentAPI != GraphicsApi::METAL) return false;
    m_driver = static_cast<MetalDriver*>(driver);
    id<MTLDevice> device = (__bridge id<MTLDevice>)m_driver->GetMTLDevice();
    if (!device) return false;
    m_ring = std::make_unique<GpuTimestampBatchRing>(capacity);
    m_slots.resize(capacity);
    for (Slot& slot : m_slots) {
      slot.layout.maxRegions = kMetalTimestampMaxRegions;
      slot.layout.maxQueries = 2 + kMetalTimestampMaxRegions * 2;
    }

    id<MTLCounterSet> timestampSet = nil;
    for (id<MTLCounterSet> set in device.counterSets) {
      if (set.name && [set.name isEqualToString:MTLCommonCounterSetTimestamp]) {
        timestampSet = set;
        break;
      }
    }
    const bool stageBoundary =
        [device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary] ? true : false;
    m_useCounterBuffer = timestampSet != nil && stageBoundary;
    if (m_useCounterBuffer) {
      MTLCounterSampleBufferDescriptor* desc = [MTLCounterSampleBufferDescriptor new];
      desc.counterSet = timestampSet;
      desc.storageMode = MTLStorageModeShared;
      desc.sampleCount = kMetalTimestampSamplesPerBatch;
      desc.label = @"T850 GPU timestamps";
      for (Slot& slot : m_slots) {
        NSError* error = nil;
        slot.counterBuffer = [device newCounterSampleBufferWithDescriptor:desc error:&error];
        if (!slot.counterBuffer) {
          T8_LOG_INFO("[Metal][GpuTimestamp] counter sample buffer creation failed (%s); using command-buffer times",
                      MetalErrorText(error));
          m_useCounterBuffer = false;
          break;
        }
      }
      if (!m_useCounterBuffer) {
        for (Slot& slot : m_slots) slot.counterBuffer = nil;
      }
    }
    T8_LOG_INFO("[Metal][GpuTimestamp] method=%s counterSet=%s stageBoundary=%d sampleCapacity=%u pendingCapacity=%zu",
                TimestampSource(), timestampSet ? "timestamp" : "none", stageBoundary ? 1 : 0,
                kMetalTimestampSamplesPerBatch, capacity);
    return true;
  }

  bool BeginFrame(uint64_t frame) override {
    if (m_activeSlot || !m_ring) return false;
    const auto slot = m_ring->Acquire(frame, m_ring->Generation());
    if (!slot) return false;
    m_activeSlot = *slot;
    Slot& state = m_slots[*slot];
    state.layout.BeginFrame();
    state.regions.clear();
    state.regions.resize(0);
    state.encoders.clear();
    state.sampleCountUsed = 0;
    state.completion.reset();
    return true;
  }

  bool BeginRegion(std::string_view name) override {
    if (!m_activeSlot) return false;
    Slot& state = m_slots[*m_activeSlot];
    if (!state.layout.BeginRegion(name)) return false;
    if (state.regions.size() < state.layout.regions.size())
      state.regions.resize(state.layout.regions.size());
    return true;
  }

  void EndRegion() override {
    if (!m_activeSlot) return;
    m_slots[*m_activeSlot].layout.EndRegion();
  }

  void EndFrame() override {
    if (!m_activeSlot) return;
    Slot& state = m_slots[*m_activeSlot];
    while (!state.layout.activeRegions.empty()) state.layout.EndRegion();
    state.layout.EndFrame();
  }

  // Must run before [commandBuffer commit]: Metal rejects addCompletedHandler after commit.
  void AttachCompletionHandler(void* commandBuffer) {
    if (!m_activeSlot) return;
    Slot& state = m_slots[*m_activeSlot];
    if (!state.completion) state.completion = std::make_shared<MetalTimestampCompletion>();
    auto completion = state.completion;
    id<MTLCommandBuffer> cb = (__bridge id<MTLCommandBuffer>)commandBuffer;
    if (!cb) {
      completion->done.store(true, std::memory_order_release);
      return;
    }
    [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
      completion->success = completed && completed.status == MTLCommandBufferStatusCompleted;
      completion->gpuStart = completed ? completed.GPUStartTime : 0.0;
      completion->gpuEnd = completed ? completed.GPUEndTime : 0.0;
      completion->done.store(true, std::memory_order_release);
    }];
  }

  void OnSubmitted(uint64_t submissionToken) override {
    if (!m_activeSlot) return;
    const std::size_t slotIndex = *m_activeSlot;
    const uint64_t generation = m_ring->Generation();
    Slot& state = m_slots[slotIndex];
    const uint32_t queryCount = state.layout.queryCount;
    if (!m_ring->MarkSubmitted(slotIndex, generation, submissionToken, queryCount)) {
      m_activeSlot.reset();
      return;
    }
    if (!state.completion) {
      state.completion = std::make_shared<MetalTimestampCompletion>();
      id<MTLCommandBuffer> cb = m_driver->GetImpl()->lastCommandBuffer;
      if (cb && (cb.status == MTLCommandBufferStatusCompleted ||
                 cb.status == MTLCommandBufferStatusError)) {
        state.completion->success = cb.status == MTLCommandBufferStatusCompleted;
        state.completion->gpuStart = cb.GPUStartTime;
        state.completion->gpuEnd = cb.GPUEndTime;
      }
      state.completion->done.store(true, std::memory_order_release);
    }
    m_activeSlot.reset();
  }

  // Reserve a start/end sample pair for an encoder whose pass descriptor is about to be
  // created; attach it to every active region (nested pass/kernel share the encoder bounds).
  bool CaptureEncoder(void** outSampleBuffer, uint32_t* outStartSample, uint32_t* outEndSample) {
    if (!m_useCounterBuffer || !m_activeSlot) return false;
    Slot& state = m_slots[*m_activeSlot];
    if (!state.counterBuffer) return false;
    if (state.sampleCountUsed + 2 > kMetalTimestampSamplesPerBatch) return false;
    const uint32_t start = state.sampleCountUsed++;
    const uint32_t end = state.sampleCountUsed++;
    state.encoders.push_back({start, end});
    for (const std::size_t regionIndex : state.layout.activeRegions) {
      if (regionIndex >= state.regions.size()) continue;
      MetalTimestampRegionCapture& capture = state.regions[regionIndex];
      if (!capture.sampled) {
        capture.firstStartSample = start;
        capture.sampled = true;
      }
      capture.lastEndSample = end;
    }
    *outSampleBuffer = (__bridge void*)state.counterBuffer;
    *outStartSample = start;
    *outEndSample = end;
    return true;
  }

  void Poll(uint64_t currentFrame, std::vector<GpuTimestampSample>& samples) override {
    if (!m_ring) return;
    for (std::size_t slotIndex = 0; slotIndex < m_ring->Capacity(); ++slotIndex) {
      const GpuTimestampBatch batch = m_ring->Batch(slotIndex);
      if (batch.state != GpuTimestampBatchState::Submitted) continue;
      Slot& state = m_slots[slotIndex];
      const auto completion = state.completion;
      if (!completion || !completion->done.load(std::memory_order_acquire)) continue;
      if (!completion->success) {
        m_ring->MarkFailed(slotIndex, batch.generation);
        state.completion.reset();
        continue;
      }

      std::vector<uint64_t> timestamps;
      if (m_useCounterBuffer && state.counterBuffer && state.sampleCountUsed > 0) {
        NSData* resolved = [state.counterBuffer
            resolveCounterRange:NSMakeRange(0, state.sampleCountUsed)];
        if (resolved && resolved.length >= state.sampleCountUsed * sizeof(uint64_t)) {
          const uint64_t* values = static_cast<const uint64_t*>(resolved.bytes);
          timestamps.assign(values, values + state.sampleCountUsed);
        }
      }
      const auto sampleValue = [&timestamps](uint32_t index, uint64_t& out) {
        if (index >= timestamps.size()) return false;
        const uint64_t value = timestamps[index];
        if (value == 0 || value == MTLCounterErrorValue) return false;
        out = value;
        return true;
      };

      bool frameValid = false;
      double frameMs = 0.0;
      if (!state.encoders.empty()) {
        uint64_t begin = 0, end = 0;
        if (sampleValue(state.encoders.front().start, begin) &&
            sampleValue(state.encoders.back().end, end) && end >= begin) {
          frameMs = static_cast<double>(end - begin) / 1000000.0;
          frameValid = true;
        }
      }
      if (!frameValid && completion->gpuEnd > completion->gpuStart) {
        frameMs = (completion->gpuEnd - completion->gpuStart) * 1000.0;
        frameValid = true;
      }
      if (!frameValid) {
        m_ring->MarkFailed(slotIndex, batch.generation);
        state.completion.reset();
        continue;
      }

      const uint64_t latency = currentFrame >= batch.frame ? currentFrame - batch.frame : 0;
      samples.push_back({batch.frame, "gpu.frame", frameMs, latency, true});
      for (std::size_t regionIndex = 0; regionIndex < state.layout.regions.size(); ++regionIndex) {
        const GpuTimestampRegionRange& region = state.layout.regions[regionIndex];
        bool valid = false;
        double ms = 0.0;
        if (regionIndex < state.regions.size() && state.regions[regionIndex].sampled) {
          uint64_t begin = 0, end = 0;
          if (sampleValue(state.regions[regionIndex].firstStartSample, begin) &&
              sampleValue(state.regions[regionIndex].lastEndSample, end) && end >= begin) {
            ms = static_cast<double>(end - begin) / 1000000.0;
            valid = true;
          }
        }
        samples.push_back({batch.frame, region.name, ms, latency, valid});
      }
      m_ring->MarkReady(slotIndex, batch.generation);
      state.completion.reset();
    }
    m_ring->ConsumeTerminal(m_ring->Generation());
  }

  const GpuTimestampBatchStats& Stats() const override { return m_ring->Stats(); }

private:
  struct EncoderSample {
    uint32_t start = 0;
    uint32_t end = 0;
  };
  struct Slot {
    __strong id<MTLCounterSampleBuffer> counterBuffer = nil;
    std::shared_ptr<MetalTimestampCompletion> completion;
    GpuTimestampQueryLayout layout;
    std::vector<MetalTimestampRegionCapture> regions;
    std::vector<EncoderSample> encoders;
    uint32_t sampleCountUsed = 0;
  };

  MetalDriver* m_driver = nullptr;
  std::unique_ptr<GpuTimestampBatchRing> m_ring;
  std::vector<Slot> m_slots;
  std::optional<std::size_t> m_activeSlot;
  bool m_useCounterBuffer = false;
};

} // namespace

std::unique_ptr<GpuTimestampBackend> CreateMetalGpuTimestampBackend(BaseDriver* driver) {
  (void)driver;
  return std::make_unique<MetalGpuTimestampBackend>();
}

void MetalDriver::ConfigureMetalRenderPassForTimestamps(void* mtlRenderPassDescriptor) {
  if (!g_gpuTimestampProfiler || !mtlRenderPassDescriptor) return;
  auto* backend = dynamic_cast<MetalGpuTimestampBackend*>(g_gpuTimestampProfiler->Backend());
  if (!backend) return;
  void* sampleBuffer = nullptr;
  uint32_t start = 0, end = 0;
  if (!backend->CaptureEncoder(&sampleBuffer, &start, &end)) return;
  MTLRenderPassDescriptor* descriptor = (__bridge MTLRenderPassDescriptor*)mtlRenderPassDescriptor;
  MTLRenderPassSampleBufferAttachmentDescriptor* attachment = descriptor.sampleBufferAttachments[0];
  attachment.sampleBuffer = (__bridge id<MTLCounterSampleBuffer>)sampleBuffer;
  attachment.startOfVertexSampleIndex = start;
  attachment.endOfVertexSampleIndex = MTLCounterDontSample;
  attachment.startOfFragmentSampleIndex = MTLCounterDontSample;
  attachment.endOfFragmentSampleIndex = end;
}

void MetalDriver::ConfigureMetalComputePassForTimestamps(void* mtlComputePassDescriptor) {
  if (!g_gpuTimestampProfiler || !mtlComputePassDescriptor) return;
  auto* backend = dynamic_cast<MetalGpuTimestampBackend*>(g_gpuTimestampProfiler->Backend());
  if (!backend) return;
  void* sampleBuffer = nullptr;
  uint32_t start = 0, end = 0;
  if (!backend->CaptureEncoder(&sampleBuffer, &start, &end)) return;
  MTLComputePassDescriptor* descriptor = (__bridge MTLComputePassDescriptor*)mtlComputePassDescriptor;
  MTLComputePassSampleBufferAttachmentDescriptor* attachment = descriptor.sampleBufferAttachments[0];
  attachment.sampleBuffer = (__bridge id<MTLCounterSampleBuffer>)sampleBuffer;
  attachment.startOfEncoderSampleIndex = start;
  attachment.endOfEncoderSampleIndex = end;
}
#endif // T850_ENABLE_GPU_PROFILING

// ══════════════════════════════════════════════════════
//  Samplers
// ══════════════════════════════════════════════════════

static id<MTLSamplerState> CreateSamplerState(id<MTLDevice> dev, unsigned params, unsigned cilProps,
                                              bool whiteBorder, float& outMaxAniso) {
  MTLSamplerDescriptor* sd = [MTLSamplerDescriptor new];
  MTLSamplerAddressMode address = MTLSamplerAddressModeClampToEdge;
  if (params & TILED) address = MTLSamplerAddressModeRepeat;
  sd.borderColor = MTLSamplerBorderColorTransparentBlack;
  if (params & CLAMP_TO_BORDER) {
    // Apple7+ supports border colours; older Apple GPUs and the Simulator use clamp-to-edge
    // as WebGPU does (MTLSamplerBorderColorOpaqueWhite aborts the Simulator with debug layer).
    if (whiteBorder) {
      address = MTLSamplerAddressModeClampToBorderColor;
      sd.borderColor = MTLSamplerBorderColorOpaqueWhite;
    } else {
      address = MTLSamplerAddressModeClampToEdge;
    }
  }
  sd.sAddressMode = address;
  sd.tAddressMode = address;
  sd.rAddressMode = address;
  const bool nearest = (params & NEAREST_FILTER) != 0;
  sd.minFilter = nearest ? MTLSamplerMinMagFilterNearest : MTLSamplerMinMagFilterLinear;
  sd.magFilter = nearest ? MTLSamplerMinMagFilterNearest : MTLSamplerMinMagFilterLinear;
  // Mirror Vulkan quirk: explicit NEAREST or LINEAR filter selects NEAREST mip mode.
  if (params & (NEAREST_FILTER | LINEAR_FILTER)) sd.mipFilter = MTLSamplerMipFilterNearest;
  else sd.mipFilter = MTLSamplerMipFilterLinear;
  const bool allowAniso = !(cilProps & CIL_CUBE_MAP) && !(params & NEAREST_FILTER) &&
                          !(params & LINEAR_FILTER) && !(params & CLAMP_TO_BORDER);
  sd.maxAnisotropy = allowAniso ? 16 : 1;
  outMaxAniso = (float)sd.maxAnisotropy;
  sd.lodMinClamp = 0.0f;
  sd.lodMaxClamp = (params & (NEAREST_FILTER | LINEAR_FILTER)) ? 0.0f : FLT_MAX;
  sd.supportArgumentBuffers = YES;
  return [dev newSamplerStateWithDescriptor:sd];
}

// ══════════════════════════════════════════════════════
//  MetalTexture
// ══════════════════════════════════════════════════════

static inline MetalDriver::Impl* DriverImpl() {
  return static_cast<MetalDriver*>(g_pBaseDriver)->GetImpl();
}

MetalTexture::~MetalTexture() { DestroyAPITexture(); }

static void InvalidateDriverBindings() {
  if (g_pBaseDriver) static_cast<MetalDriver*>(g_pBaseDriver)->InvalidateCachedBindings();
}

void MetalTexture::DestroySamplers() {
  InvalidateDriverBindings();
  ReleaseObj(m_sampler);
  for (auto& v : m_samplerVariants) { void* p = v.second; ReleaseObj(p); }
  m_samplerVariants.clear();
}

void MetalTexture::DestroyAPITexture() {
  DestroySamplers();
  // A pending upload blit may still reference this texture; commit it before releasing
  // (the command buffer retains the MTLTexture until the copy completes).
  if (m_texture && g_pBaseDriver) {
    auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
    if (MetalDriver::Impl* impl = drv->GetImpl()) {
      if (impl->device) impl->FlushTextureUploads();
    }
  }
  ReleaseObj(m_texture);
}

void MetalTexture::SetTextureParams() {
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl || !impl->device) return;
  const uint64_t variantKey = (static_cast<uint64_t>(params) << 32) | static_cast<uint32_t>(cil_props);
  for (const auto& variant : m_samplerVariants) {
    if (variant.first == variantKey) {
      if (m_sampler) { void* old = m_sampler; ReleaseObj(old); }
      m_sampler = RetainObj((__bridge ::id)variant.second);
      return;
    }
  }
  MTLSamplerStateRef sampler = CreateSamplerState(impl->device, params, cil_props, impl->whiteBorder, m_samplerMaxAnisotropy);
  if (!sampler) { T8_LOG_ERROR("[Metal] Sampler creation failed"); return; }
  void* retained = RetainObj(sampler);
  m_samplerVariants.emplace_back(variantKey, retained);
  if (m_sampler) { void* old = m_sampler; ReleaseObj(old); }
  m_sampler = RetainObj(sampler);
}

void MetalTexture::GetFormatBpp(unsigned int& outProps, unsigned int& format, unsigned int& bpp) {
  outProps = TextBasicFormat::CH_RGBA;
  format = (unsigned int)BaseRT::RGBA8;
  bpp = 4;
}

void MetalTexture::LoadAPITexture(DeviceContext* context, unsigned char* buffer) {
  (void)context;
  T8_UPLOAD_SOURCE(RuntimeTelemetry::CurrentUploadSource() == RuntimeTelemetry::UploadSource::Streaming ? RuntimeTelemetry::UploadSource::Streaming : RuntimeTelemetry::UploadSource::AssetLoad);
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture, buffer ? UploadByteSize() : 0, 0);
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl || !impl->device || !buffer) return;

  // Expand 3-channel (and 2-channel) sources to RGBA8; Metal has no RGB8 format.
  std::vector<unsigned char> rgbaTmp;
  unsigned char* uploadBuf = buffer;
  int uploadChannels = (int)m_channels;
  if (m_channels == 3) {
    uploadChannels = 4;
    rgbaTmp.resize((size_t)x * y * 4);
    for (unsigned int i = 0; i < x * y; ++i) {
      rgbaTmp[i * 4 + 0] = buffer[i * 3 + 0];
      rgbaTmp[i * 4 + 1] = buffer[i * 3 + 1];
      rgbaTmp[i * 4 + 2] = buffer[i * 3 + 2];
      rgbaTmp[i * 4 + 3] = 255;
    }
    uploadBuf = rgbaTmp.data();
  } else if (m_channels == 2) {
    uploadChannels = 4;
    rgbaTmp.resize((size_t)x * y * 4);
    for (unsigned int i = 0; i < x * y; ++i) {
      rgbaTmp[i * 4 + 0] = buffer[i * 2 + 0];
      rgbaTmp[i * 4 + 1] = buffer[i * 2 + 0];
      rgbaTmp[i * 4 + 2] = buffer[i * 2 + 0];
      rgbaTmp[i * 4 + 3] = buffer[i * 2 + 1];
    }
    uploadBuf = rgbaTmp.data();
  }

  const bool isHalfFloat = (cil_props & CIL_HALF_FLOAT) != 0;
  MTLPixelFormat pf = MTLPixelFormatRGBA8Unorm;
  uint32_t bpp = 4;
  if (isHalfFloat) { pf = MTLPixelFormatRGBA16Float; bpp = 8; }
  else if (uploadChannels == 1) { pf = MTLPixelFormatR8Unorm; bpp = 1; }
  m_pixelFormat = (uint32_t)pf;
  m_isHalfFloat = isHalfFloat;

  const bool isCube = (cil_props & CIL_CUBE_MAP) != 0;
  const uint32_t layerCount = isCube ? 6 : 1;
  const bool hasSourceMips = mipmaps > 1;
  uint32_t mipCount = hasSourceMips ? mipmaps : 1;
  std::vector<unsigned char> generatedMips;
  if (!hasSourceMips && !isHalfFloat && uploadBuf) {
    mipCount = CalculateFullMipCount(x, y);
    if (mipCount > 1) {
      GenerateMipChain8(uploadBuf, x, y, layerCount, bpp, generatedMips);
      uploadBuf = generatedMips.data();
    }
  }

  MTLTextureDescriptor* d = nil;
  if (isCube) {
    d = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:pf size:x mipmapped:(mipCount > 1)];
  } else {
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pf width:x height:y mipmapped:(mipCount > 1)];
  }
  d.mipmapLevelCount = mipCount;
  d.arrayLength = 1;
  d.usage = MTLTextureUsageShaderRead;
  d.storageMode = MTLStorageModePrivate;
  // R8 samples (r,r,r,r) like Vulkan's R8_UNORM R->RGBA view swizzle (matches D3D11).
  if (pf == MTLPixelFormatR8Unorm) {
    d.swizzle = MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed, MTLTextureSwizzleRed,
                                              MTLTextureSwizzleRed, MTLTextureSwizzleRed);
  }
  MTLTextureRef tex = [impl->device newTextureWithDescriptor:d];
  if (!tex) {
    T8_LOG_ERROR("[Metal] Texture creation failed (%ux%u fmt=%s cube=%d)", x, y, MTLFormatName((uint32_t)pf), (int)isCube);
    return;
  }

  // Upload: source layout is face-major, mip-major, rows top-to-bottom. The staging
  // copy is synchronous, so temporary input buffers may be freed by the caller.
  MetalTexUploadLayout layout;
  layout.width = x;
  layout.height = y;
  layout.mipCount = mipCount;
  layout.faces = layerCount;
  layout.bytesPerUnit = bpp;
  layout.compressed = false;
  const size_t sourceBytesHint = !generatedMips.empty()
      ? generatedMips.size()
      : ((!hasSourceMips) ? (size_t)x * y * bpp : 0);
  if (!impl->UploadTextureData(tex, layout, uploadBuf, sourceBytesHint, "LoadAPITexture")) {
    T8_LOG_ERROR("[Metal] Texture upload failed (%ux%u fmt=%s cube=%d)", x, y, MTLFormatName((uint32_t)pf), (int)isCube);
    return;
  }

  if (m_texture) impl->FlushTextureUploads();
  InvalidateDriverBindings();
  ReleaseObj(m_texture);
  ReleaseObj(m_sampler);
  m_texture = RetainObj(tex);
  m_width = x; m_height = y;
  m_mipLevels = (int)mipCount;
  m_arrayLength = (int)layerCount;
  m_isCube = isCube;
  this->mipmaps = mipCount;
  if (mipCount > 1) params |= MIPMAPS;
  SetTextureParams();
  T8_LOG_INFO("[Metal] LoadAPITexture OK (%ux%u ch=%u fmt=%s mips=%u cube=%d)", x, y, m_channels, MTLFormatName((uint32_t)pf), mipCount, (int)isCube);
}

void MetalTexture::LoadAPITextureCompressed(unsigned char* buffer) {
  T8_UPLOAD_SOURCE(RuntimeTelemetry::CurrentUploadSource() == RuntimeTelemetry::UploadSource::Streaming ? RuntimeTelemetry::UploadSource::Streaming : RuntimeTelemetry::UploadSource::AssetLoad);
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture, buffer ? UploadByteSize() : 0, 0);
  if (!buffer) return;
  MetalDriver::Impl* impl = DriverImpl();
  const bool isCube = (cil_props & CIL_CUBE_MAP) != 0;
  const uint32_t numFaces = isCube ? 6 : 1;
  const uint32_t mipCount = (mipmaps > 0) ? mipmaps : 1;

  // Direct BC upload when the device supports BC compression. BC1_RGBA matches the
  // 1-bit alpha DXT1 decode of DecompressDXTToRGBA (and WebGPU's BC1RGBAUnorm);
  // DXT3/BC2_RGBA and DXT5/BC3_RGBA carry full alpha.
  const unsigned int dxtFormat = cil_props & (CIL_DXT1 | CIL_DXT3 | CIL_DXT5);
  MTLPixelFormat bcFormat = MTLPixelFormatInvalid;
  uint32_t blockBytes = 0;
  if (dxtFormat == CIL_DXT1) { bcFormat = MTLPixelFormatBC1_RGBA; blockBytes = 8; }
  else if (dxtFormat == CIL_DXT3) { bcFormat = MTLPixelFormatBC2_RGBA; blockBytes = 16; }
  else if (dxtFormat == CIL_DXT5) { bcFormat = MTLPixelFormatBC3_RGBA; blockBytes = 16; }
  if (impl && impl->device && bcFormat != MTLPixelFormatInvalid && impl->bcDirect &&
      ValidateBCPayload(buffer, (size_t)size, x, y, mipCount, numFaces, cil_props)) {
    MTLTextureDescriptor* d = isCube
      ? [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:bcFormat size:x mipmapped:(mipCount > 1)]
      : [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:bcFormat width:x height:y mipmapped:(mipCount > 1)];
    d.mipmapLevelCount = mipCount;
    d.arrayLength = 1;
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModePrivate;
    MTLTextureRef tex = [impl->device newTextureWithDescriptor:d];
    if (tex) {
      MetalTexUploadLayout layout;
      layout.width = x;
      layout.height = y;
      layout.mipCount = mipCount;
      layout.faces = numFaces;
      layout.bytesPerUnit = blockBytes;
      layout.compressed = true;
      size_t payloadBytes = 0;
      for (uint32_t mip = 0; mip < mipCount; ++mip) {
        uint32_t mw = MipExtent(x, mip), mh = MipExtent(y, mip);
        payloadBytes += (size_t)((mw + 3u) / 4u) * ((mh + 3u) / 4u) * blockBytes;
      }
      payloadBytes *= numFaces;
      if (impl->UploadTextureData(tex, layout, buffer, payloadBytes, "LoadAPITextureCompressed")) {
        const unsigned int cubeFlag = cil_props & CIL_CUBE_MAP;
        cil_props = cubeFlag | CIL_RGBA | CIL_RAW;
        props = TextBasicFormat::CH_RGBA;
        m_channels = 4;
        m_pixelFormat = (uint32_t)bcFormat;
        m_isHalfFloat = false;
        m_isCube = isCube;
        if (m_texture) impl->FlushTextureUploads();
        InvalidateDriverBindings();
        ReleaseObj(m_texture);
        ReleaseObj(m_sampler);
        m_texture = RetainObj(tex);
        m_width = x; m_height = y;
        m_mipLevels = (int)mipCount;
        m_arrayLength = (int)numFaces;
        this->mipmaps = mipCount;
        if (mipCount > 1) params |= MIPMAPS;
        SetTextureParams();
        T8_LOG_INFO("[Metal] Compressed texture OK (%ux%u fmt=%s mips=%u faces=%u cube=%d direct BC)",
                    x, y, MTLFormatName((uint32_t)bcFormat), mipCount, numFaces, (int)isCube);
        return;
      }
      T8_LOG_ERROR("[Metal] Compressed texture upload failed (%ux%u fmt=%s), falling back to CPU decompression",
                   x, y, MTLFormatName((uint32_t)bcFormat));
    } else {
      T8_LOG_ERROR("[Metal] Compressed texture creation failed (%ux%u fmt=%s mips=%u cube=%d), falling back to CPU decompression",
                   x, y, MTLFormatName((uint32_t)bcFormat), mipCount, (int)isCube);
    }
  }

  std::vector<unsigned char> decompressed;
  if (!DecompressDXTToRGBA(buffer, size, x, y, mipCount, numFaces, cil_props, decompressed)) {
    T8_LOG_ERROR("[Metal] Compressed texture CPU decompression failed (%ux%u mips=%u)", x, y, mipCount);
    return;
  }
  const unsigned int cubeFlag = cil_props & CIL_CUBE_MAP;
  cil_props = cubeFlag | CIL_RGBA | CIL_RAW;
  props = TextBasicFormat::CH_RGBA;
  m_channels = 4;
  size = (unsigned int)decompressed.size();
  LoadAPITexture(T8DeviceContext, decompressed.data());
  T8_LOG_INFO("[Metal] Compressed texture decompressed to RGBA8: %ux%u mips=%u faces=%u cube=%d", x, y, mipCount, numFaces, (int)isCube);
}

void MetalTexture::Set(const DeviceContext& deviceContext, unsigned int slot, std::string shaderTextureName) {
  (void)deviceContext;
  if (slot >= MetalShader::kMaxTextureSlots) return;
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl) return;
  impl->pendingTextures[slot].texture = AsTex(m_texture);
  impl->pendingTextures[slot].sampler = AsSampler(m_sampler);
  impl->pendingTextures[slot].bound = (m_texture != nullptr);
  // Set(slot N) also participates in HLSL sampler register state (N < 16), so draws that
  // never call SetSampler (text, lines) bind their own texture's sampler instead of
  // inheriting the previous draw's register.
  if (slot < (unsigned)MetalDriver::Impl::kMaxSamplerRegisters)
    impl->pendingSamplers[slot] = AsSampler(m_sampler);
  T8_LOG_TRACE("[Metal] Texture::Set slot=%u tex=%p sampler=%p name=%s", slot, m_texture, m_sampler, shaderTextureName.c_str());
}

void MetalTexture::SetVS(const DeviceContext& deviceContext, unsigned int slot, std::string shaderTextureName) {
  Set(deviceContext, slot, shaderTextureName);
}

void MetalTexture::SetSampler(const DeviceContext& deviceContext, unsigned int slot) {
  // D3D11 PSSetSamplers(slot) / D3D12 samplerSlots[slot] analogue: the texture's own sampler
  // becomes the state of HLSL sampler register s<slot> (callers pass the HLSL register 0..15).
  (void)deviceContext;
  if (slot >= (unsigned)MetalDriver::Impl::kMaxSamplerRegisters) return;
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl) return;
  impl->pendingSamplers[slot] = AsSampler(m_sampler);
}

void MetalTexture::UpdateFloatData(const DeviceContext& deviceContext, int w, int h, const float* data) {
  (void)deviceContext;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture, data && w > 0 && h > 0 ? static_cast<uint64_t>(w) * h * 16 : 0, 0);
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl || !impl->device || !m_texture || !data || !m_isFloatTex) return;
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  if (!impl->frameStarted) drv->BeginFrame(BaseDriver::FrameTargetMode::Offscreen);
  if (!impl->EnsureCmd()) return;
  void* retained = drv->CreateTransientBuffer(data, (uint32_t)w * h * 16);
  if (!retained) return;
  MTLBufferRef staging = AsBuf(retained);
  const NSUInteger rowBytes = (NSUInteger)w * 16;
  const NSUInteger imgBytes = rowBytes * h;
  // Blit encoders cannot run inside a render encoder: end it; the next draw lazily
  // reopens the same target with loadActionLoad.
  impl->EndEncoder();
  MTLBlitEncoderRef blit = [impl->cmd blitCommandEncoder];
  [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:rowBytes sourceBytesPerImage:imgBytes
             sourceSize:MTLSizeMake(w, h, 1) toTexture:AsTex(m_texture)
      destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
  [blit endEncoding];
}

// ══════════════════════════════════════════════════════
//  MetalRT
// ══════════════════════════════════════════════════════

bool MetalRT::LoadAPIRT() {
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl || !impl->device) return false;
  std::string diagnostic;
  if (!drv->ValidateRenderTarget(number_RT, color_format, depth_format, w, h, GenMips, perColorFormats, diagnostic)) {
    T8_LOG_ERROR("%s", diagnostic.c_str());
    return false;
  }
  // Per-RT colour budget against the active target's maxColorBytesPerPixel (depth excluded).
  // Target required limit is the budget; fall back to the device limit when the target has
  // no requirement (e.g. non-Apple target rows).
  {
    uint32_t requestedBytes = 0;
    for (int i = 0; i < number_RT; ++i) {
      const int fmt = perColorFormats.empty() ? color_format
                                              : (i < (int)perColorFormats.size() ? perColorFormats[i] : color_format);
      requestedBytes += ColorBytesPerPixelForBaseRT(fmt);
    }
    const uint32_t targetBudget = impl->activeTarget.requiredLimits.maxColorBytesPerPixel;
    const uint32_t budget = targetBudget ? targetBudget : impl->availableLimits.maxColorBytesPerPixel;
    if (budget != 0 && requestedBytes > budget) {
      T8_LOG_ERROR("[Metal] Target '%s' render target limit check failed: limit=maxColorBytesPerPixel needed=%u available=%u",
                   impl->activeTarget.name.c_str(), requestedBytes, budget);
      return false;
    }
  }
  vColorTextures.assign(number_RT, nullptr);
  vColorTexturesMTL.assign(number_RT, nullptr);
  m_colorPixelFormats.fill(0);

  const uint32_t mipLevels = GenMips ? CalculateFullMipCount(w, h) : 1;
  for (int i = 0; i < number_RT; ++i) {
    const int fmt = perColorFormats.empty() ? color_format
                                            : (i < (int)perColorFormats.size() ? perColorFormats[i] : color_format);
    const MTLPixelFormat pf = (MTLPixelFormat)PixelFormatFromBaseRT(fmt);
    m_colorPixelFormats[i] = (uint32_t)pf;
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pf
                                                                               width:w height:h mipmapped:(mipLevels > 1)];
    d.mipmapLevelCount = mipLevels;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead |
              (AllowUnorderedAccess ? MTLTextureUsageShaderWrite : 0);
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> tex = [impl->device newTextureWithDescriptor:d];
    if (!tex) {
      T8_LOG_ERROR("[Metal] RT color texture[%d] creation failed (%s %dx%d)", i, MTLFormatName((uint32_t)pf), w, h);
      return false;
    }
    vColorTexturesMTL[i] = RetainObj(tex);

    MetalTexture* wrapper = new MetalTexture();
    wrapper->m_texture = RetainObj(tex);
    wrapper->m_pixelFormat = (uint32_t)pf;
    wrapper->m_width = w; wrapper->m_height = h;
    wrapper->m_mipLevels = (int)mipLevels;
    wrapper->m_arrayLength = 1;
    wrapper->x = (unsigned int)w; wrapper->y = (unsigned int)h;
    wrapper->m_channels = 4;
    wrapper->m_storageUsage = AllowUnorderedAccess;
    wrapper->params = CLAMP_TO_EDGE | LINEAR_FILTER;
    wrapper->SetTextureParams();
    vColorTextures[i] = wrapper;
  }

  m_depthPixelFormat = 0;
  if (depth_format != BaseRT::NOTHING) {
    if (depth_format != BaseRT::F32 && depth_format != BaseRT::FD16) {
      T8_LOG_ERROR("[Metal] RT depth format %d unsupported", depth_format);
      return false;
    }
    MTLTextureDescriptor* dd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                               width:w height:h mipmapped:NO];
    dd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    dd.storageMode = MTLStorageModePrivate;
    id<MTLTexture> dtex = [impl->device newTextureWithDescriptor:dd];
    if (!dtex) { T8_LOG_ERROR("[Metal] RT depth texture creation failed"); return false; }
    m_depthTexture = RetainObj(dtex);
    m_depthPixelFormat = (uint32_t)MTLPixelFormatDepth32Float;

    MetalTexture* dw = new MetalTexture();
    dw->m_texture = RetainObj(dtex);
    dw->m_pixelFormat = (uint32_t)MTLPixelFormatDepth32Float;
    dw->m_width = w; dw->m_height = h;
    dw->m_mipLevels = 1; dw->m_arrayLength = 1;
    dw->x = (unsigned int)w; dw->y = (unsigned int)h;
    dw->m_channels = 1;
    dw->m_isDepth = true;
    dw->params = CLAMP_TO_BORDER | NEAREST_FILTER;
    dw->SetTextureParams();
    pDepthTexture = dw;
  } else {
    pDepthTexture = nullptr;
  }

  // Initial content: clear all attachments to 0 (mirrors Vulkan's init clear so first load/sample is defined).
  if (impl->queue && impl->device) {
    id<MTLCommandBuffer> cb = [impl->queue commandBuffer];
    MTLRenderPassDescriptor* desc = [MTLRenderPassDescriptor renderPassDescriptor];
    for (int i = 0; i < number_RT; ++i) {
      desc.colorAttachments[i].texture = AsTex(vColorTexturesMTL[i]);
      desc.colorAttachments[i].loadAction = MTLLoadActionClear;
      desc.colorAttachments[i].storeAction = MTLStoreActionStore;
      desc.colorAttachments[i].clearColor = MTLClearColorMake(0, 0, 0, 0);
    }
    if (m_depthTexture) {
      desc.depthAttachment.texture = AsTex(m_depthTexture);
      desc.depthAttachment.loadAction = MTLLoadActionClear;
      desc.depthAttachment.storeAction = MTLStoreActionStore;
      desc.depthAttachment.clearDepth = 0.0;
    }
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:desc];
    [enc endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status == MTLCommandBufferStatusError) {
      impl->RecordGpuError("RT init clear", cb.error);
    }
  }

  T8_LOG_INFO("[Metal] LoadAPIRT OK (%dx%d, %d color, depth=%s, mips=%u)", w, h, number_RT,
              depth_format != BaseRT::NOTHING ? "yes" : "no", mipLevels);
  return true;
}

void MetalRT::DestroyAPIRT() {
  InvalidateDriverBindings();
  for (auto* tex : vColorTextures) {
    if (tex) delete static_cast<MetalTexture*>(tex);
  }
  vColorTextures.clear();
  for (void*& p : vColorTexturesMTL) ReleaseObj(p);
  vColorTexturesMTL.clear();
  if (pDepthTexture) {
    delete static_cast<MetalTexture*>(pDepthTexture);
    pDepthTexture = nullptr;
  }
  ReleaseObj(m_depthTexture);
  m_depthPixelFormat = 0;
  m_colorPixelFormats.fill(0);
}

MetalRT::~MetalRT() { DestroyAPIRT(); }

void MetalRT::Set(const DeviceContext& context) { SetInternal(context, false); }
void MetalRT::SetLoad(const DeviceContext& context) { SetInternal(context, true); }

void MetalRT::SetInternal(const DeviceContext& context, bool preserve) {
  (void)context;
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl) return;
  impl->StartRTPass(this, preserve, 0.0f, 0.0f, 0.0f, 0.0f, true);
  T8_LOG_TRACE("[Metal] RT::Set%s %dx%d (%d attachments)", preserve ? "Load" : "", w, h, number_RT);
}

void MetalRT::ChangeCubeDepthTexture(int i) {
  T8_LOG_TRACE("[Metal] ChangeCubeDepthTexture(%d)", i);
}

// ══════════════════════════════════════════════════════
//  Buffers
// ══════════════════════════════════════════════════════

void* MetalVertexBuffer::GetAPIObject() const { return m_buffer; }
void** MetalVertexBuffer::GetAPIObjectReference() const { return nullptr; }

void MetalVertexBuffer::Create(const Device& device, BufferDesc desc, void* initialData) {
  (void)device;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Vertex, initialData ? desc.byteWidth : 0, 0);
  descriptor = desc;
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl || !impl->device || desc.byteWidth == 0) return;
  id<MTLBuffer> buf = initialData
    ? [impl->device newBufferWithBytes:initialData length:desc.byteWidth options:MTLResourceStorageModeShared]
    : [impl->device newBufferWithLength:desc.byteWidth options:MTLResourceStorageModeShared];
  if (!buf) { T8_LOG_ERROR("[Metal] VB create failed (%u bytes)", desc.byteWidth); return; }
  if (initialData) sysMemCpy.assign((char*)initialData, (char*)initialData + desc.byteWidth);
  m_buffer = RetainObj(buf);
  T8_LOG_DEBUG("[Metal] VB created: %d bytes", desc.byteWidth);
  if (initialData) RuntimeTelemetry::RecordStaging(RuntimeTelemetry::UploadResource::Vertex, 0, 1);
}

void MetalVertexBuffer::Set(const DeviceContext& deviceContext, const unsigned stride, const unsigned offset) {
  const_cast<DeviceContext*>(&deviceContext)->actualVertexBuffer = this;
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl) return;
  // The transient ring copy mirrors the whole buffer from byte 0 (see
  // UpdateFromSystemCopy/UpdateFromBuffer), so the caller's offset applies
  // to the ring buffer exactly as it does to the primary buffer.
  m_lastSetOffset = offset;
  impl->pendingVB = (m_ringBuffer != nullptr) ? AsBuf(m_ringBuffer) : AsBuf(m_buffer);
  impl->pendingVBOffset = offset;
  impl->pendingVBStride = stride;
}

void MetalVertexBuffer::UpdateFromSystemCopy(const DeviceContext& deviceContext) {
  (void)deviceContext;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Vertex, sysMemCpy.size(), 0);
  if (!m_buffer || sysMemCpy.empty()) return;
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  if (!drv) return;
  // Stage into a transient shared buffer so a previous in-flight frame reading m_buffer /
  // the old ring copy is never overwritten by the CPU.
  const size_t copyLen = std::min(sysMemCpy.size(), (size_t)descriptor.byteWidth);
  MTLBufferRef oldBuffer = AsBuf(m_buffer);
  MTLBufferRef oldRing = AsBuf(m_ringBuffer);
  void* retained = drv->CreateTransientBuffer(nullptr, descriptor.byteWidth);
  if (!retained) return;
  MTLBufferRef staged = AsBuf(retained);
  memcpy(staged.contents, sysMemCpy.data(), copyLen);
  ReleaseObj(m_ringBuffer);
  m_ringBuffer = RetainObj(staged);
  m_ringSize = descriptor.byteWidth;
  MetalDriver::Impl* impl = drv->GetImpl();
  if (impl && (impl->pendingVB == oldBuffer || impl->pendingVB == oldRing)) {
    impl->pendingVB = AsBuf(m_ringBuffer);
    impl->pendingVBOffset = m_lastSetOffset;
  }
}

void MetalVertexBuffer::UpdateFromBuffer(const DeviceContext& deviceContext, const void* buffer) {
  (void)deviceContext;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Vertex, descriptor.byteWidth, 0);
  if (!buffer || descriptor.byteWidth == 0) return;
  sysMemCpy.assign((char*)buffer, (char*)buffer + descriptor.byteWidth);
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  MetalDriver::Impl* impl = drv->GetImpl();
  void* retained = drv->CreateTransientBuffer(buffer, descriptor.byteWidth);
  if (!retained) return;
  ReleaseObj(m_ringBuffer);
  m_ringBuffer = RetainObj(AsBuf(retained));
  m_ringSize = descriptor.byteWidth;
  // Rebind immediately at the pending level; stride and offset stay whatever the last Set recorded.
  impl->pendingVB = AsBuf(m_ringBuffer);
  impl->pendingVBOffset = m_lastSetOffset;
}

void MetalVertexBuffer::release() {
  // The encoder state caches the bound MTLBuffer address and pendingVB holds a strong reference;
  // invalidate before freeing so a reused address cannot be skipped by DrawIndexed.
  if (g_pBaseDriver) {
    if (MetalDriver::Impl* impl = static_cast<MetalDriver*>(g_pBaseDriver)->GetImpl()) {
      const MTLBufferRef oldBuffer = AsBuf(m_buffer);
      const MTLBufferRef oldRing = AsBuf(m_ringBuffer);
      if ((oldBuffer && impl->pendingVB == oldBuffer) || (oldRing && impl->pendingVB == oldRing)) {
        impl->pendingVB = nil;
        impl->pendingVBOffset = 0;
        impl->pendingVBStride = 0;
      }
    }
    InvalidateDriverBindings();
  }
  ReleaseObj(m_ringBuffer);
  ReleaseObj(m_buffer);
  sysMemCpy.clear();
  m_lastSetOffset = 0;
  delete this;
}

void* MetalIndexBuffer::GetAPIObject() const { return m_buffer; }
void** MetalIndexBuffer::GetAPIObjectReference() const { return nullptr; }

void MetalIndexBuffer::Create(const Device& device, BufferDesc desc, void* initialData) {
  (void)device;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Index, initialData ? desc.byteWidth : 0, 0);
  descriptor = desc;
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl || !impl->device || desc.byteWidth == 0) return;
  id<MTLBuffer> buf = initialData
    ? [impl->device newBufferWithBytes:initialData length:desc.byteWidth options:MTLResourceStorageModeShared]
    : [impl->device newBufferWithLength:desc.byteWidth options:MTLResourceStorageModeShared];
  if (!buf) { T8_LOG_ERROR("[Metal] IB create failed (%u bytes)", desc.byteWidth); return; }
  if (initialData) sysMemCpy.assign((char*)initialData, (char*)initialData + desc.byteWidth);
  m_buffer = RetainObj(buf);
  T8_LOG_DEBUG("[Metal] IB created: %d bytes", desc.byteWidth);
  if (initialData) RuntimeTelemetry::RecordStaging(RuntimeTelemetry::UploadResource::Index, 0, 1);
}

void MetalIndexBuffer::Set(const DeviceContext& deviceContext, const unsigned offset, IndexBufferFormat::E format) {
  const_cast<DeviceContext*>(&deviceContext)->actualIndexBuffer = this;
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl) return;
  // The transient ring copy mirrors the whole buffer from byte 0 (see
  // UpdateFromSystemCopy/UpdateFromBuffer), so the caller's offset applies
  // to the ring buffer exactly as it does to the primary buffer. Dropping
  // it to 0 here would start the draw at the first index after an update.
  m_lastSetOffset = offset;
  impl->pendingIB = (m_ringBuffer != nullptr) ? AsBuf(m_ringBuffer) : AsBuf(m_buffer);
  impl->pendingIBOffset = offset;
  impl->pendingIB16 = (format == IndexBufferFormat::R16);
}

void MetalIndexBuffer::UpdateFromSystemCopy(const DeviceContext& deviceContext) {
  (void)deviceContext;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Index, sysMemCpy.size(), 0);
  if (!m_buffer || sysMemCpy.empty()) return;
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  if (!drv) return;
  const size_t copyLen = std::min(sysMemCpy.size(), (size_t)descriptor.byteWidth);
  MTLBufferRef oldBuffer = AsBuf(m_buffer);
  MTLBufferRef oldRing = AsBuf(m_ringBuffer);
  // Stage into a transient shared buffer so a previous in-flight frame reading the old
  // index buffer copy is never overwritten by the CPU.
  void* retained = drv->CreateTransientBuffer(nullptr, descriptor.byteWidth);
  if (!retained) return;
  MTLBufferRef staged = AsBuf(retained);
  memcpy(staged.contents, sysMemCpy.data(), copyLen);
  ReleaseObj(m_ringBuffer);
  m_ringBuffer = RetainObj(staged);
  MetalDriver::Impl* impl = drv->GetImpl();
  if (impl && (impl->pendingIB == oldBuffer || impl->pendingIB == oldRing)) {
    impl->pendingIB = AsBuf(m_ringBuffer);
    impl->pendingIBOffset = m_lastSetOffset;
  }
}

void MetalIndexBuffer::UpdateFromBuffer(const DeviceContext& deviceContext, const void* buffer) {
  (void)deviceContext;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Index, descriptor.byteWidth, 0);
  if (!buffer || descriptor.byteWidth == 0) return;
  sysMemCpy.assign((char*)buffer, (char*)buffer + descriptor.byteWidth);
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  if (!drv) return;
  MTLBufferRef oldBuffer = AsBuf(m_buffer);
  MTLBufferRef oldRing = AsBuf(m_ringBuffer);
  void* retained = drv->CreateTransientBuffer(buffer, descriptor.byteWidth);
  if (!retained) return;
  ReleaseObj(m_ringBuffer);
  m_ringBuffer = RetainObj(AsBuf(retained));
  MetalDriver::Impl* impl = drv->GetImpl();
  if (impl && (impl->pendingIB == oldBuffer || impl->pendingIB == oldRing)) {
    impl->pendingIB = AsBuf(m_ringBuffer);
    impl->pendingIBOffset = m_lastSetOffset;
  }
}

void MetalIndexBuffer::release() {
  // Clear a pending bind before freeing the MTLBuffer; InvalidateCachedBindings matches the
  // other buffer/texture release paths.
  if (g_pBaseDriver) {
    if (MetalDriver::Impl* impl = static_cast<MetalDriver*>(g_pBaseDriver)->GetImpl()) {
      const MTLBufferRef oldBuffer = AsBuf(m_buffer);
      const MTLBufferRef oldRing = AsBuf(m_ringBuffer);
      if ((oldBuffer && impl->pendingIB == oldBuffer) || (oldRing && impl->pendingIB == oldRing)) {
        impl->pendingIB = nil;
        impl->pendingIBOffset = 0;
        impl->pendingIB16 = false;
      }
    }
    InvalidateDriverBindings();
  }
  ReleaseObj(m_ringBuffer);
  ReleaseObj(m_buffer);
  sysMemCpy.clear();
  m_lastSetOffset = 0;
  delete this;
}

void* MetalConstantBuffer::GetAPIObject() const { return m_buffer; }
void** MetalConstantBuffer::GetAPIObjectReference() const { return nullptr; }

void MetalConstantBuffer::Create(const Device& device, BufferDesc desc, void* initialData) {
  (void)device;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Uniform, initialData ? desc.byteWidth : 0, 0);
  descriptor = desc;
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl || !impl->device) return;
  m_alignedSize = MetalAlignUp(desc.byteWidth, 256);
  if (m_alignedSize == 0) m_alignedSize = 256;
  id<MTLBuffer> buf = [impl->device newBufferWithLength:m_alignedSize options:MTLResourceStorageModeShared];
  if (!buf) { T8_LOG_ERROR("[Metal] CB create failed size=%u", m_alignedSize); return; }
  if (initialData) {
    sysMemCpy.assign((char*)initialData, (char*)initialData + desc.byteWidth);
    memcpy(buf.contents, initialData, desc.byteWidth);
  }
  m_buffer = RetainObj(buf);
  T8_LOG_DEBUG("[Metal] CB created: %d bytes (aligned=%u)", desc.byteWidth, m_alignedSize);
  if (initialData) RuntimeTelemetry::RecordStaging(RuntimeTelemetry::UploadResource::Uniform, 0, 1);
}

void MetalConstantBuffer::Set(const DeviceContext& deviceContext, unsigned int slot) {
  const_cast<DeviceContext*>(&deviceContext)->actualConstantBuffer = this;
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  MetalDriver::Impl* impl = drv->GetImpl();
  if (!impl || slot >= MetalShader::kMaxCBufferSlots) return;
  if (sysMemCpy.empty()) {
    // Never leave the slot's previous constants bound when this buffer has no data.
    impl->pendingCBs[slot].offset = 0;
    impl->pendingCBs[slot].size = MetalDriver::Impl::kDummyCBSliceSize;
    return;
  }
  if (m_ringEpoch == impl->bindingEpoch) {
    impl->pendingCBs[slot].offset = m_ringOffset;
    impl->pendingCBs[slot].size = m_ringSize;
    return;
  }
  MetalRingAlloc a = drv->AllocateConstantRing(sysMemCpy.data(), (uint32_t)sysMemCpy.size());
  if (!a.valid) {
    // Ring overflow: bind the zeroed dummy slice instead of the slot's stale previous
    // offset/constants. AllocRing already recorded/logged the overflow.
    impl->pendingCBs[slot].offset = 0;
    impl->pendingCBs[slot].size = MetalDriver::Impl::kDummyCBSliceSize;
    return;
  }
  impl->pendingCBs[slot].offset = a.offset;
  impl->pendingCBs[slot].size = a.size;
  m_ringEpoch = impl->bindingEpoch;
  m_ringOffset = a.offset;
  m_ringSize = a.size;
  T8_LOG_TRACE("[Metal] CB::Set slot=%u offset=%u dataSize=%zu", slot, a.offset, sysMemCpy.size());
}

void MetalConstantBuffer::UpdateFromSystemCopy(const DeviceContext& deviceContext) {
  (void)deviceContext;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Uniform, sysMemCpy.size(), 0);
  m_ringEpoch = 0;  // shaders read the ring copy made by the next Set
}

void MetalConstantBuffer::UpdateFromBuffer(const DeviceContext& deviceContext, const void* buffer) {
  (void)deviceContext;
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Uniform, descriptor.byteWidth, 0);
  if (!buffer) return;
  sysMemCpy.assign((char*)buffer, (char*)buffer + descriptor.byteWidth);
  m_ringEpoch = 0;  // shaders read the ring copy made by the next Set
}

void MetalConstantBuffer::release() {
  ReleaseObj(m_buffer);
  sysMemCpy.clear();
  delete this;
}

// ══════════════════════════════════════════════════════
//  MetalShader
// ══════════════════════════════════════════════════════

static id<MTLLibrary> CompileMSLLibrary(id<MTLDevice> dev, const std::string& msl, const std::string& debugName, const char* stage) {
  if (!dev || msl.empty()) return nil;
  MTLCompileOptions* opts = [MTLCompileOptions new];
  opts.languageVersion = MTLLanguageVersion3_0;
  NSError* err = nil;
  NSString* src = [NSString stringWithUTF8String:msl.c_str()];
  id<MTLLibrary> lib = [dev newLibraryWithSource:src options:opts error:&err];
  if (!lib) {
    std::error_code ec;
    std::filesystem::path dumpPath =
        std::filesystem::temp_directory_path(ec) / ("t850_metal_fail_" + debugName + "_" + stage + ".msl");
    if (ec) dumpPath = std::filesystem::path("/tmp") / ("t850_metal_fail_" + debugName + "_" + stage + ".msl");
    const std::string path = dumpPath.string();
    std::ofstream out(dumpPath, std::ios::binary);
    out << msl;
    T8_LOG_ERROR("[Metal] MSL compile failed (%s %s): %s (source: %s)", debugName.c_str(), stage,
                 err ? [[err localizedDescription] UTF8String] : "unknown", path.c_str());
    return nil;
  }
  return lib;
}

static id<MTLArgumentEncoder> BuildArgEncoder(id<MTLDevice> dev, const metal::StageResult& stage) {
  if (!dev || stage.args.empty()) return nil;
  std::vector<metal::ArgMember> sorted = stage.args;
  std::sort(sorted.begin(), sorted.end(), [](const metal::ArgMember& a, const metal::ArgMember& b) { return a.id < b.id; });
  NSMutableArray<MTLArgumentDescriptor*>* descs = [NSMutableArray arrayWithCapacity:sorted.size()];
  for (const auto& a : sorted) {
    MTLArgumentDescriptor* d = [[MTLArgumentDescriptor alloc] init];
    d.index = a.id;
    d.arrayLength = 1;
    switch (a.kind) {
      case metal::ArgKind::UniformBuffer:
      case metal::ArgKind::ReadOnlyBuffer:
        d.dataType = MTLDataTypePointer;
        d.access = MTLBindingAccessReadOnly;
        break;
      case metal::ArgKind::ReadWriteBuffer:
        d.dataType = MTLDataTypePointer;
        d.access = MTLBindingAccessReadWrite;
        break;
      case metal::ArgKind::Texture:
        d.dataType = MTLDataTypeTexture;
        d.access = a.writeAccess ? MTLBindingAccessReadWrite : MTLBindingAccessReadOnly;
        d.textureType = a.isCube ? MTLTextureTypeCube : MTLTextureType2D;
        break;
      case metal::ArgKind::Sampler:
        d.dataType = MTLDataTypeSampler;
        d.access = MTLBindingAccessReadOnly;
        break;
      default:
        d.dataType = MTLDataTypePointer;
        d.access = MTLBindingAccessReadOnly;
        break;
    }
    [descs addObject:d];
  }
  return [dev newArgumentEncoderWithArguments:descs];
}

bool MetalShader::CreateShaderAPI(std::string src_vs, std::string src_fs,
                                  const std::string& vs_name, const std::string& fs_name) {
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  MetalDriver::Impl* impl = drv ? drv->GetImpl() : nullptr;
  if (!impl || !impl->device) return false;
  m_vsName = vs_name.empty() ? std::string("<inline>") : vs_name;
  m_fsName = fs_name.empty() ? std::string("<inline>") : fs_name;

  const std::string flow = g_config.metalShaderFlow;
  auto StemOf = [](const std::string& name, bool* isNativeName) -> std::string {
    const size_t slash = name.find_last_of("/\\");
    const std::string base = (slash == std::string::npos) ? name : name.substr(slash + 1);
    const size_t dot = base.find_last_of('.');
    const std::string ext = (dot == std::string::npos) ? std::string() : base.substr(dot);
    bool hlslOrMetal = (ext == ".hlsl" || ext == ".metal" || ext == ".HLSL" || ext == ".METAL");
    if (isNativeName) *isNativeName = hlslOrMetal;
    return (dot == std::string::npos) ? base : base.substr(0, dot);
  };
  bool vsNamed = false, fsNamed = false;
  const std::string vsStem = StemOf(vs_name, &vsNamed);
  const std::string fsStem = StemOf(fs_name, &fsNamed);
  const bool isNamed = vsNamed && fsNamed;

  const ProfileTargetDesc& activeTarget = GetActiveProfileTarget();
  auto IsTargetShader = [&](const std::string& stem) -> bool {
    return std::find(activeTarget.targetShaders.begin(), activeTarget.targetShaders.end(), stem) !=
           activeTarget.targetShaders.end();
  };
  auto NativePathFor = [&](const std::string& stem) -> std::string {
    if (IsTargetShader(stem)) {
      return "Shaders/targets/" + activeTarget.name + "/" + stem + ".metal";
    }
    return "Shaders/" + stem + ".metal";
  };
  const bool vsTarget = isNamed && IsTargetShader(vsStem);
  const bool fsTarget = isNamed && IsTargetShader(fsStem);
  const std::string vsPath = isNamed ? NativePathFor(vsStem) : std::string();
  const std::string fsPath = isNamed ? NativePathFor(fsStem) : std::string();

  metal::GraphicsResult result;
  std::string error;
  std::string sourceTag;
  std::string dbg;
  id<MTLLibrary> vsLib = nil;
  id<MTLLibrary> fsLib = nil;
  id<MTLFunction> vsFn = nil;
  id<MTLFunction> fsFn = nil;

  // Compile a stage pair (MSL -> libraries -> entry-point functions). Returns false with *why.
  auto CompileStages = [&](const metal::GraphicsResult& gr, const std::string& tag, std::string* why) -> bool {
    id<MTLLibrary> vl = CompileMSLLibrary(impl->device, gr.vs.msl, tag, "vs");
    if (!vl) { if (why) *why = "VS MSL compile failed"; return false; }
    id<MTLLibrary> fl = CompileMSLLibrary(impl->device, gr.fs.msl, tag, "fs");
    if (!fl) { if (why) *why = "FS MSL compile failed"; return false; }
    id<MTLFunction> vf = [vl newFunctionWithName:[NSString stringWithUTF8String:gr.vs.entryPoint.c_str()]];
    id<MTLFunction> ff = [fl newFunctionWithName:[NSString stringWithUTF8String:gr.fs.entryPoint.c_str()]];
    if (!vf) { if (why) *why = "missing VS entry point '" + gr.vs.entryPoint + "'"; return false; }
    if (!ff) { if (why) *why = "missing FS entry point '" + gr.fs.entryPoint + "'"; return false; }
    vsLib = vl; fsLib = fl; vsFn = vf; fsFn = ff;
    return true;
  };

  bool usedNative = false;
  bool nativeAttempted = false;
  bool targetFailure = false;
  std::string failPath, failStem, failReason;
  if (flow != "spirv" && isNamed) {
    nativeAttempted = true;
    const metal::NativeIncludeReader readInclude = [](const std::string& includePath,
                                                      std::string& text) {
      return ResourceLocator::Instance().ReadText("Shaders/" + includePath, text);
    };
    std::string vsRaw, fsRaw, vsPre, fsPre, diag;
    bool ok = true;
    auto failOn = [&](const std::string& path, const std::string& stem, bool isTarget,
                      const std::string& reason) {
      ok = false;
      failPath = path;
      failStem = stem;
      targetFailure = isTarget;
      failReason = reason;
    };
    if (!ResourceLocator::Instance().ReadText(vsPath, vsRaw)) failOn(vsPath, vsStem, vsTarget, "missing");
    else if (!ResourceLocator::Instance().ReadText(fsPath, fsRaw)) failOn(fsPath, fsStem, fsTarget, "missing");
    if (ok && !metal::PreprocessNativeMetal(vsRaw, vsPath, m_sourceDefines, vsPre, diag, readInclude)) {
      failOn(vsPath, vsStem, vsTarget, diag.empty() ? "preprocess failed" : diag);
    }
    if (ok && !metal::PreprocessNativeMetal(fsRaw, fsPath, m_sourceDefines, fsPre, diag, readInclude)) {
      failOn(fsPath, fsStem, fsTarget, diag.empty() ? "preprocess failed" : diag);
    }
    if (ok) {
      metal::GraphicsResult nativeRes;
      std::string perr;
      if (!metal::ParseNativeGraphicsStages(vsPre, fsPre, vs_name, fs_name, nativeRes, &perr) ||
          !nativeRes.vs.valid || !nativeRes.fs.valid) {
        const bool vsError = perr.rfind("vertex:", 0) == 0;
        failOn(vsError ? vsPath : fsPath, vsError ? vsStem : fsStem,
               vsError ? vsTarget : fsTarget, perr.empty() ? "parse failed" : perr);
      } else {
        std::string why;
        const std::string nativeDbg = vsStem + "_" + fsStem + "_native";
        if (!CompileStages(nativeRes, nativeDbg, &why)) {
          const bool vsError = why.rfind("VS ", 0) == 0 || why.rfind("missing VS ", 0) == 0;
          failOn(vsError ? vsPath : fsPath, vsError ? vsStem : fsStem,
                 vsError ? vsTarget : fsTarget, why);
        } else {
          result = std::move(nativeRes);
          usedNative = true;
          sourceTag = "native";
          dbg = nativeDbg;
        }
      }
    }
    if (!ok && (flow == "metal" || targetFailure)) {
      if (targetFailure) {
        if (failReason == "missing") {
          T8_LOG_ERROR("[Metal] Native target shader missing: target='%s' shader='%s' path='%s'",
                       activeTarget.name.c_str(), failStem.c_str(), failPath.c_str());
        } else {
          T8_LOG_ERROR("[Metal] Native target shader failed: target='%s' shader='%s' path='%s' (%s)",
                       activeTarget.name.c_str(), failStem.c_str(), failPath.c_str(),
                       failReason.c_str());
        }
      } else {
        T8_LOG_ERROR("[Metal] Native shader '%s' failed (%s)", failPath.c_str(), failReason.c_str());
      }
      return false;
    }
  } else if (flow == "metal" && !isNamed) {
    T8_LOG_INFO("[Metal] Shader '%s'/'%s' is inline; using SPIR-V translation", vs_name.c_str(), fs_name.c_str());
  }

  if (!usedNative) {
#if defined(T850_METAL_NATIVE_ONLY)
    // Native-only build: the HLSL -> SPIR-V -> MSL translator is not compiled in.
    if (flow == "spirv") {
      T8_LOG_ERROR("[Metal] --shaderFlow spirv requested but this build has no translator (T850_METAL_NATIVE_ONLY) for '%s'/'%s'", vs_name.c_str(), fs_name.c_str());
    } else if (nativeAttempted) {
      T8_LOG_ERROR("[Metal] Native shader '%s' failed (%s)", failPath.c_str(), failReason.c_str());
    } else {
      T8_LOG_ERROR("[Metal] Shader '%s'/'%s' has no native .metal twin and this build has no translator (T850_METAL_NATIVE_ONLY)", vs_name.c_str(), fs_name.c_str());
    }
    return false;
#else
    if (nativeAttempted) {
      T8_LOG_INFO("[Metal] Native shader '%s' failed (%s); falling back to SPIR-V translation", failPath.c_str(), failReason.c_str());
    }
    if (!metal::TranslateGraphicsShader(src_vs, src_fs, vs_name, fs_name, result, &error)) {
      T8_LOG_ERROR("[Metal] Shader translation failed (VS='%s' FS='%s'): %s", vs_name.c_str(), fs_name.c_str(), error.c_str());
      return false;
    }
    if (!result.vs.valid || !result.fs.valid) {
      T8_LOG_ERROR("[Metal] Shader translation returned invalid stages (VS='%s' FS='%s')", vs_name.c_str(), fs_name.c_str());
      return false;
    }
    dbg = vs_name.empty() ? std::string("inline") : (vs_name + "_" + fs_name);
    std::string why;
    if (!CompileStages(result, dbg, &why)) {
      if (why.rfind("missing ", 0) == 0) {
        T8_LOG_ERROR("[Metal] Missing entry point (VS='%s' entry=%s, FS='%s' entry=%s)", vs_name.c_str(), result.vs.entryPoint.c_str(),
                     fs_name.c_str(), result.fs.entryPoint.c_str());
      } else {
        T8_LOG_ERROR("[Metal] MSL compile failed (%s)", why.c_str());
      }
      return false;
    }
    sourceTag = isNamed ? "translated" : "translated (inline)";
#endif
  }

  m_vs = std::move(result.vs);
  m_fs = std::move(result.fs);
  m_vsLibrary = RetainObj(vsLib);
  m_fsLibrary = RetainObj(fsLib);
  m_vsFunction = RetainObj(vsFn);
  m_fsFunction = RetainObj(fsFn);
  if (!m_vs.args.empty()) {
    id<MTLArgumentEncoder> enc = BuildArgEncoder(impl->device, m_vs);
    if (!enc) { T8_LOG_ERROR("[Metal] VS argument encoder creation failed (%s)", dbg.c_str()); return false; }
    m_vsArgEncoder = RetainObj(enc);
    m_vsArgEncodedLength = (uint32_t)enc.encodedLength;
  }
  if (!m_fs.args.empty()) {
    id<MTLArgumentEncoder> enc = BuildArgEncoder(impl->device, m_fs);
    if (!enc) { T8_LOG_ERROR("[Metal] FS argument encoder creation failed (%s)", dbg.c_str()); return false; }
    m_fsArgEncoder = RetainObj(enc);
    m_fsArgEncodedLength = (uint32_t)enc.encodedLength;
  }

  vertexStride = (int)m_vs.vertexStride;
  usesStageIn = m_vs.usesStageIn;
  for (int i = 0; i < kMaxCBufferSlots; ++i) cbvBindings[i] = -1;
  for (int i = 0; i < kMaxTextureSlots; ++i) { srvBindings[i] = -1; samplerBindings[i] = -1; srvIsCubemap[i] = false; }
  auto recordStage = [this](const metal::StageResult& st) {
    for (size_t i = 0; i < st.args.size(); ++i) {
      const metal::ArgMember& a = st.args[i];
      if (a.kind == metal::ArgKind::UniformBuffer) {
        int slot = (a.binding >= (uint32_t)kMaxTextureSlots) ? (int)a.binding - kMaxTextureSlots : (int)a.binding;
        if (slot >= 0 && slot < kMaxCBufferSlots) cbvBindings[slot] = (int)i;
      } else if (a.kind == metal::ArgKind::Texture) {
        int slot = (int)a.binding;
        if (slot >= 0 && slot < kMaxTextureSlots) { srvBindings[slot] = (int)i; srvIsCubemap[slot] = a.isCube; }
      } else if (a.kind == metal::ArgKind::Sampler) {
        int slot = -1;
        for (const auto& t : st.args)
          if (t.kind == metal::ArgKind::Texture && !a.pairedTexture.empty() && t.name == a.pairedTexture) { slot = (int)t.binding; break; }
        if (slot < 0) slot = (int)a.binding;
        if (slot >= 0 && slot < kMaxTextureSlots) samplerBindings[slot] = (int)i;
      }
    }
  };
  recordStage(m_vs);
  recordStage(m_fs);

  std::string nativePathInfo;
  if (usedNative) {
    nativePathInfo = " nativeVS='" + vsPath + "' nativeFS='" + fsPath + "'";
  }
  T8_LOG_INFO("[Metal] Shader '%s'/'%s': VS args=%zu (encLen=%u) FS args=%zu (encLen=%u) inputs=%zu stride=%d stageIn=%d source=%s target='%s'%s",
              vs_name.c_str(), fs_name.c_str(), m_vs.args.size(), m_vsArgEncodedLength,
              m_fs.args.size(), m_fsArgEncodedLength, m_vs.inputs.size(), vertexStride,
              (int)usesStageIn, sourceTag.c_str(), activeTarget.name.c_str(),
              nativePathInfo.c_str());
  if (std::getenv("T850_METAL_DUMP_ARGS")) {
    auto dumpArgs = [&](const char* stage, const metal::StageResult& st) {
      for (const auto& a : st.args)
        T8_LOG_INFO("[MetalArgs] %s/%s %s id=%u kind=%d name=%s binding=%u cube=%d cmp=%d write=%d paired=%s size=%u setBuf=%u",
                    vs_name.c_str(), fs_name.c_str(), stage, a.id, (int)a.kind, a.name.c_str(), a.binding,
                    (int)a.isCube, (int)a.depthCompare, (int)a.writeAccess, a.pairedTexture.c_str(), a.uniformSize, st.setBufferIndex);
    };
    dumpArgs("VS", m_vs);
    dumpArgs("FS", m_fs);
  }
  return true;
}

void MetalShader::Set(const DeviceContext& deviceContext) {
  // DrawIndexed selects the pipeline, because blend, depth and cull state may still change.
  const_cast<DeviceContext*>(&deviceContext)->actualShaderSet = this;
}

void MetalShader::DestroyAPIShader() {
  for (StageArgCache& cache : m_argCache) cache = StageArgCache{};
  for (auto& perStage : m_samplerFallbackLogged)
    for (uint32_t& bits : perStage) bits = 0;
  ReleaseObj(m_vsArgEncoder);
  ReleaseObj(m_fsArgEncoder);
  ReleaseObj(m_vsFunction);
  ReleaseObj(m_fsFunction);
  ReleaseObj(m_vsLibrary);
  ReleaseObj(m_fsLibrary);
  ReleaseObj(m_vertexDescriptor);
  m_vsArgEncodedLength = 0;
  m_fsArgEncodedLength = 0;
}

// ══════════════════════════════════════════════════════
//  MetalDevice
// ══════════════════════════════════════════════════════

void* MetalDevice::GetAPIObject() const { return nullptr; }
void** MetalDevice::GetAPIObjectReference() const { return nullptr; }
void MetalDevice::release() {}

Buffer* MetalDevice::CreateBuffer(BufferType::E bufferType, BufferDesc desc, void* initialData) {
  T8_LOG_DEBUG("[Metal] CreateBuffer type=%d size=%d", bufferType, desc.byteWidth);
  Buffer* buf = nullptr;
  switch (bufferType) {
    case BufferType::VERTEX:   buf = new MetalVertexBuffer;   break;
    case BufferType::INDEX:    buf = new MetalIndexBuffer;    break;
    case BufferType::CONSTANT: buf = new MetalConstantBuffer; break;
  }
  if (buf) buf->Create(*this, desc, initialData);
  return buf;
}

ShaderBase* MetalDevice::CreateShader(std::string src_vs, std::string src_fs, ShaderKey key,
                                      const std::string& vs_name, const std::string& fs_name) {
  MetalShader* sh = new MetalShader();
  if (!sh->CreateShader(src_vs, src_fs, key, vs_name, fs_name)) {
    sh->release();
    return nullptr;
  }
  return sh;
}

Texture* MetalDevice::CreateTexture(std::string path) {
  MetalTexture* tex = new MetalTexture;
  if (!tex->LoadTexture(path.c_str())) {
    delete tex;
    return nullptr;
  }
  return tex;
}

Texture* MetalDevice::CreateTextureFromMemory(const unsigned char* buff, int w, int h, int channels, std::string name) {
  MetalTexture* tex = new MetalTexture;
  tex->LoadFromMemory(buff, w, h, channels, name.c_str());
  return tex;
}

Texture* MetalDevice::CreateCubeMap(const unsigned char* buff, int w, int h) {
  MetalTexture* tex = new MetalTexture;
  tex->CreateCubeMap(buff, w, h);
  return tex;
}

Texture* MetalDevice::CreateFloatTexture(int w, int h, const float* data) {
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture, data && w > 0 && h > 0 ? static_cast<uint64_t>(w) * h * 16 : 0, 0);
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl || !impl->device || w <= 0 || h <= 0) return nullptr;
  if (w <= 0 || h <= 0) return nullptr;
  MetalTexture* tex = new MetalTexture;
  tex->m_isFloatTex = true;
  tex->m_pixelFormat = (uint32_t)MTLPixelFormatRGBA32Float;
  tex->x = (unsigned int)w; tex->y = (unsigned int)h;
  tex->mipmaps = 1; tex->m_channels = 4;
  tex->props = TextBasicFormat::CH_RGBA;
  tex->params = CLAMP_TO_EDGE | NEAREST_FILTER;
  MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
                                                                             width:w height:h mipmapped:NO];
  d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
  d.storageMode = MTLStorageModeShared;
  id<MTLTexture> mtl = [impl->device newTextureWithDescriptor:d];
  if (!mtl) { T8_LOG_ERROR("[Metal] CreateFloatTexture: texture creation failed"); delete tex; return nullptr; }
  if (data) {
    [mtl replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 slice:0 withBytes:data bytesPerRow:(NSUInteger)w * 16 bytesPerImage:(NSUInteger)w * h * 16];
  }
  tex->m_texture = RetainObj(mtl);
  tex->m_width = w; tex->m_height = h; tex->m_mipLevels = 1; tex->m_arrayLength = 1;
  tex->SetTextureParams();
  T8_LOG_INFO("[Metal] CreateFloatTexture: %dx%d RGBA32F", w, h);
  return tex;
}

Texture* MetalDevice::CreateFloatCubeMap(int size, int mipCount, const float* data) {
  MetalDriver::Impl* impl = DriverImpl();
  if (!impl || !impl->device || size <= 0 || mipCount <= 0) return nullptr;
  // RGBA32F linear filtering is not supported on every Apple GPU; use RGBA16F there.
  // IBL cubes are sampled with linear filtering, so 16F is both filterable everywhere
  // and half the memory. The policy is resolved once in InitDriver (impl->floatCubeHalf).
  const bool useHalf = impl->floatCubeHalf;
  const MTLPixelFormat pf = useHalf ? MTLPixelFormatRGBA16Float : MTLPixelFormatRGBA32Float;
  const uint32_t bytesPerPixel = useHalf ? 8u : 16u;
  T8_UPLOAD_SOURCE(RuntimeTelemetry::CurrentUploadSource() == RuntimeTelemetry::UploadSource::Streaming ? RuntimeTelemetry::UploadSource::Streaming : RuntimeTelemetry::UploadSource::AssetLoad);
  T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture, data && size > 0 && mipCount > 0 ? RuntimeTelemetry::TextureUploadBytes(size, size, mipCount, 6, bytesPerPixel) : 0, 0);
  MetalTexture* tex = new MetalTexture;
  tex->m_isFloatTex = true;
  tex->m_isCube = true;
  tex->m_isHalfFloat = useHalf;
  tex->m_pixelFormat = (uint32_t)pf;
  tex->x = (unsigned int)size; tex->y = (unsigned int)size;
  tex->mipmaps = mipCount; tex->m_channels = 4;
  tex->props = TextBasicFormat::CH_RGBA;
  tex->cil_props = CIL_CUBE_MAP;
  tex->params = CLAMP_TO_EDGE | MIPMAPS;

  MTLTextureDescriptor* d = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:pf
                                                                                size:size mipmapped:(mipCount > 1)];
  d.mipmapLevelCount = mipCount;
  d.usage = MTLTextureUsageShaderRead;
  d.storageMode = MTLStorageModePrivate;
  id<MTLTexture> mtl = [impl->device newTextureWithDescriptor:d];
  if (!mtl) { T8_LOG_ERROR("[Metal] CreateFloatCubeMap: texture creation failed"); delete tex; return nullptr; }

  size_t floatCount = 0;
  int mipSize = size;
  for (int mip = 0; mip < mipCount; ++mip) {
    floatCount += (size_t)mipSize * mipSize * 4u * 6u;
    mipSize >>= 1; if (mipSize < 1) mipSize = 1;
  }
  std::vector<float> zeroData;
  std::vector<uint16_t> halfData;
  const uint8_t* sourceBytesPtr = nullptr;
  size_t sourceByteCount = 0;
  if (useHalf) {
    halfData.resize(floatCount);
    if (data) {
      for (size_t i = 0; i < floatCount; ++i) halfData[i] = FloatToHalf(data[i]);
    } else {
      std::fill(halfData.begin(), halfData.end(), (uint16_t)0);
    }
    sourceBytesPtr = reinterpret_cast<const uint8_t*>(halfData.data());
    sourceByteCount = halfData.size() * sizeof(uint16_t);
  } else {
    const float* src = data;
    if (!src) { zeroData.assign(floatCount, 0.0f); src = zeroData.data(); }
    sourceBytesPtr = reinterpret_cast<const uint8_t*>(src);
    sourceByteCount = floatCount * sizeof(float);
  }
  MetalTexUploadLayout layout;
  layout.width = (uint32_t)size;
  layout.height = (uint32_t)size;
  layout.mipCount = (uint32_t)mipCount;
  layout.faces = 6;
  layout.bytesPerUnit = bytesPerPixel;
  layout.compressed = false;
  if (!impl->UploadTextureData(mtl, layout, sourceBytesPtr, sourceByteCount, "CreateFloatCubeMap")) {
    T8_LOG_ERROR("[Metal] CreateFloatCubeMap: upload failed (%dx%d mips=%d %s)", size, size, mipCount,
                 MTLFormatName((uint32_t)pf));
    delete tex;
    return nullptr;
  }
  tex->m_texture = RetainObj(mtl);
  tex->m_width = size; tex->m_height = size; tex->m_mipLevels = mipCount; tex->m_arrayLength = 6;
  tex->SetTextureParams();
  T8_LOG_INFO("[Metal] CreateFloatCubeMap: %dx%d mips=%d %s%s", size, size, mipCount,
              MTLFormatName((uint32_t)pf),
              useHalf && impl->device.supports32BitFloatFiltering ? " (forced half)" : "");
  return tex;
}

BaseRT* MetalDevice::CreateRT(int nrt, int cf, int df, int w, int h, bool genMips, bool allowStorage) {
  MetalRT* rt = new MetalRT;
  rt->AllowUnorderedAccess = allowStorage;
  if (rt->LoadRT(nrt, cf, df, w, h, genMips)) return rt;
  delete rt;
  return nullptr;
}

// ══════════════════════════════════════════════════════
//  MetalDeviceContext
// ══════════════════════════════════════════════════════

void* MetalDeviceContext::GetAPIObject() const { return nullptr; }
void** MetalDeviceContext::GetAPIObjectReference() const { return nullptr; }
void MetalDeviceContext::release() {}

void MetalDeviceContext::SetPrimitiveTopology(Topology::E topology) {
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  MetalDriver::Impl* impl = drv ? drv->GetImpl() : nullptr;
  if (!impl) return;
  switch (topology) {
    case Topology::LINE_LIST:      impl->currentTopology = MTLPrimitiveTypeLine;      break;
    case Topology::LINE_STRIP:     impl->currentTopology = MTLPrimitiveTypeLineStrip; break;
    case Topology::POINT_LIST:     impl->currentTopology = MTLPrimitiveTypePoint;     break;
    case Topology::TRIANGLE_STRIP: impl->currentTopology = MTLPrimitiveTypeTriangleStrip; break;
    case Topology::TRIANLE_LIST:
    default:                       impl->currentTopology = MTLPrimitiveTypeTriangle;  break;
  }
}

void MetalDeviceContext::DrawIndexed(unsigned vertexCount, unsigned startIndex, unsigned startVertex) {
  auto* drv = static_cast<MetalDriver*>(g_pBaseDriver);
  MetalDriver::Impl* impl = drv ? drv->GetImpl() : nullptr;
  if (!impl || !impl->device) return;
  if (!impl->EnsureRenderEncoder()) return;

  MetalDriver::Impl::EncoderState& state = impl->encoderState;
  if (state.cull != (int)impl->currentCull) {
    // Cull/winding are dynamic encoder state (Vulkan maps FRONT_FACES->cull back, BACK_FACES->cull front).
    switch (impl->currentCull) {
      case BaseDriver::BACK_FACES:     [impl->encoder setCullMode:MTLCullModeFront]; break;
      case BaseDriver::FRONT_AND_BACK: [impl->encoder setCullMode:MTLCullModeNone]; break;
      case BaseDriver::FRONT_FACES:
      default:             [impl->encoder setCullMode:MTLCullModeBack]; break;
    }
    if (state.cull < 0) {
      [impl->encoder setFrontFacingWinding:MTLWindingClockwise];
      [impl->encoder setTriangleFillMode:MTLTriangleFillModeFill];
    }
    state.cull = (int)impl->currentCull;
  }
  // Code that draws overlays on this encoder gets it from CurrentRenderEncoder, which clears
  // the remembered state, so everything is set again afterwards.
  impl->ApplyViewportScissor();
  id<MTLDepthStencilState> depthState = impl->GetDepthState(impl->currentDepth);
  if (depthState && state.depth != (__bridge const void*)depthState) {
    state.depth = (__bridge const void*)depthState;
    [impl->encoder setDepthStencilState:depthState];
  }

  MetalShader* shader = static_cast<MetalShader*>(actualShaderSet);
  if (!shader) {
    // No shader bound (e.g. its creation failed): never draw with the previously bound pipeline.
    if (!impl->shaderMissingLogged) {
      impl->shaderMissingLogged = true;
      T8_LOG_ERROR("[Metal] DrawIndexed skipped: no shader bound");
    }
    return;
  }
  id<MTLRenderPipelineState> pso = impl->GetOrCreatePipeline(shader);
  if (!pso) return;  // failure was logged once and negative-cached; do not draw stale pipeline
  if (state.pipeline != (__bridge const void*)pso) {
    state.pipeline = (__bridge const void*)pso;
    [impl->encoder setRenderPipelineState:pso];
  }
  if (!impl->EncodeStageArgs(shader, true)) {
    if (!impl->argEncodeFailureLogged) {
      impl->argEncodeFailureLogged = true;
      T8_LOG_ERROR("[Metal] DrawIndexed skipped: VS argument encoding failed (VS='%s' FS='%s')",
                   shader->m_vsName.c_str(), shader->m_fsName.c_str());
    }
    return;
  }
  if (!impl->EncodeStageArgs(shader, false)) {
    if (!impl->argEncodeFailureLogged) {
      impl->argEncodeFailureLogged = true;
      T8_LOG_ERROR("[Metal] DrawIndexed skipped: FS argument encoding failed (VS='%s' FS='%s')",
                   shader->m_vsName.c_str(), shader->m_fsName.c_str());
    }
    return;
  }
  if (impl->pendingVB && (state.vertexBuffer != (__bridge const void*)impl->pendingVB ||
                          state.vertexOffset != impl->pendingVBOffset)) {
    state.vertexBuffer = (__bridge const void*)impl->pendingVB;
    state.vertexOffset = impl->pendingVBOffset;
    [impl->encoder setVertexBuffer:impl->pendingVB offset:impl->pendingVBOffset atIndex:1];
  }
  if (impl->pendingIB) {
    const MTLIndexType idxType = impl->pendingIB16 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32;
    const NSUInteger idxSize = impl->pendingIB16 ? 2 : 4;
    const NSUInteger ibOffset = impl->pendingIBOffset + (NSUInteger)startIndex * idxSize;
    [impl->encoder drawIndexedPrimitives:impl->currentTopology
                              indexCount:vertexCount
                               indexType:idxType
                             indexBuffer:impl->pendingIB
                       indexBufferOffset:ibOffset
                              instanceCount:1
                                 baseVertex:startVertex
                               baseInstance:0];
    RuntimeTelemetry::RecordDraw(vertexCount);
    if (t850::g_profiler) t850::g_profiler->AddDrawCall(vertexCount);
  }
}

// ══════════════════════════════════════════════════════
//  MetalDriver::Impl — dummy resources, pipeline cache, argument encoding
// ══════════════════════════════════════════════════════

bool MetalDriver::Impl::EnsureDummyResources() {
  if (!device) return false;
  if (dummy2D && dummyCube && nearestSampler && linearSampler && dummyBuffer) return true;
  // 1x1 white 2D dummy (unbound texture slots sample white, mirrors Vulkan).
  {
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:1 height:1 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [device newTextureWithDescriptor:d];
    uint8_t px[4] = { 255, 255, 255, 255 };
    [t replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 slice:0 withBytes:px bytesPerRow:4 bytesPerImage:4];
    dummy2D = t;
  }
  // 1x1x6 black cube dummy.
  {
    MTLTextureDescriptor* d = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm size:1 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [device newTextureWithDescriptor:d];
    uint8_t px[4] = { 0, 0, 0, 255 };
    for (int f = 0; f < 6; ++f)
      [t replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 slice:f withBytes:px bytesPerRow:4 bytesPerImage:4];
    dummyCube = t;
  }
  {
    MTLSamplerDescriptor* sd = [MTLSamplerDescriptor new];
    sd.minFilter = MTLSamplerMinMagFilterNearest;
    sd.magFilter = MTLSamplerMinMagFilterNearest;
    sd.mipFilter = MTLSamplerMipFilterNearest;
    sd.sAddressMode = sd.tAddressMode = sd.rAddressMode = MTLSamplerAddressModeClampToEdge;
    sd.supportArgumentBuffers = YES;
    nearestSampler = [device newSamplerStateWithDescriptor:sd];
    sd.minFilter = MTLSamplerMinMagFilterLinear;
    sd.magFilter = MTLSamplerMinMagFilterLinear;
    sd.mipFilter = MTLSamplerMipFilterLinear;
    linearSampler = [device newSamplerStateWithDescriptor:sd];
  }
  dummyBuffer = [device newBufferWithLength:256 * 1024 options:MTLResourceStorageModeShared];
  if (dummyBuffer) memset(dummyBuffer.contents, 0, 256 * 1024);
  return dummy2D && dummyCube && nearestSampler && linearSampler && dummyBuffer;
}

id<MTLDepthStencilState> MetalDriver::Impl::GetDepthState(BaseDriver::DepthStencilStates st) {
  if (!passHasDepth) st = BaseDriver::NONE;
  const int idx = ((int)st >= 0 && (int)st < 4) ? (int)st : 0;
  if (depthStates[idx]) return depthStates[idx];
  MTLDepthStencilDescriptor* dd = [MTLDepthStencilDescriptor new];
  switch ((BaseDriver::DepthStencilStates)idx) {
    case BaseDriver::NONE:
      dd.depthCompareFunction = MTLCompareFunctionAlways;
      dd.depthWriteEnabled = NO;
      break;
    case BaseDriver::READ:
      dd.depthCompareFunction = MTLCompareFunctionGreaterEqual;
      dd.depthWriteEnabled = NO;
      break;
    case BaseDriver::DEPTH_DEFAULT:
    case BaseDriver::READ_WRITE:
    default:
      dd.depthCompareFunction = MTLCompareFunctionGreaterEqual;
      dd.depthWriteEnabled = YES;
      break;
  }
  depthStates[idx] = [device newDepthStencilStateWithDescriptor:dd];
  return depthStates[idx];
}

static void ConfigureBlend(MTLRenderPipelineColorAttachmentDescriptor* att, BaseDriver::BlendStates blend) {
  att.blendingEnabled = NO;
  switch (blend) {
    case BaseDriver::ADDITIVE:
      att.blendingEnabled = YES;
      att.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
      att.destinationRGBBlendFactor = MTLBlendFactorOne;
      att.rgbBlendOperation = MTLBlendOperationAdd;
      att.sourceAlphaBlendFactor = MTLBlendFactorSourceAlpha;
      att.destinationAlphaBlendFactor = MTLBlendFactorOne;
      att.alphaBlendOperation = MTLBlendOperationAdd;
      break;
    case BaseDriver::ALPHA_BLEND:
      att.blendingEnabled = YES;
      att.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
      att.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
      att.rgbBlendOperation = MTLBlendOperationAdd;
      att.sourceAlphaBlendFactor = MTLBlendFactorOne;
      att.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
      att.alphaBlendOperation = MTLBlendOperationAdd;
      break;
    case BaseDriver::NON_PREMULTIPLIED:
      att.blendingEnabled = YES;
      att.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
      att.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
      att.rgbBlendOperation = MTLBlendOperationAdd;
      att.sourceAlphaBlendFactor = MTLBlendFactorSourceAlpha;
      att.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
      att.alphaBlendOperation = MTLBlendOperationAdd;
      break;
    case BaseDriver::BLEND_DEFAULT:
    case BaseDriver::BLEND_OPAQUE:
    default:
      break;
  }
}

bool MetalDriver::Impl::CreatePipelineFor(MetalShader* shader, id<MTLRenderPipelineState>* outPSO, const MetalPSOKey& key) {
  *outPSO = nil;
  MTLRenderPipelineDescriptor* pd = [MTLRenderPipelineDescriptor new];
  const unsigned targetId = drv ? drv->GetShaderProgramTargetId() : 0u;
  pd.label = [NSString stringWithFormat:@"T850 PSO target=%u blend=%u depth=%u cull=%u topo=%u stride=%u",
              targetId, key.blend, key.depth, key.cull, key.topology, key.vertexStride];
  pd.vertexFunction = (__bridge id<MTLFunction>)shader->m_vsFunction;
  const bool noAlphaTest = shader->key.has(ShaderKey::NO_ALPHA_TEST);
  const uint8_t pass = shader->key.getPass();
  // An opaque shadow caster has no discard and no color output: skip the fragment
  // stage entirely. The pass check keeps this to the depth-only shadow pass.
  const bool depthOnly = noAlphaTest && pass == PassType::SHADOW_MAP && key.layout.colorCount == 0;
  id<MTLFunction> baseFragment = (__bridge id<MTLFunction>)shader->m_fsFunction;
  if (!pd.vertexFunction || (!baseFragment && !depthOnly)) {
    T8_LOG_ERROR("[Metal] Render pipeline creation failed (VS='%s' FS='%s'): missing shader function (blend=%u depth=%u cull=%u topo=%u stride=%u colors=%u depthFmt=%d)",
                 shader->m_vsName.c_str(), shader->m_fsName.c_str(),
                 key.blend, key.depth, key.cull, key.topology, key.vertexStride,
                 std::min<unsigned>(key.layout.colorCount, 8u), key.layout.depthFormat);
    return false;
  }
  if (depthOnly) {
    pd.fragmentFunction = nil;
    T8_LOG_DEBUG("[Metal] PSO depth-only: VS='%s' FS='%s' pass=%u",
                 shader->m_vsName.c_str(), shader->m_fsName.c_str(), pass);
  } else {
    // NO_ALPHA_TEST is a preprocessor define; the plain fragment function is used.
    pd.fragmentFunction = baseFragment;
  }

  if (!shader->m_vs.inputs.empty()) {
    MTLVertexDescriptor* vd = [MTLVertexDescriptor vertexDescriptor];
    for (const auto& in : shader->m_vs.inputs) {
      MTLVertexFormat f = MTLVertexFormatFloat;
      switch (in.components) {
        case 1: f = MTLVertexFormatFloat; break;
        case 2: f = MTLVertexFormatFloat2; break;
        case 3: f = MTLVertexFormatFloat3; break;
        default: f = MTLVertexFormatFloat4; break;
      }
      vd.attributes[in.location].format = f;
      vd.attributes[in.location].offset = in.offset;
      vd.attributes[in.location].bufferIndex = 1;
    }
    uint32_t stride = key.vertexStride ? key.vertexStride : (uint32_t)shader->vertexStride;
    vd.layouts[1].stride = stride;
    vd.layouts[1].stepFunction = MTLVertexStepFunctionPerVertex;
    vd.layouts[1].stepRate = 1;
    pd.vertexDescriptor = vd;
  }

  const unsigned colorCount = std::min<unsigned>(key.layout.colorCount, 8u);
  for (unsigned i = 0; i < colorCount; ++i) {
    MTLRenderPipelineColorAttachmentDescriptor* att = pd.colorAttachments[i];
    att.pixelFormat = (MTLPixelFormat)PixelFormatFromBaseRT(key.layout.colorFormats[i]);
    att.writeMask = MTLColorWriteMaskAll;
    ConfigureBlend(att, (BaseDriver::BlendStates)key.blend);
  }
  if (key.layout.depthFormat != BaseRT::NOTHING)
    pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;

  pd.rasterSampleCount = 1;
  pd.alphaToCoverageEnabled = NO;
  pd.alphaToOneEnabled = NO;


  NSError* err = nil;
  id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:pd error:&err];
  if (!pso) {
    T8_LOG_ERROR("[Metal] Render pipeline creation failed (VS='%s' FS='%s'): %s (blend=%u depth=%u cull=%u topo=%u stride=%u colors=%u depthFmt=%d)",
                 shader->m_vsName.c_str(), shader->m_fsName.c_str(),
                 err ? [[err localizedDescription] UTF8String] : "unknown",
                 key.blend, key.depth, key.cull, key.topology, key.vertexStride, colorCount, key.layout.depthFormat);
    return false;
  }
  *outPSO = pso;
  return true;
}

id<MTLRenderPipelineState> MetalDriver::Impl::GetOrCreatePipeline(MetalShader* shader) {
  if (!shader || !device) return nil;
  MetalPSOKey key;
  key.program = shader->programKey;
  key.blend = (uint8_t)currentBlend;
  key.depth = (uint8_t)currentDepth;
  key.cull = (uint8_t)currentCull;
  key.topology = (uint8_t)currentTopology;
  key.vertexStride = pendingVBStride ? pendingVBStride : (uint32_t)shader->vertexStride;
  key.layout = drv->GetRenderTargetLayout();

  auto it = psoCache.find(key);
  if (it != psoCache.end()) {
    ++psoHits;
    return (__bridge id<MTLRenderPipelineState>)it->second;
  }
  if (psoFailures.find(key) != psoFailures.end()) return nil;
  ++psoMisses;
  id<MTLRenderPipelineState> pso = nil;
  if (!CreatePipelineFor(shader, &pso, key) || !pso) {
    psoFailures.insert(key);
    return nil;
  }
  void* retained = RetainObj(pso);
  psoCache.emplace(key, retained);
  T8_LOG_DEBUG("[Metal] PSO created: shader=%p blend=%u depth=%u cull=%u topo=%u stride=%u colors=%u pass=%u noAlphaTest=%u",
               shader, key.blend, key.depth, key.cull, key.topology, key.vertexStride, key.layout.colorCount,
               shader->key.getPass(), shader->key.has(ShaderKey::NO_ALPHA_TEST) ? 1u : 0u);
  return pso;
}

id<MTLSamplerState> MetalDriver::Impl::CompareSampler() {
  if (!compareSampler) {
    MTLSamplerDescriptor* sd = [MTLSamplerDescriptor new];
    sd.minFilter = MTLSamplerMinMagFilterLinear;
    sd.magFilter = MTLSamplerMinMagFilterLinear;
    sd.mipFilter = MTLSamplerMipFilterNearest;
    sd.sAddressMode = sd.tAddressMode = sd.rAddressMode = MTLSamplerAddressModeClampToEdge;
    sd.compareFunction = MTLCompareFunctionLessEqual;
    sd.supportArgumentBuffers = YES;
    compareSampler = [device newSamplerStateWithDescriptor:sd];
  }
  return compareSampler;
}

// Logged once per shader instance, stage, sampler register and kind of fallback.
// The bitmask covers sampler registers 0..31 (the legal sampler register range).
void MetalDriver::Impl::LogSamplerFallback(MetalShader* shader, int stage, int samplerRegister,
                                           MetalShader::SamplerFallback kind) {
  uint32_t& logged = shader->m_samplerFallbackLogged[stage][kind];
  const uint32_t bit = 1u << ((uint32_t)samplerRegister & 31u);
  if (logged & bit) return;
  logged |= bit;
  T8_LOG_INFO("[Metal] Sampler fallback warning: stage=%s shader='%s'/'%s' register=%d kind=%s",
              stage == 0 ? "VS" : "FS", shader->m_vsName.c_str(), shader->m_fsName.c_str(), samplerRegister,
              kind == MetalShader::NearestSampler ? "nearest" : "paired-texture");
}

void MetalDriver::Impl::PrepareStageArgs(MetalShader::StageArgCache& cache, const metal::StageResult& stage) {
  cache = MetalShader::StageArgCache{};
  cache.args.reserve(stage.args.size());
  for (const auto& m : stage.args) {
    MetalShader::PreparedArg a;
    a.kind = m.kind;
    a.id = m.id;
    a.isCube = m.isCube;
    a.writeAccess = m.writeAccess;
    a.depthCompare = m.depthCompare;
    a.hlslSamplerRegister = m.hlslSamplerRegister;
    a.slot = (int)m.binding;
    if (m.kind == metal::ArgKind::UniformBuffer) {
      if (a.slot >= MetalShader::kMaxTextureSlots) a.slot -= MetalShader::kMaxTextureSlots;
      if (a.slot < 0 || a.slot >= MetalShader::kMaxCBufferSlots) a.slot = 0;
    } else if (m.kind == metal::ArgKind::Sampler && !m.pairedTexture.empty()) {
      for (const auto& t : stage.args) {
        if (t.kind == metal::ArgKind::Texture && t.name == m.pairedTexture) {
          a.pairedSlot = (int)t.binding;
          break;
        }
      }
    }
    cache.args.push_back(a);
  }
  cache.values.assign(cache.args.size(), 0);
  cache.next.assign(cache.args.size(), 0);
  cache.prepared = true;
}

// Resolves every argument member to a value (ring offset or object address). If nothing changed
// since the stage's last block, that block is bound again; otherwise a new block starts as a copy
// of it and only the changed members are encoded.
bool MetalDriver::Impl::EncodeStageArgs(MetalShader* shader, bool vertexStage) {
  const int stage = vertexStage ? 0 : 1;
  const metal::StageResult& st = vertexStage ? shader->m_vs : shader->m_fs;
  void* encPtr = vertexStage ? shader->m_vsArgEncoder : shader->m_fsArgEncoder;
  const uint32_t encLen = vertexStage ? shader->m_vsArgEncodedLength : shader->m_fsArgEncodedLength;
  if (!encPtr) return true;  // no resources in this stage
  const FrameSlot& ringSlot = slots[ResourceSlotIndex()];
  id<MTLBuffer> argRing = ringSlot.argRing;
  id<MTLBuffer> constRing = ringSlot.constRing;
  if (!argRing || !constRing) return false;

  MetalShader::StageArgCache& cache = shader->m_argCache[stage];
  if (!cache.prepared) PrepareStageArgs(cache, st);
  const size_t count = cache.args.size();
  for (size_t i = 0; i < count; ++i) {
    const MetalShader::PreparedArg& a = cache.args[i];
    uint64_t value = 0;
    switch (a.kind) {
      case metal::ArgKind::UniformBuffer:
        UseResource(constRing, MTLResourceUsageRead);
        value = pendingCBs[a.slot].offset;
        break;
      case metal::ArgKind::ReadOnlyBuffer:
      case metal::ArgKind::ReadWriteBuffer:
        UseResource(dummyBuffer, MTLResourceUsageRead);
        break;
      case metal::ArgKind::Texture: {
        __unsafe_unretained id<MTLTexture> tex = nil;
        if (a.slot >= 0 && a.slot < MetalShader::kMaxTextureSlots && pendingTextures[a.slot].bound)
          tex = pendingTextures[a.slot].texture;
        if (!tex) tex = a.isCube ? dummyCube : dummy2D;
        UseResource(tex, a.writeAccess ? (MTLResourceUsageRead | MTLResourceUsageWrite) : MTLResourceUsageRead);
        value = (uint64_t)(uintptr_t)(__bridge const void*)tex;
        break;
      }
      case metal::ArgKind::Sampler: {
        __unsafe_unretained id<MTLSamplerState> smp = nil;
        bool usedPaired = false;
        if (a.depthCompare) {
          smp = CompareSampler();
        } else if (a.hlslSamplerRegister) {
          // Native graphics: binding is the HLSL sampler register sN; bind that register's
          // state (Set/SetSampler writes), never a stale/unpaired texture sampler.
          if (a.slot >= 0 && a.slot < kMaxSamplerRegisters) smp = pendingSamplers[a.slot];
        } else {
          // Translated graphics: the sampler rides with its paired texture binding.
          const int slot = a.pairedSlot >= 0 ? a.pairedSlot : a.slot;
          if (slot >= 0 && slot < MetalShader::kMaxTextureSlots) {
            smp = pendingTextures[slot].sampler;
            usedPaired = true;
          }
        }
        if (!smp) {
          if (!usedPaired && a.pairedSlot >= 0 && a.pairedSlot < MetalShader::kMaxTextureSlots &&
              pendingTextures[a.pairedSlot].sampler) {
            smp = pendingTextures[a.pairedSlot].sampler;
            LogSamplerFallback(shader, stage, a.slot, MetalShader::PairedTextureSampler);
          } else if (nearestSampler) {
            smp = nearestSampler;
            LogSamplerFallback(shader, stage, a.slot, MetalShader::NearestSampler);
          }
        }
        value = (uint64_t)(uintptr_t)(__bridge const void*)smp;
        break;
      }
      default:
        break;
    }
    cache.next[i] = value;
  }

  const bool havePrevious = cache.epoch == bindingEpoch;
  if (!havePrevious || cache.next != cache.values) {
    void* cpu = nullptr;
    MetalRingAlloc alloc = AllocateArgRing(encLen, &cpu);
    if (!alloc.valid) return false;
    if (havePrevious) std::memcpy(cpu, (const uint8_t*)argRing.contents + cache.offset, encLen);
    id<MTLArgumentEncoder> enc = (__bridge id<MTLArgumentEncoder>)encPtr;
    [enc setArgumentBuffer:argRing offset:alloc.offset];
    for (size_t i = 0; i < count; ++i) {
      const uint64_t value = cache.next[i];
      if (havePrevious && value == cache.values[i]) continue;
      const MetalShader::PreparedArg& a = cache.args[i];
      switch (a.kind) {
        case metal::ArgKind::UniformBuffer:
          [enc setBuffer:constRing offset:(NSUInteger)value atIndex:a.id];
          break;
        case metal::ArgKind::ReadOnlyBuffer:
        case metal::ArgKind::ReadWriteBuffer:
          [enc setBuffer:dummyBuffer offset:0 atIndex:a.id];
          break;
        case metal::ArgKind::Texture:
          [enc setTexture:(__bridge id<MTLTexture>)(void*)(uintptr_t)value atIndex:a.id];
          break;
        case metal::ArgKind::Sampler:
          if (value) [enc setSamplerState:(__bridge id<MTLSamplerState>)(void*)(uintptr_t)value atIndex:a.id];
          break;
        default:
          break;
      }
    }
    cache.values.swap(cache.next);
    cache.epoch = bindingEpoch;
    cache.offset = alloc.offset;
  }

  const int index = (int)st.setBufferIndex;
  if (encoderState.argIndex[stage] == index) {
    if (encoderState.argOffset[stage] == cache.offset) return true;
    if (vertexStage) [encoder setVertexBufferOffset:cache.offset atIndex:index];
    else [encoder setFragmentBufferOffset:cache.offset atIndex:index];
  } else {
    if (vertexStage) [encoder setVertexBuffer:argRing offset:cache.offset atIndex:index];
    else [encoder setFragmentBuffer:argRing offset:cache.offset atIndex:index];
    encoderState.argIndex[stage] = index;
  }
  encoderState.argOffset[stage] = cache.offset;
  return true;
}

void MetalDriver::Impl::ReopenCurrentPass() {
  if (drv->CurrentRT >= 0 && drv->CurrentRT < (int)drv->RTs.size() && drv->RTs[drv->CurrentRT]) {
    StartRTPass(static_cast<MetalRT*>(drv->RTs[drv->CurrentRT]), true);
    return;
  }
  if (drv->IsOffscreenEnabled()) {
    drv->BindOffscreenTarget(false);
    return;
  }
  EnsureBackbuffer();
}

// ══════════════════════════════════════════════════════
//  MetalDriver — lifecycle
// ══════════════════════════════════════════════════════

MetalDriver::MetalDriver() {
  m_currentAPI = GraphicsApi::METAL;
  m_impl = std::make_unique<Impl>();
  m_impl->drv = this;
}

MetalDriver::~MetalDriver() = default;

static bool SetupMetalViewFor(MetalDriver::Impl* im, SDL_Window* win, int w, int h) {
  if (!im->device || !win) return false;
  if (!im->metalView) {
    im->metalView = SDL_Metal_CreateView(win);
    if (!im->metalView) {
      T8_LOG_ERROR("[Metal] SDL_Metal_CreateView failed: %s", SDL_GetError());
      return false;
    }
  }
  if (!im->layer) {
    im->layer = (__bridge CAMetalLayer*)SDL_Metal_GetLayer(im->metalView);
    if (!im->layer) {
      T8_LOG_ERROR("[Metal] SDL_Metal_GetLayer returned null");
      return false;
    }
  }
  im->layer.device = im->device;
  im->layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  im->layer.framebufferOnly = NO;
  im->layer.maximumDrawableCount = 3;
  // Match VulkanDriver's present-mode preference (VK_PRESENT_MODE_IMMEDIATE over MAILBOX/FIFO):
  // uncapped present so benchmarks/rendering aren't vsync-pinned to 60 Hz. Still composited
  // by WindowServer (no tearing).
#if !defined(OS_IOS)
  // displaySyncEnabled is macOS-only in CAMetalLayer (iOS presents via CADisplayLink/CoreAnimation).
  im->layer.displaySyncEnabled = NO;
  // macOS: drawableSize is driven explicitly in pixels; keep contentsScale at 1 so AppKit
  // does not apply a second backing-scale factor.
  im->layer.contentsScale = 1.0;
#endif
  // iOS: SDL_uikitmetalview already sets contentsScale to the screen's native scale
  // (SDL_WINDOW_HIGH_PIXEL_DENSITY), so w/h (pixels) match bounds * contentsScale.
  im->layer.drawableSize = CGSizeMake(std::max(w, 1), std::max(h, 1));
  return true;
}

void MetalDriver::SetWindow(void* window) {
  m_impl->window = static_cast<SDL_Window*>(window);
}

void MetalDriver::SetDimensions(int w, int h) {
  width = w; height = h;
  if (m_impl->layer && w > 0 && h > 0)
    m_impl->layer.drawableSize = CGSizeMake(w, h);
  // Fallback sizing path when ResizeSwapchain is unavailable (benchmark
  // reset): a stale full-size viewport/scissor would fail MTL_DEBUG_LAYER
  // on the next backbuffer pass, so reset all four tracked rects too.
  if (w > 0 && h > 0)
    m_impl->ResetViewportScissorToFull((uint32_t)w, (uint32_t)h);
}

void MetalDriver::InitDriver() {
  Impl& im = *m_impl;
  T8Device = new MetalDevice;
  T8DeviceContext = new MetalDeviceContext;
  width = width > 0 ? width : 1;
  height = height > 0 ? height : 1;
  auto storeInitFailure = [&im](const char* reason) {
    std::lock_guard<std::mutex> lock(im.failureState->mutex);
    im.failureState->failed = true;
    im.failureState->reason = reason;
  };

  im.device = MTLCreateSystemDefaultDevice();
  if (!im.device) {
    storeInitFailure("No Metal device available");
    T8_LOG_ERROR("[Metal] MTLCreateSystemDefaultDevice returned nil");
    return;
  }
  im.queue = [im.device newCommandQueue];
  if (!im.queue) {
    storeInitFailure("Failed to create MTLCommandQueue");
    T8_LOG_ERROR("[Metal] newCommandQueue failed");
    return;
  }
  SetupMetalViewFor(&im, im.window, width, height);

  // Target limit check + one-time texture-format policy resolution. Failure returns before
  // allocating the constant/arg rings, depth texture fallback and dummy resources.
  const std::string deviceName = im.device.name ? [im.device.name UTF8String] : "unknown";
  const MetalDeviceLimits available = QueryMetalDeviceLimits(im.device);
  const ProfileTargetDesc& target = GetActiveProfileTarget();
  const std::string limitFailure = CheckProfileGpuLimits(target.requiredLimits, available.limits);
  if (!limitFailure.empty()) {
    const std::string reason = "[Metal] Target '" + target.name +
                               "' limit check failed on device='" + deviceName + "': " + limitFailure;
    storeInitFailure(reason.c_str());
    T8_LOG_ERROR("%s", reason.c_str());
    return;
  }
  im.activeTarget = target;
  im.programTargetId = 0;
  im.programTargetId = GetShaderProgramTargetId();
  im.availableLimits = available.limits;
  im.bcDirect = target.textureFormatPolicy.compressedTextures == ProfileCompressedTexturePolicy::BcWhenSupported &&
                im.device.supportsBCTextureCompression && !MetalEnvFlag("T850_METAL_DISABLE_BC");
  im.floatCubeHalf = target.textureFormatPolicy.floatCubeMaps == ProfileFloatCubePolicy::AlwaysRgba16F ||
                     !im.device.supports32BitFloatFiltering || MetalEnvFlag("T850_METAL_FORCE_HALF_CUBE");
  im.whiteBorder = target.textureFormatPolicy.depthBorderColor == ProfileBorderColorPolicy::WhiteWhenSupported &&
                   available.supportsApple7 && !MetalEnvFlag("T850_METAL_FORCE_BORDER_EDGE");
  T8_LOG_INFO("[Metal] Target '%s' active on device='%s': limits maxColorAttachments %u>=%u maxColorBytesPerPixel %u>=%u maxSamplersPerStage %u>=%u maxTexturesPerStage %u>=%u maxBuffersPerStage %u>=%u maxThreadgroupMemoryBytes %u>=%u maxBufferLengthBytes %llu>=%llu argumentBufferTier %u>=%u; texture policy bcDirect=%d floatCube=%s border=%s; shaders=%s",
              target.name.c_str(), deviceName.c_str(),
              available.limits.maxColorAttachments, target.requiredLimits.maxColorAttachments,
              available.limits.maxColorBytesPerPixel, target.requiredLimits.maxColorBytesPerPixel,
              available.limits.maxSamplersPerStage, target.requiredLimits.maxSamplersPerStage,
              available.limits.maxTexturesPerStage, target.requiredLimits.maxTexturesPerStage,
              available.limits.maxBuffersPerStage, target.requiredLimits.maxBuffersPerStage,
              available.limits.maxThreadgroupMemoryBytes, target.requiredLimits.maxThreadgroupMemoryBytes,
              (unsigned long long)available.limits.maxBufferLengthBytes,
              (unsigned long long)target.requiredLimits.maxBufferLengthBytes,
              available.limits.argumentBufferTier, target.requiredLimits.argumentBufferTier,
              im.bcDirect ? 1 : 0, im.floatCubeHalf ? "RGBA16F" : "RGBA32F",
              im.whiteBorder ? "white" : "edge",
              target.targetShaders.empty() ? "shared" : "target");

  im.EnsureDepthTexture((uint32_t)width, (uint32_t)height);
  im.framesInFlight = MetalEnvFramesInFlight();
  bool ringAllocated = true;
  for (uint32_t i = 0; i < im.framesInFlight; ++i) {
    auto& slot = im.slots[i];
    slot.constRing = [im.device newBufferWithLength:Impl::kConstRingSize options:MTLResourceStorageModeShared];
    slot.argRing = [im.device newBufferWithLength:Impl::kArgRingSize options:MTLResourceStorageModeShared];
    slot.constRingCapacity = slot.constRing ? Impl::kConstRingSize : 0;
    slot.argRingCapacity = slot.argRing ? Impl::kArgRingSize : 0;
    // Offset 0..kDummyCBSliceSize-1 is the reserved dummy CB slice: zero it so unbound UBO
    // superset members read 0 (the ring writes start after it).
    if (slot.constRing) memset(slot.constRing.contents, 0, Impl::kDummyCBSliceSize);
    if (!slot.constRing || !slot.argRing) ringAllocated = false;
  }
  if (!ringAllocated) {
    storeInitFailure("Failed to allocate Metal ring buffers");
    T8_LOG_ERROR("[Metal] Ring buffer allocation failed");
    return;
  }
  im.currentSlot = 0;
  im.ResetPendingForFrame();
  im.EnsureDummyResources();
  im.ResetViewportScissorToFull((uint32_t)width, (uint32_t)height);
  T8_LOG_INFO("[Metal] Driver initialized: device='%s' (%dx%d) layer=%s rgbs=%s target='%s'",
              deviceName.c_str(), width, height,
              im.layer ? "CAMetalLayer" : "none", "BGRA8Unorm", im.activeTarget.name.c_str());
  T8_LOG_INFO("[Metal] Frames in flight=%u, per-slot rings const=%u arg=%u (total=%u bytes)",
              im.framesInFlight, Impl::kConstRingSize, Impl::kArgRingSize,
              im.framesInFlight * (Impl::kConstRingSize + Impl::kArgRingSize));
}

void MetalDriver::CreateSurfaces() {}
void MetalDriver::DestroySurfaces() {}
void MetalDriver::Update() {}
void MetalDriver::BuildPipelineObjects() { T8_LOG_INFO("[Metal] BuildPipelineObjects"); }

void MetalDriver::BeginResourceUploadBatch() { ++m_impl->uploadBatchDepth; }
void MetalDriver::EndResourceUploadBatch() {
  if (m_impl->uploadBatchDepth > 0) --m_impl->uploadBatchDepth;
  // Outermost batch ended: commit pending texture uploads without waiting.
  if (m_impl->uploadBatchDepth == 0) m_impl->FlushTextureUploads();
}
bool MetalDriver::IsResourceUploadBatchActive() const { return m_impl->uploadBatchDepth > 0; }

void MetalDriver::RetireBuffer(Buffer* buffer) {
  if (!buffer) return;
  Impl& im = *m_impl;
  // Release only after the (upcoming) frame that may still reference the buffer completed.
  if (im.frameStarted) im.slots[im.currentSlot].retired.push_back(buffer);
  else im.preFrameRetired.push_back(buffer);
}

uint64_t MetalDriver::ProfilingAdapterId() const {
  if (m_impl->device) return (uint64_t)m_impl->device.registryID;
  return 0;
}

uint32_t MetalDriver::GetShaderProgramTargetId() const {
  if (m_impl && m_impl->programTargetId) return m_impl->programTargetId;
  // Stable nonzero FNV-1a32 id for the active pipeline target; 0 is the non-Metal default.
  const ProfileTargetDesc& target = GetActiveProfileTarget();
  if (target.name.empty()) return 1u;
  uint32_t hash = 2166136261u;
  for (unsigned char c : target.name) {
    hash ^= c;
    hash *= 16777619u;
  }
  return hash ? hash : 1u;
}

bool MetalDriver::GetDeviceFailure(std::string& diagnostic) const {
  diagnostic.clear();
  if (!m_impl || !m_impl->failureState) return false;
  auto state = m_impl->failureState;
  std::lock_guard<std::mutex> lock(state->mutex);
  if (state->failed) { diagnostic = state->reason; return true; }
  return false;
}

void MetalDriver::RecordDeviceFailure(const std::string& reason) {
  if (!m_impl) return;
  RecordMetalFailure(m_impl->failureState, reason);
}

void MetalDriver::WaitForGPU() {
  Impl& im = *m_impl;
  im.FlushTextureUploads();
  if (im.lastUploadCmd) {
    [im.lastUploadCmd waitUntilCompleted];
    if (im.lastUploadCmd.status == MTLCommandBufferStatusError) {
      im.RecordGpuError("WaitForGPU texture upload", im.lastUploadCmd.error);
    }
    im.lastUploadCmd = nil;
  }
  im.WaitAllSlots("WaitForGPU");
  im.frameSlotWaited = false;
  im.ReleasePreFrameResources();
  im.lastCommandBuffer = nil;
}

void MetalDriver::FlushGPUResources() {
  Impl& im = *m_impl;
  if (!im.device) return;
  im.FlushTextureUploads();
  if (im.frameStarted) CompleteFrame(FrameCompletionMode::SubmitNoPresent);
  WaitForGPU();
  im.EndEncoder();
  for (auto& slot : im.slots) im.ReleaseSlotPayload(slot);
  im.ReleasePreFrameResources();
  im.drawable = nil;
}

void MetalDriver::DestroyDriver() {
  Impl& im = *m_impl;
  if (im.device) {
    FlushGPUResources();
    ReleaseMetalComputeState(this);
    DestroyShaders();
    im.ClearPipelineCache();
    DestroyRTs();
    DestroyTextures();
    im.dummy2D = nil;
    im.dummyCube = nil;
    im.dummyBuffer = nil;
    im.nearestSampler = nil;
    im.linearSampler = nil;
    im.compareSampler = nil;
    im.depthTexture = nil;
    im.fallbackColor = nil;
    im.drawable = nil;
    im.uploadBlit = nil;
    im.uploadCmd = nil;
    im.lastUploadCmd = nil;
    im.uploadStaging = nil;
    im.uploadStagingCapacity = 0;
    im.uploadStagingOffset = 0;
    im.cmd = nil;
    im.lastCommandBuffer = nil;
    for (auto& slot : im.slots) {
      slot.submittedCB = nil;
      slot.submittedSerial = 0;
      slot.constRing = nil;
      slot.argRing = nil;
      slot.constRingCapacity = 0;
      slot.argRingCapacity = 0;
      slot.constRingOffset = 0;
      slot.argRingOffset = 0;
    }
    im.preFrameTransient.clear();
    im.preFrameRetired.clear();
    im.queue = nil;
    if (im.metalView) { SDL_Metal_DestroyView(im.metalView); im.metalView = nullptr; }
    im.layer = nil;
    im.device = nil;
  }
  if (T8Device) { T8Device->release(); delete T8Device; T8Device = nullptr; }
  if (T8DeviceContext) { T8DeviceContext->release(); delete T8DeviceContext; T8DeviceContext = nullptr; }
  T8_LOG_INFO("[Metal] Driver destroyed constRingPeak=%u argRingPeak=%u", im.constRingPeak, im.argRingPeak);
}

bool MetalDriver::ResizeSwapchain(int newW, int newH) {
  if (newW <= 0 || newH <= 0) return false;
  T8_LOG_INFO("[Metal] ResizeSwapchain %dx%d -> %dx%d", width, height, newW, newH);
  FlushGPUResources();
  width = newW;
  height = newH;
  Impl& im = *m_impl;
  if (im.layer) im.layer.drawableSize = CGSizeMake(newW, newH);
  im.depthTexture = nil;
  im.fallbackColor = nil;
  im.drawable = nil;
  CurrentRT = -1;
  im.frameStarted = false;
  // Reset all four tracked rects: StartBackbufferPass restores
  // driverViewport/driverScissor, so leaving the old (larger) size here
  // aborted MTL_DEBUG_LAYER with rect.width(1280) > render pass width(800).
  im.ResetViewportScissorToFull((uint32_t)newW, (uint32_t)newH);
  return true;
}

bool MetalDriver::SuspendWindowSurface() {
  FlushGPUResources();
  Impl& im = *m_impl;
  if (im.metalView) { SDL_Metal_DestroyView(im.metalView); im.metalView = nullptr; }
  im.layer = nil;
  im.window = nullptr;
  T8_LOG_INFO("[Metal] Window surface suspended");
  return true;
}

bool MetalDriver::ResumeWindowSurface(void* nativeWindow, int newW, int newH) {
  if (!m_impl->device || !nativeWindow || newW <= 0 || newH <= 0) return false;
  FlushGPUResources();
  Impl& im = *m_impl;
  im.window = static_cast<SDL_Window*>(nativeWindow);
  width = newW; height = newH;
  im.depthTexture = nil;
  im.fallbackColor = nil;
  // Same stale-size reset as ResizeSwapchain (before SetupMetalViewFor so
  // a failed resume still leaves coherent tracked rects).
  im.ResetViewportScissorToFull((uint32_t)newW, (uint32_t)newH);
  if (!SetupMetalViewFor(&im, im.window, newW, newH)) return false;
  T8_LOG_INFO("[Metal] Window surface resumed (%dx%d)", width, height);
  return true;
}

// ══════════════════════════════════════════════════════
//  MetalDriver — frame lifecycle
// ══════════════════════════════════════════════════════

void MetalDriver::WaitForFrameSlot() {
  Impl& im = *m_impl;
  if (!im.device || im.frameStarted || im.frameSlotWaited) return;
  const auto started = std::chrono::steady_clock::now();
  // Textures loaded between frames must be uploaded before this frame's GPU work.
  im.FlushTextureUploads();
  // Reuse only the slot this frame will use (frames in flight): wait for its previous
  // command buffer (frame N - framesInFlight), not for the frame just submitted.
  const uint32_t slotIndex = (uint32_t)(im.frameCounter % im.framesInFlight);
  im.WaitSlotCompletion(slotIndex, "WaitForFrameSlot");
  im.frameSlotWaited = true;
  RecordFrameSlotWaitTelemetry(std::chrono::duration<double, std::milli>(
      std::chrono::steady_clock::now() - started).count());
}

void MetalDriver::BeginFrame(FrameTargetMode target) {
  Impl& im = *m_impl;
  if (im.frameStarted) return;
  if (!im.device) return;
  PublishPendingFrameSlotWaitTelemetry();
  im.FlushTextureUploads();
  // Reuse only the slot this frame will use (frames in flight): wait for its previous
  // command buffer (frame N - framesInFlight), not for the frame just submitted.
  const uint32_t slotIndex = (uint32_t)(im.frameCounter % im.framesInFlight);
  im.currentSlot = slotIndex;
  WaitForFrameSlot();
  im.ReleaseSlotPayload(im.slots[slotIndex]);
  for (void* p : im.preFrameTransient) im.slots[slotIndex].transients.push_back(p);
  im.preFrameTransient.clear();
  for (Buffer* b : im.preFrameRetired) im.slots[slotIndex].retired.push_back(b);
  im.preFrameRetired.clear();
  im.ResetPendingForFrame();
  im.frameUsesSwapchain = (target == FrameTargetMode::Swapchain) && !IsOffscreenEnabled();
  im.drawable = nil;
  CurrentRT = -1;
  im.frameStarted = true;
  im.lastCommandBuffer = nil;
  im.StartNewCmd();
#if T850_ENABLE_GPU_PROFILING
  if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->BeginFrame();
#endif
}

void MetalDriver::EndFrame() {}

void MetalDriver::SetPrePresentOverlayCallback(std::function<void()> callback) {
  if (!callback) { m_impl->prePresentOverlayCallback = nullptr; return; }
  if (!m_impl->prePresentOverlayCallback) { m_impl->prePresentOverlayCallback = std::move(callback); return; }
  auto previous = std::move(m_impl->prePresentOverlayCallback);
  m_impl->prePresentOverlayCallback = [previous = std::move(previous), callback = std::move(callback)]() mutable {
    previous();
    callback();
  };
}

void MetalDriver::SetLatePresentSource(int rtID, int attachment) { (void)rtID; (void)attachment; }

void MetalDriver::CompleteFrame(FrameCompletionMode mode) {
  Impl& im = *m_impl;
  if (!im.frameStarted) return;
  const bool offscreenMode = IsOffscreenEnabled();
  const bool present = (mode == FrameCompletionMode::Present) && !offscreenMode;
  if (present) {
    EnsureBackbufferDrawable();
    if (im.prePresentOverlayCallback) {
      EnsureBackbufferRenderPass();
      auto cb = std::move(im.prePresentOverlayCallback);
      im.prePresentOverlayCallback = nullptr;
      cb();
    }
#if T850_ENABLE_GPU_PROFILING
    if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->EndFrame();
#endif
    im.EndEncoder();
    if (im.cmd) {
      id<MTLCommandBuffer> frameCB = im.cmd;
      if (im.drawable) [frameCB presentDrawable:im.drawable];
      // Commit pending texture uploads first: same queue, so they execute before
      // this frame's draws. Never wait here.
      im.FlushTextureUploads();
      im.cmd = nil;
      im.lastCommandBuffer = frameCB;
      im.lastCommittedSerial = im.cbSerial;
      Impl::FrameSlot& slot = im.slots[im.currentSlot];
      slot.submittedCB = frameCB;
      slot.submittedSerial = im.cbSerial;
      im.AddFailureHandler(frameCB, "Frame present");
#if T850_ENABLE_GPU_PROFILING
      if (g_gpuTimestampProfiler) {
        if (auto* backend = dynamic_cast<MetalGpuTimestampBackend*>(g_gpuTimestampProfiler->Backend()))
          backend->AttachCompletionHandler((__bridge void*)frameCB);
      }
#endif
      [frameCB commit];
    } else {
      im.FlushTextureUploads();
    }
#if T850_ENABLE_GPU_PROFILING
    if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->OnSubmitted(im.lastCommittedSerial);
#endif
    im.drawable = nil;
  } else {
#if T850_ENABLE_GPU_PROFILING
    if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->EndFrame();
#endif
    im.EndEncoder();
    if (im.cmd) {
      id<MTLCommandBuffer> frameCB = im.cmd;
      im.FlushTextureUploads();
      im.cmd = nil;
      im.lastCommandBuffer = frameCB;
      im.lastCommittedSerial = im.cbSerial;
      Impl::FrameSlot& slot = im.slots[im.currentSlot];
      slot.submittedCB = frameCB;
      slot.submittedSerial = im.cbSerial;
      im.AddFailureHandler(frameCB, "Frame submit");
#if T850_ENABLE_GPU_PROFILING
      if (g_gpuTimestampProfiler) {
        if (auto* backend = dynamic_cast<MetalGpuTimestampBackend*>(g_gpuTimestampProfiler->Backend()))
          backend->AttachCompletionHandler((__bridge void*)frameCB);
      }
#endif
      [frameCB commit];
    } else {
      im.FlushTextureUploads();
    }
#if T850_ENABLE_GPU_PROFILING
    if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->OnSubmitted(im.lastCommittedSerial);
#endif
    im.drawable = nil;
  }
  im.frameStarted = false;
  im.frameSlotWaited = false;
  im.frameCounter++;
  if (im.frameCounter % 30 == 0 && MetalEnvFlag("T850_METAL_LOG_RINGS"))
    T8_LOG_INFO("[Metal][RingPeak] frame=%llu const=%u arg=%u",
                (unsigned long long)im.frameCounter, im.constRingPeak, im.argRingPeak);
  if (offscreenMode) CompleteOffscreenFrame();
  else CurrentRT = -1;
}

void MetalDriver::SwapBuffers() { CompleteFrame(FrameCompletionMode::Present); }

bool MetalDriver::EnsureBackbufferDrawable() {
  Impl& im = *m_impl;
  if (im.drawable) return true;
  if (!im.layer || !im.layer.device) return false;
  const CGFloat w = (CGFloat)std::max(width, 1);
  const CGFloat h = (CGFloat)std::max(height, 1);
  if (im.layer.drawableSize.width != w || im.layer.drawableSize.height != h)
    im.layer.drawableSize = CGSizeMake(w, h);
  im.drawable = [im.layer nextDrawable];
  return im.drawable != nil;
}

bool MetalDriver::EnsureCommandBuffer() {
  if (!m_impl->frameStarted) return false;
  return m_impl->EnsureCmd();
}

bool MetalDriver::IsFrameStarted() const { return m_impl->frameStarted; }

void* MetalDriver::CurrentCommandBuffer() const {
  Impl& im = *const_cast<Impl*>(m_impl.get());
  if (!im.cmd && im.frameStarted) im.EnsureCmd();
  return (__bridge void*)im.cmd;
}

uint64_t MetalDriver::CommandBufferSerial() const { return m_impl->cbSerial; }
uint64_t MetalDriver::CompletedCommandBufferSerial() const { return m_impl->completedCbSerial; }
uint32_t MetalDriver::CurrentFrameSlotIndex() const { return m_impl->currentSlot; }
uint64_t MetalDriver::FrameSlotWaitSerial(uint32_t slot) const {
  if (!m_impl || slot >= MetalDriver::Impl::kMaxFramesInFlight) return 0;
  return m_impl->slots[slot].waitSerial;
}

bool MetalDriver::FlushCurrentFrameAndWait() {
  if (!m_impl->frameStarted) return false;
  CommitCurrentCommandBufferAndWait(true);
  return true;
}

void* MetalDriver::GetMTLTexture(const Texture* texture) const {
  if (!texture) return nullptr;
  return static_cast<const MetalTexture*>(texture)->m_texture;
}

void* MetalDriver::GetMTLSamplerState(const Texture* texture) const {
  if (!texture) return nullptr;
  const MetalTexture* mt = static_cast<const MetalTexture*>(texture);
  if (mt->m_sampler) return mt->m_sampler;
  return (__bridge void*)m_impl->linearSampler;
}

void* MetalDriver::CurrentRenderEncoder() {
  Impl& im = *m_impl;
  if (!im.encoder) im.EnsureRenderEncoder();
  im.InvalidateEncoderState();  // the caller sets its own state on this encoder
  return (__bridge void*)im.encoder;
}

void* MetalDriver::CurrentRenderPassDescriptor() {
  Impl& im = *m_impl;
  if (!im.encoder) im.EnsureRenderEncoder();
  return (__bridge void*)im.passDesc;
}

void MetalDriver::EndCurrentEncoder() { m_impl->EndEncoder(); }

void MetalDriver::InvalidateCachedBindings() {
  if (!m_impl) return;
  ++m_impl->bindingEpoch;
  m_impl->InvalidateEncoderState();
}

bool MetalDriver::HasActiveEncoder() const { return m_impl->encoder != nil; }

void MetalDriver::EnsureBackbufferRenderPass() {
  Impl& im = *m_impl;
  if (im.encoder && im.encoderIsBackbuffer) return;
  if (!im.frameStarted) BeginFrame(FrameTargetMode::Swapchain);
  EnsureBackbufferDrawable();
  // An RT/offscreen encoder may be active (e.g. a scene whose final pass targeted an RT):
  // switch the engine target to the backbuffer so StartBackbufferPass replaces that encoder
  // and subsequent pipeline selection/overlays use the backbuffer layout.
  if (im.StartBackbufferPass(im.backbufferHasContent, 0.227f, 0.227f, 0.227f, 1.0f))
    CurrentRT = -1;
}

void MetalDriver::CommitCurrentCommandBufferAndWait(bool reopenPass) {
  Impl& im = *m_impl;
  im.FlushTextureUploads();
  im.EndEncoder();
  if (im.cmd) {
    id<MTLCommandBuffer> c = im.cmd;
    im.cmd = nil;
    [c commit];
    [c waitUntilCompleted];
    if (c.status == MTLCommandBufferStatusError) {
      im.RecordGpuError("CommitCurrentCommandBufferAndWait", c.error);
    }
    if (im.cbSerial > im.completedCbSerial) im.completedCbSerial = im.cbSerial;
  }
  if (im.frameStarted) {
    im.StartNewCmd();
    if (reopenPass) im.ReopenCurrentPass();
  }
}

void MetalDriver::Clear() {
  Impl& im = *m_impl;
  if (!im.device) return;
  if (!im.frameStarted) BeginFrame();
  if ((CurrentRT < 0 || IsCurrentOffscreenTarget()) && BindOffscreenTarget(true))
    return;
  if (CurrentRT < 0) {
    EnsureBackbufferDrawable();
    im.StartBackbufferPass(false, 0.227f, 0.227f, 0.227f, 1.0f);
  }
}

void MetalDriver::ClearWithColor(float r, float g, float b, float a) {
  Impl& im = *m_impl;
  if (!im.device) return;
  if (!im.frameStarted) BeginFrame();
  if (CurrentRT < 0 || IsCurrentOffscreenTarget()) BindOffscreenTarget(true);
  // A RT target clear opens the pass directly: after a compute flush / EndCurrentEncoder the
  // encoder is nil while CurrentRT is still the target, and the clear must not be dropped.
  if (CurrentRT >= 0 && CurrentRT < (int)RTs.size() && RTs[CurrentRT]) {
    im.StartRTPass(static_cast<MetalRT*>(RTs[CurrentRT]), false, r, g, b, a, true);
    return;
  }
  EnsureBackbufferDrawable();
  im.StartBackbufferPass(false, r, g, b, a);
}

void MetalDriver::ClearBackbufferWithColor(float r, float g, float b, float a) {
  Impl& im = *m_impl;
  if (!im.device) return;
  if (!im.frameStarted) BeginFrame(FrameTargetMode::Swapchain);
  EnsureBackbufferDrawable();
  CurrentRT = -1;
  im.StartBackbufferPass(false, r, g, b, a);
}

void MetalDriver::SetBlendState(BlendStates state) { m_impl->currentBlend = state; }
void MetalDriver::SetDepthStencilState(DepthStencilStates state) { m_impl->currentDepth = state; }
void MetalDriver::SetCullFace(FaceCulling state) {
  m_impl->currentCull = state;
  m_FaceCulling = state;
}

void MetalDriver::SetViewport(float x, float y, float w, float h) {
  if (w <= 0.0f || h <= 0.0f) return;  // preserve prior state, as the other drivers do
  Impl& im = *m_impl;
  // Viewport: pass through exactly as the engine asked (scale+offset;
  // negative/oversized viewports crop, they do not need clamping).
  im.viewport = { (double)x, (double)y, (double)w, (double)h, 0.0, 1.0 };
  // Scissor: derived from (x, y, w, h) as before, negative origins
  // clamped to 0 with a shrunk size. Upper-bound clamping is left to
  // ApplyViewportScissor on a local copy against the live attachment.
  im.scissor = Impl::ScissorFromRect(x, y, w, h);
  im.driverViewport = im.viewport;
  im.driverScissor = im.scissor;
  if (im.encoder) im.ApplyViewportScissor();
}

void MetalDriver::SetScissorRect(int x, int y, int w, int h) {
  if (w <= 0 || h <= 0) return;  // preserve prior state, as the other drivers do
  Impl& im = *m_impl;
  // Store the requested rect (negative origins clamped to 0, size shrunk);
  // only the scissor is clamped, and only for the encoder call, in
  // ApplyViewportScissor -- the viewport is untouched here.
  im.scissor = Impl::ScissorFromRect((float)x, (float)y, (float)w, (float)h);
  im.driverScissor = im.scissor;
  if (im.encoder) im.ApplyViewportScissor();
}

void MetalDriver::ClearPendingTextureBinding(int slot) {
  Impl& im = *m_impl;
  if (slot < 0 || slot >= MetalShader::kMaxTextureSlots) return;
  im.pendingTextures[slot].texture = nil;
  im.pendingTextures[slot].sampler = nil;
  im.pendingTextures[slot].bound = false;
  if (slot < Impl::kMaxSamplerRegisters) im.pendingSamplers[slot] = nil;
}

void MetalDriver::PopRT() {
  Impl& im = *m_impl;
  T8_LOG_TRACE("[Metal] PopRT (CurrentRT=%d)", CurrentRT);
  if (CurrentRT >= 0 && CurrentRT < (int)RTs.size() && RTs[CurrentRT]) {
    MetalRT* rt = static_cast<MetalRT*>(RTs[CurrentRT]);
    im.EndEncoder();
    if (rt->GenMips && rt->number_RT > 0 && im.cmd) {
      id<MTLBlitCommandEncoder> blit = [im.cmd blitCommandEncoder];
      for (int i = 0; i < rt->number_RT && i < (int)rt->vColorTexturesMTL.size(); ++i) {
        id<MTLTexture> tex = AsTex(rt->vColorTexturesMTL[i]);
        if (tex) [blit generateMipmapsForTexture:tex];
      }
      [blit endEncoding];
    }
    if (IsOffscreenEnabled()) { CurrentRT = -1; return; }
  }
  CurrentRT = -1;
}

void MetalDriver::OnShaderDestroying(ShaderBase& shader) {
  Impl& im = *m_impl;
  for (auto it = im.psoCache.begin(); it != im.psoCache.end();) {
    if (it->first.program == shader.programKey) {
      void* p = it->second;
      ReleaseObj(p);
      it = im.psoCache.erase(it);
      ++im.psoEvictions;
    } else {
      ++it;
    }
  }
  // A recreated shader with the same program key gets a fresh pipeline attempt.
  for (auto it = im.psoFailures.begin(); it != im.psoFailures.end();) {
    if (it->program == shader.programKey) it = im.psoFailures.erase(it);
    else ++it;
  }
  // Released PSOs may dangle in the live encoder cache and a new PSO can reuse their address;
  // clear it like ClearPipelineCache so DrawIndexed always rebinds.
  im.encoderState.pipeline = nullptr;
}

void MetalDriver::ClearPipelineCache() { m_impl->ClearPipelineCache(); }

#ifdef T850_RENDER_TRACE
void MetalDriver::RefreshTracePendingRenderState() {
  if (!T8_TRACE_ACTIVE()) return;
  int numAtt = 1;
  if (CurrentRT >= 0 && CurrentRT < (int)RTs.size() && RTs[CurrentRT])
    numAtt = RTs[CurrentRT]->number_RT > 0 ? RTs[CurrentRT]->number_RT : 1;
  g_renderTracer->RecomputePendingRenderStateVulkan(numAtt);
}
#endif

// ══════════════════════════════════════════════════════
//  MetalDriver — helpers exposed to compute / ImGui
// ══════════════════════════════════════════════════════

void* MetalDriver::GetMTLDevice() const { return (__bridge void*)m_impl->device; }
void* MetalDriver::GetMTLQueue() const { return (__bridge void*)m_impl->queue; }

MetalRingAlloc MetalDriver::AllocateConstantRing(const void* data, uint32_t size, void** outCpu) {
  return m_impl->AllocateConstantRing(data, size, outCpu);
}
MetalRingAlloc MetalDriver::AllocateArgRing(uint32_t size, void** outCpu) {
  return m_impl->AllocateArgRing(size, outCpu);
}
void* MetalDriver::GetConstantRingBuffer() const {
  return (__bridge void*)m_impl->slots[m_impl->ResourceSlotIndex()].constRing;
}
void* MetalDriver::GetArgRingBuffer() const {
  return (__bridge void*)m_impl->slots[m_impl->ResourceSlotIndex()].argRing;
}
uint32_t MetalDriver::ConstantRingUsed() const {
  return m_impl->slots[m_impl->ResourceSlotIndex()].constRingOffset;
}
uint32_t MetalDriver::ConstantRingCapacity() const {
  return m_impl->slots[m_impl->ResourceSlotIndex()].constRingCapacity;
}
uint32_t MetalDriver::ArgRingUsed() const {
  return m_impl->slots[m_impl->ResourceSlotIndex()].argRingOffset;
}
uint32_t MetalDriver::ArgRingCapacity() const {
  return m_impl->slots[m_impl->ResourceSlotIndex()].argRingCapacity;
}
void* MetalDriver::CreateTransientBuffer(const void* data, uint32_t size) { return m_impl->CreateTransientBuffer(data, size); }

BaseDriver::DepthStencilStates MetalDriver::GetCurrentDepthState() const { return m_impl->currentDepth; }
BaseDriver::BlendStates MetalDriver::GetCurrentBlendState() const { return m_impl->currentBlend; }
BaseDriver::FaceCulling MetalDriver::GetCurrentCullFace() const { return m_impl->currentCull; }
void* MetalDriver::GetDefaultSampler() const { return (__bridge void*)m_impl->linearSampler; }
void* MetalDriver::GetDummyTexture() const { return (__bridge void*)m_impl->dummy2D; }
void* MetalDriver::GetDummyCubeTexture() const { return (__bridge void*)m_impl->dummyCube; }

void MetalDriver::SetPendingVertexBuffer(void* mtlBuffer, uint32_t stride, uint32_t offset) {
  m_impl->pendingVB = AsBuf(mtlBuffer);
  m_impl->pendingVBStride = stride;
  m_impl->pendingVBOffset = offset;
}

void MetalDriver::SetPendingIndexBuffer(void* mtlBuffer, uint32_t offset, bool use16Bit) {
  m_impl->pendingIB = AsBuf(mtlBuffer);
  m_impl->pendingIBOffset = offset;
  m_impl->pendingIB16 = use16Bit;
}

void MetalDriver::NoteTextureParamsDirty(int slot) { (void)slot; }

// ══════════════════════════════════════════════════════
//  MetalDriver — screenshots / readbacks
// ══════════════════════════════════════════════════════

static void WritePPMFile(const std::string& path, uint32_t w, uint32_t h, const std::vector<uint8_t>& rgb) {
  std::ofstream out(path + ".ppm", std::ios::binary);
  out << "P6\n" << w << " " << h << "\n255\n";
  out.write((const char*)rgb.data(), (std::streamsize)rgb.size());
}

// Commit and wait the current frame command buffer (if any), then start a fresh one so
// rendering can continue after the readback.
static void FlushFrameCommandBufferForReadback(MetalDriver::Impl& im) {
  im.FlushTextureUploads();
  im.EndEncoder();
  if (im.cmd) {
    id<MTLCommandBuffer> c = im.cmd;
    im.cmd = nil;
    [c commit];
    [c waitUntilCompleted];
    if (c.status == MTLCommandBufferStatusError) {
      im.RecordGpuError("Readback flush", c.error);
    }
    if (im.cbSerial > im.completedCbSerial) im.completedCbSerial = im.cbSerial;
  }
  if (im.frameStarted) im.StartNewCmd();
}

void MetalDriver::SaveScreenshot(std::string path) {
  Impl& im = *m_impl;
  if (!im.device) return;
  if (!im.frameStarted) BeginFrame(FrameTargetMode::Swapchain);
  EnsureBackbufferDrawable();
  FlushFrameCommandBufferForReadback(im);

  id<MTLTexture> src = nil;
  if (im.drawable) src = im.drawable.texture;
  if (!src) {
    const uint32_t w = (uint32_t)std::max(width, 1);
    const uint32_t h = (uint32_t)std::max(height, 1);
    if (im.EnsureFallbackColor(w, h)) src = im.fallbackColor;
  }
  if (!src) return;
  const uint32_t w = (uint32_t)src.width;
  const uint32_t h = (uint32_t)src.height;
  const uint32_t pf = (uint32_t)src.pixelFormat;
  const uint32_t bpp = BytesPerPixelForMTLFormat(pf);
  ReadbackResult rb = ReadTextureRegion(im.device, im.queue, src, 0, 0, w, h, bpp, im.failureState);
  if (!rb.ok) return;

  std::vector<uint8_t> rgb((size_t)w * h * 3);
  const bool isBGRA = (pf == (uint32_t)MTLPixelFormatBGRA8Unorm || pf == (uint32_t)MTLPixelFormatBGRA8Unorm_sRGB);
  for (size_t i = 0; i < (size_t)w * h; ++i) {
    const uint8_t* px = rb.bytes.data() + i * bpp;
    if (isBGRA) { rgb[i * 3 + 0] = px[2]; rgb[i * 3 + 1] = px[1]; rgb[i * 3 + 2] = px[0]; }
    else        { rgb[i * 3 + 0] = px[0]; rgb[i * 3 + 1] = px[1]; rgb[i * 3 + 2] = px[2]; }
  }
  WritePPMFile(path, w, h, rgb);
  T8_LOG_INFO("[Metal] Saved %s.ppm (%ux%u fmt=%s)", path.c_str(), w, h, MTLFormatName(pf));

  // Restart the backbuffer pass with the default grey clear (mirrors Vulkan SaveScreenshot).
  im.StartBackbufferPass(false, 0.227f, 0.227f, 0.227f, 1.0f);
}

void MetalDriver::SaveRTToFile(int rtID, int attachment, std::string path) {
  Impl& im = *m_impl;
  if (!im.device || rtID < 0 || rtID >= (int)RTs.size() || !RTs[rtID]) return;
  MetalRT* rt = static_cast<MetalRT*>(RTs[rtID]);
  const bool frameOpen = im.frameStarted;
  if (frameOpen) {
    FlushFrameCommandBufferForReadback(im);
  } else {
    WaitForGPU();
  }

  id<MTLTexture> tex = nil;
  uint32_t pf = 0;
  if (attachment == DEPTH_ATTACHMENT) {
    if (rt->m_depthTexture) { tex = AsTex(rt->m_depthTexture); pf = rt->m_depthPixelFormat; }
  } else if (attachment >= 0 && attachment < rt->number_RT && attachment < (int)rt->vColorTexturesMTL.size()) {
    tex = AsTex(rt->vColorTexturesMTL[attachment]);
    pf = rt->m_colorPixelFormats[attachment];
  }
  const uint32_t w = (uint32_t)rt->w, h = (uint32_t)rt->h;
  const uint32_t bpp = BytesPerPixelForMTLFormat(pf);
  bool ok = false;
  if (tex && bpp > 0 && w > 0 && h > 0) {
    ReadbackResult rb = ReadTextureRegion(im.device, im.queue, tex, 0, 0, w, h, bpp, im.failureState);
    if (rb.ok) {
      ok = true;
      const MTLPixelFormat mpf = (MTLPixelFormat)pf;
      const bool isFloat16 = (mpf == MTLPixelFormatR16Float || mpf == MTLPixelFormatRGBA16Float);
      const bool isFloat32 = (mpf == MTLPixelFormatR32Float || mpf == MTLPixelFormatDepth32Float);
      const bool isR8 = (mpf == MTLPixelFormatR8Unorm);
      const bool isBGRA = (mpf == MTLPixelFormatBGRA8Unorm || mpf == MTLPixelFormatBGRA8Unorm_sRGB);
      std::vector<uint8_t> rgb((size_t)w * h * 3, 0);
      const uint8_t* pixels = rb.bytes.data();
      auto clampByte = [](float v) -> uint8_t {
        v = v < 0.0f ? 0.0f : (v > 1.0f ? 1.0f : v);
        return (uint8_t)(v * 255.0f);
      };
      for (size_t i = 0; i < (size_t)w * h; ++i) {
        if (bpp == 4 && !isFloat32) {
          if (isBGRA) { rgb[i*3+0] = pixels[i*4+2]; rgb[i*3+1] = pixels[i*4+1]; rgb[i*3+2] = pixels[i*4+0]; }
          else        { rgb[i*3+0] = pixels[i*4+0]; rgb[i*3+1] = pixels[i*4+1]; rgb[i*3+2] = pixels[i*4+2]; }
        } else if (isFloat16 && bpp == 8) {
          const uint16_t* fp = (const uint16_t*)(pixels + i * 8);
          for (int c = 0; c < 3; ++c) rgb[i*3+c] = clampByte(HalfToFloat(fp[c]));
        } else if (isR8) {
          rgb[i*3+0] = rgb[i*3+1] = rgb[i*3+2] = pixels[i];
        } else if (isFloat32) {
          const float* fp = (const float*)(pixels + i * 4);
          rgb[i*3+0] = rgb[i*3+1] = rgb[i*3+2] = clampByte(*fp);
        } else if (isFloat16 && bpp == 2) {
          const uint16_t* fp = (const uint16_t*)(pixels + i * 2);
          rgb[i*3+0] = rgb[i*3+1] = rgb[i*3+2] = clampByte(HalfToFloat(*fp));
        } else if (mpf == MTLPixelFormatRGBA32Float) {
          const float* fp = (const float*)(pixels + i * 16);
          for (int c = 0; c < 3; ++c) rgb[i*3+c] = clampByte(fp[c]);
        }
      }
      WritePPMFile(path, w, h, rgb);
      T8_LOG_INFO("[Metal] Saved %s.ppm (%ux%u fmt=%s)", path.c_str(), w, h, MTLFormatName(pf));
      if (GetActiveProfileTarget().name == "ios" && bpp == 4 &&
          (mpf == MTLPixelFormatRGBA8Unorm || mpf == MTLPixelFormatRGBA8Unorm_sRGB)) {
        static const std::string kEmissiveSuffix = "GBuffer_Emissive";
        const size_t slash = path.find_last_of("/\\");
        const std::string base = slash == std::string::npos ? path : path.substr(slash + 1);
        bool isEmissive = false;
        std::string rgbaPath;
        if (base.size() >= kEmissiveSuffix.size() + 4 &&
            base.compare(base.size() - kEmissiveSuffix.size() - 4,
                         kEmissiveSuffix.size(), kEmissiveSuffix) == 0 &&
            base.compare(base.size() - 4, 4, ".ppm") == 0) {
          isEmissive = true;
          rgbaPath = path.substr(0, path.size() - 4) + ".rgba";
        } else if (base.size() >= kEmissiveSuffix.size() &&
                   base.compare(base.size() - kEmissiveSuffix.size(),
                                kEmissiveSuffix.size(), kEmissiveSuffix) == 0) {
          isEmissive = true;
          rgbaPath = path + ".rgba";
        }
        if (isEmissive) {
          std::ofstream sidecar(rgbaPath, std::ios::binary | std::ios::trunc);
          bool sidecarOk = sidecar.is_open();
          if (sidecarOk) {
            sidecar.write(reinterpret_cast<const char*>(rb.bytes.data()),
                          static_cast<std::streamsize>(rb.bytes.size()));
            sidecarOk = sidecar.good();
          }
          if (!sidecarOk) {
            T8_LOG_ERROR("[Metal] Failed to write RGBA sidecar '%s'", rgbaPath.c_str());
          } else {
            T8_LOG_INFO("[Metal] Saved %s (%ux%u RGBA8)", rgbaPath.c_str(), w, h);
          }
        }
      }
    }
  }
  if (!ok) T8_LOG_ERROR("[Metal] SaveRTToFile failed rt=%d attachment=%d (%ux%u fmt=%s)", rtID, attachment, w, h, MTLFormatName(pf));
  if (frameOpen) im.ReopenCurrentPass();
}

bool MetalDriver::ReadRTColorFloat(int rtID, int attachment, float outRGBA[4]) {
  Impl& im = *m_impl;
  if (!outRGBA) return false;
  outRGBA[0] = outRGBA[1] = outRGBA[2] = 0.0f;
  outRGBA[3] = 1.0f;
  if (!im.device || rtID < 0 || rtID >= (int)RTs.size() || !RTs[rtID] || attachment < 0) return false;
  MetalRT* rt = static_cast<MetalRT*>(RTs[rtID]);
  if (attachment >= rt->number_RT || attachment >= (int)rt->vColorTexturesMTL.size()) return false;
  const bool frameOpen = im.frameStarted;
  if (frameOpen) FlushFrameCommandBufferForReadback(im);
  else WaitForGPU();

  id<MTLTexture> tex = AsTex(rt->vColorTexturesMTL[attachment]);
  const uint32_t pf = rt->m_colorPixelFormats[attachment];
  const uint32_t bpp = BytesPerPixelForMTLFormat(pf);
  bool ok = false;
  if (tex && bpp > 0) {
    ReadbackResult rb = ReadTextureRegion(im.device, im.queue, tex, 0, 0, 1, 1, bpp, im.failureState);
    if (rb.ok) {
      const uint8_t* pixels = rb.bytes.data();
      const MTLPixelFormat mpf = (MTLPixelFormat)pf;
      switch (mpf) {
        case MTLPixelFormatR8Unorm:
          outRGBA[0] = outRGBA[1] = outRGBA[2] = pixels[0] / 255.0f; ok = true; break;
        case MTLPixelFormatR16Float:
          outRGBA[0] = outRGBA[1] = outRGBA[2] = HalfToFloat(*(const uint16_t*)pixels); ok = true; break;
        case MTLPixelFormatR32Float:
          outRGBA[0] = outRGBA[1] = outRGBA[2] = *(const float*)pixels; ok = true; break;
        case MTLPixelFormatRGBA16Float: {
          const uint16_t* fp = (const uint16_t*)pixels;
          outRGBA[0] = HalfToFloat(fp[0]); outRGBA[1] = HalfToFloat(fp[1]);
          outRGBA[2] = HalfToFloat(fp[2]); outRGBA[3] = HalfToFloat(fp[3]); ok = true; break;
        }
        case MTLPixelFormatRGBA32Float: {
          const float* fp = (const float*)pixels;
          outRGBA[0] = fp[0]; outRGBA[1] = fp[1]; outRGBA[2] = fp[2]; outRGBA[3] = fp[3]; ok = true; break;
        }
        case MTLPixelFormatBGRA8Unorm:
        case MTLPixelFormatBGRA8Unorm_sRGB:
          outRGBA[0] = pixels[2] / 255.0f; outRGBA[1] = pixels[1] / 255.0f;
          outRGBA[2] = pixels[0] / 255.0f; outRGBA[3] = pixels[3] / 255.0f; ok = true; break;
        case MTLPixelFormatRGBA8Unorm:
        case MTLPixelFormatRGBA8Unorm_sRGB:
          outRGBA[0] = pixels[0] / 255.0f; outRGBA[1] = pixels[1] / 255.0f;
          outRGBA[2] = pixels[2] / 255.0f; outRGBA[3] = pixels[3] / 255.0f; ok = true; break;
        default: break;
      }
    }
  }
  if (frameOpen) im.ReopenCurrentPass();
  return ok;
}

uint32_t MetalDriver::FramesInFlight() const {
  return (m_impl && m_impl->framesInFlight) ? m_impl->framesInFlight : 1u;
}

} // namespace t850

#endif // OS_MAC
