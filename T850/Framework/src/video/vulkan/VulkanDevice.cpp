#include <pch.h>
#include <debug/RuntimeTelemetry.h>
/*********************************************************
 * T850 Engine — Vulkan Backend
 * VulkanDevice.cpp: Device implementation
 *********************************************************/

#include <video/vulkan/VulkanDevice.h>
#include <video/vulkan/VulkanVertexBuffer.h>
#include <video/vulkan/VulkanIndexBuffer.h>
#include <video/vulkan/VulkanConstantBuffer.h>
#include <video/vulkan/VulkanTexture.h>
#include <video/vulkan/VulkanRT.h>
#include <video/vulkan/VulkanShader.h>
#include <video/vulkan/VulkanDriver.h>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

#if defined(OS_WINDOWS) || defined(OS_ANDROID) || defined(OS_LINUX) || defined(OS_MAC)

#include <utils/Log.h>

namespace t850 {

  extern Device*        T8Device;
  extern DeviceContext*  T8DeviceContext;

  namespace {
    uint16_t Float32ToFloat16(float value) {
      if (!std::isfinite(value)) {
        value = value < 0.0f ? -65504.0f : 65504.0f;
      }

      uint32_t bits = 0;
      std::memcpy(&bits, &value, sizeof(bits));

      const uint32_t sign = (bits >> 16) & 0x8000u;
      int32_t exponent = static_cast<int32_t>((bits >> 23) & 0xffu) - 127 + 15;
      uint32_t mantissa = bits & 0x7fffffu;

      if (exponent <= 0) {
        if (exponent < -10)
          return static_cast<uint16_t>(sign);
        mantissa = (mantissa | 0x800000u) >> (1 - exponent);
        return static_cast<uint16_t>(sign | ((mantissa + 0x1000u) >> 13));
      }

      if (exponent >= 31)
        return static_cast<uint16_t>(sign | 0x7bffu);

      mantissa += 0x1000u;
      if (mantissa & 0x800000u) {
        mantissa = 0;
        ++exponent;
        if (exponent >= 31)
          return static_cast<uint16_t>(sign | 0x7bffu);
      }

      return static_cast<uint16_t>(sign | (static_cast<uint32_t>(exponent) << 10) | (mantissa >> 13));
    }

    const char* FloatCubeFormatName(VkFormat format) {
      switch (format) {
      case VK_FORMAT_R16G16B16A16_SFLOAT: return "RGBA16F";
      case VK_FORMAT_R32G32B32A32_SFLOAT: return "RGBA32F";
      default: return "unknown";
      }
    }
  }

  // ══════════════════════════════════════════════════════
  //  VulkanDevice
  // ══════════════════════════════════════════════════════

  void* VulkanDevice::GetAPIObject() const { return (void*)m_device; }
  void** VulkanDevice::GetAPIObjectReference() const { return nullptr; }
  void VulkanDevice::release() { m_device = VK_NULL_HANDLE; }

  Buffer* VulkanDevice::CreateBuffer(BufferType::E bufferType, BufferDesc desc, void* initialData) {
    T8_LOG_DEBUG("[Vulkan] CreateBuffer type=%d size=%d", bufferType, desc.byteWidth);
    Buffer* buf = nullptr;
    switch (bufferType) {
      case BufferType::VERTEX:   buf = new VulkanVertexBuffer;   break;
      case BufferType::INDEX:    buf = new VulkanIndexBuffer;    break;
      case BufferType::CONSTANT: buf = new VulkanConstantBuffer; break;
    }
    if (buf) buf->Create(*this, desc, initialData);
    return buf;
  }

  ShaderBase* VulkanDevice::CreateShader(std::string src_vs, std::string src_fs, ShaderKey key,
                                          const std::string& vs_name, const std::string& fs_name) {
    VulkanShader* sh = new VulkanShader();
    if (!sh->CreateShader(src_vs, src_fs, key, vs_name, fs_name)) {
      sh->release();
      return nullptr;
    }
    return sh;
  }

  Texture* VulkanDevice::CreateTexture(std::string path) {
    VulkanTexture* tex = new VulkanTexture;
    if (!tex->LoadTexture(path.c_str())) {
      delete tex;
      return nullptr;
    }
    return tex;
  }

  Texture* VulkanDevice::CreateTextureFromMemory(const unsigned char* buff, int w, int h, int channels, std::string name) {
    VulkanTexture* tex = new VulkanTexture;
    tex->LoadFromMemory(buff, w, h, channels, name.c_str());
    return tex;
  }

