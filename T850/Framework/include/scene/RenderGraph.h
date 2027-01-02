#ifndef T800_RENDERGRAPH_H
#define T800_RENDERGRAPH_H

#include <scene/RenderGraphDescriptor.h>
#include <scene/SceneProp.h>
#include <debug/RuntimeTelemetry.h>
#include <cstdint>
#include <string>
#include <vector>
#include <unordered_map>
#include <unordered_set>
#include <functional>
#include <memory>

class Camera;

namespace t850 {

  class BaseDriver;
  class ComputeBuffer;
  class Texture;
  class PrimitiveInst;
  class ComputePipeline;

  namespace EnvironmentTextureSlot {
    constexpr int DiffuseIBL = 10;
    constexpr int SpecularIBL = 11;
    constexpr int BrdfLUT = 12;
    constexpr int CharlieIBL = 13;
    constexpr int CharlieLUT = 14;
    constexpr int SheenELUT = 15;
  }

  namespace MaterialTextureSlot {
    constexpr int SheenColor = 16;
    constexpr int SheenRoughness = 17;
    constexpr int Clearcoat = 18;
    constexpr int ClearcoatRoughness = 19;
    constexpr int Occlusion = 20;
    constexpr int SpecularFactor = 21;
    constexpr int SpecularColor = 22;
    constexpr int Transmission = 23;
    constexpr int Lightmap = 25; // t24 is reserved for skinned bone textures
  }

  struct EnvironmentMapSet {
    int Sky = -1;
    int DiffuseIBL = -1;
    int SpecularIBL = -1;
    int BrdfLUT = -1;
    int CharlieIBL = -1;
    int CharlieLUT = -1;
    int SheenELUT = -1;
    // Driver generated-IBL cache claim owned by the loaded scene, released by
    // ReleaseEnvironmentIBLResources() in the scene's DestroyAssets().
    uint64_t iblResourceClaim = 0;

    void SetFallback(int textureIndex) {
      Sky = textureIndex;
      DiffuseIBL = textureIndex;
      SpecularIBL = textureIndex;
      BrdfLUT = -1;
      CharlieIBL = textureIndex;
      CharlieLUT = -1;
      SheenELUT = -1;
    }
  };

  // Resolved edge: a texture dependency between two passes.
  struct GraphEdge {
    int from_pass;     // index of the producing pass (-1 for built-in textures)
    int to_pass;       // index of the consuming pass
    std::string rt;    // RT name (or "@ssao_noise", "@environment_map")
    int attachment;    // BaseDriver attachment enum value
    int slot;          // texture slot on the consumer
  };

  // Runtime node: a resolved pass with its adjacency.
  struct GraphNode {
    RuntimeTelemetry::ScopeId profileScope = RuntimeTelemetry::InvalidId;
    RuntimeTelemetry::ScopeId telemetryScope = RuntimeTelemetry::InvalidId;
    RuntimeTelemetry::ScopeId drawCounter = RuntimeTelemetry::InvalidId;
    RuntimeTelemetry::ScopeId indexCounter = RuntimeTelemetry::InvalidId;
    int index;
    const RenderPassDesc* desc;
    int rt_handle;                   // resolved RT handle from BaseDriver (-1 if none)
    std::vector<int> inputs_from;    // indices of passes this depends on
    std::vector<int> outputs_to;     // indices of passes that consume our output
  };

  // The render graph: a DAG of render passes.
  //
  // Nodes are render passes. Edges are texture dependencies.
  // The graph can be loaded from JSON and executed against the engine.
  class RenderGraph {
  public:
    using CustomDrawCallback = std::function<void(const std::string&)>;
    RenderGraph() = default;
    ~RenderGraph();
    RenderGraph(RenderGraph&&) noexcept;
    RenderGraph& operator=(RenderGraph&&) noexcept;
    RenderGraph(const RenderGraph&) = delete;
    RenderGraph& operator=(const RenderGraph&) = delete;

    // Load the graph descriptor from JSON and build the DAG.
    bool Load(const std::string& path);

    // Configure the graph: merge typed shadow overrides, validate structural
    // data, expand generated shadow passes, and initialize unbound runtime
    // projection records. Must be called before CreateRenderTargets for graphs
    // that declare shadow_projections.
    bool Configure(
      SceneProps& props,
      const std::vector<ShadowProjectionOverrideDesc>& baseOverrides,
      const std::vector<ShadowProjectionOverrideDesc>& runtimeOverrides,
      std::string* error);

