/*********************************************************
* T850 Engine — Metal Backend
*
* MetalCompute.mm: compute pipeline / buffer / 3D texture creation,
* argument-buffer encoding + MTLComputeCommandEncoder dispatch, blocking
* readback and async readback tickets. Mirrors VulkanCompute.cpp semantics.
*********************************************************/

#include <pch.h>
#include <core/Config.h>
#include <debug/RuntimeTelemetry.h>
#if T850_ENABLE_GPU_PROFILING
#include <debug/GpuTimestampProfiler.h>
#endif
#include <utils/Log.h>
#include <utils/ResourceLocator.h>
#include <utils/ShaderPermutationDump.h>
#include <video/metal/MetalCompute.h>
#include <video/metal/MetalDriver.h>
#include <video/metal/MetalShaderTranslator.h>

#if defined(OS_MAC)

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <array>
#include <cstring>
#include <memory>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace t850 {

extern DeviceContext* T8DeviceContext;

namespace {

constexpr uint32_t kReadbackSlots = 8;
constexpr uint32_t kComputeDispatchBudget = 2048;

// ── Small ARC helpers ────────────────────────────────────────────────

void ReleaseObj(void*& handle) {
  if (!handle) return;
  id object = (__bridge_transfer id)handle;
  handle = nullptr;
  (void)object;
}

NSString* ToNSString(const std::string& text) {
  return text.empty() ? nil : [NSString stringWithUTF8String:text.c_str()];
}

const char* ErrorText(NSError* error) {
  if (!error) return "unknown error";
  const char* text = error.localizedDescription.UTF8String;
  return text ? text : "unknown error";
}

MTLPixelFormat ToMetalStorageFormat(ComputeStorageFormat format) {
  switch (format) {
    case ComputeStorageFormat::Rgba8Unorm: return MTLPixelFormatRGBA8Unorm;
    case ComputeStorageFormat::Rgba16Float: return MTLPixelFormatRGBA16Float;
    case ComputeStorageFormat::R32Float: return MTLPixelFormatR32Float;
    default: return MTLPixelFormatInvalid;
  }
}

uint32_t StorageFormatBytesPerPixel(ComputeStorageFormat format) {
  switch (format) {
    case ComputeStorageFormat::Rgba8Unorm: return 4;
    case ComputeStorageFormat::Rgba16Float: return 8;
    case ComputeStorageFormat::R32Float: return 4;
    default: return 0;
  }
}

bool EngineTextureFormatMatches(MTLPixelFormat pixelFormat, ComputeStorageFormat format) {
  switch (format) {
    case ComputeStorageFormat::Rgba8Unorm:
      return pixelFormat == MTLPixelFormatRGBA8Unorm || pixelFormat == MTLPixelFormatBGRA8Unorm ||
             pixelFormat == MTLPixelFormatRGBA8Unorm_sRGB || pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB;
    case ComputeStorageFormat::Rgba16Float:
      return pixelFormat == MTLPixelFormatRGBA16Float;
    case ComputeStorageFormat::R32Float:
      return pixelFormat == MTLPixelFormatR32Float;
    default: return true;
  }
}

MTLTextureType TextureDimensionToMetal(ComputeTextureDimension dimension) {
  switch (dimension) {
    case ComputeTextureDimension::Cube: return MTLTextureTypeCube;
    case ComputeTextureDimension::Tex3D: return MTLTextureType3D;
    default: return MTLTextureType2D;
  }
}

// ── Per-driver compute state (readback slots + frame tracking) ───────

struct PendingReadbackSlot {
  __strong id<MTLCommandBuffer> commandBuffer = nil;
  __strong id<MTLBuffer> buffer = nil;
  size_t byteCount = 0;
  // Frame slot that recorded the copy and its wait/reuse generation at request time. The ticket
  // is delivered only once FrameSlotWaitSerial(frameSlot) has advanced past slotWaitSerial.
  uint32_t frameSlot = 0;
  uint64_t slotWaitSerial = 0;
  int ticket = 0;
  bool pending = false;
};

struct FrameTracker {
  bool valid = false;
  uint64_t commandBufferSerial = 0;
  bool openedByCompute = false;
  uint32_t dispatches = 0;
};

struct ComputeDriverState {
  FrameTracker frame;
  std::array<PendingReadbackSlot, kReadbackSlots> readbacks{};
  int ticketCounter = 0;
};

std::unordered_map<MetalDriver*, std::unique_ptr<ComputeDriverState>>& ComputeStates() {
  static std::unordered_map<MetalDriver*, std::unique_ptr<ComputeDriverState>> states;
  return states;
}

ComputeDriverState& StateFor(MetalDriver* driver) {
  auto& slot = ComputeStates()[driver];
  if (!slot) slot = std::make_unique<ComputeDriverState>();
  return *slot;
}

ComputeDriverState* FindState(MetalDriver* driver) {
  auto& states = ComputeStates();
  auto it = states.find(driver);
  return it == states.end() ? nullptr : it->second.get();
}

void SyncFrameState(MetalDriver* driver, ComputeDriverState& state) {
  // The driver bumps CommandBufferSerial() for every new recording MTLCommandBuffer
  // (BeginFrame, mid-frame readback flushes). Keying the tracker on the serial is exact;
  // ring usage is not (graphics draws also allocate from the shared argument ring).
  const uint64_t serial = driver->CommandBufferSerial();
  if (!state.frame.valid || serial != state.frame.commandBufferSerial) {
    state.frame.valid = true;
    state.frame.commandBufferSerial = serial;
    state.frame.openedByCompute = false;
    state.frame.dispatches = 0;
  }
}

bool RingNearlyFull(MetalDriver* driver) {
  const uint32_t argCapacity = driver->ArgRingCapacity();
  if (argCapacity && driver->ArgRingUsed() * 4u > argCapacity * 3u) return true;
  const uint32_t constantCapacity = driver->ConstantRingCapacity();
  if (constantCapacity && driver->ConstantRingUsed() * 4u > constantCapacity * 3u) return true;
  return false;
}

// Sampler state for a compute Sampler binding: the texture's current sampler, then its
// variant table, then the driver's default sampler. Mirrors VulkanTexture::m_sampler.
id<MTLSamplerState> SamplerForTexture(MetalDriver* driver, MetalTexture* texture) {
  if (texture) {
    if (texture->m_sampler) return (__bridge id<MTLSamplerState>)texture->m_sampler;
    const uint64_t key =
        (static_cast<uint64_t>(texture->params) << 32u) | texture->cil_props;
    for (const auto& entry : texture->m_samplerVariants)
      if (entry.first == key && entry.second)
        return (__bridge id<MTLSamplerState>)entry.second;
    for (const auto& entry : texture->m_samplerVariants)
      if (entry.second) return (__bridge id<MTLSamplerState>)entry.second;
  }
  return driver ? (__bridge id<MTLSamplerState>)driver->GetDefaultSampler() : nil;
}

bool ArgMatchesLayout(const metal::ArgMember& arg, const ComputeBindingLayoutDesc& layout) {
  if (arg.binding != layout.bindingIndex) return false;
  switch (layout.type) {
    case ComputeBindingType::Constants32: return arg.kind == metal::ArgKind::UniformBuffer;
    case ComputeBindingType::ReadOnlyBuffer: return arg.kind == metal::ArgKind::ReadOnlyBuffer;
    case ComputeBindingType::ReadWriteBuffer: return arg.kind == metal::ArgKind::ReadWriteBuffer;
    case ComputeBindingType::ReadOnlyTexture:
      return arg.kind == metal::ArgKind::Texture && !arg.writeAccess;
    case ComputeBindingType::ReadWriteTexture:
      return arg.kind == metal::ArgKind::Texture && arg.writeAccess;
    case ComputeBindingType::Sampler: return arg.kind == metal::ArgKind::Sampler;
  }
  return false;
}

} // namespace

