#include <pch.h>
#include <core/Config.h>
#include <debug/RuntimeTelemetry.h>
#include <video/d3d12/D3D12Compute.h>
#include <video/d3d12/D3D12Device.h>
#include <video/d3d12/D3D12Driver.h>
#include <video/d3d12/D3D12Shader.h>
#include <video/d3d12/D3D12PipelineLibrary.h>
#include <video/d3d12/D3D12ShaderCacheSession.h>
#include <video/d3d12/D3D12Texture.h>

#ifdef OS_WINDOWS

#include <utils/Log.h>
#include <utils/ShaderDiskCache.h>
#include <utils/ShaderPermutationDump.h>

#include <algorithm>
#include <cstring>
#include <sstream>
#include <unordered_set>
#include <vector>

namespace t850 {

  extern Device* T8Device;
  extern DeviceContext* T8DeviceContext;

  namespace {
    bool BuildComputeSource(const ComputePipelineDesc& desc, std::string& source) {
      std::ostringstream prefix;
      for (const std::string& define : desc.defines) {
        if (define.empty())
          continue;
        if (define.find('\n') != std::string::npos || define.find('\r') != std::string::npos) {
          T8_LOG_ERROR("[D3D12][Compute] Invalid multiline define in permutation '%s'",
                       desc.permutationName.c_str());
          return false;
        }
        prefix << "#define " << define << '\n';
      }
      if (!desc.defines.empty())
        prefix << '\n';
      prefix << desc.source;
      source = prefix.str();
      return true;
    }

    int FindRootIndex(const std::unordered_map<uint32_t, int>& indices, uint32_t shaderRegister) {
      const auto found = indices.find(shaderRegister);
      return found == indices.end() ? -1 : found->second;
    }

    // One place maps a compute storage format to a DXGI format, so the resource, the UAV
    // and the binding check can never disagree (a mismatch here is silent garbage).
    DXGI_FORMAT ToDxgiStorageFormat(ComputeStorageFormat format) {
      switch (format) {
        case ComputeStorageFormat::Rgba8Unorm:  return DXGI_FORMAT_R8G8B8A8_UNORM;
        case ComputeStorageFormat::Rgba16Float: return DXGI_FORMAT_R16G16B16A16_FLOAT;
        case ComputeStorageFormat::R32Float:    return DXGI_FORMAT_R32_FLOAT;
        default:                                return DXGI_FORMAT_UNKNOWN;
      }
    }

    void TransitionBuffer(ID3D12GraphicsCommandList* commandList,
                          D3D12ComputeBuffer& buffer,
                          D3D12_RESOURCE_STATES nextState) {
      if (buffer.GetState() == nextState)
        return;

      D3D12_RESOURCE_BARRIER barrier = {};
      barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
      barrier.Transition.pResource = buffer.GetResource();
      barrier.Transition.StateBefore = buffer.GetState();
      barrier.Transition.StateAfter = nextState;
      barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
      commandList->ResourceBarrier(1, &barrier);
      buffer.SetState(nextState);
    }

    void TransitionTexture(ID3D12GraphicsCommandList* commandList,
                           D3D12Texture& texture,
                           D3D12_RESOURCE_STATES nextState) {
      if (!texture.pTexResource || texture.GetTrackedState() == nextState)
        return;

      D3D12_RESOURCE_BARRIER barrier = {};
      barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
      barrier.Transition.pResource = texture.pTexResource.Get();
      barrier.Transition.StateBefore = texture.GetTrackedState();
      barrier.Transition.StateAfter = nextState;
      barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
      commandList->ResourceBarrier(1, &barrier);
      texture.SetTrackedState(nextState);
    }

    void TransitionVolume(ID3D12GraphicsCommandList* commandList,
                          D3D12ComputeTexture3D& volume,
                          D3D12_RESOURCE_STATES nextState) {
      if (!volume.GetResource() || volume.GetState() == nextState)
        return;

      D3D12_RESOURCE_BARRIER barrier = {};
      barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
      barrier.Transition.pResource = volume.GetResource();
      barrier.Transition.StateBefore = volume.GetState();
      barrier.Transition.StateAfter = nextState;
      barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
      commandList->ResourceBarrier(1, &barrier);
      volume.SetState(nextState);
    }
  }

  int D3D12ComputePipeline::GetConstantRootIndex(uint32_t shaderRegister) const {
    return FindRootIndex(m_constantRootIndices, shaderRegister);
  }

  int D3D12ComputePipeline::GetBufferSrvRootIndex(uint32_t shaderRegister) const {
    return FindRootIndex(m_bufferSrvRootIndices, shaderRegister);
  }

  int D3D12ComputePipeline::GetBufferUavRootIndex(uint32_t shaderRegister) const {
    return FindRootIndex(m_bufferUavRootIndices, shaderRegister);
  }

  int D3D12ComputePipeline::GetTextureSrvRootIndex(uint32_t shaderRegister) const {
    return FindRootIndex(m_textureSrvRootIndices, shaderRegister);
  }

  int D3D12ComputePipeline::GetTextureUavRootIndex(uint32_t shaderRegister) const {
    return FindRootIndex(m_textureUavRootIndices, shaderRegister);
  }

  int D3D12ComputePipeline::GetSamplerRootIndex(uint32_t shaderRegister) const {
    return FindRootIndex(m_samplerRootIndices, shaderRegister);
  }

  uint32_t D3D12ComputePipeline::GetConstantWordCount(uint32_t shaderRegister) const {
    const auto found = m_constantWordCounts.find(shaderRegister);
    return found == m_constantWordCounts.end() ? 0u : found->second;
  }

  bool D3D12ComputePipeline::ConstantUsesCbv(uint32_t shaderRegister) const {
    return m_constantCbvRegisters.count(shaderRegister) != 0;
  }