    // Create all render targets declared in the graph.
    // Call after Load(), before Execute().
    bool CreateRenderTargets(BaseDriver* driver, const SceneProps& props);
    bool CreateRenderTargets(BaseDriver* driver, const SceneProps& props, int widthOverride, int heightOverride);
    // Creates the graph's named compute_buffers[]. Share the RT lifetime (render thread).
    bool CreateComputeBuffers(BaseDriver* driver, int widthOverride, int heightOverride);
    void DestroyRenderTargets(BaseDriver* driver);

    // Execute all passes in order.
    // meshes/meshCount: the scene's mesh instances
    // quads: the scene's quad instances (quads[0] = fullscreen, quads[7] = final)
    // mainCam/lightCam: scene cameras
    // omniCams: optional array of 6 omni light cameras (can be nullptr)
    void Execute(
      BaseDriver* driver,
      SceneProps& props,
      PrimitiveInst* meshes, int meshCount,
      PrimitiveInst* quads,
      ::Camera* mainCam,
      ::Camera* lightCam,
      ::Camera* omniCams,
      const EnvironmentMapSet& envMaps,
      int finalOutputRT = -1,
      CustomDrawCallback customDraw = {}
    );

    // ---- Graph inspection (for future GUI) ----

    const std::vector<GraphNode>& GetNodes() const { return m_nodes; }
    const std::vector<GraphEdge>& GetEdges() const { return m_edges; }
    const RenderGraphDesc& GetSourceDescriptor() const { return m_sourceDesc; }
    const RenderGraphDesc& GetEffectiveDescriptor() const { return m_effectiveDesc; }
    const RenderGraphDesc& GetDescriptor() const { return m_effectiveDesc; }

    // Get the RT handle for a named render target.
    int GetRTHandle(const std::string& name) const;

    // Print the graph structure to stdout (for debugging).
    void PrintGraph() const;

    // Drop the cached shadow-map key so the next Execute redraws every shadow pass.
    void InvalidateShadowCache();
    // True when the last Execute skipped unchanged shadow passes.
    bool ShadowCacheKeptLastFrame() const { return m_shadowCacheKeptLastFrame; }

    // Runtime pass enable/disable (a change invalidates the shadow-map cache)
    void DisablePass(const std::string& name) {
      if (m_disabledPasses.insert(name).second) InvalidateShadowCache();
    }
    void EnablePass(const std::string& name) {
      if (m_disabledPasses.erase(name) != 0) InvalidateShadowCache();
    }
    void SetPassEnabled(const std::string& name, bool enabled) {
      if (enabled) EnablePass(name); else DisablePass(name);
    }

  private:
    std::unordered_set<std::string> m_disabledPasses;
    RenderGraphDesc m_sourceDesc;     // exact parsed JSON
    RenderGraphDesc m_effectiveDesc;  // overrides applied + passes expanded
    std::vector<uint8_t> m_rtColorCountAuthored; // per source RT: JSON had a color_count key

    // Merge typed shadow overrides into the effective projection baselines.
    void MergeShadowOverrides(
      const std::vector<ShadowProjectionOverrideDesc>& baseOverrides,
      const std::vector<ShadowProjectionOverrideDesc>& runtimeOverrides);

    // Expand one directional shadow projection into N internal depth passes.
    bool ExpandDirectionalProjection(
      SceneProps& props,
      const ShadowProjectionDesc& projection,
      int projectionIndex,
      std::string* error);

    // Size a shadow-referenced render target from its projection.
    void SizeShadowTarget(RTDesc& rt, const SceneProps& props);

