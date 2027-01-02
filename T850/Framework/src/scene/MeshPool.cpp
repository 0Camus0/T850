#include <pch.h>

#include <scene/MeshPool.h>
#include <utils/Log.h>
#include <video/BaseDriver.h>

#include <algorithm>

namespace t850 {

  extern Device* T8Device;
  extern BaseDriver* g_pBaseDriver;

  namespace {
    template <typename RangeList>
    void InsertFreeRange(RangeList& freeRanges, uint32_t offsetElems, uint32_t countElems) {
      auto it = std::lower_bound(freeRanges.begin(), freeRanges.end(), offsetElems,
                                 [](const PoolFreeRange& range, uint32_t offset) {
                                   return range.offsetElems < offset;
                                 });
      it = freeRanges.insert(it, PoolFreeRange{offsetElems, countElems});
      if (it + 1 != freeRanges.end() &&
          it->offsetElems + it->countElems == (it + 1)->offsetElems) {
        it->countElems += (it + 1)->countElems;
        freeRanges.erase(it + 1);
      }
      if (it != freeRanges.begin()) {
        auto previous = it - 1;
        if (previous->offsetElems + previous->countElems == it->offsetElems) {
          previous->countElems += it->countElems;
          freeRanges.erase(it);
        }
      }
    }

    void TrimTrailingFreeRange(std::vector<PoolFreeRange>& freeRanges,
                               uint32_t& highWaterElems,
                               bool& sealed,
                               std::vector<uint8_t>& staging,
                               uint32_t stride) {
      while (!freeRanges.empty()) {
        const PoolFreeRange& last = freeRanges.back();
        if (last.offsetElems + last.countElems != highWaterElems) break;
        highWaterElems = last.offsetElems;
        freeRanges.pop_back();
      }
      if (!sealed) staging.resize(static_cast<std::size_t>(highWaterElems) * stride);
    }

    template <typename RangeList>
    uint32_t AllocateFreeRange(RangeList& freeRanges, uint32_t countElems, bool& reused) {
      reused = false;
      for (auto it = freeRanges.begin(); it != freeRanges.end(); ++it) {
        if (it->countElems < countElems) continue;
        const uint32_t offset = it->offsetElems;
        if (it->countElems == countElems) {
          freeRanges.erase(it);
        } else {
          it->offsetElems += countElems;
          it->countElems -= countElems;
        }
        reused = true;
        return offset;
      }
      return 0;
    }
  }

  VertexPool::VertexPool(uint64_t formatHash, uint32_t vertexStride)
    : m_formatHash(formatHash), m_vertexStride(vertexStride) {
  }

  VertexPool::~VertexPool() {
    RetireGpuBuffer();
  }

  void VertexPool::RetireGpuBuffer() {
    if (m_gpuVB) {
      if (g_pBaseDriver) g_pBaseDriver->RetireBuffer(m_gpuVB);
      else m_gpuVB->release();
    }
    m_gpuVB = nullptr;
  }

  uint32_t VertexPool::Suballocate(const void* data, uint32_t byteCount) {
    if (m_sealed) {
      T8_LOG_ERROR("[MeshPool] VertexPool format=0x%016llX stride=%u is sealed; suballocation requires a new pool generation",
                   static_cast<unsigned long long>(m_formatHash), m_vertexStride);
      return m_highWaterElems;
    }
    const uint32_t countElems = (m_vertexStride > 0) ? (byteCount / m_vertexStride) : 0;
    if (byteCount == 0 || countElems == 0 || (byteCount % m_vertexStride) != 0) {
      T8_LOG_ERROR("[MeshPool] VertexPool format=0x%016llX stride=%u invalid byteCount=%u",
                   static_cast<unsigned long long>(m_formatHash), m_vertexStride, byteCount);
      return m_highWaterElems;
    }

    bool reused = false;
    uint32_t offsetElems = AllocateFreeRange(m_freeRanges, countElems, reused);
    if (!reused) {
      offsetElems = m_highWaterElems;
      const uint64_t oldBytes = static_cast<uint64_t>(m_highWaterElems) * m_vertexStride;
      m_cpuStaging.resize(static_cast<std::size_t>(oldBytes + byteCount));
      m_highWaterElems += countElems;
    }
    const std::size_t offsetBytes = static_cast<std::size_t>(offsetElems) * m_vertexStride;
    if (data && byteCount) std::memcpy(m_cpuStaging.data() + offsetBytes, data, byteCount);
    m_dirty = true;
    m_dirtyAccessLogged = false;
    ++m_stagingVersion;
    ++m_liveAllocations;
    m_liveElems += countElems;
    return offsetElems;
  }