  Texture* VulkanDevice::CreateCubeMap(const unsigned char* buff, int w, int h) {
    VulkanTexture* tex = new VulkanTexture;
    tex->CreateCubeMap(buff, w, h);
    return tex;
  }

  Texture* VulkanDevice::CreateFloatTexture(int w, int h, const float* data) {
    T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture, data && w > 0 && h > 0 ? static_cast<uint64_t>(w) * h * 16 : 0, 0);
    auto* driver = static_cast<VulkanDriver*>(g_pBaseDriver);
    VkDevice device = driver->GetDevice();
    VmaAllocator allocator = driver->GetAllocator();

    VulkanTexture* tex = new VulkanTexture;
    tex->m_format = VK_FORMAT_R32G32B32A32_SFLOAT;
    tex->m_isFloatTex = true;
    tex->x = w;
    tex->y = h;
    tex->mipmaps = 1;
    tex->m_channels = 4;
    tex->props = TextBasicFormat::CH_RGBA;
    tex->params = TextBasicParams::CLAMP_TO_EDGE | TextBasicParams::NEAREST_FILTER;

    // Create VkImage
    VkImageCreateInfo imgCI = { VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO };
    imgCI.imageType = VK_IMAGE_TYPE_2D;
    imgCI.format = tex->m_format;
    imgCI.extent = { (uint32_t)w, (uint32_t)h, 1 };
    imgCI.mipLevels = 1;
    imgCI.arrayLayers = 1;
    imgCI.samples = VK_SAMPLE_COUNT_1_BIT;
    imgCI.tiling = VK_IMAGE_TILING_OPTIMAL;
    imgCI.usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
    imgCI.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;

    VmaAllocationCreateInfo allocCI = {};
    allocCI.usage = VMA_MEMORY_USAGE_AUTO;
    if (vmaCreateImage(allocator, &imgCI, &allocCI, &tex->m_image, &tex->m_allocation, nullptr) != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] CreateFloatTexture: vmaCreateImage failed");
      delete tex; return nullptr;
    }
    vmaSetAllocationName(allocator, tex->m_allocation, "T850 float texture image");

    // Create image view
    VkImageViewCreateInfo ivCI = { VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO };
    ivCI.image = tex->m_image;
    ivCI.viewType = VK_IMAGE_VIEW_TYPE_2D;
    ivCI.format = tex->m_format;
    ivCI.subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
    if (vkCreateImageView(device, &ivCI, nullptr, &tex->m_imageView) != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] CreateFloatTexture: vkCreateImageView failed");
      tex->release(); return nullptr;
    }

    tex->SetTextureParams();
    if (!tex->m_sampler) {
      tex->release(); return nullptr;
    }

    // Upload initial data if provided
    if (data) {
      VkDeviceSize totalSize = (VkDeviceSize)w * h * 16;
      VkBuffer stagingBuffer = VK_NULL_HANDLE;
      VmaAllocation stagingAlloc = nullptr;
      VkBufferCreateInfo stagingInfo = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
      stagingInfo.size = totalSize;
      stagingInfo.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
      VmaAllocationCreateInfo stagingAllocCI = {};
      stagingAllocCI.usage = VMA_MEMORY_USAGE_AUTO;
      stagingAllocCI.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
      VmaAllocationInfo stagingAllocInfo = {};
      VkResult stagingRes = vmaCreateBuffer(allocator, &stagingInfo, &stagingAllocCI, &stagingBuffer, &stagingAlloc, &stagingAllocInfo);
      if (stagingRes != VK_SUCCESS || !stagingAllocInfo.pMappedData) {
        T8_LOG_ERROR("[Vulkan] CreateFloatTexture: staging buffer failed res=%d mapped=%p", stagingRes, stagingAllocInfo.pMappedData);
        if (stagingBuffer)
          vmaDestroyBuffer(allocator, stagingBuffer, stagingAlloc);
        tex->release();
        return nullptr;
      }
      vmaSetAllocationName(allocator, stagingAlloc, "T850 float texture staging");
      memcpy(stagingAllocInfo.pMappedData, data, static_cast<size_t>(totalSize));
      RuntimeTelemetry::RecordStaging(RuntimeTelemetry::UploadResource::Texture, totalSize, 1);
      VkResult flushRes = vmaFlushAllocation(allocator, stagingAlloc, 0, totalSize);
      if (flushRes != VK_SUCCESS) {
        T8_LOG_ERROR("[Vulkan] CreateFloatTexture: staging flush failed res=%d", flushRes);
        vmaDestroyBuffer(allocator, stagingBuffer, stagingAlloc);
        tex->release();
        return nullptr;
      }

      VkCommandBuffer cmd = driver->GetTransientCommandBuffer();
      VkImageMemoryBarrier barrier = { VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER };
      barrier.image = tex->m_image;
      barrier.subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
      barrier.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED;
      barrier.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
      barrier.srcAccessMask = 0;
      barrier.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
      vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                           0, 0, nullptr, 0, nullptr, 1, &barrier);

      VkBufferImageCopy region = {};
      region.imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 };
      region.imageExtent = { (uint32_t)w, (uint32_t)h, 1 };
      vkCmdCopyBufferToImage(cmd, stagingBuffer, tex->m_image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);

      barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
      barrier.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
      barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
      barrier.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
      vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                           0, 0, nullptr, 0, nullptr, 1, &barrier);

      driver->SubmitTransientCommandBuffer(cmd);
      vmaDestroyBuffer(allocator, stagingBuffer, stagingAlloc);
    }

    T8_LOG_INFO("[Vulkan] CreateFloatTexture: %dx%d RGBA32F", w, h);
    return tex;
  }

  Texture* VulkanDevice::CreateFloatCubeMap(int size, int mipCount, const float* data) {
    T8_UPLOAD_SOURCE(RuntimeTelemetry::CurrentUploadSource() == RuntimeTelemetry::UploadSource::Streaming ? RuntimeTelemetry::UploadSource::Streaming : RuntimeTelemetry::UploadSource::AssetLoad);
    T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Texture, data && size > 0 && mipCount > 0 ? RuntimeTelemetry::TextureUploadBytes(size, size, mipCount, 6, 16) : 0, 0);
    if (size <= 0 || mipCount <= 0)
      return nullptr;

    auto* driver = static_cast<VulkanDriver*>(g_pBaseDriver);
    VkDevice device = driver->GetDevice();
    VmaAllocator allocator = driver->GetAllocator();

    VulkanTexture* tex = new VulkanTexture;
