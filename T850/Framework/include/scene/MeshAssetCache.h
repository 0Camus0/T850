/*********************************************************
 * MeshAssetCache — path-based dedup for MeshAsset.
 *
 * Phase A scaffolding: process-wide singleton keyed by
 * normalized source path. Acquire() returns an existing
 * asset or creates a new (empty) one and bumps refcount.
 * Release() decrements; the asset and its GPU resources
 * are destroyed at zero.
 *
 * In Phase A step 1 this is created but not yet called by
 * RenderMesh. Step 2 hooks RenderMesh::Load to populate
 * the cache and step 3 makes RenderMesh borrow VB/IB from
 * the cached asset rather than owning its own.
 *********************************************************/

#ifndef T850_MESH_ASSET_CACHE_H
#define T850_MESH_ASSET_CACHE_H

#include <scene/MeshAsset.h>
#include <scene/MeshPool.h>

#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace t850 {
  struct MeshPreprocessCacheSettings {
    uint32_t minTrianglesForClustering = 0;
    uint32_t targetTrianglesPerCluster = 0;
    uint32_t flags = 0;
  };

  struct MeshPreprocessCacheData {
    uint64_t vertexAttribMask = 0;
    uint64_t topologyHash = 0;
    uint32_t vertexStride = 0;
    uint32_t vertexCount = 0;
    uint32_t indexCount = 0;
    AABB rootAABB;
    std::vector<Submesh> submeshes;
    std::vector<SubmeshCluster> clusters;
  };

  // Snapshot of the mesh pools for diagnostics and --scene-reload-test.
  // Pool bytes are element storage sizes; live bytes are the sum of ranges
  // held by current MeshAssets; staging/gpu bytes are current allocations.
  struct MeshAssetCacheStats {
    std::size_t assetCount = 0;
    std::size_t vertexPoolCount = 0;
    std::size_t indexPoolCount = 0;
    uint64_t vertexPoolBytes = 0;
    uint64_t vertexPoolLiveBytes = 0;
    uint64_t vertexPoolStagingBytes = 0;
    uint64_t vertexPoolGpuBytes = 0;
    uint64_t indexPoolBytes = 0;
    uint64_t indexPoolLiveBytes = 0;
    uint64_t indexPoolStagingBytes = 0;
    uint64_t indexPoolGpuBytes = 0;
    uint64_t TotalPoolBytes() const { return vertexPoolBytes + indexPoolBytes; }
    uint64_t TotalLivePoolBytes() const { return vertexPoolLiveBytes + indexPoolLiveBytes; }
    uint64_t TotalStagingBytes() const { return vertexPoolStagingBytes + indexPoolStagingBytes; }
    uint64_t TotalGpuBytes() const { return vertexPoolGpuBytes + indexPoolGpuBytes; }
  };

  class MeshAssetCache {
  public:
    static MeshAssetCache& Get();

    // Returns the cached asset for `sourcePath` if present, otherwise
    // inserts a new empty MeshAsset and returns it. The caller is
    // expected to populate fields on first acquisition (refCount==1).
    // `outCreated` is set to true when a new entry was inserted.
    MeshAsset* Acquire(const std::string& sourcePath, bool* outCreated = nullptr);

    // Look up without bumping refcount. Returns nullptr if not present.
    MeshAsset* Find(const std::string& sourcePath);

    // Decrement refcount. When it reaches zero the asset and its GPU
    // resources are destroyed and the entry removed.
    void Release(MeshAsset* asset);

    // ── Phase A.5 pool API ───────────────────────────────────────────
    // Look up (or create) the pool that holds vertices of the given
    // (formatHash, vertexStride) combination. Returned pointer remains
    // valid for the life of the cache. `outPoolId` is the index used
    // by Submesh::vbAlloc.poolId.
    VertexPool* GetOrCreateVertexPool(uint64_t formatHash, uint32_t vertexStride, uint32_t* outPoolId);
    IndexPool*  GetOrCreateIndexPool(bool ib32Bit, uint32_t* outPoolId);

    VertexPool* GetVertexPool(uint32_t poolId);
    IndexPool*  GetIndexPool(uint32_t poolId);

    // Upload every dirty mesh pool explicitly after asset population.
    // Returns the number of pools that were dirty at the start of the pass.
    std::size_t UploadDirtyPools();

    // Called once at the end of a scene load: upload any remaining dirty
    // pools, then release their CPU staging vectors. Live allocations keep
    // using the uploaded GPU buffers; a later asset that needs to append
    // starts a new pool generation.
    void SealPools();

    // Diagnostics.
    std::size_t Size() const;
    MeshAssetCacheStats GetStats() const;
    void DumpToLog() const;

    bool LoadPreprocessCache(const std::string& sourcePath,
                             const MeshPreprocessCacheSettings& settings,
                             MeshPreprocessCacheData& outData) const;
    bool SavePreprocessCache(const std::string& sourcePath,
                             const MeshPreprocessCacheSettings& settings,
                             const MeshAsset& asset) const;

    // Test/teardown only — destroy all assets unconditionally.
    void Clear();

  private:
    MeshAssetCache() = default;
    ~MeshAssetCache();
    MeshAssetCache(const MeshAssetCache&) = delete;
    MeshAssetCache& operator=(const MeshAssetCache&) = delete;

    static std::string Normalize(const std::string& path);
    void DestroyAsset(MeshAsset* asset);
    void FreeEmptyVertexPool(uint32_t poolId);
    void FreeEmptyIndexPool(uint32_t poolId);

    mutable std::mutex                                                m_mutex;
    std::unordered_map<std::string, std::unique_ptr<MeshAsset>>       m_assets;

    // Pool slots are recycled through the free-id lists. Active (unsealed)
    // pools are reachable through the key maps; sealed generations stay
    // reachable through the poolId stored in live MeshAssets. Offsets of
    // live allocations never move: a released range is only reused by a
    // later Suballocate.
    static uint64_t VertexPoolKey(uint64_t formatHash, uint32_t vertexStride);
    std::vector<std::unique_ptr<VertexPool>>                          m_vertexPools;
    std::vector<uint32_t>                                             m_freeVertexPoolIds;
    std::unordered_map<uint64_t, uint32_t>                            m_vertexPoolIndex;  // key → active poolId
    std::vector<std::unique_ptr<IndexPool>>                           m_indexPools;        // [0]=16-bit, [1]=32-bit (lazy)
    std::vector<uint32_t>                                             m_freeIndexPoolIds;
    int32_t                                                           m_indexPool16 = -1;
    int32_t                                                           m_indexPool32 = -1;
  };
}

#endif // T850_MESH_ASSET_CACHE_H