// ══════════════════════════════════════════════════════════════════════
//  MetalComputePipeline
// ══════════════════════════════════════════════════════════════════════

MetalComputePipeline::~MetalComputePipeline() {
  ReleaseObj(m_argEncoder);
  ReleaseObj(m_pso);
}

const ComputeBindingLayoutDesc* MetalComputePipeline::Find(ComputeBindingType type,
                                                           uint32_t shaderRegister) const {
  for (const auto& binding : bindingLayout)
    if (binding.type == type && binding.shaderRegister == shaderRegister) return &binding;
  return nullptr;
}

bool MetalComputePipeline::Create(MetalDriver* driver, const ComputePipelineDesc& desc) {
  if (!driver || !driver->GetMTLDevice() || desc.source.empty() || desc.bindings.empty()) return false;
  owner = driver;
  m_debugName = desc.debugName;
  {
    std::string base = desc.debugName;
    const size_t slash = base.find_last_of("/\\");
    if (slash != std::string::npos) base = base.substr(slash + 1);
    std::string suffix;
    const size_t hash = base.find('#');
    if (hash != std::string::npos) {
      suffix = base.substr(hash);
      base.resize(hash);
    }
    const size_t dot = base.find_last_of('.');
    if (dot != std::string::npos && dot > 0) base.resize(dot);
    if (base.empty()) base = "compute";
    if (suffix.empty() && !desc.permutationName.empty() && desc.permutationName != "base")
      suffix = "#" + desc.permutationName;
    m_profileName = "kernel:" + base + suffix;
  }

  std::unordered_set<uint32_t> descriptorBindings;
  std::unordered_set<uint64_t> logicalBindings;
  for (const ComputeBindingLayoutDesc& binding : desc.bindings) {
    const uint64_t logicalKey =
        (static_cast<uint64_t>(binding.type) << 32u) | binding.shaderRegister;
    if (!descriptorBindings.insert(binding.bindingIndex).second ||
        !logicalBindings.insert(logicalKey).second ||
        (binding.type == ComputeBindingType::Constants32 && binding.constantCount == 0)) {
      T8_LOG_ERROR("[Metal][Compute] Invalid or duplicate binding in pipeline '%s'",
                   desc.debugName.c_str());
      return false;
    }
  }

  id<MTLDevice> device = (__bridge id<MTLDevice>)driver->GetMTLDevice();

  // Build the pipeline from a StageResult (either the native .metal parser or the HLSL ->
  // SPIR-V -> MSL translator). Returns false with a short reason; the caller decides whether
  // to fall back and what to log.
  auto buildFromStage = [&](metal::StageResult& stage, std::string& reason) -> bool {
    if (!stage.valid || stage.msl.empty()) {
      reason = "invalid stage";
      return false;
    }
    if (!stage.localSize[0] || !stage.localSize[1] || !stage.localSize[2]) {
      reason = "invalid thread-group size";
      return false;
    }
    if (stage.args.empty()) {
      reason = "no argument-buffer members";
      return false;
    }

    NSString* mslSource = [NSString stringWithUTF8String:stage.msl.c_str()];
    if (!mslSource) {
      reason = "MSL is not valid UTF-8";
      return false;
    }
    MTLCompileOptions* options = [[MTLCompileOptions alloc] init];
    options.languageVersion = MTLLanguageVersion3_0;
    NSError* nsError = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:mslSource options:options error:&nsError];
    if (!library) {
      reason = std::string("Metal compile: ") + ErrorText(nsError);
      return false;
    }
    const std::string entryName = stage.entryPoint.empty() ? desc.entryPoint : stage.entryPoint;
    id<MTLFunction> function = [library newFunctionWithName:ToNSString(entryName)];
    if (!function) {
      reason = "entry point '" + entryName + "' not found in MSL";
      return false;
    }
    MTLComputePipelineReflection* reflection = nil;
    id<MTLComputePipelineState> pso =
        [device newComputePipelineStateWithFunction:function
                                            options:(MTLPipelineOptionBindingInfo |
                                                     MTLPipelineOptionBufferTypeInfo)
                                         reflection:&reflection
                                              error:&nsError];
    if (!pso) {
      reason = std::string("pipeline state: ") + ErrorText(nsError);
      return false;
    }
    // The native .metal parser cannot know the cbuffer pointee struct size; Metal's binding
    // reflection supplies it (MTLPointerType.dataSize) so Constants32 validation works the same
    // on both paths. Translator args already carry uniformSize and keep it.
    if (reflection) {
      for (id<MTLBinding> binding in reflection.bindings) {
        if (binding.type != MTLBindingTypeBuffer) continue;
        id<MTLBufferBinding> bufferBinding = (id<MTLBufferBinding>)binding;
        MTLStructType* structType = bufferBinding.bufferStructType;
        if (!structType) continue;
        for (MTLStructMember* member in structType.members) {
          MTLPointerType* pointerType = member.pointerType;
          if (!pointerType || !member.name) continue;
          const std::string memberName = member.name.UTF8String;
          const uint32_t dataSize = static_cast<uint32_t>(pointerType.dataSize);
          for (auto& arg : stage.args)
            if (arg.kind == metal::ArgKind::UniformBuffer && arg.name == memberName &&
                arg.uniformSize == 0)
              arg.uniformSize = dataSize;
        }
      }
    }

    std::vector<ComputeBindingLayoutDesc> reflected;
    reflected.reserve(stage.args.size());
    std::vector<ComputeTextureDimension> argDimensions(stage.args.size(),
                                                       ComputeTextureDimension::Tex2D);
    for (size_t index = 0; index < stage.args.size(); ++index) {
      const metal::ArgMember& arg = stage.args[index];
      ComputeBindingLayoutDesc r;
      r.bindingIndex = arg.binding;
      r.shaderRegister = arg.binding;
      switch (arg.kind) {
        case metal::ArgKind::UniformBuffer: {
          r.type = ComputeBindingType::Constants32;
          uint32_t declaredCount = 0;
          bool hasDeclared = false;
          for (const auto& declared : desc.bindings)
            if (declared.type == ComputeBindingType::Constants32 &&
                declared.bindingIndex == arg.binding) {
              declaredCount = declared.constantCount;
              hasDeclared = true;
              break;
            }
          const uint32_t reflectedCount =
              (arg.uniformSize > 0 && (arg.uniformSize % 4u) == 0) ? arg.uniformSize / 4u : 0u;
          // Prefer the declared count when it covers the reflected block (tolerates a padded
          // declared struct whose packed source size is smaller). A declared count that is
          // strictly smaller than the reflected block stays a validation error.
          if (hasDeclared && (reflectedCount == 0 || reflectedCount <= declaredCount)) {
            r.constantCount = declaredCount;
          } else if (reflectedCount > 0) {
            r.constantCount = reflectedCount;
          } else {
            r.constantCount = declaredCount;
          }
          break;
        }
        case metal::ArgKind::ReadOnlyBuffer: r.type = ComputeBindingType::ReadOnlyBuffer; break;
        case metal::ArgKind::ReadWriteBuffer: r.type = ComputeBindingType::ReadWriteBuffer; break;
        case metal::ArgKind::Texture: {
          r.type = arg.writeAccess ? ComputeBindingType::ReadWriteTexture
                                   : ComputeBindingType::ReadOnlyTexture;
          ComputeTextureDimension dimension = ComputeTextureDimension::Tex2D;
          if (arg.textureDimension == 1) dimension = ComputeTextureDimension::Cube;
          else if (arg.textureDimension == 2) dimension = ComputeTextureDimension::Tex3D;
          argDimensions[index] = dimension;
          r.dimension = dimension;
          break;
        }
        case metal::ArgKind::Sampler: r.type = ComputeBindingType::Sampler; break;
        default:
          reason = "unrecognized argument buffer member '" + arg.name + "'";
          return false;
      }
      reflected.push_back(r);
    }

    if (!SetValidatedLayout(desc, reflected, true)) {
      reason = "declared bindings do not match reflection (declared " +
               std::to_string(desc.bindings.size()) + ", reflected " +
               std::to_string(reflected.size()) + ")";
      return false;
    }
    threadGroupSize = stage.localSize;

    // Map every validated layout entry to its MSL argument-buffer member.
    m_argBindings.assign(bindingLayout.size(), MetalArgBinding{});
    std::vector<bool> argUsed(stage.args.size(), false);
    for (size_t i = 0; i < bindingLayout.size(); ++i) {
      const ComputeBindingLayoutDesc& layout = bindingLayout[i];
      int found = -1;
      for (size_t j = 0; j < stage.args.size(); ++j) {
        if (!ArgMatchesLayout(stage.args[j], layout)) continue;
        if (found >= 0) {
          reason = "multiple argument-buffer members match binding " +
                   std::to_string(layout.bindingIndex);
          return false;
        }
        found = static_cast<int>(j);
      }
      if (found < 0) {
        reason = "no argument-buffer member for binding " +
                 std::to_string(layout.bindingIndex);
        return false;
      }
      argUsed[static_cast<size_t>(found)] = true;
      MetalArgBinding& entry = m_argBindings[i];
      entry.argId = stage.args[static_cast<size_t>(found)].id;
      entry.isTexture = (layout.type == ComputeBindingType::ReadOnlyTexture ||
                         layout.type == ComputeBindingType::ReadWriteTexture) ? 1 : 0;
      entry.isVolume = layout.dimension == ComputeTextureDimension::Tex3D ? 1 : 0;
      entry.textureType = static_cast<uint32_t>(TextureDimensionToMetal(layout.dimension));
      entry.access = static_cast<uint8_t>(
          (layout.type == ComputeBindingType::ReadWriteBuffer ||
           layout.type == ComputeBindingType::ReadWriteTexture) ? MTLBindingAccessReadWrite
                                                                : MTLBindingAccessReadOnly);
    }
    for (size_t j = 0; j < stage.args.size(); ++j) {
      if (!argUsed[j]) {
        reason = "argument-buffer member '" + stage.args[j].name + "' (binding " +
                 std::to_string(stage.args[j].binding) + ") has no declared binding";
        return false;
      }
    }

    NSMutableArray<MTLArgumentDescriptor*>* descriptors =
        [NSMutableArray arrayWithCapacity:stage.args.size()];
    for (size_t index = 0; index < stage.args.size(); ++index) {
      const metal::ArgMember& arg = stage.args[index];
      MTLArgumentDescriptor* descriptor = [MTLArgumentDescriptor argumentDescriptor];
      descriptor.index = arg.id;
      switch (arg.kind) {
        case metal::ArgKind::UniformBuffer:
          descriptor.dataType = MTLDataTypePointer;
          descriptor.access = MTLBindingAccessReadOnly;
          break;
        case metal::ArgKind::ReadOnlyBuffer:
          descriptor.dataType = MTLDataTypePointer;
          descriptor.access = MTLBindingAccessReadOnly;
          break;
        case metal::ArgKind::ReadWriteBuffer:
          descriptor.dataType = MTLDataTypePointer;
          descriptor.access = MTLBindingAccessReadWrite;
          break;
        case metal::ArgKind::Texture:
          descriptor.dataType = MTLDataTypeTexture;
          descriptor.access = arg.writeAccess ? MTLBindingAccessReadWrite : MTLBindingAccessReadOnly;
          descriptor.textureType = TextureDimensionToMetal(argDimensions[index]);
          break;
        case metal::ArgKind::Sampler:
          descriptor.dataType = MTLDataTypeSampler;
          descriptor.access = MTLBindingAccessReadOnly;
          break;
        default:
          reason = "unrecognized argument buffer member '" + arg.name + "'";
          return false;
      }
      [descriptors addObject:descriptor];
    }

    const NSUInteger totalThreads = static_cast<NSUInteger>(stage.localSize[0]) *
                                    static_cast<NSUInteger>(stage.localSize[1]) *
                                    static_cast<NSUInteger>(stage.localSize[2]);
    if (totalThreads > pso.maxTotalThreadsPerThreadgroup ||
        stage.localSize[0] > device.maxThreadsPerThreadgroup.width ||
        stage.localSize[1] > device.maxThreadsPerThreadgroup.height ||
        stage.localSize[2] > device.maxThreadsPerThreadgroup.depth) {
      reason = "thread-group size " + std::to_string(stage.localSize[0]) + "x" +
               std::to_string(stage.localSize[1]) + "x" + std::to_string(stage.localSize[2]) +
               " exceeds the pipeline limit";
      return false;
    }
    id<MTLArgumentEncoder> encoder = [device newArgumentEncoderWithArguments:descriptors];
    if (!encoder) {
      reason = "argument encoder creation failed";
      return false;
    }
    if (encoder.encodedLength == 0) {
      reason = "argument encoder has zero encoded length";
      return false;
    }
    m_pso = (__bridge_retained void*)pso;
    m_argEncoder = (__bridge_retained void*)encoder;
    m_encodedLength = static_cast<uint32_t>(encoder.encodedLength);
    m_setBufferIndex = stage.setBufferIndex;
    return true;
  };

  const std::string flow =
      g_config.metalShaderFlow.empty() ? std::string("auto") : g_config.metalShaderFlow;

  // Stem = basename of desc.debugName without its extension (also drops a "#permutation"
  // suffix, e.g. "CS_FluidSeed3D.hlsl#divergent" -> "CS_FluidSeed3D").
  std::string nativeStem;
  {
    std::string base = desc.debugName;
    const size_t slash = base.find_last_of("/\\");
    if (slash != std::string::npos) base = base.substr(slash + 1);
    const size_t hash = base.find('#');
    if (hash != std::string::npos) base.resize(hash);
    const size_t dot = base.find_last_of('.');
    if (dot != std::string::npos && dot > 0) base = base.substr(0, dot);
    nativeStem = base;
  }
  const std::string nativePath =
      nativeStem.empty() ? std::string() : ("Shaders/" + nativeStem + ".metal");
  std::string definesText;
  for (const std::string& define : desc.defines)
    if (!define.empty()) definesText += "#define " + define + "\n";

  metal::StageResult stage;
  std::string error;
  bool useNative = false;

  std::string nativeReason;
  if (flow != "spirv" && !nativePath.empty()) {
    bool loaded = false;
    {
      T8_TELEMETRY_SCOPE("shader.compile");
      T8_TELEMETRY_ADD("shader.cache.uncached", 1);
      std::string raw;
      if (!ResourceLocator::Instance().ReadText(nativePath, raw)) {
        nativeReason = "missing";
      } else {
        std::string preprocessed;
        std::string diagnostic;
        if (!metal::PreprocessNativeMetal(raw, nativePath, definesText, preprocessed,
                                          diagnostic)) {
          nativeReason =
              "preprocess: " + (diagnostic.empty() ? std::string("failed") : diagnostic);
        } else {
          std::array<uint32_t, 3> localSize{};
          std::string parseError;
          if (!metal::ParseNativeThreadgroup(raw, localSize, &parseError)) {
            nativeReason =
                "threadgroup: " +
                (parseError.empty() ? std::string("missing T850-THREADGROUP") : parseError);
          } else if (!metal::ParseNativeComputeStage(preprocessed, nativePath, localSize, stage,
                                                     &parseError)) {
            nativeReason = "parse: " + (parseError.empty() ? std::string("failed") : parseError);
          } else if (!stage.valid) {
            nativeReason = "parse: invalid stage";
          } else {
            loaded = true;
          }
        }
      }
    }
    if (loaded) {
      std::string buildReason;
      if (buildFromStage(stage, buildReason)) {
        useNative = true;
      } else {
        nativeReason = buildReason;
      }
    }
    if (!useNative) {
      if (flow == "metal") {
        T8_LOG_ERROR("[Metal][Compute] Native shader '%s' failed (%s)", nativePath.c_str(),
                     nativeReason.empty() ? "unknown error" : nativeReason.c_str());
        return false;
      }
      T8_LOG_INFO(
          "[Metal][Compute] Native shader '%s' failed (%s); falling back to SPIR-V translation",
          nativePath.c_str(), nativeReason.empty() ? "unknown error" : nativeReason.c_str());
    }
  }

  if (!useNative) {
#if defined(T850_METAL_NATIVE_ONLY)
    // Native-only build: the HLSL -> SPIR-V -> MSL translator is not compiled in.
    if (flow == "spirv") {
      T8_LOG_ERROR("[Metal][Compute] --shaderFlow spirv requested but this build has no translator (T850_METAL_NATIVE_ONLY) for '%s'", desc.debugName.c_str());
    } else {
      T8_LOG_ERROR("[Metal][Compute] Native shader '%s' failed (%s)", nativePath.empty() ? desc.debugName.c_str() : nativePath.c_str(), nativeReason.empty() ? "missing" : nativeReason.c_str());
    }
    return false;
#else
    stage = metal::StageResult{};
    error.clear();
    bool translated = false;
    {
      T8_TELEMETRY_SCOPE("shader.compile");
      T8_TELEMETRY_ADD("shader.cache.uncached", 1);
      translated = metal::TranslateComputeShader(desc.source, desc.entryPoint, desc.defines,
                                                 desc.debugName, stage, &error);
    }
    if (!translated || !stage.valid) {
      T8_LOG_ERROR("[Metal][Compute] Shader translation failed '%s': %s",
                   desc.debugName.c_str(), error.empty() ? "unknown error" : error.c_str());
      return false;
    }
    std::string buildReason;
    if (!buildFromStage(stage, buildReason)) {
      T8_LOG_ERROR("[Metal][Compute] Pipeline build failed for '%s' (%s)", desc.debugName.c_str(),
                   buildReason.c_str());
      return false;
    }
#endif
  }

  ShaderPermutationDump::RecordCompute(desc.debugName, desc.entryPoint, desc.permutationName,
                                       desc.defines);
  T8_LOG_INFO(
      "[Metal][Compute] Pipeline '%s' created (bindings=%zu, threadgroup=%ux%ux%u, source=%s)",
      desc.debugName.c_str(), bindingLayout.size(), stage.localSize[0], stage.localSize[1],
      stage.localSize[2], useNative ? "native" : "translated");
  return true;
}