#if defined(OS_ANDROID)
    constexpr bool kUseHalfFloatCubeMap = true;
#else
    constexpr bool kUseHalfFloatCubeMap = false;
#endif
    tex->m_format = kUseHalfFloatCubeMap ? VK_FORMAT_R16G16B16A16_SFLOAT : VK_FORMAT_R32G32B32A32_SFLOAT;
    tex->x = size;
    tex->y = size;
    tex->mipmaps = mipCount;
    tex->m_channels = 4;
    tex->props = TextBasicFormat::CH_RGBA;
    tex->cil_props = CIL_CUBE_MAP;
    tex->params = TextBasicParams::CLAMP_TO_EDGE | TextBasicParams::MIPMAPS;

    VkImageCreateInfo imgCI = { VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO };
    imgCI.imageType = VK_IMAGE_TYPE_2D;
    imgCI.format = tex->m_format;
    imgCI.extent = { static_cast<uint32_t>(size), static_cast<uint32_t>(size), 1 };
    imgCI.mipLevels = static_cast<uint32_t>(mipCount);
    imgCI.arrayLayers = 6;
    imgCI.samples = VK_SAMPLE_COUNT_1_BIT;
    imgCI.tiling = VK_IMAGE_TILING_OPTIMAL;
    imgCI.usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
    imgCI.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
    imgCI.flags = VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT;

    VmaAllocationCreateInfo allocCI = {};
    allocCI.usage = VMA_MEMORY_USAGE_AUTO;
    if (vmaCreateImage(allocator, &imgCI, &allocCI, &tex->m_image, &tex->m_allocation, nullptr) != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] CreateFloatCubeMap: vmaCreateImage failed");
      delete tex; return nullptr;
    }
    vmaSetAllocationName(allocator, tex->m_allocation, "T850 float cubemap image");

    size_t floatCount = 0;
    int mipSizeForCount = size;
    for (int mip = 0; mip < mipCount; ++mip) {
      floatCount += size_t(mipSizeForCount) * size_t(mipSizeForCount) * 4u * 6u;
      mipSizeForCount >>= 1; if (mipSizeForCount < 1) mipSizeForCount = 1;
    }
    std::vector<float> zeroData;
    const float* sourceFloats = data;
    if (!sourceFloats) {
      zeroData.assign(floatCount, 0.0f);
      sourceFloats = zeroData.data();
    }

    std::vector<uint16_t> halfData;
    const void* sourceBytes = sourceFloats;
    const VkDeviceSize bytesPerComponent = kUseHalfFloatCubeMap ? sizeof(uint16_t) : sizeof(float);
    if (kUseHalfFloatCubeMap) {
      halfData.resize(floatCount);
      for (size_t i = 0; i < floatCount; ++i) {
        halfData[i] = Float32ToFloat16(sourceFloats[i]);
      }
      sourceBytes = halfData.data();
    }

    VkDeviceSize totalSize = static_cast<VkDeviceSize>(floatCount) * bytesPerComponent;
    VkBuffer stagingBuffer; VmaAllocation stagingAlloc;
    VkBufferCreateInfo stagingInfo = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
    stagingInfo.size = totalSize;
    stagingInfo.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
    VmaAllocationCreateInfo stagingAllocCI = {};
    stagingAllocCI.usage = VMA_MEMORY_USAGE_AUTO;
    stagingAllocCI.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
    VmaAllocationInfo stagingAllocInfo;
    if (vmaCreateBuffer(allocator, &stagingInfo, &stagingAllocCI, &stagingBuffer, &stagingAlloc, &stagingAllocInfo) != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] CreateFloatCubeMap: staging buffer failed");
      delete tex; return nullptr;
    }
    vmaSetAllocationName(allocator, stagingAlloc, "T850 float cubemap staging");
    memcpy(stagingAllocInfo.pMappedData, sourceBytes, static_cast<size_t>(totalSize));
    RuntimeTelemetry::RecordStaging(RuntimeTelemetry::UploadResource::Texture, totalSize, 1);

    VkCommandBuffer cmd = driver->GetTransientCommandBuffer();
    VkImageMemoryBarrier barrier = { VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER };
    barrier.image = tex->m_image;
    barrier.subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, static_cast<uint32_t>(mipCount), 0, 6 };
    barrier.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED;
    barrier.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    barrier.srcAccessMask = 0;
    barrier.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                         0, 0, nullptr, 0, nullptr, 1, &barrier);

    std::vector<VkBufferImageCopy> regions(6 * mipCount);
    VkDeviceSize sourceOffset = 0;
    for (uint32_t face = 0; face < 6; ++face) {
      uint32_t mipSize = static_cast<uint32_t>(size);
      for (uint32_t mip = 0; mip < static_cast<uint32_t>(mipCount); ++mip) {
        uint32_t regionIndex = face * static_cast<uint32_t>(mipCount) + mip;
        regions[regionIndex] = {};
        regions[regionIndex].bufferOffset = sourceOffset;
        regions[regionIndex].imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, mip, face, 1 };
        regions[regionIndex].imageExtent = { mipSize, mipSize, 1 };
        sourceOffset += VkDeviceSize(mipSize) * VkDeviceSize(mipSize) * 4 * bytesPerComponent;
        mipSize >>= 1; if (mipSize < 1) mipSize = 1;
      }
    }
    T8_LOG_DEBUG("[Vulkan] CreateFloatCubeMap upload: %dx%d mips=%d %s bytes=%llu",
                 size,
                 size,
                 mipCount,
                 FloatCubeFormatName(tex->m_format),
                 static_cast<unsigned long long>(totalSize));
    vkCmdCopyBufferToImage(cmd, stagingBuffer, tex->m_image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                           static_cast<uint32_t>(regions.size()), regions.data());

    barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    barrier.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
    barrier.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                         0, 0, nullptr, 0, nullptr, 1, &barrier);
    driver->SubmitTransientCommandBuffer(cmd);
    vmaDestroyBuffer(allocator, stagingBuffer, stagingAlloc);

    VkImageViewCreateInfo ivCI = { VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO };
    ivCI.image = tex->m_image;
    ivCI.viewType = VK_IMAGE_VIEW_TYPE_CUBE;
    ivCI.format = tex->m_format;
    ivCI.subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, static_cast<uint32_t>(mipCount), 0, 6 };
    if (vkCreateImageView(device, &ivCI, nullptr, &tex->m_imageView) != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] CreateFloatCubeMap: vkCreateImageView failed");
      delete tex; return nullptr;
    }

    tex->SetTextureParams();
    T8_LOG_INFO("[Vulkan] CreateFloatCubeMap: %dx%d mips=%d %s", size, size, mipCount, FloatCubeFormatName(tex->m_format));
    return tex;
  }

  BaseRT* VulkanDevice::CreateRT(int nrt, int cf, int df, int w, int h,
                                 bool genMips, bool allowStorage) {
    VulkanRT* rt = new VulkanRT;
    rt->AllowUnorderedAccess = allowStorage;
    if (rt->LoadRT(nrt, cf, df, w, h, genMips)) return rt;
    // LoadAPIRT can fail after creating some attachments/passes; release them before delete.
    rt->DestroyAPIRT();
    delete rt;
    return nullptr;
  }

} // namespace t850

#endif // OS_WINDOWS