  bool D3D12ComputePipeline::Create(ID3D12Device* device, D3D12PipelineLibrary* pipelineLibrary,
                                    D3D12ShaderCacheSession* cacheSession, const ComputePipelineDesc& desc) {
    if (!device || desc.source.empty() || desc.entryPoint.empty()) {
      T8_LOG_ERROR("[D3D12][Compute] Invalid pipeline descriptor");
      return false;
    }

    std::string compiledSource;
    if (!BuildComputeSource(desc, compiledSource))
      return false;

    const std::string driverSignature = GetD3D12ShaderCacheDriverSignature(device);
    const bool legacy = UseLegacyD3D12ShaderCompiler();
  #ifdef _DEBUG
    const std::string cacheApi = legacy ? "d3d12-legacy-debug" : "d3d12-debug";
  #else
    const std::string cacheApi = legacy ? "d3d12-legacy" : "d3d12";
  #endif
    const std::string shaderProfile = GetD3D12ShaderProfile(device, D3D12ShaderStage::Compute);
    const std::string cacheProfile = shaderProfile + ";flow=" + (legacy ? "legacyHLSL" : "dxc");
    const ShaderDiskCacheKey cacheKey = ShaderDiskCache::MakeComputeKey(
      cacheApi,
      driverSignature,
      desc.debugName,
      desc.entryPoint,
      cacheProfile,
      compiledSource);

    const std::string artifact = legacy ? "cs.dxbc" : "cs.dxil";
    const std::string reflectionArtifact = "cs.reflection";
    std::vector<uint8_t> cachedShader, cachedReflection;
    D3D12CompiledShader compiled;
    std::string diagnostic;
    if (ShaderDiskCache::LoadArtifact(cacheKey, artifact, cachedShader) &&
        (legacy || ShaderDiskCache::LoadArtifact(cacheKey, reflectionArtifact, cachedReflection)) &&
        RestoreD3D12Shader(cachedShader, cachedReflection, legacy, compiled, diagnostic)) {
      T8_TELEMETRY_ADD("shader.cache.hits", 1);
      T8_LOG_DEBUG("[ShaderCache][D3D12] CS hit %s", cacheKey.sha1.c_str());
    } else {
      T8_TELEMETRY_ADD("shader.cache.misses", 1);
      const auto compileStarted = std::chrono::steady_clock::now();
      if (!T8_TELEMETRY_CALL("shader.compile", CompileD3D12Shader(
            device, compiledSource, desc.debugName, desc.entryPoint,
            D3D12ShaderStage::Compute, compiled, diagnostic))) {
        T8_LOG_ERROR("[D3D12][Compute] Shader compile failed for '%s': %s",
                     desc.debugName.c_str(), diagnostic.c_str());
        return false;
      }
      const double compileMs = std::chrono::duration<double, std::milli>(
        std::chrono::steady_clock::now() - compileStarted).count();
      if (g_config.flags.compileShaders) {
        T8_LOG_INFO("[ShaderCompileProfile] backend=d3d12 flow=%s stage=compute shader=\"%s\" entry=%s permutation=\"%s\" cache=miss elapsedMs=%.6f",
          legacy ? "legacyHLSL" : "dxc", desc.debugName.c_str(), desc.entryPoint.c_str(),
          desc.permutationName.c_str(), compileMs);
      }
      ShaderDiskCache::StoreArtifact(
        cacheKey, artifact, compiled.bytecode->GetBufferPointer(), compiled.bytecode->GetBufferSize());
      if (!legacy) ShaderDiskCache::StoreArtifact(
        cacheKey, reflectionArtifact, compiled.reflectionData->GetBufferPointer(), compiled.reflectionData->GetBufferSize());
      ShaderDiskCache::WriteManifest(cacheKey, driverSignature);
      T8_LOG_DEBUG("[ShaderCache][D3D12] CS stored %s", cacheKey.sha1.c_str());
    }
    m_shaderBlob = compiled.bytecode;
    Microsoft::WRL::ComPtr<ID3D12ShaderReflection> reflection = compiled.reflection;

    D3D12_SHADER_DESC shaderDesc = {};
    if (FAILED(reflection->GetDesc(&shaderDesc))) {
      T8_LOG_ERROR("[D3D12][Compute] Could not inspect shader resources");
      return false;
    }
    UINT threadGroupX = 0;
    UINT threadGroupY = 0;
    UINT threadGroupZ = 0;
    reflection->GetThreadGroupSize(&threadGroupX, &threadGroupY, &threadGroupZ);
    if (!threadGroupX || !threadGroupY || !threadGroupZ) {
      T8_LOG_ERROR("[D3D12][Compute] Shader '%s' has an invalid thread-group size",
                   desc.debugName.c_str());
      return false;
    }
    threadGroupSize = {threadGroupX, threadGroupY, threadGroupZ};

    // D3D12 limits a root signature to 64 DWORDs. Root constants cost one DWORD per
    // 32-bit value, root SRV/UAV descriptors cost two, and descriptor tables cost one.
    // The particle splat is 60 constants + three root buffers + two tables = 68, so
    // serialization failed and the pass silently fell back to an empty graphics draw.
    //
    // When the budget is exceeded, bind the cbuffer as a root CBV (two DWORDs) instead
    // of root constants. That takes the splat to 10/64 and does not change the shader ABI.
    bool constantsAsCbv = false;
    uint32_t rootCost = 0;
    uint32_t cbufferCost = 0;
    uint32_t cbufferCount = 0;
    for (UINT resourceIndex = 0; resourceIndex < shaderDesc.BoundResources; ++resourceIndex) {
      D3D12_SHADER_INPUT_BIND_DESC binding = {};
      if (FAILED(reflection->GetResourceBindingDesc(resourceIndex, &binding)))
        continue;
      switch (binding.Type) {
        case D3D_SIT_CBUFFER: {
          ID3D12ShaderReflectionConstantBuffer* constantBuffer =
            reflection->GetConstantBufferByName(binding.Name);
          D3D12_SHADER_BUFFER_DESC constantDesc = {};
          if (constantBuffer && SUCCEEDED(constantBuffer->GetDesc(&constantDesc))) {
            const uint32_t words = constantDesc.Size / sizeof(uint32_t);
            rootCost += words;
            cbufferCost += words;
            ++cbufferCount;
          }
          break;
        }
        case D3D_SIT_STRUCTURED:
        case D3D_SIT_BYTEADDRESS:
        case D3D_SIT_UAV_RWSTRUCTURED:
        case D3D_SIT_UAV_RWBYTEADDRESS:
          rootCost += 2;
          break;
        default:
          rootCost += 1;
          break;
      }
    }
    const uint32_t rootCostWithConstants = rootCost;
    if (rootCost > 64 && cbufferCount > 0) {
      constantsAsCbv = true;
      rootCost = rootCost - cbufferCost + 2u * cbufferCount;
    }
    T8_LOG_INFO("[D3D12][Compute] Root cost %u/64 for '%s': %s (root-constant layout would be %u)",
                rootCost, desc.debugName.c_str(),
                constantsAsCbv ? "constants bound as root CBV" : "root constants",
                rootCostWithConstants);
    if (rootCost > 64) {
      T8_LOG_ERROR("[D3D12][Compute] Root signature still exceeds 64 DWORDs (%u) after moving "
                   "constants to a CBV for '%s'", rootCost, desc.debugName.c_str());
      return false;
    }

    std::vector<D3D12_ROOT_PARAMETER> parameters;
    std::vector<ComputeBindingLayoutDesc> reflected;
    parameters.reserve(shaderDesc.BoundResources);
    std::vector<D3D12_DESCRIPTOR_RANGE> descriptorRanges;
    descriptorRanges.reserve(shaderDesc.BoundResources);
    for (UINT resourceIndex = 0; resourceIndex < shaderDesc.BoundResources; ++resourceIndex) {
      D3D12_SHADER_INPUT_BIND_DESC binding = {};
      if (FAILED(reflection->GetResourceBindingDesc(resourceIndex, &binding))) {
        T8_LOG_ERROR("[D3D12][Compute] Could not inspect resource %u", resourceIndex);
        return false;
      }
      if (binding.BindCount != 1) {
        T8_LOG_ERROR("[D3D12][Compute] Resource arrays are not supported yet: '%s' count=%u",
                     binding.Name, binding.BindCount);
        return false;
      }
      if (binding.Space != 0) {
        T8_LOG_ERROR("[D3D12][Compute] Register spaces are not supported yet: '%s' space=%u",
                     binding.Name, binding.Space);
        return false;
      }

      D3D12_ROOT_PARAMETER parameter = {};
      parameter.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
      const int rootIndex = static_cast<int>(parameters.size());

      switch (binding.Type) {
        case D3D_SIT_CBUFFER: {
          ID3D12ShaderReflectionConstantBuffer* constantBuffer =
            reflection->GetConstantBufferByName(binding.Name);
          D3D12_SHADER_BUFFER_DESC constantDesc = {};
          if (!constantBuffer || FAILED(constantBuffer->GetDesc(&constantDesc)) ||
              constantDesc.Size == 0 || (constantDesc.Size % sizeof(uint32_t)) != 0) {
            T8_LOG_ERROR("[D3D12][Compute] Invalid constant buffer layout for '%s'", binding.Name);
            return false;
          }
          const uint32_t wordCount = constantDesc.Size / sizeof(uint32_t);
          if (constantsAsCbv) {
            parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_CBV;
            parameter.Descriptor.ShaderRegister = binding.BindPoint;
            parameter.Descriptor.RegisterSpace = binding.Space;
            m_constantCbvRegisters.insert(binding.BindPoint);
            T8_LOG_INFO("[D3D12][Compute] Root parameter %d: constants b%u (%u DWORDs) as root CBV",
                        rootIndex, binding.BindPoint, wordCount);
          } else {
            if (wordCount > 64) {
              T8_LOG_ERROR("[D3D12][Compute] Root constants exceed 64 DWORDs for '%s'", binding.Name);
              return false;
            }
            parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
            parameter.Constants.ShaderRegister = binding.BindPoint;
            parameter.Constants.RegisterSpace = binding.Space;
            parameter.Constants.Num32BitValues = wordCount;
            T8_LOG_INFO("[D3D12][Compute] Root parameter %d: constants b%u (%u DWORDs)",
                        rootIndex, binding.BindPoint, wordCount);
          }
          m_constantRootIndices[binding.BindPoint] = rootIndex;
          m_constantWordCounts[binding.BindPoint] = wordCount;
          break;
        }
        case D3D_SIT_STRUCTURED:
        case D3D_SIT_BYTEADDRESS:
          parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
          parameter.Descriptor.ShaderRegister = binding.BindPoint;
          parameter.Descriptor.RegisterSpace = binding.Space;
          m_bufferSrvRootIndices[binding.BindPoint] = rootIndex;
          T8_LOG_INFO("[D3D12][Compute] Root parameter %d: structured SRV t%u",
                      rootIndex, binding.BindPoint);
          break;
        case D3D_SIT_UAV_RWSTRUCTURED:
        case D3D_SIT_UAV_RWBYTEADDRESS:
          parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV;
          parameter.Descriptor.ShaderRegister = binding.BindPoint;
          parameter.Descriptor.RegisterSpace = binding.Space;
          m_bufferUavRootIndices[binding.BindPoint] = rootIndex;
          T8_LOG_INFO("[D3D12][Compute] Root parameter %d: structured UAV u%u",
                      rootIndex, binding.BindPoint);
          break;
        case D3D_SIT_TEXTURE:
        case D3D_SIT_UAV_RWTYPED:
        case D3D_SIT_SAMPLER: {
          D3D12_DESCRIPTOR_RANGE range = {};
          range.NumDescriptors = 1;
          range.BaseShaderRegister = binding.BindPoint;
          range.RegisterSpace = binding.Space;
          range.OffsetInDescriptorsFromTableStart = D3D12_DESCRIPTOR_RANGE_OFFSET_APPEND;
          if (binding.Type == D3D_SIT_TEXTURE) {
            range.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
            m_textureSrvRootIndices[binding.BindPoint] = rootIndex;
          } else if (binding.Type == D3D_SIT_UAV_RWTYPED) {
            range.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_UAV;
            m_textureUavRootIndices[binding.BindPoint] = rootIndex;
          } else {
            range.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER;
            m_samplerRootIndices[binding.BindPoint] = rootIndex;
          }
          descriptorRanges.push_back(range);
          parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
          parameter.DescriptorTable.NumDescriptorRanges = 1;
          parameter.DescriptorTable.pDescriptorRanges = &descriptorRanges.back();
          T8_LOG_INFO("[D3D12][Compute] Root parameter %d: descriptor type=%d register=%u",
                      rootIndex, static_cast<int>(range.RangeType), binding.BindPoint);
          break;
        }
        default:
          T8_LOG_ERROR("[D3D12][Compute] Unsupported resource '%s' type=%d",
                       binding.Name, static_cast<int>(binding.Type));
          return false;
      }
      parameters.push_back(parameter);
      ComputeBindingLayoutDesc resource;
      resource.shaderRegister = binding.BindPoint;
      switch (binding.Type) {
        case D3D_SIT_CBUFFER:
          resource.type = ComputeBindingType::Constants32;
          resource.constantCount = m_constantWordCounts.at(binding.BindPoint);
          break;
        case D3D_SIT_STRUCTURED: case D3D_SIT_BYTEADDRESS: resource.type = ComputeBindingType::ReadOnlyBuffer; break;
        case D3D_SIT_UAV_RWSTRUCTURED: case D3D_SIT_UAV_RWBYTEADDRESS: resource.type = ComputeBindingType::ReadWriteBuffer; break;
        case D3D_SIT_TEXTURE: resource.type = ComputeBindingType::ReadOnlyTexture; break;
        case D3D_SIT_UAV_RWTYPED: resource.type = ComputeBindingType::ReadWriteTexture; break;
        case D3D_SIT_SAMPLER: resource.type = ComputeBindingType::Sampler; break;
        default: return false;
      }
      if ((resource.type == ComputeBindingType::ReadOnlyTexture || resource.type == ComputeBindingType::ReadWriteTexture)) {
        if (binding.Dimension == D3D_SRV_DIMENSION_TEXTURE3D) {
          resource.dimension = ComputeTextureDimension::Tex3D;
        } else if (binding.Dimension == D3D_SRV_DIMENSION_TEXTURECUBE &&
                   resource.type == ComputeBindingType::ReadOnlyTexture) {
          // An environment cube binds through the texture's own SRV, like a 2D texture.
          resource.dimension = ComputeTextureDimension::Cube;
        } else if (binding.Dimension != D3D_SRV_DIMENSION_TEXTURE2D) {
          return false;
        }
      }
      reflected.push_back(resource);
    }
    if (!SetValidatedLayout(desc, reflected, false)) return false;

    D3D12_ROOT_SIGNATURE_DESC rootDesc = {};
    rootDesc.NumParameters = static_cast<UINT>(parameters.size());
    rootDesc.pParameters = parameters.empty() ? nullptr : parameters.data();
    rootDesc.Flags = D3D12_ROOT_SIGNATURE_FLAG_NONE;

    Microsoft::WRL::ComPtr<ID3DBlob> signature;
    Microsoft::WRL::ComPtr<ID3DBlob> signatureErrors;
    const HRESULT serializeHr = D3D12SerializeRootSignature(
      &rootDesc,
      D3D_ROOT_SIGNATURE_VERSION_1,
      &signature,
      &signatureErrors);
    if (FAILED(serializeHr)) {
      T8_LOG_ERROR("[D3D12][Compute] Root signature serialization failed (hr=0x%08X): %s",
                   static_cast<unsigned>(serializeHr),
                   signatureErrors ? static_cast<const char*>(signatureErrors->GetBufferPointer()) : "unknown error");
      return false;
    }

    const HRESULT rootHr = device->CreateRootSignature(
      0,
      signature->GetBufferPointer(),
      signature->GetBufferSize(),
      IID_PPV_ARGS(&m_rootSignature));
    if (FAILED(rootHr)) {
      T8_LOG_ERROR("[D3D12][Compute] Root signature creation failed (hr=0x%08X)",
                   static_cast<unsigned>(rootHr));
      return false;
    }

    D3D12_COMPUTE_PIPELINE_STATE_DESC pipelineDesc = {};
    pipelineDesc.pRootSignature = m_rootSignature.Get();
    pipelineDesc.CS.pShaderBytecode = m_shaderBlob->GetBufferPointer();
    pipelineDesc.CS.BytecodeLength = m_shaderBlob->GetBufferSize();
    const std::string persistentKey = "t850-compute-pso-v1:" + cacheKey.sha1;
    const std::span<const uint8_t> persistentKeyBytes(
      reinterpret_cast<const uint8_t*>(persistentKey.data()), persistentKey.size());
    if (pipelineLibrary && pipelineLibrary->IsEnabled()) {
      if (!pipelineLibrary->LoadCompute(persistentKeyBytes, pipelineDesc, m_pipelineState)) {
        const HRESULT pipelineHr = T8_TELEMETRY_CALL("pipeline.create.compute", device->CreateComputePipelineState(
          &pipelineDesc, IID_PPV_ARGS(&m_pipelineState)));
        if (FAILED(pipelineHr)) {
          T8_LOG_ERROR("[D3D12][Compute] Pipeline creation failed (hr=0x%08X)", static_cast<unsigned>(pipelineHr));
          return false;
        }
        pipelineLibrary->Store(persistentKeyBytes, m_pipelineState.Get());
      }
    } else {
      std::vector<uint8_t> cachedPipeline;
      bool restoredPipeline = cacheSession && cacheSession->Find(
        persistentKeyBytes, cachedPipeline);
      if (restoredPipeline) pipelineDesc.CachedPSO = {cachedPipeline.data(), cachedPipeline.size()};
      HRESULT pipelineHr = T8_TELEMETRY_CALL("pipeline.create.compute", device->CreateComputePipelineState(
        &pipelineDesc, IID_PPV_ARGS(&m_pipelineState)));
      if (FAILED(pipelineHr) && restoredPipeline) {
        cacheSession->RecordRejected();
        pipelineDesc.CachedPSO = {};
        restoredPipeline = false;
        pipelineHr = T8_TELEMETRY_CALL("pipeline.create.compute", device->CreateComputePipelineState(
          &pipelineDesc, IID_PPV_ARGS(&m_pipelineState)));
      }
      if (FAILED(pipelineHr)) {
        T8_LOG_ERROR("[D3D12][Compute] Pipeline creation failed (hr=0x%08X)",
                     static_cast<unsigned>(pipelineHr));
        return false;
      }
      if (cacheSession && !restoredPipeline) {
        cacheSession->Store(persistentKeyBytes, m_pipelineState.Get());
      }
    }

    if (!desc.debugName.empty()) {
      const std::wstring debugName(desc.debugName.begin(), desc.debugName.end());
      const std::wstring rootName = debugName + L" Root Signature";
      const std::wstring pipelineName = debugName + L" Compute PSO";
      m_rootSignature->SetName(rootName.c_str());
      m_pipelineState->SetName(pipelineName.c_str());
    }

    ShaderPermutationDump::RecordCompute(
      desc.debugName, desc.entryPoint, desc.permutationName, desc.defines);

    T8_LOG_INFO("[D3D12][Compute] Pipeline '%s' created (permutation=%s profile=%s flow=%s threads=%ux%ux%u constants=%zu bufferSRVs=%zu bufferUAVs=%zu textureSRVs=%zu textureUAVs=%zu samplers=%zu)",
                desc.debugName.c_str(),
                desc.permutationName.c_str(),
          shaderProfile.c_str(), legacy ? "legacyHLSL" : "dxc",
                threadGroupX, threadGroupY, threadGroupZ,
                m_constantRootIndices.size(),
          m_bufferSrvRootIndices.size(),
          m_bufferUavRootIndices.size(),
          m_textureSrvRootIndices.size(),
          m_textureUavRootIndices.size(),
          m_samplerRootIndices.size());
    return true;
  }