    // Resolved graph
    std::vector<GraphNode> m_nodes;
    std::vector<GraphEdge> m_edges;
    std::unordered_map<std::string, int> m_rtHandles;  // RT name -> driver RT handle
    // Named compute buffers: name -> (handle index into m_computeBuffers, creation desc).
    std::unordered_map<std::string, int> m_computeBufferHandles;
    std::vector<std::unique_ptr<ComputeBuffer>> m_computeBuffers;
    std::vector<ComputeBufferDescJson> m_computeBufferDescs;
    // "$window" buffers: name -> (width, height) they were created for.
    std::unordered_map<std::string, std::pair<uint32_t, uint32_t>> m_computeBufferWindowSizes;
    std::unordered_map<int, std::unique_ptr<ComputePipeline>> m_computePipelines;
    std::unordered_set<int> m_loggedComputeDispatches;
    // Targets whose compute-only pass could not get a pipeline (no compute support or a
    // pipeline-creation failure). Passes that sample them are skipped rather than composited
    // as an undefined/empty target.
    std::unordered_set<std::string> m_failedComputeTargets;
    uint32_t m_frameIndex = 0;   // monotonic, incremented once per Execute; 1-based
    bool m_initializedTargetsPending = true;

    // Unchanged shadow-depth pass cache. The state is split in two parts: a small
    // key rebuilt from frame-varying state every frame, and a large key (geometry,
    // material, snapshot data) rebuilt only when the small key equals the previous
    // frame's small key. When both match, every shadow pass is skipped without
    // pushing, clearing or drawing its target (target contents are retained).
    // Skinned bone data is compared directly with the stored pose data instead of
    // being copied into the small key every frame.
    std::vector<uint8_t> m_shadowSmallKey;
    std::vector<uint8_t> m_shadowSmallScratch;
    std::vector<uint8_t> m_shadowLargeKey;
    std::vector<uint8_t> m_shadowLargeScratch;
    std::vector<std::vector<float>> m_shadowBonePoses;
    bool m_shadowSmallValid = false;
    bool m_shadowLargeValid = false;
    bool m_shadowCacheKeptLastFrame = false;

    // Build the DAG (nodes + edges) from the descriptor.
    bool ValidateResourceLifetimes(const RenderGraphDesc& desc) const;
    void BuildGraph();
    static bool IsShadowPass(const RenderPassDesc& pass);
    bool BuildShadowCacheSmallKey(
      BaseDriver* driver, const SceneProps& props,
      PrimitiveInst* meshes, int meshCount,
      ::Camera* mainCam, ::Camera* lightCam,
      std::vector<uint8_t>& out, bool& boneChanged);
    bool BuildShadowCacheLargeKey(
      BaseDriver* driver, const SceneProps& props,
      PrimitiveInst* meshes, int meshCount,
      ::Camera* mainCam, ::Camera* lightCam,
      std::vector<uint8_t>& out);
    bool BuildShadowCachePart(
      BaseDriver* driver, const SceneProps& props,
      PrimitiveInst* meshes, int meshCount,
      ::Camera* mainCam, ::Camera* lightCam,
      bool largePart, std::vector<uint8_t>& out, bool& boneChanged);
    void CreateComputePipelines(BaseDriver* driver);
    // `envMaps` resolves the "@environment_map" built-in (the scene's sky cube) for compute
    // kernels that sample it.
    bool ExecuteComputePass(const GraphNode& node, BaseDriver* driver, SceneProps& props,
                            const EnvironmentMapSet* envMaps = nullptr);

    // Resolve a "Source:ATTACHMENT" string into (rt_handle, attachment_enum).
    struct ResolvedTexture {
      int rt_handle;
      int attachment;
      bool is_builtin;       // true for @ssao_noise, @environment_map
      std::string builtin;   // the @name if builtin
    };
    ResolvedTexture ResolveTextureInput(const std::string& source) const;

    // Map string names to engine enum values.
    static int ResolveAttachment(const std::string& name);
    static int ResolveColorFormat(const std::string& name);
    static int ResolveDepthFormat(const std::string& name);
    static ShaderKey ResolveSignature(const std::string& name);
    static int ResolveDepthStencilState(const std::string& name);
    static int ResolveCullFace(const std::string& name);
    static int ResolveBlendState(const std::string& name);
    static RenderPassKind ResolvePassKind(const std::string& name);

    // Execute a single pass.
    void ExecutePass(
      const GraphNode& node,
      BaseDriver* driver,
      SceneProps& props,
      PrimitiveInst* meshes, int meshCount,
      PrimitiveInst* quads,
      ::Camera* mainCam,
      ::Camera* lightCam,
      ::Camera* omniCams,
      const EnvironmentMapSet& envMaps,
      int finalOutputRT,
      const CustomDrawCallback& customDraw
    );
  };

} // namespace t850

#endif