// ══════════════════════════════════════════════════════════════════════
//  MetalComputeBuffer
// ══════════════════════════════════════════════════════════════════════

MetalComputeBuffer::~MetalComputeBuffer() {
  ReleaseObj(m_buffer);
}

bool MetalComputeBuffer::Create(MetalDriver* driver, const ComputeBufferDesc& desc,
                                const void* initialData) {
  if (!driver || !driver->GetMTLDevice() || !desc.byteWidth || !desc.structureStride ||
      (desc.byteWidth % desc.structureStride) != 0) {
    T8_LOG_ERROR("[Metal][Compute] Invalid compute buffer descriptor '%s' (width=%u stride=%u)",
                 desc.debugName.c_str(), desc.byteWidth, desc.structureStride);
    return false;
  }
  owner = driver;
  descriptor = desc;
  id<MTLDevice> device = (__bridge id<MTLDevice>)driver->GetMTLDevice();
  const NSUInteger length =
      (static_cast<NSUInteger>(desc.byteWidth) + 255u) & ~static_cast<NSUInteger>(255u);
  id<MTLBuffer> buffer = [device newBufferWithLength:length
                                             options:MTLResourceStorageModeShared];
  if (!buffer) {
    T8_LOG_ERROR("[Metal][Compute] Buffer creation failed for '%s' (%u bytes)",
                 desc.debugName.c_str(), desc.byteWidth);
    return false;
  }
  if (!desc.debugName.empty()) buffer.label = ToNSString(desc.debugName);
  if (initialData) std::memcpy(buffer.contents, initialData, desc.byteWidth);
  m_buffer = (__bridge_retained void*)buffer;
  return true;
}