  bool D3D12ComputeBuffer::Create(ID3D12Device* device,
                                  D3D12Driver* driver,
                                  const ComputeBufferDesc& desc,
                                  const void* initialData) {
    if (!device || !driver || desc.byteWidth == 0 || desc.structureStride == 0 ||
        (desc.byteWidth % desc.structureStride) != 0) {
      T8_LOG_ERROR("[D3D12][Compute] Invalid buffer descriptor for '%s'", desc.debugName.c_str());
      return false;
    }

    descriptor = desc;
    D3D12_RESOURCE_DESC resourceDesc = {};
    resourceDesc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    resourceDesc.Width = desc.byteWidth;
    resourceDesc.Height = 1;
    resourceDesc.DepthOrArraySize = 1;
    resourceDesc.MipLevels = 1;
    resourceDesc.SampleDesc.Count = 1;
    resourceDesc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    resourceDesc.Flags = desc.access == ComputeBufferAccess::ReadWrite
      ? D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS
      : D3D12_RESOURCE_FLAG_NONE;

    const D3D12_RESOURCE_STATES finalState = desc.access == ComputeBufferAccess::ReadWrite
      ? D3D12_RESOURCE_STATE_UNORDERED_ACCESS
      : D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
    // D3D12 buffers are effectively created in COMMON. Initial uploads rely on
    // implicit promotion to COPY_DEST; otherwise DispatchCompute transitions
    // from COMMON to the reflected SRV/UAV state before first use.
    const D3D12_RESOURCE_STATES initialState = D3D12_RESOURCE_STATE_COMMON;

    D3D12_HEAP_PROPERTIES heap = {};
    heap.Type = D3D12_HEAP_TYPE_DEFAULT;
    const HRESULT createHr = device->CreateCommittedResource(
      &heap,
      D3D12_HEAP_FLAG_NONE,
      &resourceDesc,
      initialState,
      nullptr,
      IID_PPV_ARGS(&m_resource));
    if (FAILED(createHr)) {
      T8_LOG_ERROR("[D3D12][Compute] Buffer '%s' creation failed (hr=0x%08X)",
                   desc.debugName.c_str(), static_cast<unsigned>(createHr));
      return false;
    }

    if (!desc.debugName.empty()) {
      const std::wstring debugName(desc.debugName.begin(), desc.debugName.end());
      m_resource->SetName(debugName.c_str());
    }

    m_state = initialState;
    if (initialData) {
      driver->UploadBufferData(m_resource.Get(), initialData, desc.byteWidth, finalState);
      m_state = finalState;
    }

    T8_LOG_INFO("[D3D12][Compute] Buffer '%s' created (%u bytes, stride=%u, access=%s)",
                desc.debugName.c_str(), desc.byteWidth, desc.structureStride,
                desc.access == ComputeBufferAccess::ReadWrite ? "read-write" : "read-only");
    return true;
  }