  void VertexPool::Release(uint32_t offsetElems, uint32_t countElems) {
    if (countElems == 0 || m_liveAllocations == 0) return;
    if (offsetElems > m_highWaterElems || countElems > m_highWaterElems - offsetElems) {
      T8_LOG_ERROR("[MeshPool] VertexPool format=0x%016llX release out of range offset=%u count=%u highWater=%u",
                   static_cast<unsigned long long>(m_formatHash), offsetElems, countElems, m_highWaterElems);
      return;
    }
    --m_liveAllocations;
    m_liveElems -= countElems;
    InsertFreeRange(m_freeRanges, offsetElems, countElems);
    TrimTrailingFreeRange(m_freeRanges, m_highWaterElems, m_sealed, m_cpuStaging, m_vertexStride);
  }

  void VertexPool::EnsureUploaded() {
    if (!m_dirty) return;
    RetireGpuBuffer();
    if (m_highWaterElems == 0 || m_cpuStaging.empty()) {
      m_dirty = false;
      m_dirtyAccessLogged = false;
      m_uploadedVersion = m_stagingVersion;
      return;
    }
    BufferDesc desc;
    desc.byteWidth = static_cast<int>(static_cast<uint64_t>(m_highWaterElems) * m_vertexStride);
    desc.usage = BufferUsage::DEFAULT;
    m_gpuVB = (VertexBuffer*)T8Device->CreateBuffer(BufferType::VERTEX, desc, m_cpuStaging.data());
    // The pool owns the only needed copy of the geometry after upload; pool
    // draws never call UpdateFromSystemCopy(). Release the driver's CPU shadow.
    if (m_gpuVB) std::vector<char>().swap(m_gpuVB->sysMemCpy);
    m_dirty = false;
    m_dirtyAccessLogged = false;
    m_uploadedVersion = m_stagingVersion;
  }

  VertexBuffer* VertexPool::GetGPUBuffer() {
    if (m_dirty) {
      if (!m_dirtyAccessLogged) {
        T8_LOG_ERROR("[MeshPool] VertexPool format=0x%016llX stride=%u accessed before UploadDirtyPools (stagingVersion=%llu uploadedVersion=%llu)",
                     static_cast<unsigned long long>(m_formatHash),
                     m_vertexStride,
                     static_cast<unsigned long long>(m_stagingVersion),
                     static_cast<unsigned long long>(m_uploadedVersion));
        m_dirtyAccessLogged = true;
      }
      return nullptr;
    }
    return m_gpuVB;
  }

  void VertexPool::Seal() {
    if (m_sealed) return;
    if (m_dirty) EnsureUploaded();
    std::vector<uint8_t>().swap(m_cpuStaging);
    m_sealed = true;
  }

  // ────────────────────────────────────────────────────────────────────

  IndexPool::IndexPool(bool ib32Bit) : m_ib32Bit(ib32Bit) {}

  IndexPool::~IndexPool() {
    RetireGpuBuffer();
  }

  void IndexPool::RetireGpuBuffer() {
    if (m_gpuIB) {
      if (g_pBaseDriver) g_pBaseDriver->RetireBuffer(m_gpuIB);
      else m_gpuIB->release();
    }
    m_gpuIB = nullptr;
  }