// ══════════════════════════════════════════════════════════════════════
//  MetalComputeTexture3D
// ══════════════════════════════════════════════════════════════════════

MetalComputeTexture3D::~MetalComputeTexture3D() {
  if (owner && owner == g_pBaseDriver) owner->InvalidateCachedBindings();
  ReleaseObj(m_texture);
}

bool MetalComputeTexture3D::Create(MetalDriver* driver, const ComputeTexture3DDesc& desc,
                                   const void* initialData) {
  if (!driver || !driver->GetMTLDevice() || !desc.width || !desc.height || !desc.depth ||
      desc.format == ComputeStorageFormat::Unspecified) {
    return false;
  }
  owner = driver;
  descriptor = desc;
  const MTLPixelFormat pixelFormat = ToMetalStorageFormat(desc.format);
  if (pixelFormat == MTLPixelFormatInvalid) {
    T8_LOG_ERROR("[Metal][Compute] Volume '%s' has an unsupported storage format",
                 desc.debugName.c_str());
    return false;
  }
  id<MTLDevice> device = (__bridge id<MTLDevice>)driver->GetMTLDevice();
  MTLTextureDescriptor* td = [[MTLTextureDescriptor alloc] init];
  td.textureType = MTLTextureType3D;
  td.pixelFormat = pixelFormat;
  td.width = desc.width;
  td.height = desc.height;
  td.depth = desc.depth;
  td.mipmapLevelCount = 1;
  td.sampleCount = 1;
  td.arrayLength = 1;
  td.usage = MTLTextureUsageShaderRead |
             (desc.access == ComputeBufferAccess::ReadWrite ? MTLTextureUsageShaderWrite
                                                            : MTLTextureUsageUnknown);
  td.storageMode = MTLStorageModeShared;
  id<MTLTexture> texture = [device newTextureWithDescriptor:td];
  if (!texture) {
    // Shared textures are supported on Apple silicon; keep a private fallback.
    td.storageMode = MTLStorageModePrivate;
    texture = [device newTextureWithDescriptor:td];
  }
  if (!texture) {
    T8_LOG_ERROR("[Metal][Compute] Volume creation failed for '%s' (%ux%ux%u)",
                 desc.debugName.c_str(), desc.width, desc.height, desc.depth);
    return false;
  }
  if (!desc.debugName.empty()) texture.label = ToNSString(desc.debugName);

  if (initialData) {
    const uint32_t bytesPerPixel = StorageFormatBytesPerPixel(desc.format);
    const NSUInteger bytesPerRow = static_cast<NSUInteger>(desc.width) * bytesPerPixel;
    const NSUInteger bytesPerImage = bytesPerRow * desc.height;
    const MTLRegion region = MTLRegionMake3D(0, 0, 0, desc.width, desc.height, desc.depth);
    if (texture.storageMode == MTLStorageModeShared) {
      [texture replaceRegion:region
                 mipmapLevel:0
                       slice:0
                   withBytes:initialData
                 bytesPerRow:bytesPerRow
               bytesPerImage:bytesPerImage];
    } else {
      id<MTLBuffer> staging = [device newBufferWithBytes:initialData
                                                 length:bytesPerImage * desc.depth
                                                options:MTLResourceStorageModeShared];
      id<MTLCommandQueue> queue = (__bridge id<MTLCommandQueue>)driver->GetMTLQueue();
      id<MTLCommandBuffer> cb = (staging && queue) ? [queue commandBuffer] : nil;
      id<MTLBlitCommandEncoder> blit = cb ? [cb blitCommandEncoder] : nil;
      if (!blit) {
        T8_LOG_ERROR("[Metal][Compute] Volume upload setup failed for '%s'",
                     desc.debugName.c_str());
        return false;
      }
      [blit copyFromBuffer:staging
               sourceOffset:0
          sourceBytesPerRow:bytesPerRow
        sourceBytesPerImage:bytesPerImage
                 sourceSize:MTLSizeMake(desc.width, desc.height, desc.depth)
                  toTexture:texture
           destinationSlice:0
           destinationLevel:0
          destinationOrigin:MTLOriginMake(0, 0, 0)];
      [blit endEncoding];
      [cb commit];
      [cb waitUntilCompleted];
      if (cb.status != MTLCommandBufferStatusCompleted) {
        driver->RecordDeviceFailure(
            std::string("Compute volume upload '") + desc.debugName + "': " +
            (cb.error ? ErrorText(cb.error) : "unknown error"));
        return false;
      }
    }
  }

  m_texture = (__bridge_retained void*)texture;
  T8_LOG_INFO("[Metal][Compute] Volume created (%ux%ux%u, %s)", desc.width, desc.height,
              desc.depth, desc.access == ComputeBufferAccess::ReadWrite ? "read-write" : "read-only");
  return true;
}