  std::unique_ptr<ComputePipeline> D3D12Driver::CreateComputePipeline(const ComputePipelineDesc& desc) {
    auto pipeline = std::make_unique<D3D12ComputePipeline>();
    ID3D12Device* device = static_cast<D3D12Device*>(T8Device)->GetNativeDevice();
    if (!pipeline->Create(device, &m_pipelineLibrary, &m_shaderCacheSession, desc))
      return {};
    return pipeline;
  }

  bool D3D12ComputeTexture3D::Create(ID3D12Device* device,
                                     D3D12Driver* driver,
                                     const ComputeTexture3DDesc& desc,
                                     const void* initialData) {
    if (!device || !driver || desc.width == 0 || desc.height == 0 || desc.depth == 0) {
      T8_LOG_ERROR("[D3D12][Compute] Invalid volume descriptor for '%s'", desc.debugName.c_str());
      return false;
    }
    if (desc.format == ComputeStorageFormat::Unspecified || initialData) {
      T8_LOG_ERROR("[D3D12][Compute] Volume '%s' requires a storage format and GPU-side seeding",
                   desc.debugName.c_str());
      return false;
    }

    descriptor = desc;
    const DXGI_FORMAT format = ToDxgiStorageFormat(desc.format);
    if (format == DXGI_FORMAT_UNKNOWN) {
      T8_LOG_ERROR("[D3D12][Compute] Volume '%s' has an unsupported storage format", desc.debugName.c_str());
      return false;
    }

    D3D12_RESOURCE_DESC resourceDesc = {};
    resourceDesc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE3D;
    resourceDesc.Width = desc.width;
    resourceDesc.Height = desc.height;
    resourceDesc.DepthOrArraySize = static_cast<UINT16>(desc.depth);
    resourceDesc.MipLevels = 1;
    resourceDesc.Format = format;
    resourceDesc.SampleDesc.Count = 1;
    resourceDesc.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    resourceDesc.Flags = desc.access == ComputeBufferAccess::ReadWrite
      ? D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS
      : D3D12_RESOURCE_FLAG_NONE;

    D3D12_HEAP_PROPERTIES heap = {};
    heap.Type = D3D12_HEAP_TYPE_DEFAULT;
    const D3D12_RESOURCE_STATES initialState = D3D12_RESOURCE_STATE_COMMON;
    const HRESULT createHr = device->CreateCommittedResource(
      &heap, D3D12_HEAP_FLAG_NONE, &resourceDesc, initialState, nullptr, IID_PPV_ARGS(&m_resource));
    if (FAILED(createHr)) {
      T8_LOG_ERROR("[D3D12][Compute] Volume '%s' creation failed (hr=0x%08X)",
                   desc.debugName.c_str(), static_cast<unsigned>(createHr));
      return false;
    }
    if (!desc.debugName.empty()) {
      const std::wstring debugName(desc.debugName.begin(), desc.debugName.end());
      m_resource->SetName(debugName.c_str());
    }

    D3D12_SHADER_RESOURCE_VIEW_DESC srvDesc = {};
    srvDesc.Format = format;
    srvDesc.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE3D;
    srvDesc.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    srvDesc.Texture3D.MipLevels = 1;
    srvDesc.Texture3D.MostDetailedMip = 0;
    m_srvCPU = driver->GetHeap(D3D12Heap::CBV_SRV_UAV_VISIBLE).AllocateCPU();
    m_srvGPU = driver->GetHeap(D3D12Heap::CBV_SRV_UAV_VISIBLE).AllocateGPU();
    device->CreateShaderResourceView(m_resource.Get(), &srvDesc, m_srvCPU);

    if (desc.access == ComputeBufferAccess::ReadWrite) {
      D3D12_UNORDERED_ACCESS_VIEW_DESC uavDesc = {};
      uavDesc.Format = format;
      uavDesc.ViewDimension = D3D12_UAV_DIMENSION_TEXTURE3D;
      uavDesc.Texture3D.MipSlice = 0;
      uavDesc.Texture3D.FirstWSlice = 0;
      uavDesc.Texture3D.WSize = desc.depth;
      m_uavCPU = driver->GetHeap(D3D12Heap::CBV_SRV_UAV_VISIBLE).AllocateCPU();
      m_uavGPU = driver->GetHeap(D3D12Heap::CBV_SRV_UAV_VISIBLE).AllocateGPU();
      device->CreateUnorderedAccessView(m_resource.Get(), nullptr, &uavDesc, m_uavCPU);
    }

    m_state = initialState;
    T8_LOG_INFO("[D3D12][Compute] Volume '%s' created (%ux%ux%u, access=%s)",
                desc.debugName.c_str(), desc.width, desc.height, desc.depth,
                desc.access == ComputeBufferAccess::ReadWrite ? "read-write" : "read-only");
    return true;
  }

