/*********************************************************
* T850 Engine — Metal Backend
*
* MetalCompute.h: compute pipeline / buffer / 3D texture declarations.
*
* Headers stay plain C++: Metal object handles are opaque `void*` (id<...>),
* bridged with __bridge in MetalCompute.mm. The compute virtuals of MetalDriver
* (CreateComputePipeline, CreateComputeBuffer, CreateComputeTexture3D,
* DispatchCompute, ReadComputeBuffer, RequestComputeReadback,
* ConsumeComputeReadback) are declared in MetalDriver.h and defined in
* MetalCompute.mm.
*********************************************************/

#ifndef T800_METAL_COMPUTE_H
#define T800_METAL_COMPUTE_H

#include <video/BaseDriver.h>

#include <cstdint>
#include <string>
#include <vector>

namespace t850 {

class MetalDriver;

// Links one validated binding-layout entry (parallel to ComputePipeline::bindingLayout)
// to the MSL argument-buffer member that carries it.
struct MetalArgBinding {
  uint32_t argId = 0;        // [[id(n)]] of the member in spvDescriptorSetBuffer0
  uint32_t textureType = 0;  // MTLTextureType for Texture members (0 otherwise)
  uint8_t access = 0;        // MTLBindingAccess for the member
  uint8_t isTexture = 0;     // 1 for ReadOnly/ReadWriteTexture members
  uint8_t isVolume = 0;      // 1 when the layout dimension is Tex3D
};

class MetalComputePipeline final : public ComputePipeline {
public:
  ~MetalComputePipeline() override;
  bool Create(MetalDriver* driver, const ComputePipelineDesc& desc);
  const ComputeBindingLayoutDesc* Find(ComputeBindingType type, uint32_t shaderRegister) const;

  MetalDriver* owner = nullptr;
  void* m_pso = nullptr;         // id<MTLComputePipelineState>, retained
  void* m_argEncoder = nullptr;  // id<MTLArgumentEncoder>, retained
  uint32_t m_encodedLength = 0;
  uint32_t m_setBufferIndex = 0; // [[buffer(n)]] of spvDescriptorSet0
  std::string m_debugName;
  std::string m_profileName;     // stable GPU-timeline kernel region name
  // Parallel to bindingLayout: index i describes how bindingLayout[i] is encoded.
  std::vector<MetalArgBinding> m_argBindings;
};

class MetalComputeBuffer final : public ComputeBuffer {
public:
  ~MetalComputeBuffer() override;
  bool Create(MetalDriver* driver, const ComputeBufferDesc& desc, const void* initialData);

  MetalDriver* owner = nullptr;
  void* m_buffer = nullptr;  // id<MTLBuffer>, retained (storageModeShared)
};

class MetalComputeTexture3D final : public ComputeTexture3D {
public:
  ~MetalComputeTexture3D() override;
  bool Create(MetalDriver* driver, const ComputeTexture3DDesc& desc, const void* initialData);

  MetalDriver* owner = nullptr;
  void* m_texture = nullptr;  // id<MTLTexture>, retained
};

// Releases per-driver compute state (readback slots/tickets). Optional: the driver may
// call this from DestroyDriver. Safe to call with a driver that never used compute.
void ReleaseMetalComputeState(MetalDriver* driver);

} // namespace t850

#endif // T800_METAL_COMPUTE_H