// ══════════════════════════════════════════════════════════════════════
//  MetalDriver compute virtuals
// ══════════════════════════════════════════════════════════════════════

std::unique_ptr<ComputePipeline> MetalDriver::CreateComputePipeline(const ComputePipelineDesc& desc) {
  auto pipeline = std::make_unique<MetalComputePipeline>();
  return pipeline->Create(this, desc) ? std::move(pipeline) : nullptr;
}

std::unique_ptr<ComputeBuffer> MetalDriver::CreateComputeBuffer(const ComputeBufferDesc& desc,
                                                                 const void* initialData) {
  auto buffer = std::make_unique<MetalComputeBuffer>();
  return buffer->Create(this, desc, initialData) ? std::move(buffer) : nullptr;
}

std::unique_ptr<ComputeTexture3D> MetalDriver::CreateComputeTexture3D(
    const ComputeTexture3DDesc& desc, const void* initialData) {
  auto volume = std::make_unique<MetalComputeTexture3D>();
  return volume->Create(this, desc, initialData) ? std::move(volume) : nullptr;
}

bool MetalDriver::DispatchCompute(ComputePipeline& pipelineBase,
                                  const std::vector<ComputeBindingDesc>& bindings,
                                  uint32_t groupCountX, uint32_t groupCountY, uint32_t groupCountZ) {
  auto* pipeline = dynamic_cast<MetalComputePipeline*>(&pipelineBase);
  if (!pipeline || pipeline->owner != this || !pipeline->m_pso || !pipeline->m_argEncoder)
    return false;
  if (!groupCountX || !groupCountY || !groupCountZ || groupCountX > 65535 ||
      groupCountY > 65535 || groupCountZ > 65535)
    return false;
  if (!pipeline->ValidateBindings(bindings)) return false;

  // Resource validation mirrors VulkanCompute.cpp.
  for (const auto& binding : bindings) {
    if (binding.buffer) {
      const auto* buffer = dynamic_cast<MetalComputeBuffer*>(binding.buffer);
      if (!buffer || buffer->owner != this || !buffer->m_buffer) return false;
      if (binding.type == ComputeBindingType::ReadWriteBuffer &&
          buffer->descriptor.access != ComputeBufferAccess::ReadWrite)
        return false;
    }
    if (binding.texture) {
      auto* texture = dynamic_cast<MetalTexture*>(binding.texture);
      if (!texture || !texture->m_texture) return false;
      id<MTLTexture> metalTexture = (__bridge id<MTLTexture>)texture->m_texture;
      const ComputeBindingLayoutDesc* layout = pipeline->Find(binding.type, binding.shaderRegister);
      const bool isCube = metalTexture.textureType == MTLTextureTypeCube ||
                          metalTexture.textureType == MTLTextureTypeCubeArray;
      bool cubeAllowed = false;
      if (layout) {
        if (binding.type == ComputeBindingType::ReadOnlyTexture &&
            layout->dimension == ComputeTextureDimension::Cube)
          cubeAllowed = true;
        if (binding.type == ComputeBindingType::Sampler) {
          // A compute sampler pairs with a sampled texture of the same shader register;
          // allow a cube environment map (CS_ParticleShade) through the sampler binding.
          for (const auto& other : pipeline->bindingLayout)
            if (other.type == ComputeBindingType::ReadOnlyTexture &&
                other.dimension == ComputeTextureDimension::Cube) {
              cubeAllowed = true;
              break;
            }
        }
      }
      if (isCube && !cubeAllowed) return false;
      if (binding.type == ComputeBindingType::ReadOnlyTexture && layout &&
          layout->dimension == ComputeTextureDimension::Cube && !isCube)
        return false;
      if (binding.type == ComputeBindingType::Sampler &&
          !SamplerForTexture(this, texture))
        return false;
      if (binding.type == ComputeBindingType::ReadWriteTexture) {
        if (!texture->m_storageUsage) return false;
        if (!(metalTexture.usage & MTLTextureUsageShaderWrite)) {
          T8_LOG_ERROR("[Metal][Compute] Texture u%u has no shader-write usage",
                       binding.shaderRegister);
          return false;
        }
        if (!layout ||
            !EngineTextureFormatMatches(metalTexture.pixelFormat, layout->storageFormat)) {
          T8_LOG_ERROR("[Metal][Compute] Texture u%u format does not match the shader's "
                       "storage format", binding.shaderRegister);
          return false;
        }
      }
    }
    if (binding.texture3D) {
      const auto* volume = dynamic_cast<MetalComputeTexture3D*>(binding.texture3D);
      if (!volume || volume->owner != this || !volume->m_texture) {
        T8_LOG_ERROR("[Metal][Compute] Invalid volume binding u%u", binding.shaderRegister);
        return false;
      }
      if (binding.type == ComputeBindingType::ReadWriteTexture &&
          volume->descriptor.access != ComputeBufferAccess::ReadWrite) {
        T8_LOG_ERROR("[Metal][Compute] Volume u%u is not writable", binding.shaderRegister);
        return false;
      }
      const ComputeBindingLayoutDesc* layout = pipeline->Find(binding.type, binding.shaderRegister);
      if (layout && layout->storageFormat != ComputeStorageFormat::Unspecified &&
          ToMetalStorageFormat(volume->descriptor.format) !=
              ToMetalStorageFormat(layout->storageFormat)) {
        T8_LOG_ERROR("[Metal][Compute] Volume u%u format does not match the shader's storage format",
                     binding.shaderRegister);
        return false;
      }
      id<MTLTexture> metalTexture = (__bridge id<MTLTexture>)volume->m_texture;
      if (metalTexture.pixelFormat != ToMetalStorageFormat(volume->descriptor.format)) {
        T8_LOG_ERROR("[Metal][Compute] Volume u%u texture format mismatch", binding.shaderRegister);
        return false;
      }
      if (binding.type == ComputeBindingType::ReadWriteTexture &&
          !(metalTexture.usage & MTLTextureUsageShaderWrite)) {
        T8_LOG_ERROR("[Metal][Compute] Volume u%u has no shader-write usage",
                     binding.shaderRegister);
        return false;
      }
    }
  }

  // Frame handling: recycle a headless compute-opened frame at a dispatch/ring budget,
  // then open an Offscreen frame when none is active (mirrors VulkanCompute.cpp).
  ComputeDriverState& state = StateFor(this);
  bool openedHere = false;
  if (IsFrameStarted()) {
    id<MTLCommandBuffer> current = (__bridge id<MTLCommandBuffer>)CurrentCommandBuffer();
    if (!current) {
      T8_LOG_ERROR("[Metal][Compute] Frame is started but has no command buffer");
      return false;
    }
    SyncFrameState(this, state);
    if (state.frame.openedByCompute && CurrentRT < 0 && !HasActiveEncoder() &&
        (state.frame.dispatches >= kComputeDispatchBudget || RingNearlyFull(this))) {
      T8_LOG_DEBUG("[Metal][Compute] Recycling compute-opened frame at %u dispatches",
                   state.frame.dispatches);
      CompleteFrame(FrameCompletionMode::SubmitNoPresent);
      WaitForGPU();
      state.frame.valid = false;
    }
  }
  if (!IsFrameStarted()) {
    BeginFrame(FrameTargetMode::Offscreen);
    if (!IsFrameStarted()) {
      T8_LOG_ERROR("[Metal][Compute] Could not open an offscreen compute frame");
      return false;
    }
    openedHere = true;
  }
  id<MTLCommandBuffer> cb = (__bridge id<MTLCommandBuffer>)CurrentCommandBuffer();
  if (!cb) {
    T8_LOG_ERROR("[Metal][Compute] No command buffer for dispatch");
    return false;
  }
  SyncFrameState(this, state);
  if (openedHere) state.frame.openedByCompute = true;

  // Allocate the argument buffer in the driver's per-frame argument ring.
  void* argCpu = nullptr;
  const uint32_t argLength = pipeline->m_encodedLength;
  MetalRingAlloc argSlot = AllocateArgRing(argLength, &argCpu);
  if (!argSlot.valid || argLength == 0) {
    T8_LOG_ERROR("[Metal][Compute] Argument ring allocation failed (%u bytes) for '%s'",
                 argLength, pipeline->m_debugName.c_str());
    return false;
  }
  void* argRingHandle = GetArgRingBuffer();
  if (!argRingHandle) {
    T8_LOG_ERROR("[Metal][Compute] Argument ring buffer is missing");
    return false;
  }
  id<MTLBuffer> argRing = (__bridge id<MTLBuffer>)argRingHandle;
  id<MTLArgumentEncoder> argEncoder = (__bridge id<MTLArgumentEncoder>)pipeline->m_argEncoder;
  [argEncoder setArgumentBuffer:argRing offset:argSlot.offset];

  std::vector<void*> usedResources;
  std::vector<MTLResourceUsage> usedUsages;
  usedResources.reserve(bindings.size() + 1);
  usedUsages.reserve(bindings.size() + 1);

  auto recordResource = [&usedResources, &usedUsages](void* handle, MTLResourceUsage usage) {
    if (!handle) return;
    usedResources.push_back(handle);
    usedUsages.push_back(usage);
  };

  for (const auto& binding : bindings) {
    const ComputeBindingLayoutDesc* layout = pipeline->Find(binding.type, binding.shaderRegister);
    if (!layout) return false;
    const size_t layoutIndex = static_cast<size_t>(layout - pipeline->bindingLayout.data());
    if (layoutIndex >= pipeline->m_argBindings.size()) return false;
    const MetalArgBinding& argBinding = pipeline->m_argBindings[layoutIndex];

    switch (binding.type) {
      case ComputeBindingType::Constants32: {
        if (!binding.constants || !binding.constantCount) return false;
        MetalRingAlloc slot =
            AllocateConstantRing(binding.constants, binding.constantCount * sizeof(uint32_t));
        if (!slot.valid) {
          T8_LOG_ERROR("[Metal][Compute] Constant ring allocation failed (%u bytes) for '%s'",
                       binding.constantCount * 4u, pipeline->m_debugName.c_str());
          return false;
        }
        void* ringHandle = GetConstantRingBuffer();
        if (!ringHandle) return false;
        [argEncoder setBuffer:(__bridge id<MTLBuffer>)ringHandle
                       offset:slot.offset
                      atIndex:argBinding.argId];
        recordResource(ringHandle, MTLResourceUsageRead);
        break;
      }
      case ComputeBindingType::ReadOnlyBuffer:
      case ComputeBindingType::ReadWriteBuffer: {
        if (binding.type == ComputeBindingType::ReadOnlyBuffer && !binding.buffer) {
          if (!binding.inlineData || !binding.inlineBytes) return false;
          void* transient = CreateTransientBuffer(binding.inlineData, binding.inlineBytes);
          if (!transient) {
            T8_LOG_ERROR("[Metal][Compute] Inline buffer allocation failed (%u bytes) for '%s'",
                         binding.inlineBytes, pipeline->m_debugName.c_str());
            return false;
          }
          [argEncoder setBuffer:(__bridge id<MTLBuffer>)transient offset:0 atIndex:argBinding.argId];
          recordResource(transient, MTLResourceUsageRead);
        } else {
          auto* buffer = dynamic_cast<MetalComputeBuffer*>(binding.buffer);
          if (!buffer || !buffer->m_buffer) return false;
          [argEncoder setBuffer:(__bridge id<MTLBuffer>)buffer->m_buffer
                         offset:0
                        atIndex:argBinding.argId];
          recordResource(buffer->m_buffer,
                         binding.type == ComputeBindingType::ReadWriteBuffer
                             ? static_cast<MTLResourceUsage>(MTLResourceUsageRead | MTLResourceUsageWrite)
                             : MTLResourceUsageRead);
        }
        break;
      }
      default: {
        if (argBinding.isVolume) {
          auto* volume = dynamic_cast<MetalComputeTexture3D*>(binding.texture3D);
          if (!volume || !volume->m_texture) return false;
          if (binding.type != ComputeBindingType::ReadOnlyTexture &&
              binding.type != ComputeBindingType::ReadWriteTexture)
            return false;
          [argEncoder setTexture:(__bridge id<MTLTexture>)volume->m_texture
                         atIndex:argBinding.argId];
          recordResource(volume->m_texture,
                         binding.type == ComputeBindingType::ReadWriteTexture
                             ? static_cast<MTLResourceUsage>(MTLResourceUsageRead | MTLResourceUsageWrite)
                             : MTLResourceUsageRead);
        } else if (binding.type == ComputeBindingType::ReadOnlyTexture ||
                   binding.type == ComputeBindingType::ReadWriteTexture) {
          auto* texture = dynamic_cast<MetalTexture*>(binding.texture);
          if (!texture || !texture->m_texture) return false;
          [argEncoder setTexture:(__bridge id<MTLTexture>)texture->m_texture
                         atIndex:argBinding.argId];
          recordResource(texture->m_texture,
                         binding.type == ComputeBindingType::ReadWriteTexture
                             ? static_cast<MTLResourceUsage>(MTLResourceUsageRead | MTLResourceUsageWrite)
                             : MTLResourceUsageRead);
        } else if (binding.type == ComputeBindingType::Sampler) {
          auto* texture = dynamic_cast<MetalTexture*>(binding.texture);
          id<MTLSamplerState> sampler = SamplerForTexture(this, texture);
          if (!sampler) return false;
          [argEncoder setSamplerState:sampler atIndex:argBinding.argId];
        } else {
          return false;
        }
        break;
      }
    }
  }

  EndCurrentEncoder();
#if T850_ENABLE_GPU_PROFILING
  const bool profileKernel = g_gpuTimestampProfiler &&
      g_gpuTimestampProfiler->BeginKernelRegion(pipeline->m_profileName);
#endif
  id<MTLComputeCommandEncoder> encoder = nil;
#if T850_ENABLE_GPU_PROFILING
  if (g_gpuTimestampProfiler) {
    MTLComputePassDescriptor* computePass = [MTLComputePassDescriptor computePassDescriptor];
    ConfigureMetalComputePassForTimestamps((__bridge void*)computePass);
    encoder = [cb computeCommandEncoderWithDescriptor:computePass];
  } else
#endif
  {
    encoder = [cb computeCommandEncoder];
  }
  if (!encoder) {
#if T850_ENABLE_GPU_PROFILING
    if (profileKernel) g_gpuTimestampProfiler->EndRegion();
#endif
    T8_LOG_ERROR("[Metal][Compute] Could not create compute encoder for '%s'",
                 pipeline->m_debugName.c_str());
    return false;
  }
  [encoder setComputePipelineState:(__bridge id<MTLComputePipelineState>)pipeline->m_pso];
  [encoder setBuffer:argRing offset:argSlot.offset atIndex:pipeline->m_setBufferIndex];
  [encoder useResource:argRing usage:MTLResourceUsageRead];
  for (size_t i = 0; i < usedResources.size(); ++i)
    [encoder useResource:(__bridge id<MTLResource>)usedResources[i] usage:usedUsages[i]];
  const auto& threads = pipeline->threadGroupSize;
  [encoder dispatchThreadgroups:MTLSizeMake(groupCountX, groupCountY, groupCountZ)
          threadsPerThreadgroup:MTLSizeMake(threads[0], threads[1], threads[2])];
  [encoder endEncoding];
#if T850_ENABLE_GPU_PROFILING
  if (profileKernel) g_gpuTimestampProfiler->EndRegion();
#endif

  state.frame.dispatches++;

  if (T8DeviceContext) {
    T8DeviceContext->actualShaderSet = nullptr;
    T8DeviceContext->actualConstantBuffer = nullptr;
    T8DeviceContext->actualIndexBuffer = nullptr;
    T8DeviceContext->actualVertexBuffer = nullptr;
  }
  return true;
}