  uint32_t IndexPool::Suballocate(const void* data, uint32_t indexCount) {
    if (m_sealed) {
      T8_LOG_ERROR("[MeshPool] IndexPool %s is sealed; suballocation requires a new pool generation",
                   m_ib32Bit ? "32-bit" : "16-bit");
      return m_highWaterElems;
    }
    if (indexCount == 0) return m_highWaterElems;
    const uint32_t stride = IndexStride();

    bool reused = false;
    uint32_t offsetElems = AllocateFreeRange(m_freeRanges, indexCount, reused);
    if (!reused) {
      offsetElems = m_highWaterElems;
      const uint64_t oldBytes = static_cast<uint64_t>(m_highWaterElems) * stride;
      m_cpuStaging.resize(static_cast<std::size_t>(oldBytes + static_cast<uint64_t>(indexCount) * stride));
      m_highWaterElems += indexCount;
    }
    const std::size_t offsetBytes = static_cast<std::size_t>(offsetElems) * stride;
    if (data && indexCount) std::memcpy(m_cpuStaging.data() + offsetBytes, data, static_cast<std::size_t>(indexCount) * stride);
    m_dirty = true;
    m_dirtyAccessLogged = false;
    ++m_stagingVersion;
    ++m_liveAllocations;
    m_liveElems += indexCount;
    return offsetElems;
  }

  void IndexPool::Release(uint32_t offsetElems, uint32_t countElems) {
    if (countElems == 0 || m_liveAllocations == 0) return;
    if (offsetElems > m_highWaterElems || countElems > m_highWaterElems - offsetElems) {
      T8_LOG_ERROR("[MeshPool] IndexPool %s release out of range offset=%u count=%u highWater=%u",
                   m_ib32Bit ? "32-bit" : "16-bit", offsetElems, countElems, m_highWaterElems);
      return;
    }
    --m_liveAllocations;
    m_liveElems -= countElems;
    InsertFreeRange(m_freeRanges, offsetElems, countElems);
    TrimTrailingFreeRange(m_freeRanges, m_highWaterElems, m_sealed, m_cpuStaging, IndexStride());
  }

  void IndexPool::EnsureUploaded() {
    if (!m_dirty) return;
    RetireGpuBuffer();
    if (m_highWaterElems == 0 || m_cpuStaging.empty()) {
      m_dirty = false;
      m_dirtyAccessLogged = false;
      m_uploadedVersion = m_stagingVersion;
      return;
    }
    BufferDesc desc;
    desc.byteWidth = static_cast<int>(static_cast<uint64_t>(m_highWaterElems) * IndexStride());
    desc.usage = BufferUsage::DEFAULT;
    m_gpuIB = (IndexBuffer*)T8Device->CreateBuffer(BufferType::INDEX, desc, m_cpuStaging.data());
    if (m_gpuIB) std::vector<char>().swap(m_gpuIB->sysMemCpy);
    m_dirty = false;
    m_dirtyAccessLogged = false;
    m_uploadedVersion = m_stagingVersion;
  }

  IndexBuffer* IndexPool::GetGPUBuffer() {
    if (m_dirty) {
      if (!m_dirtyAccessLogged) {
        T8_LOG_ERROR("[MeshPool] IndexPool %s accessed before UploadDirtyPools (stagingVersion=%llu uploadedVersion=%llu)",
                     m_ib32Bit ? "32-bit" : "16-bit",
                     static_cast<unsigned long long>(m_stagingVersion),
                     static_cast<unsigned long long>(m_uploadedVersion));
        m_dirtyAccessLogged = true;
      }
      return nullptr;
    }
    return m_gpuIB;
  }

  void IndexPool::Seal() {
    if (m_sealed) return;
    if (m_dirty) EnsureUploaded();
    std::vector<uint8_t>().swap(m_cpuStaging);
    m_sealed = true;
  }

}
