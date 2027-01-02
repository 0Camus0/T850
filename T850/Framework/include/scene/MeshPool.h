/*********************************************************
 * VertexPool / IndexPool — Tier 1 storage pools for the
 * per-format / per-IB-width sharing of GPU buffers across
 * MeshAssets.
 *
 * Pools are populated by RenderMesh::Create and are uploaded by
 * MeshAssetCache::UploadDirtyPools(). Suballocation reuses ranges
 * released by DestroyAsset(), so reloading the same geometry does
 * not append it behind the old copy; offsets of live allocations
 * never move while another asset is added or removed. Once a scene
 * has finished loading, MeshAssetCache::SealPools() drops the CPU
 * staging vector (the GPU buffer stays alive) and a later asset
 * that needs to append gets a fresh pool generation.
 *********************************************************/

#ifndef T850_MESH_POOL_H
#define T850_MESH_POOL_H

#include <Config.h>
#include <video/BaseDriver.h>

#include <cstdint>
#include <cstring>
#include <vector>

namespace t850 {

  struct PoolFreeRange {
    uint32_t offsetElems = 0;
    uint32_t countElems = 0;
  };

  class VertexPool {
  public:
    VertexPool(uint64_t formatHash, uint32_t vertexStride);
    ~VertexPool();

    uint64_t FormatHash()    const { return m_formatHash; }
    uint32_t VertexStride()  const { return m_vertexStride; }
    uint32_t VertexCount()   const { return static_cast<uint32_t>(m_highWaterElems); }
    uint32_t UsedBytes()     const { return static_cast<uint32_t>(static_cast<uint64_t>(m_highWaterElems) * m_vertexStride); }
    uint32_t LiveBytes()     const { return static_cast<uint32_t>(static_cast<uint64_t>(m_liveElems) * m_vertexStride); }
    uint32_t LiveAllocations() const { return m_liveAllocations; }
    bool HasAllocations() const { return m_liveAllocations > 0; }
    bool IsSealed() const { return m_sealed; }
    uint64_t StagingBytes() const { return static_cast<uint64_t>(m_cpuStaging.capacity()); }
    uint64_t GpuBytes() const { return m_gpuVB ? static_cast<uint64_t>(m_gpuVB->descriptor.byteWidth) : 0; }
    bool IsDirty() const { return m_dirty; }
    uint64_t StagingVersion() const { return m_stagingVersion; }
    uint64_t UploadedVersion() const { return m_uploadedVersion; }
    VertexBuffer* GetGPUBuffer();

    // Append `byteCount` bytes from `data` to the pool, reusing a freed
    // range when one fits. Returns the vertex offset (in vertices) where
    // this block starts.
    uint32_t Suballocate(const void* data, uint32_t byteCount);

    // Give back a range returned by Suballocate. The range becomes
    // reusable by a later Suballocate without moving any live range.
    void Release(uint32_t offsetElems, uint32_t countElems);

    void EnsureUploaded();

    // Drop the CPU staging copy after the pool has been uploaded. The GPU
    // buffer remains valid and the pool will not be suballocated again
    // until MeshAssetCache creates a new pool generation.
    void Seal();

  private:
    void RetireGpuBuffer();

    uint64_t              m_formatHash;
    uint32_t              m_vertexStride;
    std::vector<uint8_t>  m_cpuStaging;
    VertexBuffer*         m_gpuVB = nullptr;
    bool                  m_dirty = false;
    bool                  m_dirtyAccessLogged = false;
    bool                  m_sealed = false;
    uint32_t              m_highWaterElems = 0;
    uint32_t              m_liveElems = 0;
    uint32_t              m_liveAllocations = 0;
    std::vector<PoolFreeRange> m_freeRanges;
    uint64_t              m_stagingVersion = 0;
    uint64_t              m_uploadedVersion = 0;
  };

  class IndexPool {
  public:
    explicit IndexPool(bool ib32Bit);
    ~IndexPool();

    bool     Is32Bit()    const { return m_ib32Bit; }
    uint32_t IndexCount() const { return static_cast<uint32_t>(m_highWaterElems); }
    uint32_t UsedBytes()  const { return static_cast<uint32_t>(static_cast<uint64_t>(m_highWaterElems) * IndexStride()); }
    uint32_t LiveBytes()  const { return static_cast<uint32_t>(static_cast<uint64_t>(m_liveElems) * IndexStride()); }
    uint32_t LiveAllocations() const { return m_liveAllocations; }
    uint32_t IndexStride() const { return m_ib32Bit ? sizeof(uint32_t) : sizeof(uint16_t); }
    bool HasAllocations() const { return m_liveAllocations > 0; }
    bool IsSealed() const { return m_sealed; }
    uint64_t StagingBytes() const { return static_cast<uint64_t>(m_cpuStaging.capacity()); }
    uint64_t GpuBytes() const { return m_gpuIB ? static_cast<uint64_t>(m_gpuIB->descriptor.byteWidth) : 0; }
    bool IsDirty() const { return m_dirty; }
    uint64_t StagingVersion() const { return m_stagingVersion; }
    uint64_t UploadedVersion() const { return m_uploadedVersion; }
    IndexBuffer* GetGPUBuffer();

    // Append `indexCount` indices (of the configured width) from `data`,
    // reusing a freed range when one fits. Returns the index offset (in
    // indices) where this block starts.
    uint32_t Suballocate(const void* data, uint32_t indexCount);

    // Give back a range returned by Suballocate. The range becomes
    // reusable by a later Suballocate without moving any live range.
    void Release(uint32_t offsetElems, uint32_t countElems);

    void EnsureUploaded();

    // Drop the CPU staging copy after the pool has been uploaded.
    void Seal();

  private:
    void RetireGpuBuffer();

    bool                  m_ib32Bit;
    std::vector<uint8_t>  m_cpuStaging;
    IndexBuffer*          m_gpuIB = nullptr;
    bool                  m_dirty = false;
    bool                  m_dirtyAccessLogged = false;
    bool                  m_sealed = false;
    uint32_t              m_highWaterElems = 0;
    uint32_t              m_liveElems = 0;
    uint32_t              m_liveAllocations = 0;
    std::vector<PoolFreeRange> m_freeRanges;
    uint64_t              m_stagingVersion = 0;
    uint64_t              m_uploadedVersion = 0;
  };

}

#endif // T850_MESH_POOL_H