bool MetalDriver::ReadComputeBuffer(ComputeBuffer& bufferBase, void* destination, size_t byteCount) {
  auto* source = dynamic_cast<MetalComputeBuffer*>(&bufferBase);
  if (!source || source->owner != this || !source->m_buffer || !destination || !byteCount ||
      (byteCount % 4) != 0 || byteCount > source->descriptor.byteWidth)
    return false;
  id<MTLDevice> device = (__bridge id<MTLDevice>)GetMTLDevice();
  if (!device) return false;
  const NSUInteger stagingLength =
      (static_cast<NSUInteger>(byteCount) + 255u) & ~static_cast<NSUInteger>(255u);
  id<MTLBuffer> staging = [device newBufferWithLength:stagingLength
                                              options:MTLResourceStorageModeShared];
  if (!staging) {
    T8_LOG_ERROR("[Metal][Compute] Readback staging buffer creation failed (%zu bytes)", byteCount);
    return false;
  }
  id<MTLBuffer> sourceBuffer = (__bridge id<MTLBuffer>)source->m_buffer;

  if (IsFrameStarted()) {
    id<MTLCommandBuffer> cb = (__bridge id<MTLCommandBuffer>)CurrentCommandBuffer();
    if (!cb) return false;
    // Record the copy on the current frame command buffer, then submit and wait for it
    // (reopening the active pass with Load so render state survives, like Vulkan).
    const bool hadPass = CurrentRT >= 0 || HasActiveEncoder();
    EndCurrentEncoder();
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    if (!blit) return false;
    [blit copyFromBuffer:sourceBuffer
            sourceOffset:0
                toBuffer:staging
       destinationOffset:0
                  size:byteCount];
    [blit endEncoding];
    const uint64_t serialBeforeFlush = CommandBufferSerial();
    CommitCurrentCommandBufferAndWait(hadPass);
    // Our own mid-frame flush swaps the command buffer without starting a new frame:
    // carry the tracker over so a compute-opened frame keeps its recycle budget.
    if (ComputeDriverState* state = FindState(this)) {
      if (state->frame.valid && state->frame.commandBufferSerial == serialBeforeFlush)
        state->frame.commandBufferSerial = CommandBufferSerial();
    }
    if (cb.status != MTLCommandBufferStatusCompleted && cb.status != MTLCommandBufferStatusError)
      [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted) {
      RecordDeviceFailure(
          std::string("Compute readback: ") +
          (cb.error ? ErrorText(cb.error) : "unknown error"));
      return false;
    }
  } else {
    id<MTLCommandQueue> queue = (__bridge id<MTLCommandQueue>)GetMTLQueue();
    if (!queue) return false;
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = cb ? [cb blitCommandEncoder] : nil;
    if (!blit) return false;
    [blit copyFromBuffer:sourceBuffer
            sourceOffset:0
                toBuffer:staging
       destinationOffset:0
                  size:byteCount];
    [blit endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted) {
      RecordDeviceFailure(
          std::string("Compute standalone readback: ") +
          (cb.error ? ErrorText(cb.error) : "unknown error"));
      return false;
    }
  }
  std::memcpy(destination, staging.contents, byteCount);
  return true;
}