  std::unique_ptr<ComputeTexture3D> D3D12Driver::CreateComputeTexture3D(const ComputeTexture3DDesc& desc,
                                                                        const void* initialData) {
    auto volume = std::make_unique<D3D12ComputeTexture3D>();
    ID3D12Device* device = static_cast<D3D12Device*>(T8Device)->GetNativeDevice();
    if (!volume->Create(device, this, desc, initialData))
      return {};
    return volume;
  }

  std::unique_ptr<ComputeBuffer> D3D12Driver::CreateComputeBuffer(const ComputeBufferDesc& desc,
                                                                  const void* initialData) {
    auto buffer = std::make_unique<D3D12ComputeBuffer>();
    ID3D12Device* device = static_cast<D3D12Device*>(T8Device)->GetNativeDevice();
    if (!buffer->Create(device, this, desc, initialData))
      return {};
    return buffer;
  }

  bool D3D12Driver::DispatchCompute(ComputePipeline& pipelineBase,
                                    const std::vector<ComputeBindingDesc>& bindings,
                                    uint32_t groupCountX,
                                    uint32_t groupCountY,
                                    uint32_t groupCountZ) {
    auto* pipeline = dynamic_cast<D3D12ComputePipeline*>(&pipelineBase);
    if (!pipeline || !pipeline->ValidateBindings(bindings) || groupCountX == 0 || groupCountY == 0 || groupCountZ == 0) {
      T8_LOG_ERROR("[D3D12][Compute] Invalid pipeline or zero dispatch extent");
      return false;
    }
    constexpr uint32_t maxDispatchGroupsPerDimension = 65535;
    if (groupCountX > maxDispatchGroupsPerDimension ||
        groupCountY > maxDispatchGroupsPerDimension ||
        groupCountZ > maxDispatchGroupsPerDimension) {
      T8_LOG_ERROR("[D3D12][Compute] Dispatch extent exceeds D3D12 limits: %u x %u x %u",
                   groupCountX, groupCountY, groupCountZ);
      return false;
    }
    // Clear() and PopRT() bind the shared offscreen target and leave CurrentRT pointing at it;
    // computes still run while that target is bound (the render target state stays valid for
    // the graphics pass that follows).
    if (CurrentRT >= 0 && !IsCurrentOffscreenTarget()) {
      T8_LOG_ERROR("[D3D12][Compute] Dispatch requested while render target %d is active", CurrentRT);
      return false;
    }

    struct ResolvedBinding {
      const ComputeBindingDesc* binding = nullptr;
      D3D12ComputeBuffer* buffer = nullptr;
      D3D12Texture* texture = nullptr;
      D3D12ComputeTexture3D* texture3D = nullptr;
      int rootIndex = -1;
    };
    std::vector<ResolvedBinding> resolved;
    resolved.reserve(bindings.size());
    std::unordered_set<uint32_t> boundConstants;
    std::unordered_set<uint32_t> boundBufferSrvs;
    std::unordered_set<uint32_t> boundBufferUavs;
    std::unordered_set<uint32_t> boundTextureSrvs;
    std::unordered_set<uint32_t> boundTextureUavs;
    std::unordered_set<uint32_t> boundSamplers;

    for (const ComputeBindingDesc& binding : bindings) {
      const ComputeBindingLayoutDesc* layout = nullptr;
      for (const auto& candidate : pipeline->bindingLayout)
        if (candidate.type == binding.type && candidate.shaderRegister == binding.shaderRegister) layout = &candidate;
      const bool volume = layout && layout->dimension == ComputeTextureDimension::Tex3D;
      if (binding.type == ComputeBindingType::ReadWriteTexture || binding.type == ComputeBindingType::ReadOnlyTexture) {
        if (volume) {
          const auto* texture3D = dynamic_cast<D3D12ComputeTexture3D*>(binding.texture3D);
          if (!texture3D || !texture3D->GetResource())
            return false;
          if (binding.type == ComputeBindingType::ReadWriteTexture &&
              (texture3D->descriptor.access != ComputeBufferAccess::ReadWrite || !texture3D->UavGPU().ptr))
            return false;
          // A storage volume's texel format must equal what the shader declared; writing
          // float into an RGBA16F view (or reading R32F as RGBA16F) is silent garbage.
          if (layout->storageFormat != ComputeStorageFormat::Unspecified &&
              ToDxgiStorageFormat(texture3D->descriptor.format) != ToDxgiStorageFormat(layout->storageFormat))
            return false;
        } else {
          const auto* texture = dynamic_cast<D3D12Texture*>(binding.texture);
          if (!texture || !texture->pTexResource) return false;
          const auto view = texture->pTexResource->GetDesc();
          if (layout && layout->dimension == ComputeTextureDimension::Cube) {
            // An environment cube: one resource, six faces. The texture's own SRV is already
            // TEXTURECUBE, so it binds as is. Only read-only: there is no cube UAV here.
            if (binding.type != ComputeBindingType::ReadOnlyTexture ||
                view.Dimension != D3D12_RESOURCE_DIMENSION_TEXTURE2D || view.DepthOrArraySize != 6 ||
                view.SampleDesc.Count != 1) {
              T8_LOG_ERROR("[D3D12][Compute] Cube t%u does not match: type=%d dim=%d faces=%u samples=%u",
                           binding.shaderRegister, static_cast<int>(binding.type),
                           static_cast<int>(view.Dimension), view.DepthOrArraySize, view.SampleDesc.Count);
              return false;
            }
          } else if (view.Dimension != D3D12_RESOURCE_DIMENSION_TEXTURE2D || view.DepthOrArraySize != 1 || view.SampleDesc.Count != 1)
            return false;
          if (binding.type == ComputeBindingType::ReadWriteTexture)
            if (view.Format != ToDxgiStorageFormat(layout->storageFormat)) return false;
        }
      }
      ResolvedBinding item;
      item.binding = &binding;
      switch (binding.type) {
        case ComputeBindingType::Constants32:
          item.rootIndex = pipeline->GetConstantRootIndex(binding.shaderRegister);
          if (!binding.constants || binding.constantCount == 0 ||
              binding.constantCount != pipeline->GetConstantWordCount(binding.shaderRegister)) {
            T8_LOG_ERROR("[D3D12][Compute] Constants b%u do not match reflected layout",
                         binding.shaderRegister);
            return false;
          }
          if (!boundConstants.insert(binding.shaderRegister).second) {
            T8_LOG_ERROR("[D3D12][Compute] Duplicate constants binding b%u", binding.shaderRegister);
            return false;
          }
          break;
        case ComputeBindingType::ReadOnlyBuffer:
          item.rootIndex = pipeline->GetBufferSrvRootIndex(binding.shaderRegister);
          item.buffer = dynamic_cast<D3D12ComputeBuffer*>(binding.buffer);
          if (!item.buffer && !binding.inlineData) {
            T8_LOG_ERROR("[D3D12][Compute] Invalid read-only buffer t%u", binding.shaderRegister);
            return false;
          }
          if (!boundBufferSrvs.insert(binding.shaderRegister).second) {
            T8_LOG_ERROR("[D3D12][Compute] Duplicate read-only binding t%u", binding.shaderRegister);
            return false;
          }
          break;
        case ComputeBindingType::ReadWriteBuffer:
          item.rootIndex = pipeline->GetBufferUavRootIndex(binding.shaderRegister);
          item.buffer = dynamic_cast<D3D12ComputeBuffer*>(binding.buffer);
          if (!item.buffer || item.buffer->descriptor.access != ComputeBufferAccess::ReadWrite) {
            T8_LOG_ERROR("[D3D12][Compute] Invalid read-write buffer u%u", binding.shaderRegister);
            return false;
          }
          if (!boundBufferUavs.insert(binding.shaderRegister).second) {
            T8_LOG_ERROR("[D3D12][Compute] Duplicate read-write binding u%u", binding.shaderRegister);
            return false;
          }
          break;
        case ComputeBindingType::ReadOnlyTexture:
          item.rootIndex = pipeline->GetTextureSrvRootIndex(binding.shaderRegister);
          if (volume) {
            item.texture3D = dynamic_cast<D3D12ComputeTexture3D*>(binding.texture3D);
            if (!item.texture3D || !item.texture3D->GetResource() || !item.texture3D->SrvGPU().ptr) {
              T8_LOG_ERROR("[D3D12][Compute] Invalid sampled volume t%u", binding.shaderRegister);
              return false;
            }
          } else {
            item.texture = dynamic_cast<D3D12Texture*>(binding.texture);
            if (!item.texture || !item.texture->pTexResource || !item.texture->srvGPU.ptr) {
              T8_LOG_ERROR("[D3D12][Compute] Invalid sampled texture t%u", binding.shaderRegister);
              return false;
            }
          }
          if (!boundTextureSrvs.insert(binding.shaderRegister).second) {
            T8_LOG_ERROR("[D3D12][Compute] Duplicate sampled texture t%u", binding.shaderRegister);
            return false;
          }
          break;
        case ComputeBindingType::ReadWriteTexture:
          item.rootIndex = pipeline->GetTextureUavRootIndex(binding.shaderRegister);
          if (volume) {
            item.texture3D = dynamic_cast<D3D12ComputeTexture3D*>(binding.texture3D);
            if (!item.texture3D || !item.texture3D->GetResource() || !item.texture3D->UavGPU().ptr) {
              T8_LOG_ERROR("[D3D12][Compute] Invalid storage volume u%u", binding.shaderRegister);
              return false;
            }
          } else {
            item.texture = dynamic_cast<D3D12Texture*>(binding.texture);
            if (!item.texture || !item.texture->pTexResource || !item.texture->uavGPU.ptr) {
              T8_LOG_ERROR("[D3D12][Compute] Invalid storage texture u%u", binding.shaderRegister);
              return false;
            }
          }
          if (!boundTextureUavs.insert(binding.shaderRegister).second) {
            T8_LOG_ERROR("[D3D12][Compute] Duplicate storage texture u%u", binding.shaderRegister);
            return false;
          }
          break;
        case ComputeBindingType::Sampler:
          item.rootIndex = pipeline->GetSamplerRootIndex(binding.shaderRegister);
          item.texture = dynamic_cast<D3D12Texture*>(binding.texture);
          if (!item.texture || !item.texture->hasSampler || !item.texture->samplerGPU.ptr) {
            T8_LOG_ERROR("[D3D12][Compute] Invalid sampler s%u", binding.shaderRegister);
            return false;
          }
          if (!boundSamplers.insert(binding.shaderRegister).second) {
            T8_LOG_ERROR("[D3D12][Compute] Duplicate sampler s%u", binding.shaderRegister);
            return false;
          }
          break;
      }
      if (item.rootIndex < 0) {
        T8_LOG_ERROR("[D3D12][Compute] Shader register %u is not present in the pipeline",
                     binding.shaderRegister);
        return false;
      }
      resolved.push_back(item);
    }

    if (boundConstants.size() != pipeline->m_constantRootIndices.size() ||
        boundBufferSrvs.size() != pipeline->m_bufferSrvRootIndices.size() ||
        boundBufferUavs.size() != pipeline->m_bufferUavRootIndices.size() ||
        boundTextureSrvs.size() != pipeline->m_textureSrvRootIndices.size() ||
        boundTextureUavs.size() != pipeline->m_textureUavRootIndices.size() ||
        boundSamplers.size() != pipeline->m_samplerRootIndices.size()) {
      T8_LOG_ERROR("[D3D12][Compute] Dispatch bindings are incomplete (b=%zu/%zu buffer-t=%zu/%zu buffer-u=%zu/%zu texture-t=%zu/%zu texture-u=%zu/%zu s=%zu/%zu)",
                   boundConstants.size(), pipeline->m_constantRootIndices.size(),
                   boundBufferSrvs.size(), pipeline->m_bufferSrvRootIndices.size(),
                   boundBufferUavs.size(), pipeline->m_bufferUavRootIndices.size(),
                   boundTextureSrvs.size(), pipeline->m_textureSrvRootIndices.size(),
                   boundTextureUavs.size(), pipeline->m_textureUavRootIndices.size(),
                   boundSamplers.size(), pipeline->m_samplerRootIndices.size());
      return false;
    }

    BeginFrame(FrameTargetMode::Offscreen);
    ID3D12GraphicsCommandList* commandList = GetCmdList();
    BindDescriptorHeaps(commandList);
    // P5: the pressure solve dispatches the same pipeline 120 times in a row, so the
    // pipeline state, root signature and descriptor heaps only need setting when they
    // actually change. The graphics path compares against the same trackers, and a compute
    // PSO never equals a graphics one, so it still rebinds its own.
    if (m_lastPSO != pipeline->GetPipelineState() || m_lastRootSig != pipeline->GetRootSignature()) {
      commandList->SetComputeRootSignature(pipeline->GetRootSignature());
      commandList->SetPipelineState(pipeline->GetPipelineState());
      m_lastPSO = pipeline->GetPipelineState();
      m_lastRootSig = pipeline->GetRootSignature();
    }
    auto& keepAlive = m_computeKeepAlive[m_currentBackBuffer];
    keepAlive.try_emplace(pipeline->GetPipelineState(), pipeline->GetPipelineState());
    keepAlive.try_emplace(pipeline->GetRootSignature(), pipeline->GetRootSignature());

    std::unordered_set<ID3D12Resource*> writtenResources;
    for (const ResolvedBinding& item : resolved) {
      if (item.buffer) keepAlive.try_emplace(item.buffer->GetResource(), item.buffer->GetResource());
      if (item.texture) keepAlive.try_emplace(item.texture->pTexResource.Get(), item.texture->pTexResource.Get());
      if (item.texture3D) keepAlive.try_emplace(item.texture3D->GetResource(), item.texture3D->GetResource());
      const ComputeBindingDesc& binding = *item.binding;
      switch (binding.type) {
        case ComputeBindingType::Constants32:
          if (pipeline->ConstantUsesCbv(binding.shaderRegister)) {
            // Root CBV: copy the block into the per-frame 256-byte-aligned CB ring and
            // bind its GPU VA. The shader's cbuffer is unchanged; only the root
            // parameter type differs.
            const UINT bytes = binding.constantCount * static_cast<UINT>(sizeof(uint32_t));
            commandList->SetComputeRootConstantBufferView(
              static_cast<UINT>(item.rootIndex), AllocateCBData(binding.constants, bytes));
          } else {
            commandList->SetComputeRoot32BitConstants(
              static_cast<UINT>(item.rootIndex),
              binding.constantCount,
              binding.constants,
              0);
          }
          break;
        case ComputeBindingType::ReadOnlyBuffer:
          if (!item.buffer) {
            // Upload-heap memory is in GENERIC_READ, which a root SRV may read directly.
            commandList->SetComputeRootShaderResourceView(
              static_cast<UINT>(item.rootIndex),
              AllocateRingData(binding.inlineData, binding.inlineBytes));
            break;
          }
          TransitionBuffer(commandList, *item.buffer, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
          commandList->SetComputeRootShaderResourceView(
            static_cast<UINT>(item.rootIndex),
            item.buffer->GetResource()->GetGPUVirtualAddress());
          break;
        case ComputeBindingType::ReadWriteBuffer:
          TransitionBuffer(commandList, *item.buffer, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
          commandList->SetComputeRootUnorderedAccessView(
            static_cast<UINT>(item.rootIndex),
            item.buffer->GetResource()->GetGPUVirtualAddress());
          writtenResources.insert(item.buffer->GetResource());
          break;
        case ComputeBindingType::ReadOnlyTexture:
          if (item.texture3D) {
            TransitionVolume(commandList, *item.texture3D, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
            commandList->SetComputeRootDescriptorTable(
              static_cast<UINT>(item.rootIndex), item.texture3D->SrvGPU());
          } else {
            TransitionTexture(commandList, *item.texture, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
            commandList->SetComputeRootDescriptorTable(
              static_cast<UINT>(item.rootIndex), item.texture->srvGPU);
          }
          break;
        case ComputeBindingType::ReadWriteTexture:
          if (item.texture3D) {
            TransitionVolume(commandList, *item.texture3D, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
            commandList->SetComputeRootDescriptorTable(
              static_cast<UINT>(item.rootIndex), item.texture3D->UavGPU());
            writtenResources.insert(item.texture3D->GetResource());
          } else {
            TransitionTexture(commandList, *item.texture, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
            commandList->SetComputeRootDescriptorTable(
              static_cast<UINT>(item.rootIndex), item.texture->uavGPU);
            writtenResources.insert(item.texture->pTexResource.Get());
          }
          break;
        case ComputeBindingType::Sampler:
          commandList->SetComputeRootDescriptorTable(
            static_cast<UINT>(item.rootIndex), item.texture->samplerGPU);
          break;
      }
    }

    commandList->Dispatch(groupCountX, groupCountY, groupCountZ);
    for (ID3D12Resource* resource : writtenResources) {
      D3D12_RESOURCE_BARRIER barrier = {};
      barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
      barrier.UAV.pResource = resource;
      commandList->ResourceBarrier(1, &barrier);
    }
    for (const ResolvedBinding& item : resolved) {
      if (item.texture && item.binding->type != ComputeBindingType::Sampler)
        TransitionTexture(commandList, *item.texture, item.texture->GetGraphicsReadState());
      if (item.texture3D && item.binding->type != ComputeBindingType::Sampler)
        TransitionVolume(commandList, *item.texture3D, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
    }

    // Graphics state must be rebound after a compute pipeline/root signature: the tracked
    // PSO and root signature stay pointing at the compute objects (a graphics draw compares
    // against them, sees a different pointer and binds its own), but the cached shader and
    // constant buffer are cleared because compute does not bind through them.
    T8DeviceContext->actualShaderSet = nullptr;
    T8DeviceContext->actualConstantBuffer = nullptr;
    T8_LOG_TRACE("[D3D12][Compute] Dispatched %u x %u x %u workgroups",
           groupCountX, groupCountY, groupCountZ);
    return true;
  }

  int D3D12Driver::RequestComputeReadback(ComputeBuffer& bufferBase, size_t byteCount) {
    auto* buffer = dynamic_cast<D3D12ComputeBuffer*>(&bufferBase);
    if (!buffer || byteCount == 0 || byteCount % 4 || byteCount > buffer->descriptor.byteWidth)
      return -1;
    // A copy has to be recorded into a command list, so this needs an open frame.
    if (!m_frameStarted || !GetCmdList()) return -1;

    ID3D12Device* device = static_cast<D3D12Device*>(T8Device)->GetNativeDevice();
    // A pending slot belongs to a copy that is already queued: replacing its resource would release
    // memory the GPU is about to read. Take a free slot whose size already matches, else any free one.
    PendingReadback* slotPtr = nullptr;
    PendingReadback* freeSlot = nullptr;
    for (uint32_t i = 0; i < kReadbackSlotsPerFrame; ++i) {
      PendingReadback& candidate = m_pendingReadbacks[m_currentBackBuffer][i];
      if (candidate.pending) continue;
      if (!freeSlot) freeSlot = &candidate;
      if (candidate.resource && candidate.byteCount == byteCount) {
        slotPtr = &candidate;
        break;
      }
    }
    if (!slotPtr) slotPtr = freeSlot;
    if (!slotPtr) {
      T8_LOG_DEBUG("[D3D12][Compute] No free readback slot for %zu bytes this frame", byteCount);
      return -1;
    }
    PendingReadback& slot = *slotPtr;
    if (!slot.resource || slot.byteCount != byteCount) {
      D3D12_HEAP_PROPERTIES readbackHeap = {};
      readbackHeap.Type = D3D12_HEAP_TYPE_READBACK;
      D3D12_RESOURCE_DESC readbackDesc = {};
      readbackDesc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
      readbackDesc.Width = byteCount;
      readbackDesc.Height = 1;
      readbackDesc.DepthOrArraySize = 1;
      readbackDesc.MipLevels = 1;
      readbackDesc.SampleDesc.Count = 1;
      readbackDesc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
      slot.resource.Reset();
      const HRESULT hr = device->CreateCommittedResource(
        &readbackHeap, D3D12_HEAP_FLAG_NONE, &readbackDesc,
        D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&slot.resource));
      if (FAILED(hr)) {
        T8_LOG_ERROR("[D3D12][Compute] Async readback slot creation failed (hr=0x%08X)",
                     static_cast<unsigned>(hr));
        return -1;
      }
      slot.byteCount = byteCount;
    }

    ID3D12GraphicsCommandList* cmdList = GetCmdList();
    TransitionBuffer(cmdList, *buffer, D3D12_RESOURCE_STATE_COPY_SOURCE);
    cmdList->CopyBufferRegion(slot.resource.Get(), 0, buffer->GetResource(), 0, byteCount);
    // The frame that recorded this copy is tracked by its serial; Consume delivers after
    // m_framesInFlight frames have completed and WaitForFrameSlot has waited for that frame
    // (D3D12 waits one fence for the oldest queued frame, not a fence per slot like Metal/Vulkan).
    slot.frame = m_currentBackBuffer;
    slot.serial = m_frameSerial;
    slot.pending = true;
    slot.ticket = ++m_readbackTicketCounter;
    return slot.ticket;
  }

  bool D3D12Driver::ConsumeComputeReadback(int ticket, void* destination, size_t byteCount) {
    if (ticket <= 0 || !destination) return false;
    // Delivery follows m_framesInFlight (T850_D3D12_FRAMES): WaitForFrameSlot waits one fence for
    // the oldest of m_framesInFlight queued present frames, so a copy recorded in frame S is
    // guaranteed complete once m_framesInFlight frames have completed and that slot wait has run.
    // SubmitNoPresent and offscreen frames pin the back buffer and overwrite its frame fence, so
    // the next WaitForFrameSlot waits the previous frame (even stronger); ResizeSwapchain and
    // FlushGPUResources drain with WaitForGPU and reset the submitted fence ring. A Consume that
    // runs before the new frame's WaitForFrameSlot sees m_frameSlotWaited false after CompleteFrame
    // even though m_frameSerial already advanced, so that case keeps one extra completed frame
    // (m_framesInFlight + 1) rather than delivering before the wait. No fence-status poll and no
    // wait here.
    const uint64_t requiredFrames = static_cast<uint64_t>(m_framesInFlight) +
                                    (m_frameSlotWaited ? 0ull : 1ull);
    for (uint32_t frame = 0; frame < kBackBufferCount; ++frame)
    for (uint32_t index = 0; index < kReadbackSlotsPerFrame; ++index) {
      PendingReadback& slot = m_pendingReadbacks[frame][index];
      if (!slot.pending || slot.ticket != ticket || slot.byteCount < byteCount) continue;
      if (m_frameSerial <= slot.serial || m_frameSerial - slot.serial < requiredFrames) {
        T8_LOG_DEBUG("[D3D12][Compute] readback not ready: serial %llu minus %llu < %llu "
                     "(framesInFlight=%u waited=%d)",
                     static_cast<unsigned long long>(m_frameSerial),
                     static_cast<unsigned long long>(slot.serial),
                     static_cast<unsigned long long>(requiredFrames),
                     static_cast<unsigned>(m_framesInFlight), m_frameSlotWaited ? 1 : 0);
        return false;
      }
      void* mapped = nullptr;
      const D3D12_RANGE readRange = {0, byteCount};
      if (FAILED(slot.resource->Map(0, &readRange, &mapped)) || !mapped) return false;
      std::memcpy(destination, mapped, byteCount);
      slot.resource->Unmap(0, nullptr);
      slot.pending = false;
      return true;
    }
    return false;
  }

  bool D3D12Driver::ReadComputeBuffer(ComputeBuffer& bufferBase,
                                      void* destination,
                                      size_t byteCount) {
    auto* buffer = dynamic_cast<D3D12ComputeBuffer*>(&bufferBase);
    if (!buffer || !destination || byteCount == 0 || byteCount % 4 || byteCount > buffer->descriptor.byteWidth) {
      T8_LOG_ERROR("[D3D12][Compute] Invalid readback request");
      return false;
    }
    ID3D12Device* device = static_cast<D3D12Device*>(T8Device)->GetNativeDevice();
    D3D12_HEAP_PROPERTIES readbackHeap = {};
    readbackHeap.Type = D3D12_HEAP_TYPE_READBACK;
    D3D12_RESOURCE_DESC readbackDesc = {};
    readbackDesc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    readbackDesc.Width = byteCount;
    readbackDesc.Height = 1;
    readbackDesc.DepthOrArraySize = 1;
    readbackDesc.MipLevels = 1;
    readbackDesc.SampleDesc.Count = 1;
    readbackDesc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;

    Microsoft::WRL::ComPtr<ID3D12Resource> readback;
    const HRESULT createHr = device->CreateCommittedResource(
      &readbackHeap,
      D3D12_HEAP_FLAG_NONE,
      &readbackDesc,
      D3D12_RESOURCE_STATE_COPY_DEST,
      nullptr,
      IID_PPV_ARGS(&readback));
    if (FAILED(createHr)) {
      T8_LOG_ERROR("[D3D12][Compute] Readback buffer creation failed (hr=0x%08X) reason=0x%08X",
                   static_cast<unsigned>(createHr),
                   static_cast<unsigned>(device->GetDeviceRemovedReason()));
      return false;
    }

    const bool frameOpen = m_frameStarted;
    Microsoft::WRL::ComPtr<ID3D12CommandAllocator> allocator;
    Microsoft::WRL::ComPtr<ID3D12GraphicsCommandList> standalone;
    if (!frameOpen && (FAILED(device->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&allocator))) ||
        FAILED(device->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator.Get(), nullptr, IID_PPV_ARGS(&standalone)))))
      return false;
    ID3D12GraphicsCommandList* commandList = frameOpen ? GetCmdList() : standalone.Get();
    const D3D12_RESOURCE_STATES previousState = buffer->GetState();
    TransitionBuffer(commandList, *buffer, D3D12_RESOURCE_STATE_COPY_SOURCE);
    commandList->CopyBufferRegion(readback.Get(), 0, buffer->GetResource(), 0, byteCount);
    TransitionBuffer(commandList, *buffer, previousState);

    if (FAILED(commandList->Close())) return false;
    ID3D12CommandList* lists[] = {commandList};
    m_commandQueue->ExecuteCommandLists(1, lists);
    WaitForGPU();
    if (frameOpen) {
      if (FAILED(commandList->Reset(m_commandAllocators[m_currentBackBuffer].Get(), nullptr))) return false;
      InvalidatePipelineStateCache();
      BindDescriptorHeaps(commandList);
      T8DeviceContext->actualShaderSet = nullptr;
      T8DeviceContext->actualConstantBuffer = nullptr;
      T8DeviceContext->actualIndexBuffer = nullptr;
      T8DeviceContext->actualVertexBuffer = nullptr;
      const auto viewport = m_viewport;
      const auto scissor = m_scissorRect;
      if (CurrentRT >= 0) PushRTLoad(CurrentRT);
      else PopRT();
      m_viewport = viewport;
      m_scissorRect = scissor;
      commandList->RSSetViewports(1, &m_viewport);
      commandList->RSSetScissorRects(1, &m_scissorRect);
    }

    D3D12_RANGE readRange = { 0, byteCount };
    void* mapped = nullptr;
    const HRESULT mapHr = readback->Map(0, &readRange, &mapped);
    if (FAILED(mapHr) || !mapped) {
      T8_LOG_ERROR("[D3D12][Compute] Readback mapping failed (hr=0x%08X)",
                   static_cast<unsigned>(mapHr));
      return false;
    }
    std::memcpy(destination, mapped, byteCount);
    const D3D12_RANGE writtenRange = { 0, 0 };
    readback->Unmap(0, &writtenRange);
    return true;
  }

} // namespace t850

#endif // OS_WINDOWS
