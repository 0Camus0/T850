#include <pch.h>
#include <debug/RuntimeTelemetry.h>
/*********************************************************
 * T850 Engine — Vulkan Backend
 * VulkanConstantBuffer.cpp: Constant Buffer implementation
 *********************************************************/

#include <video/vulkan/VulkanConstantBuffer.h>
#include <video/vulkan/VulkanDriver.h>
#include <video/vulkan/VulkanDeviceContext.h>
#include <video/vulkan/VulkanUtils.h>

#if defined(OS_WINDOWS) || defined(OS_ANDROID) || defined(OS_LINUX) || defined(OS_MAC)

#include <utils/Log.h>
#include <debug/RenderTrace.h>
#include <cstring>

namespace t850 {

  extern Device*        T8Device;
  extern DeviceContext*  T8DeviceContext;

  // ══════════════════════════════════════════════════════
  //  Vulkan Buffers — Constant Buffer
  // ══════════════════════════════════════════════════════

  void* VulkanConstantBuffer::GetAPIObject() const { return (void*)m_buffer; }
  void** VulkanConstantBuffer::GetAPIObjectReference() const { return nullptr; }

  void VulkanConstantBuffer::Create(const Device& device, BufferDesc desc, void* initialData) {
    T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Uniform, initialData ? desc.byteWidth : 0, 0);
    descriptor = desc;
    auto* driver = GetVkDriver();
    VmaAllocator allocator = driver->GetAllocator();

    // Align to physical device's minUniformBufferOffsetAlignment (typically 64–256 on desktop GPUs)
    VkPhysicalDeviceProperties props = {};
    vkGetPhysicalDeviceProperties(driver->GetPhysicalDevice(), &props);
    VkDeviceSize uboAlign = props.limits.minUniformBufferOffsetAlignment;
    if (uboAlign == 0) uboAlign = 256;
    m_alignedSize = (uint32_t)((desc.byteWidth + (uboAlign - 1)) & ~(uboAlign - 1));

    VkBufferCreateInfo bufInfo = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
    bufInfo.size = m_alignedSize;
    bufInfo.usage = VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT;
    bufInfo.sharingMode = VK_SHARING_MODE_EXCLUSIVE;

    VmaAllocationCreateInfo allocCI = {};
    allocCI.usage = VMA_MEMORY_USAGE_AUTO;
    allocCI.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT |
                    VMA_ALLOCATION_CREATE_MAPPED_BIT;

    VmaAllocationInfo allocInfo = {};
    VkResult res = vmaCreateBuffer(allocator, &bufInfo, &allocCI, &m_buffer, &m_allocation, &allocInfo);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] CB create failed res=%d size=%u", res, m_alignedSize);
      return;
    }
    vmaSetAllocationName(allocator, m_allocation, "T850 constant buffer");
    m_mappedData = allocInfo.pMappedData;

    if (initialData) {
      sysMemCpy.assign((char*)initialData, (char*)initialData + desc.byteWidth);
      if (m_mappedData) {
        memcpy(m_mappedData, initialData, desc.byteWidth);
        vmaFlushAllocation(allocator, m_allocation, 0, desc.byteWidth);
      }
    }
    T8_LOG_DEBUG("[Vulkan] CB created: %d bytes (aligned=%u)", desc.byteWidth, m_alignedSize);
    if (initialData) RuntimeTelemetry::RecordStaging(RuntimeTelemetry::UploadResource::Uniform, 0, 1);
  }

  void VulkanConstantBuffer::Set(const DeviceContext& deviceContext, unsigned int slot) {
    const_cast<DeviceContext*>(&deviceContext)->actualConstantBuffer = (ConstantBuffer*)this;
    auto* driver = GetVkDriver();
    if (!sysMemCpy.empty() && slot < VulkanShader::kMaxCBufferSlots) {
      auto alloc = driver->AllocateCBData(sysMemCpy.data(), (uint32_t)sysMemCpy.size());
      driver->m_pendingCBs[slot].bufferInfo = alloc;
      driver->m_cbDirty = true;
      T8_LOG_TRACE("[Vulkan] CB::Set slot=%u offset=%llu dataSize=%u", slot, alloc.offset, (uint32_t)sysMemCpy.size());
#ifdef T850_RENDER_TRACE
      if (T8_TRACE_ACTIVE()) {
        int bufId = g_renderTracer->EnsureBufferId(this, "cbuffer");
        driver->m_pendingCBs[slot].tracerId = bufId;
        // Record the upload of these bytes into the new ring slice (this is
        // what BindPendingDescriptors will reference at draw time).
        g_renderTracer->EvUpdateCBuffer(bufId, sysMemCpy.data(),
                                        (uint32_t)sysMemCpy.size(),
                                        (uint32_t)alloc.offset);
        g_renderTracer->EvBindCBufferRequest(bufId);
      }
#endif
    }
  }

  void VulkanConstantBuffer::UpdateFromSystemCopy(const DeviceContext& deviceContext) {
    T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Uniform, sysMemCpy.size(), 0);
    if (m_mappedData && !sysMemCpy.empty()) {
      memcpy(m_mappedData, sysMemCpy.data(), sysMemCpy.size());
      vmaFlushAllocation(GetVkDriver()->GetAllocator(), m_allocation, 0, sysMemCpy.size());
    }
  }

  void VulkanConstantBuffer::UpdateFromBuffer(const DeviceContext& deviceContext, const void* buffer) {
    T8_UPLOAD_SCOPE(RuntimeTelemetry::UploadResource::Uniform, descriptor.byteWidth, 0);
    // Set() copies sysMemCpy into the per-frame ring, which is what the shader reads;
    // the standalone m_buffer allocation is not bound on the draw path.
    sysMemCpy.assign((char*)buffer, (char*)buffer + descriptor.byteWidth);
  }

  void VulkanConstantBuffer::release() {
    auto* driver = GetVkDriver();
    if (m_buffer && driver->GetAllocator()) {
      vmaDestroyBuffer(driver->GetAllocator(), m_buffer, m_allocation);
    }
    m_buffer = VK_NULL_HANDLE;
    m_allocation = VK_NULL_HANDLE;
    m_mappedData = nullptr;
    sysMemCpy.clear();
    delete this;
  }

} // namespace t850

#endif // OS_WINDOWS