int MetalDriver::RequestComputeReadback(ComputeBuffer& bufferBase, size_t byteCount) {
  auto* source = dynamic_cast<MetalComputeBuffer*>(&bufferBase);
  if (!source || source->owner != this || !source->m_buffer || byteCount == 0 ||
      (byteCount % 4) != 0 || byteCount > source->descriptor.byteWidth)
    return -1;
  if (!IsFrameStarted()) return -1;
  id<MTLCommandBuffer> cb = (__bridge id<MTLCommandBuffer>)CurrentCommandBuffer();
  if (!cb) return -1;

  ComputeDriverState& state = StateFor(this);
  PendingReadbackSlot* slotPtr = nullptr;
  PendingReadbackSlot* freeSlot = nullptr;
  for (auto& candidate : state.readbacks) {
    if (candidate.pending) continue;
    if (!freeSlot) freeSlot = &candidate;
    if (candidate.commandBuffer == cb && candidate.byteCount == byteCount) {
      slotPtr = &candidate;
      break;
    }
  }
  if (!slotPtr) {
    for (auto& candidate : state.readbacks) {
      if (candidate.pending) continue;
      if (candidate.buffer && candidate.byteCount == byteCount) {
        slotPtr = &candidate;
        break;
      }
    }
  }
  if (!slotPtr) slotPtr = freeSlot;
  if (!slotPtr) {
    T8_LOG_DEBUG("[Metal][Compute] No free readback slot for %zu bytes", byteCount);
    return -1;
  }
  PendingReadbackSlot& slot = *slotPtr;
  if (!slot.buffer || slot.byteCount != byteCount) {
    id<MTLDevice> device = (__bridge id<MTLDevice>)GetMTLDevice();
    if (!device) return -1;
    const NSUInteger stagingLength =
        (static_cast<NSUInteger>(byteCount) + 255u) & ~static_cast<NSUInteger>(255u);
    slot.buffer = [device newBufferWithLength:stagingLength
                                      options:MTLResourceStorageModeShared];
    if (!slot.buffer) return -1;
    slot.byteCount = byteCount;
  }

  id<MTLBuffer> sourceBuffer = (__bridge id<MTLBuffer>)source->m_buffer;
  EndCurrentEncoder();
  id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
  if (!blit) return -1;
  [blit copyFromBuffer:sourceBuffer
          sourceOffset:0
              toBuffer:slot.buffer
     destinationOffset:0
                size:byteCount];
  [blit endEncoding];

  slot.commandBuffer = cb;
  slot.frameSlot = CurrentFrameSlotIndex();
  slot.slotWaitSerial = FrameSlotWaitSerial(slot.frameSlot);
  slot.pending = true;
  slot.ticket = ++state.ticketCounter;
  T8_LOG_DEBUG("[Metal][Compute] Readback ticket %d requested (%zu bytes)", slot.ticket, byteCount);
  return slot.ticket;
}

bool MetalDriver::ConsumeComputeReadback(int ticket, void* destination, size_t byteCount) {
  if (ticket <= 0 || !destination) return false;
  ComputeDriverState* state = FindState(this);
  if (!state) return false;
  for (auto& slot : state->readbacks) {
    if (!slot.pending || slot.ticket != ticket || slot.byteCount < byteCount ||
        !slot.buffer || !slot.commandBuffer)
      continue;
    const MTLCommandBufferStatus status = slot.commandBuffer.status;
    if (status == MTLCommandBufferStatusError) {
      RecordDeviceFailure(
          std::string("Compute async readback: ") +
          (slot.commandBuffer.error ? ErrorText(slot.commandBuffer.error) : "unknown error"));
      slot.pending = false;
      slot.commandBuffer = nil;
      return false;
    }
    // Strict delivery rule: an asynchronous compute readback is delivered when its frame slot is
    // reused (WaitSlotCompletion advances that slot's wait serial), never earlier and never by
    // waiting here. Mid-frame command-buffer waits and between-frame polls do not count, so the
    // result arrives the same number of frames later regardless of GPU speed. Never wait here:
    // that would make the CPU and the GPU take turns again.
    if (FrameSlotWaitSerial(slot.frameSlot) <= slot.slotWaitSerial) return false;
    std::memcpy(destination, slot.buffer.contents, byteCount);
    slot.pending = false;
    slot.commandBuffer = nil;
    T8_LOG_DEBUG("[Metal][Compute] Readback ticket %d delivered (%zu bytes)", ticket, byteCount);
    return true;
  }
  return false;
}

void ReleaseMetalComputeState(MetalDriver* driver) {
  // Called from DestroyDriver after the GPU is idle: erasing the state releases every pending
  // readback MTLBuffer (__strong) before the device and queue are torn down.
  auto& states = ComputeStates();
  auto it = states.find(driver);
  if (it != states.end()) states.erase(it);
}

} // namespace t850

#endif // OS_MAC
