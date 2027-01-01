#include <video/webgpu/WebGPUShaderCompiler.h>
#include <utils/ResourceLocator.h>
#include <utils/ShaderDiskCache.h>
#include <utils/ShaderPreprocessor.h>
#include <glaze/glaze.hpp>
#include <webgpu/webgpu_cpp.h>
#include <dawn/native/D3DBackend.h>
#include <d3dcompiler.h>
#include <d3d11shader.h>
#include <wrl/client.h>
#include "ShaderNumerics.h"

#include <atomic>
#include <algorithm>
#include <bit>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iostream>
#include <map>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <system_error>
#include <vector>

struct ProbeCacheRecord {
  uint32_t version = 1;
  std::string sourceKey;
  std::string checksum;
  std::string wgsl;
};

struct RecordedPermutation {
  std::string vertexShader;
  std::string fragmentShader;
  std::vector<std::string> defines;
};
struct RecordedInventory {
  std::map<std::string, RecordedPermutation> permutations;
};

namespace {
using namespace t850::webgpu;
std::atomic<unsigned> hardwareErrors{0};

void Require(bool value, const std::string& message) {
  if (!value) throw std::runtime_error(message);
}

std::string Message(wgpu::StringView text) {
  if (!text.data) return {};
  return text.length == WGPU_STRLEN ? std::string(text.data) : std::string(text.data, text.length);
}

void Wait(const wgpu::Instance& instance, wgpu::Future future) {
  Require(instance.WaitAny(future, 30'000'000'000ULL) == wgpu::WaitStatus::Success, "Dawn callback timed out");
}

void CheckNativeBlur(const ShaderRequest& request) {
  Microsoft::WRL::ComPtr<ID3DBlob> bytecode;
  Microsoft::WRL::ComPtr<ID3DBlob> errors;
  const auto result = D3DCompile(request.source.data(), request.source.size(), request.name.c_str(), nullptr, nullptr,
    "CS", "cs_5_0", D3DCOMPILE_ENABLE_STRICTNESS, 0, &bytecode, &errors);
  Require(SUCCEEDED(result), errors ? std::string(static_cast<const char*>(errors->GetBufferPointer()), errors->GetBufferSize()) : "SM5 blur compile failed");
  Microsoft::WRL::ComPtr<ID3D11ShaderReflection> reflection;
  Require(SUCCEEDED(D3DReflect(bytecode->GetBufferPointer(), bytecode->GetBufferSize(), IID_PPV_ARGS(&reflection))), "SM5 reflection failed");
  auto* constants = reflection->GetConstantBufferByName("BlurConstants");
  D3D11_SHADER_BUFFER_DESC buffer{};
  Require(SUCCEEDED(constants->GetDesc(&buffer)) && buffer.Size == 16, "SM5 blur constants size mismatch");
  uint32_t offset = 0;
  for (const char* name : {"width", "height", "directionX", "directionY"}) {
    D3D11_SHADER_VARIABLE_DESC variable{};
    Require(SUCCEEDED(constants->GetVariableByName(name)->GetDesc(&variable)) && variable.StartOffset == offset && variable.Size == 4,
      "SM5 blur member layout mismatch");
    offset += 4;
  }
  std::cout << "Native SM5 blur PASS: constants size=16 offsets=0,4,8,12\n";
}

void CheckHardware(const std::map<std::string, ShaderArtifact>& artifacts, bool numerics = false) {
  wgpu::InstanceFeatureName feature = wgpu::InstanceFeatureName::TimedWaitAny;
  wgpu::InstanceDescriptor instanceDesc{};
  instanceDesc.requiredFeatureCount = 1;
  instanceDesc.requiredFeatures = &feature;
  auto instance = wgpu::CreateInstance(&instanceDesc);
  Require(static_cast<bool>(instance), "Dawn instance creation failed");
  auto adapter = std::make_shared<wgpu::Adapter>();
  wgpu::RequestAdapterOptions options{};
  options.backendType = wgpu::BackendType::D3D12;
  options.featureLevel = wgpu::FeatureLevel::Core;
  options.powerPreference = wgpu::PowerPreference::HighPerformance;
  Wait(instance, instance.RequestAdapter(&options, wgpu::CallbackMode::WaitAnyOnly,
    [adapter](wgpu::RequestAdapterStatus status, wgpu::Adapter result, wgpu::StringView message) {
      if (status == wgpu::RequestAdapterStatus::Success) *adapter = std::move(result);
      else std::cerr << Message(message) << '\n';
    }));
  Require(static_cast<bool>(*adapter), "Hardware adapter request failed");
  wgpu::AdapterInfo info{};
  Require(adapter->GetInfo(&info) == wgpu::Status::Success && info.backendType == wgpu::BackendType::D3D12
    && info.adapterType != wgpu::AdapterType::CPU, "Hardware D3D12 required; software fallback rejected");
  std::cout << "Shader pipelines: provider=Dawn backend=D3D12 adapter=" << Message(info.device) << '\n';
  hardwareErrors = 0;
  auto device = std::make_shared<wgpu::Device>();
  wgpu::DeviceDescriptor deviceDesc{};
  deviceDesc.SetUncapturedErrorCallback([](const wgpu::Device&, wgpu::ErrorType, wgpu::StringView message) {
    ++hardwareErrors;
    std::cerr << "Dawn error: " << Message(message) << '\n';
  });
  deviceDesc.SetDeviceLostCallback(wgpu::CallbackMode::AllowProcessEvents,
    [](const wgpu::Device&, wgpu::DeviceLostReason reason, wgpu::StringView message) {
      if (reason != wgpu::DeviceLostReason::Destroyed && reason != wgpu::DeviceLostReason::CallbackCancelled) {
        ++hardwareErrors;
        std::cerr << "Device lost: " << Message(message) << '\n';
      }
    });
  Wait(instance, adapter->RequestDevice(&deviceDesc, wgpu::CallbackMode::WaitAnyOnly,
    [device](wgpu::RequestDeviceStatus status, wgpu::Device result, wgpu::StringView message) {
      if (status == wgpu::RequestDeviceStatus::Success) *device = std::move(result);
      else std::cerr << Message(message) << '\n';
    }));
  Require(static_cast<bool>(*device), "Dawn device request failed");
  {
    std::map<std::string, wgpu::ShaderModule> modules;
    for (const auto& [name, artifact] : artifacts) {
      wgpu::ShaderSourceWGSL wgsl{};
      wgsl.code = artifact.wgsl.c_str();
      wgpu::ShaderModuleDescriptor descriptor{};
      descriptor.label = name.c_str();
      descriptor.nextInChain = &wgsl;
      modules.emplace(name, device->CreateShaderModule(&descriptor));
    }
    for (const std::string family : {"tri", "Text"}) {
      const bool text = family == "Text";
      wgpu::VertexAttribute attributes[2]{};
      attributes[0].format = text ? wgpu::VertexFormat::Float32x4 : wgpu::VertexFormat::Float32x3;
      attributes[0].shaderLocation = 0;
      attributes[1].format = text ? wgpu::VertexFormat::Float32x2 : wgpu::VertexFormat::Float32x3;
      attributes[1].offset = text ? 16 : 12;
      attributes[1].shaderLocation = 1;
      wgpu::VertexBufferLayout buffer{};
      buffer.arrayStride = 24;
      buffer.attributeCount = 2;
      buffer.attributes = attributes;
      wgpu::ColorTargetState color{};
      color.format = wgpu::TextureFormat::RGBA8Unorm;
      wgpu::FragmentState fragment{};
      fragment.module = modules.at("FS_" + family + ".hlsl");
      fragment.entryPoint = "FS";
      fragment.targetCount = 1;
      fragment.targets = &color;
      wgpu::RenderPipelineDescriptor descriptor{};
      descriptor.vertex.module = modules.at("VS_" + family + ".hlsl");
      descriptor.vertex.entryPoint = "VS";
      descriptor.vertex.bufferCount = 1;
      descriptor.vertex.buffers = &buffer;
      descriptor.fragment = &fragment;
      auto accepted = std::make_shared<bool>(false);
      Wait(instance, device->CreateRenderPipelineAsync(&descriptor, wgpu::CallbackMode::WaitAnyOnly,
        [accepted](wgpu::CreatePipelineAsyncStatus status, wgpu::RenderPipeline pipeline, wgpu::StringView message) {
          *accepted = status == wgpu::CreatePipelineAsyncStatus::Success && static_cast<bool>(pipeline);
          if (!*accepted) std::cerr << Message(message) << '\n';
        }));
      Require(*accepted, family + " hardware graphics pipeline rejected");
      std::cout << family << " hardware graphics pipeline PASS\n";
    }
    wgpu::ComputePipelineDescriptor descriptor{};
    descriptor.compute.module = modules.at("CS_SeparableBlur.hlsl");
    descriptor.compute.entryPoint = "CS";
    auto accepted = std::make_shared<bool>(false);
    Wait(instance, device->CreateComputePipelineAsync(&descriptor, wgpu::CallbackMode::WaitAnyOnly,
      [accepted](wgpu::CreatePipelineAsyncStatus status, wgpu::ComputePipeline pipeline, wgpu::StringView message) {
        *accepted = status == wgpu::CreatePipelineAsyncStatus::Success && static_cast<bool>(pipeline);
        if (!*accepted) std::cerr << Message(message) << '\n';
      }));
    Require(*accepted, "Blur hardware compute pipeline rejected");
    std::cout << "Blur hardware compute pipeline PASS\n";
    if (numerics) {
      auto nativeAdapter = dawn::native::d3d::GetDXGIAdapter(adapter->Get());
      Require(static_cast<bool>(nativeAdapter), "Dawn DXGI adapter unavailable");
      DXGI_ADAPTER_DESC nativeInfo{};
      Require(SUCCEEDED(nativeAdapter->GetDesc(&nativeInfo)), "Dawn DXGI adapter description failed");
      std::cout << "Differential adapter LUID=" << nativeInfo.AdapterLuid.HighPart << ':' << nativeInfo.AdapterLuid.LowPart << '\n';
      CheckBlurNumerics(instance, *device, nativeAdapter.Get(), modules.at("CS_SeparableBlur.hlsl"));
      auto changed = artifacts.at("CS_SeparableBlur.hlsl").wgsl;
      const auto divisor = changed.find("/ 16.0");
      Require(divisor != std::string::npos, "Missing blur mutation site");
      changed.replace(divisor, 6, "/ 15.0");
      wgpu::ShaderSourceWGSL mutation{};
      mutation.code = changed.c_str();
      wgpu::ShaderModuleDescriptor mutationDesc{};
      mutationDesc.nextInChain = &mutation;
      auto mutatedModule = device->CreateShaderModule(&mutationDesc);
      bool detected = false;
      try { CheckBlurNumerics(instance, *device, nativeAdapter.Get(), mutatedModule); }
      catch (const std::runtime_error& error) {
        detected = std::string(error.what()).starts_with("Blur mismatch:");
        if (!detected) throw;
      }
      Require(detected, "Numeric tests failed to detect a changed blur divisor");
      std::cout << "Blur mutation detection PASS\n";
      CheckShaderFunctionNumerics(instance, *device, nativeAdapter.Get());
    }
  }
  device->Destroy();
  instance.ProcessEvents();
  Require(hardwareErrors.load() == 0, "Dawn reported validation errors or device loss");
}

t850::ShaderDiskCacheKey CacheKey(const ShaderRequest& request, const std::string& specialization = {}) {
  const auto signature = CompilerSignature() + ";layout=" + std::to_string(static_cast<int>(request.layout))
    + ";language=" + std::to_string(static_cast<int>(request.sourceLanguage))
    + ";specialization=" + specialization;
  const char* stage = request.stage == ShaderStage::Vertex ? "vertex" : request.stage == ShaderStage::Fragment ? "fragment" : "compute";
  return t850::ShaderDiskCache::MakeStageKey("webgpu", signature, request.keyBits, stage, request.entryPoint,
    request.name, request.defines + "\n" + request.source);
}

ShaderArtifact Compile(const ShaderRequest& request, bool expectedHit, const std::string& specialization = {}) {
  ShaderArtifact artifact;
  std::string diagnostic;
  Require(LoadOrTranslateShader(request, artifact, diagnostic, specialization), diagnostic);
  Require(artifact.cacheHit == expectedHit, request.name + ": unexpected cache state");
  Require(expectedHit ? artifact.translationMilliseconds == 0 : artifact.cacheStored, "Cache did not skip translation or store its result");
  return artifact;
}

// Compiles the native HLSL contract once so both the translated and direct-WGSL
// artifacts can be compared against the same reflection without compiling twice.
class NativeShaderContract {
public:
  explicit NativeShaderContract(const ShaderRequest& request) : name_(request.name), stage_(request.stage) {
    Microsoft::WRL::ComPtr<ID3DBlob> errors;
    const std::string source = request.defines + "\n" + request.source;
    const char* profile = stage_ == ShaderStage::Vertex ? "vs_5_0" : stage_ == ShaderStage::Fragment ? "ps_5_0" : "cs_5_0";
    const auto status = D3DCompile(source.data(), source.size(), name_.c_str(), nullptr, nullptr,
      request.entryPoint.c_str(), profile, D3DCOMPILE_ENABLE_STRICTNESS, 0, &bytecode_, &errors);
    Require(SUCCEEDED(status), errors ? std::string(static_cast<const char*>(errors->GetBufferPointer()), errors->GetBufferSize()) : "Native contract compile failed");
    Require(SUCCEEDED(D3DReflect(bytecode_->GetBufferPointer(), bytecode_->GetBufferSize(), IID_PPV_ARGS(&reflection_))), "Native contract reflection failed");
    Require(SUCCEEDED(reflection_->GetDesc(&desc_)), "Native shader description failed");
  }

  void Verify(const ShaderArtifact& wgsl) const {
    for (UINT index = 0; index < desc_.BoundResources; ++index) {
      D3D11_SHADER_INPUT_BIND_DESC binding{};
      Require(SUCCEEDED(reflection_->GetResourceBindingDesc(index, &binding)), "Native resource reflection failed");
      if (binding.Type != D3D_SIT_CBUFFER) {
        const bool sampler = binding.Type == D3D_SIT_SAMPLER;
        const bool storage = binding.Type == D3D_SIT_UAV_RWTYPED;
        Require(sampler || storage || binding.Type == D3D_SIT_TEXTURE, "Unsupported native resource in parity test");
        const uint32_t slot = binding.BindPoint + (sampler ? 32 : stage_ == ShaderStage::Compute ? (storage ? 2 : 1) : 0);
        const auto kind = sampler ? ResourceKind::Sampler : storage ? ResourceKind::WriteOnlyStorageTexture : ResourceKind::SampledTexture;
        const auto actual = std::find_if(wgsl.bindings.begin(), wgsl.bindings.end(), [slot, kind](const ShaderBinding& value) {
          return value.group == 0 && value.binding == slot && value.kind == kind;
        });
        Require(actual != wgsl.bindings.end(), name_ + ": native/WGSL resource binding mismatch: " + binding.Name);
        if (!sampler) {
          TextureDimension dimension = TextureDimension::None;
          switch (binding.Dimension) {
          case D3D_SRV_DIMENSION_TEXTURE1D: dimension = TextureDimension::D1; break;
          case D3D_SRV_DIMENSION_TEXTURE2D: dimension = TextureDimension::D2; break;
          case D3D_SRV_DIMENSION_TEXTURE2DARRAY: dimension = TextureDimension::D2Array; break;
          case D3D_SRV_DIMENSION_TEXTURE3D: dimension = TextureDimension::D3; break;
          case D3D_SRV_DIMENSION_TEXTURECUBE: dimension = TextureDimension::Cube; break;
          case D3D_SRV_DIMENSION_TEXTURECUBEARRAY: dimension = TextureDimension::CubeArray; break;
          default: throw std::runtime_error("Unsupported native texture dimension");
          }
          Require(actual->dimension == dimension, name_ + ": native/WGSL texture dimension mismatch: " + binding.Name);
          const auto sampledType = binding.ReturnType == D3D_RETURN_TYPE_UINT ? ShaderComponentType::Unsigned
            : binding.ReturnType == D3D_RETURN_TYPE_SINT ? ShaderComponentType::Signed : ShaderComponentType::Float;
          Require(actual->sampledType == sampledType, name_ + ": native/WGSL texture scalar type mismatch");
        } else {
          Require(actual->comparisonSampler == ((binding.uFlags & D3D_SIF_COMPARISON_SAMPLER) != 0), "Sampler comparison mode mismatch");
        }
        continue;
      }
      const uint32_t slot = binding.BindPoint + (stage_ == ShaderStage::Compute ? 0 : 64);
      const auto actual = std::find_if(wgsl.bindings.begin(), wgsl.bindings.end(),
        [slot](const ShaderBinding& value) { return value.group == 0 && value.binding == slot && value.kind == ResourceKind::UniformBuffer; });
      Require(actual != wgsl.bindings.end(), name_ + ": missing WGSL uniform buffer");
      auto* buffer = reflection_->GetConstantBufferByName(binding.Name);
      D3D11_SHADER_BUFFER_DESC bufferDesc{};
      Require(SUCCEEDED(buffer->GetDesc(&bufferDesc)) && bufferDesc.Size == actual->minimumBufferSize, name_ + ": native/WGSL buffer size mismatch");
      std::vector<uint32_t> offsets;
      for (UINT member = 0; member < bufferDesc.Variables; ++member) {
        D3D11_SHADER_VARIABLE_DESC variable{};
        Require(SUCCEEDED(buffer->GetVariableByIndex(member)->GetDesc(&variable)), "Native member reflection failed");
        offsets.push_back(variable.StartOffset);
      }
      Require(offsets == actual->uniformMemberOffsets, name_ + ": native/WGSL uniform offsets mismatch");
    }
    if (stage_ == ShaderStage::Fragment) {
      std::vector<ShaderLocation> targets;
      bool writesDepth = false;
      for (UINT index = 0; index < desc_.OutputParameters; ++index) {
        D3D11_SIGNATURE_PARAMETER_DESC output{};
        Require(SUCCEEDED(reflection_->GetOutputParameterDesc(index, &output)), "Native fragment output reflection failed");
        if (output.SystemValueType == D3D_NAME_DEPTH) { writesDepth = true; continue; }
        Require(output.SystemValueType == D3D_NAME_TARGET, "Unsupported fragment output semantic");
        const auto type = output.ComponentType == D3D_REGISTER_COMPONENT_UINT32 ? ShaderComponentType::Unsigned
          : output.ComponentType == D3D_REGISTER_COMPONENT_SINT32 ? ShaderComponentType::Signed : ShaderComponentType::Float;
        targets.push_back({output.SemanticIndex, static_cast<uint32_t>(std::popcount(static_cast<unsigned>(output.Mask))), type});
      }
      std::sort(targets.begin(), targets.end(), [](const auto& left, const auto& right) { return left.location < right.location; });
      Require(targets == wgsl.outputs && writesDepth == wgsl.writesDepth, name_ + ": native/WGSL fragment targets mismatch");
    }
  }

private:
  std::string name_;
  ShaderStage stage_;
  Microsoft::WRL::ComPtr<ID3DBlob> bytecode_;
  Microsoft::WRL::ComPtr<ID3D11ShaderReflection> reflection_;
  D3D11_SHADER_DESC desc_{};
};

void CheckNativeContract(const ShaderRequest& request, const ShaderArtifact& wgsl) {
  NativeShaderContract(request).Verify(wgsl);
}

// The shader probe translates each distinct preprocessed stage source once per process.
// Every entry still preprocesses its own source/defines (so a malformed define fails),
// and every entry still validates the cache-hit artifact's bindings, native contract and
// vertex/fragment interface. Preprocessing failure falls back to a unique raw key so the
// normal TranslateShader diagnostic is reported for that entry.
struct TranslationCache {
  std::map<std::string, ShaderArtifact> artifacts;
  size_t requests = 0;
  size_t translations = 0;
};

std::string CanonicalTranslationKey(const ShaderRequest& request, bool hlsl) {
  std::string defines = request.defines;
  if (hlsl) defines = "#define T850_SPIRV 1\n" + defines;
  std::ostringstream key;
  key << (hlsl ? 'H' : 'W') << '|' << static_cast<int>(request.stage) << '|'
      << static_cast<int>(request.layout) << '|' << request.entryPoint << '|' << request.name << '\n';
  std::string canonical;
  std::string diagnostic;
  if (t850::PreprocessShader(request.source, request.name, defines, canonical, diagnostic)) {
    key << "pre|" << canonical;
  } else {
    key << "raw|" << request.defines << '\n' << request.source;
  }
  return key.str();
}

ShaderArtifact TranslateCached(const ShaderRequest& request, bool hlsl, TranslationCache& cache) {
  ++cache.requests;
  const std::string key = CanonicalTranslationKey(request, hlsl);
  if (const auto found = cache.artifacts.find(key); found != cache.artifacts.end()) return found->second;
  ShaderArtifact artifact;
  std::string diagnostic;
  Require(TranslateShader(request, artifact, diagnostic), diagnostic);
  ++cache.translations;
  cache.artifacts.emplace(key, artifact);
  return artifact;
}

struct PartitionResult {
  size_t entries = 0;
  size_t stages = 0;
};

void PartitionRange(size_t total, unsigned index, unsigned count, size_t& begin, size_t& end) {
  Require(count >= 1 && count <= 64 && index >= 1 && index <= count, "Invalid partition part or count");
  begin = total * static_cast<size_t>(index - 1) / count;
  end = total * static_cast<size_t>(index) / count;
}

void WritePartitionResult(const std::filesystem::path& directory, const char* mode,
                          unsigned index, unsigned count, size_t entries, size_t stages, size_t total) {
  std::filesystem::create_directories(directory);
  std::ofstream out(directory / (std::string(mode) + "-result.txt"), std::ios::trunc);
  Require(static_cast<bool>(out), "Cannot write partition result for " + directory.string());
  out << "mode=" << mode << "\npart=" << index << "\nparts=" << count
      << "\nentries=" << entries << "\nstages=" << stages << "\ntotal=" << total << "\n";
  out.flush();
  Require(static_cast<bool>(out), "Cannot flush partition result for " + directory.string());
}

void RemovePartitionResult(const std::filesystem::path& directory, const char* mode) {
  // Each part clears only its own old result before doing any work, so a part
  // that fails or never runs cannot leave an earlier run's result for the Sum
  // test to accept. Other parts' files are untouched.
  const auto path = directory / (std::string(mode) + "-result.txt");
  std::error_code error;
  std::filesystem::create_directories(directory, error);
  if (error) throw std::runtime_error("Cannot create partition directory " + directory.string() + ": " + error.message());
  std::filesystem::remove(path, error);
  if (error && error != std::make_error_code(std::errc::no_such_file_or_directory))
    throw std::runtime_error("Cannot remove old partition result " + path.string() + ": " + error.message());
}

size_t ParsePartitionNumber(const std::string& text, const std::string& field, const std::string& path) {
  size_t used = 0;
  unsigned long long value = 0;
  try {
    value = std::stoull(text, &used);
  } catch (const std::exception&) {
    throw std::runtime_error("Invalid " + field + " in partition result " + path);
  }
  Require(used == text.size(), "Invalid " + field + " in partition result " + path);
  return static_cast<size_t>(value);
}

std::map<std::string, std::string> ReadPartitionResult(const std::filesystem::path& path, const std::string& expectedMode) {
  std::ifstream in(path);
  Require(static_cast<bool>(in), "Missing partition result: " + path.string());
  std::map<std::string, std::string> fields;
  std::string line;
  while (std::getline(in, line)) {
    const auto equals = line.find('=');
    Require(equals != std::string::npos && equals > 0, "Malformed partition result: " + path.string());
    fields[line.substr(0, equals)] = line.substr(equals + 1);
  }
  Require(fields.contains("mode") && fields["mode"] == expectedMode, "Partition mode mismatch in " + path.string());
  for (const char* required : {"part", "parts", "entries", "stages", "total"}) {
    Require(fields.count(required) != 0, std::string("Missing ") + required + " in partition result " + path.string());
  }
  return fields;
}

struct VertexPermutationTask {
  std::string family;
  std::string skin;
  unsigned variant = 0;
};

std::vector<VertexPermutationTask> BuildVertexPermutationTasks() {
  std::vector<VertexPermutationTask> tasks;
  for (const std::string family : {"VS_Mesh", "VS_W"}) {
    for (const std::string skin : {"", "USE_SKINNING", "USE_SKINNING_QT", "USE_SKINNING_TEXTURE"}) {
      if (family == "VS_W" && skin == "USE_SKINNING_TEXTURE") continue;
      for (unsigned variant = 0; variant < (family == "VS_Mesh" ? 256u : 1u); ++variant)
        tasks.push_back({family, skin, variant});
    }
  }
  return tasks;
}

PartitionResult CheckVertexPermutations(const std::filesystem::path& cacheDirectory,
                                        unsigned partIndex, unsigned partCount) {
  RemovePartitionResult(cacheDirectory, "permutations");
  const char* flags[]{"USE_NORMALS", "USE_TANGENTS", "USE_BINORMALS", "USE_TEXCOORD0", "USE_TEXCOORD1", "USE_TEXCOORD2", "USE_TEXCOORD3"};
  const auto tasks = BuildVertexPermutationTasks();
  size_t begin = 0;
  size_t end = 0;
  PartitionRange(tasks.size(), partIndex, partCount, begin, end);
  auto& locator = t850::ResourceLocator::Instance();
  std::string sources[2][2];
  for (unsigned familyIndex = 0; familyIndex < 2; ++familyIndex) {
    const std::string family = familyIndex == 0 ? "VS_Mesh" : "VS_W";
    Require(locator.ReadText(family + ".hlsl", sources[familyIndex][0]), "Missing vertex source");
    Require(locator.ReadText(family + ".wgsl", sources[familyIndex][1]), "Missing vertex WGSL");
  }
  unsigned count = 0;
  for (size_t taskIndex = begin; taskIndex < end; ++taskIndex) {
    const auto& task = tasks[taskIndex];
    const unsigned familyIndex = task.family == "VS_Mesh" ? 0 : 1;
    ShaderRequest native;
    native.name = task.family + ".hlsl";
    native.entryPoint = "VS";
    native.source = sources[familyIndex][0];
    ShaderRequest direct = native;
    direct.name = task.family + ".wgsl";
    direct.sourceLanguage = ShaderSourceLanguage::Wgsl;
    direct.source = sources[familyIndex][1];
    native.defines = task.skin.empty() ? "" : "#define " + task.skin + "\n";
    for (unsigned bit = 0; bit < 7; ++bit) if (task.variant & (1u << bit)) native.defines += std::string("#define ") + flags[bit] + "\n";
    if (task.variant & 128u) native.defines += "#define SHADOW_MAP_PASS\n";
    direct.defines = native.defines;
    ShaderArtifact expected;
    ShaderArtifact actual;
    std::string diagnostic;
    Require(TranslateShader(native, expected, diagnostic), diagnostic);
    Require(TranslateShader(direct, actual, diagnostic), diagnostic);
    const auto order = [](const ShaderBinding& left, const ShaderBinding& right) { return left.binding < right.binding; };
    std::sort(expected.bindings.begin(), expected.bindings.end(), order);
    std::sort(actual.bindings.begin(), actual.bindings.end(), order);
    Require(expected.bindings == actual.bindings, task.family + ": vertex permutation binding mismatch\n" + native.defines);
    Require(expected.inputs == actual.inputs && expected.outputs == actual.outputs, task.family + ": vertex location/type mismatch\n" + native.defines);
    CheckNativeContract(native, actual);
    ++count;
  }
  WritePartitionResult(cacheDirectory, "permutations", partIndex, partCount, count, count, tasks.size());
  std::cout << "Vertex permutation contracts PASS: part=" << partIndex << '/' << partCount
            << " entries=" << count << " stages=" << count << " totalEntries=" << tasks.size()
            << " (native HLSL + translated HLSL + direct WGSL)\n";
  return {count, count};
}

void CheckVertexPermutationsSum(const std::filesystem::path& root, unsigned partCount) {
  const auto tasks = BuildVertexPermutationTasks();
  size_t totalEntries = 0;
  size_t totalStages = 0;
  for (unsigned partIndex = 1; partIndex <= partCount; ++partIndex) {
    const auto path = root / ("part" + std::to_string(partIndex)) / "permutations-result.txt";
    const auto fields = ReadPartitionResult(path, "permutations");
    size_t begin = 0;
    size_t end = 0;
    PartitionRange(tasks.size(), partIndex, partCount, begin, end);
    const size_t expected = end - begin;
    Require(ParsePartitionNumber(fields.at("part"), "part", path.string()) == partIndex, "Partition index mismatch in " + path.string());
    Require(ParsePartitionNumber(fields.at("parts"), "parts", path.string()) == partCount, "Partition count mismatch in " + path.string());
    Require(ParsePartitionNumber(fields.at("total"), "total", path.string()) == tasks.size(), "Partition total mismatch in " + path.string());
    const size_t entries = ParsePartitionNumber(fields.at("entries"), "entries", path.string());
    const size_t stages = ParsePartitionNumber(fields.at("stages"), "stages", path.string());
    Require(entries == expected, "Partition entry count mismatch in " + path.string());
    Require(stages == expected, "Partition stage count mismatch in " + path.string());
    totalEntries += entries;
    totalStages += stages;
  }
  Require(totalEntries == tasks.size(), "Vertex permutation partitions do not cover every entry exactly once");
  Require(totalStages == tasks.size(), "Vertex permutation partition stage sum mismatch");
  std::cout << "Vertex permutation partition PASS: parts=" << partCount << " entries=" << totalEntries
            << " stages=" << totalStages << " totalEntries=" << tasks.size() << '\n';
}

RecordedInventory LoadRecordedInventory() {
  std::string json;
  Require(t850::ResourceLocator::Instance().ReadText("shader_permutations.json", json), "Missing permutation corpus");
  RecordedInventory inventory;
  Require(!glz::read<glz::opts{.error_on_unknown_keys = false}>(inventory, json), "Invalid permutation corpus");
  inventory.permutations.emplace("0xF000000000000001", RecordedPermutation{"VS_Quad.hlsl", "FS_Quad.hlsl", {"CASCADE_DEBUG_PASS"}});
  inventory.permutations.emplace("0xF000000000000002", RecordedPermutation{"VS_Quad.hlsl", "FS_Quad.hlsl", {"DEPTH_PRE_PASS"}});
  inventory.permutations.emplace("0xF000000000000003", RecordedPermutation{"VS_Mesh.hlsl", "FS_Mesh.hlsl", {"SIMPLE_COLOR"}});
  uint64_t environmentKey = 0xF000000000000004ull;
  for (const std::string pass : {"DEFERRED_PASS", "DEFERRED_LDR_PASS", "DEFERRED_LIGHT_VOLUME_PASS"}) {
    for (unsigned toggles = 0; toggles < 4; ++toggles) {
      RecordedPermutation permutation{"VS_Quad.hlsl", "FS_Quad.hlsl", {pass, "USE_TEXCOORD0", "NO_ENVIRONMENT"}};
      if (toggles & 1) permutation.defines.push_back("ENABLE_SHADOWS");
      if (toggles & 2) permutation.defines.push_back("ENABLE_SSAO");
      std::ostringstream key;
      key << std::hex << environmentKey++;
      inventory.permutations.emplace(key.str(), std::move(permutation));
    }
  }
  return inventory;
}

PartitionResult CheckRecordedPermutations(const std::filesystem::path& cacheDirectory,
                                          unsigned partIndex, unsigned partCount) {
  RemovePartitionResult(cacheDirectory, "corpus");
  const auto inventory = LoadRecordedInventory();
  const size_t totalEntries = inventory.permutations.size();
  size_t begin = 0;
  size_t end = 0;
  PartitionRange(totalEntries, partIndex, partCount, begin, end);
  TranslationCache translationCache;
  size_t entries = 0;
  size_t stages = 0;
  size_t entryIndex = 0;
  for (const auto& [key, permutation] : inventory.permutations) {
    if (entryIndex < begin || entryIndex >= end) {
      ++entryIndex;
      continue;
    }
    ++entryIndex;
    ShaderArtifact vertex;
    ShaderArtifact translatedVertex;
    for (const std::string name : {permutation.vertexShader, permutation.fragmentShader}) {
      ShaderRequest native;
      native.name = name;
      native.stage = name.starts_with("VS") ? ShaderStage::Vertex : ShaderStage::Fragment;
      native.entryPoint = native.stage == ShaderStage::Vertex ? "VS" : "FS";
      native.keyBits = std::stoull(key, nullptr, 16);
      for (const auto& define : permutation.defines) native.defines += "#define " + define + "\n";
      Require(t850::ResourceLocator::Instance().ReadText(name, native.source), "Missing corpus HLSL");
      ShaderRequest direct = native;
      direct.name = std::filesystem::path(name).replace_extension(".wgsl").string();
      direct.sourceLanguage = ShaderSourceLanguage::Wgsl;
      Require(t850::ResourceLocator::Instance().ReadText(direct.name, direct.source), "Missing corpus WGSL: " + direct.name);
      const ShaderArtifact translated = TranslateCached(native, true, translationCache);
      const ShaderArtifact artifact = TranslateCached(direct, false, translationCache);
      if (native.defines.find("#define NO_ENVIRONMENT\n") != std::string::npos) {
        for (const auto* result : {&translated, &artifact}) {
          for (const auto& binding : result->bindings) {
            const auto slot = binding.kind == ResourceKind::Sampler ? binding.binding - 32 : binding.binding;
            Require(slot != 6 && (slot < 10 || slot > 15), "No-environment variant retained an environment resource");
          }
        }
      }
      const NativeShaderContract contract(native);
      contract.Verify(translated);
      if (native.stage == ShaderStage::Vertex) translatedVertex = translated;
      else for (const auto& input : translated.inputs) {
        Require(std::find(translatedVertex.outputs.begin(), translatedVertex.outputs.end(), input) != translatedVertex.outputs.end(),
          key + ": translated vertex/fragment location type mismatch");
      }
      if (native.stage == ShaderStage::Vertex) vertex = artifact;
      else for (const auto& input : artifact.inputs) {
        Require(std::find(vertex.outputs.begin(), vertex.outputs.end(), input) != vertex.outputs.end(),
          key + ": vertex/fragment location type mismatch");
      }
      try { contract.Verify(artifact); }
      catch (const std::exception& error) { throw std::runtime_error(key + " " + native.defines + error.what()); }
      ++stages;
    }
    ++entries;
  }
  Require(stages == entries * 2, "Recorded permutation stage accounting mismatch");
  WritePartitionResult(cacheDirectory, "corpus", partIndex, partCount, entries, stages, totalEntries);
  std::cout << "Recorded permutation contracts PASS: part=" << partIndex << '/' << partCount
            << " entries=" << entries << " stages=" << stages << " totalEntries=" << totalEntries
            << " cacheRequests=" << translationCache.requests
            << " cacheTranslations=" << translationCache.translations
            << " (native HLSL + strict translated HLSL + strict direct WGSL)\n";
  return {entries, stages};
}

void CheckRecordedPermutationsSum(const std::filesystem::path& root, unsigned partCount) {
  const auto inventory = LoadRecordedInventory();
  const size_t totalEntries = inventory.permutations.size();
  size_t sumEntries = 0;
  size_t sumStages = 0;
  for (unsigned partIndex = 1; partIndex <= partCount; ++partIndex) {
    const auto path = root / ("part" + std::to_string(partIndex)) / "corpus-result.txt";
    const auto fields = ReadPartitionResult(path, "corpus");
    size_t begin = 0;
    size_t end = 0;
    PartitionRange(totalEntries, partIndex, partCount, begin, end);
    const size_t expected = end - begin;
    Require(ParsePartitionNumber(fields.at("part"), "part", path.string()) == partIndex, "Partition index mismatch in " + path.string());
    Require(ParsePartitionNumber(fields.at("parts"), "parts", path.string()) == partCount, "Partition count mismatch in " + path.string());
    Require(ParsePartitionNumber(fields.at("total"), "total", path.string()) == totalEntries, "Partition total mismatch in " + path.string());
    const size_t entries = ParsePartitionNumber(fields.at("entries"), "entries", path.string());
    const size_t stages = ParsePartitionNumber(fields.at("stages"), "stages", path.string());
    Require(entries == expected, "Partition entry count mismatch in " + path.string());
    Require(stages == expected * 2, "Partition stage count mismatch in " + path.string());
    sumEntries += entries;
    sumStages += stages;
  }
  Require(sumEntries == totalEntries, "Recorded permutation partitions do not cover every entry exactly once");
  Require(sumStages == totalEntries * 2, "Recorded permutation partition stage sum mismatch");
  std::cout << "Recorded permutation partition PASS: parts=" << partCount << " entries=" << sumEntries
            << " stages=" << sumStages << " totalEntries=" << totalEntries << '\n';
}

void CheckPartitionStaleResult(const std::filesystem::path& scratchRoot,
                               const std::filesystem::path& shaderDirectory) {
  // Write valid synthetic result files for every part, verify Sum accepts them,
  // then run a part that fails before writing its new result. The part must have
  // removed its old result first, so Sum must reject the stale set.
  const unsigned partCount = 2;
  const auto vertexTasks = BuildVertexPermutationTasks();
  const auto inventory = LoadRecordedInventory();
  const auto root = scratchRoot / "partition-stale";
  std::error_code error;
  std::filesystem::remove_all(root, error);
  Require(!error, "Cannot clean stale-result scratch " + root.string());
  std::filesystem::create_directories(root);

  const auto writeParts = [&](const char* mode, size_t total) {
    for (unsigned partIndex = 1; partIndex <= partCount; ++partIndex) {
      size_t begin = 0;
      size_t end = 0;
      PartitionRange(total, partIndex, partCount, begin, end);
      const size_t count = end - begin;
      const size_t stages = std::string(mode) == "corpus" ? count * 2 : count;
      WritePartitionResult(root / ("part" + std::to_string(partIndex)), mode,
                           partIndex, partCount, count, stages, total);
    }
  };
  const auto expectThrow = [](const char* label, const std::function<void()>& action) {
    bool threw = false;
    try { action(); } catch (const std::exception&) { threw = true; }
    Require(threw, std::string("Expected failure: ") + label);
  };

  auto& locator = t850::ResourceLocator::Instance();
  const auto missingShaders = root / "missing-shaders";
  std::filesystem::create_directories(missingShaders);

  writeParts("permutations", vertexTasks.size());
  CheckVertexPermutationsSum(root, partCount);
  locator.SetBasePath(missingShaders.string());
  expectThrow("vertex part", [&] { CheckVertexPermutations(root / "part2", 2, partCount); });
  locator.SetBasePath(shaderDirectory.string());
  expectThrow("vertex sum after failed part", [&] { CheckVertexPermutationsSum(root, partCount); });

  writeParts("corpus", inventory.permutations.size());
  CheckRecordedPermutationsSum(root, partCount);
  locator.SetBasePath(missingShaders.string());
  expectThrow("corpus part", [&] { CheckRecordedPermutations(root / "part2", 2, partCount); });
  locator.SetBasePath(shaderDirectory.string());
  expectThrow("corpus sum after failed part", [&] { CheckRecordedPermutationsSum(root, partCount); });

  std::cout << "Partition stale-result PASS: a failed part removes its old result before Sum\n";
}

void CheckCache(const ShaderRequest& request, const ShaderArtifact& cold) {
  auto warm = Compile(request, true);
  Require(warm.wgsl == cold.wgsl, "Cold/warm WGSL mismatch");
  const auto key = CacheKey(request);
  std::vector<uint8_t> bytes;
  Require(t850::ShaderDiskCache::LoadArtifact(key, "stage.wgsl.json", bytes), "Missing cache record");
  ProbeCacheRecord record;
  Require(!glz::read_json(record, std::string(bytes.begin(), bytes.end())), "Invalid stored cache JSON");
  for (const std::string fault : {"malformed", "checksum", "stale", "invalid-wgsl"}) {
    auto broken = record;
    if (fault == "checksum") broken.wgsl += "\n";
    if (fault == "stale") broken.sourceKey = "wrong-source-key";
    if (fault == "invalid-wgsl") {
      broken.wgsl = "this is not WGSL";
      broken.checksum = t850::ShaderDiskCache::ContentHash(broken.wgsl);
    }
    std::string json;
    Require(!glz::write_json(broken, json), "Cannot encode test cache record");
    if (fault == "malformed") json = "{";
    Require(t850::ShaderDiskCache::StoreArtifact(key, "stage.wgsl.json", json.data(), json.size()), "Cannot inject cache fault");
    Require(Compile(request, false).wgsl == cold.wgsl, "Cache repair changed WGSL");
  }
  auto changed = request;
  changed.source += "\n";
  Compile(changed, false);
  changed = request;
  changed.defines = "#define CACHE_TEST 1\n";
  Compile(changed, false);
  changed = request;
  changed.name += ".other-family";
  Compile(changed, false);
  changed = request;
  changed.keyBits ^= 1;
  Compile(changed, false);
  Compile(request, false, "different-tool-or-feature-signature");
  Require(Compile(request, true).wgsl == cold.wgsl, "Signature change damaged original cache");
  changed = request;
  changed.stage = request.stage == ShaderStage::Vertex ? ShaderStage::Fragment : ShaderStage::Vertex;
  Require(CacheKey(changed).sha1 != key.sha1, "Stage identity collision");
  changed = request;
  changed.entryPoint += "_different";
  Require(CacheKey(changed).sha1 != key.sha1, "Entry-point identity collision");
  changed = request;
  changed.source = "invalid HLSL";
  ShaderArtifact failed;
  std::string diagnostic;
  Require(!LoadOrTranslateShader(changed, failed, diagnostic), "Invalid source unexpectedly compiled");
  Require(diagnostic.find(request.name) != std::string::npos && diagnostic.find(request.entryPoint) != std::string::npos
    && diagnostic.find("key=0x") != std::string::npos, "Incomplete shader diagnostic");
}

constexpr const char* shaderFiles[]{"VS_tri.hlsl", "FS_tri.hlsl", "VS_Text.hlsl", "FS_Text.hlsl", "CS_SeparableBlur.hlsl",
  "VS.hlsl", "FS.hlsl", "VS_W.hlsl", "FS_W.hlsl", "VS_EditorLine.hlsl", "FS_EditorLine.hlsl", "FS_LineFlat.hlsl",
  "FS_WireMesh.hlsl", "VS_Quad.hlsl", "FS_Quad.hlsl", "VS_Mesh.hlsl", "FS_Mesh.hlsl"};

bool RunSelectedFlow(ShaderFlow flow, const std::string& selectedFile) {
  std::vector<std::string> files;
  if (selectedFile.empty()) files.assign(std::begin(shaderFiles), std::end(shaderFiles));
  else files.push_back(selectedFile);
  bool allSucceeded = true;
  for (const auto& name : files) {
    const auto filename = std::filesystem::path(name).filename().string();
    Require(filename.starts_with("VS") || filename.starts_with("FS") || filename.starts_with("CS"), "Expected VS, FS or CS shader file prefix");
    ShaderFileRequest request;
    request.name = name;
    request.flow = flow;
    request.stage = filename.starts_with("VS") ? ShaderStage::Vertex : filename.starts_with("FS") ? ShaderStage::Fragment : ShaderStage::Compute;
    request.entryPoint = request.stage == ShaderStage::Vertex ? "VS" : request.stage == ShaderStage::Fragment ? "FS" : "CS";
    if (request.stage == ShaderStage::Compute) request.layout = BindingLayout::BlurV1;
    ShaderArtifact artifact;
    ShaderFlowReport report;
    std::string diagnostic;
    const bool success = LoadShaderFiles(request, artifact, report, diagnostic);
    const char* actual = success ? (report.attempts.back().sourceLanguage == ShaderSourceLanguage::Wgsl ? "wgsl" : "spirv") : "none";
    std::cout << name << " requested=" << ShaderFlowName(report.requestedFlow) << " actual=" << actual
      << " success=" << success << " fallback=" << report.fallbackAttempted << " cacheHit=" << artifact.cacheHit
      << " totalMs=" << report.elapsedMilliseconds << " wgslBytes=" << artifact.wgsl.size() << '\n';
    for (const auto& attempt : report.attempts) {
      std::cout << "  source=" << attempt.sourceName << " success=" << attempt.succeeded << " cacheHit=" << attempt.cacheHit
        << " preparationMs=" << attempt.preparationMilliseconds << " attemptMs=" << attempt.elapsedMilliseconds << '\n';
    }
    if (!diagnostic.empty()) std::cerr << diagnostic << '\n';
    allSucceeded &= success;
  }
  return allSucceeded;
}

bool CheckComputeV1Shaders() {
  struct ExpectedShader {
    const char* name;
    uint32_t constantWords;
    std::array<uint32_t, 3> workgroupSize;
    size_t bindingCount;
    const char* defines = "";
  };
  constexpr ExpectedShader shaders[]{
    {"CS_Arithmetic.hlsl", 4, {64, 1, 1}, 2},
    {"CS_Arithmetic.hlsl", 4, {64, 1, 1}, 3, "#define COMPUTE_READ_INPUT 1\n"},
    {"CS_ImagePatternWrite.hlsl", 4, {8, 8, 1}, 2},
    {"CS_ImagePatternRead.hlsl", 4, {8, 8, 1}, 3},
    {"CS_Blur.hlsl", 32, {8, 8, 1}, 4},
    {"CS_Bright.hlsl", 8, {8, 8, 1}, 6},
    {"CS_GodRays.hlsl", 52, {8, 8, 1}, 6},
    {"CS_HDRComposite.hlsl", 8, {8, 8, 1}, 8},
    {"CS_TorchParticles.hlsl", 60, {8, 8, 1}, 3},
  };

  for (const ExpectedShader& expected : shaders) {
    ShaderFileRequest request;
    request.name = expected.name;
    request.stage = ShaderStage::Compute;
    request.layout = BindingLayout::ComputeV1;
    request.entryPoint = "CS";
    request.flow = ShaderFlow::Spirv;
    request.defines = expected.defines;

    ShaderArtifact artifact;
    ShaderFlowReport report;
    std::string diagnostic;
    Require(LoadShaderFiles(request, artifact, report, diagnostic), diagnostic);
    const auto constants = std::find_if(artifact.bindings.begin(), artifact.bindings.end(),
      [](const ShaderBinding& binding) {
        return binding.kind == ResourceKind::UniformBuffer && binding.group == 0 && binding.binding == 0;
      });
    Require(artifact.bindings.size() == expected.bindingCount,
            std::string(expected.name) + ": unexpected ComputeV1 binding count");
    Require(constants != artifact.bindings.end() &&
            constants->minimumBufferSize == expected.constantWords * sizeof(uint32_t),
            std::string(expected.name) + ": unexpected ComputeV1 constant layout");
    Require(artifact.workgroupSize == expected.workgroupSize,
            std::string(expected.name) + ": unexpected ComputeV1 workgroup size");
        {
          request.flow = ShaderFlow::Wgsl;
          ShaderArtifact direct;
          Require(LoadShaderFiles(request, direct, report, diagnostic), diagnostic);
          Require(report.attempts.size() == 1 && !report.fallbackAttempted &&
            report.attempts.front().sourceLanguage == ShaderSourceLanguage::Wgsl,
            "Strict compute WGSL flow fell back to HLSL");
          const auto bindingOrder = [](const ShaderBinding& left, const ShaderBinding& right) {
            return std::pair(left.group, left.binding) < std::pair(right.group, right.binding);
          };
          std::sort(direct.bindings.begin(), direct.bindings.end(), bindingOrder);
          std::sort(artifact.bindings.begin(), artifact.bindings.end(), bindingOrder);
          Require(direct.bindings == artifact.bindings && direct.workgroupSize == artifact.workgroupSize,
            std::string(expected.name) + ": compute WGSL/SPIR-V interface mismatch");
        }
  }
  std::cout << "ComputeV1 shader contracts PASS: " << std::size(shaders) << " variants, strict WGSL and HLSL/SPIR-V\n";
  return true;
}

void CheckShaderFlows() {
  auto& locator = t850::ResourceLocator::Instance();
  const auto fixtureRoot = std::filesystem::absolute(locator.GetCachePath()) / "flow-fixtures"
    / std::to_string(std::chrono::steady_clock::now().time_since_epoch().count());
  std::filesystem::create_directories(fixtureRoot);
  const auto stem = (fixtureRoot / "FS_flow").generic_string();
  const std::string direct = "@fragment fn FS() -> @location(0) vec4<f32> { return vec4<f32>(0.25); }\n";
  const std::string hlsl = "float4 FS() : SV_TARGET { return float4(0.75,0.75,0.75,0.75); }\n";
  const auto write = [&](const char* extension, const std::string& source) {
    Require(locator.WriteText(stem + extension, source), "Cannot write isolated flow fixture");
  };
  ShaderFileRequest request;
  request.stage = ShaderStage::Fragment;
  request.entryPoint = "FS";
  request.name = stem;
  ShaderArtifact artifact;
  ShaderFlowReport report;
  std::string diagnostic;
  const auto load = [&](bool expectedSuccess, unsigned attempts, ShaderSourceLanguage language, bool hit = false) {
    Require(LoadShaderFiles(request, artifact, report, diagnostic) == expectedSuccess, "Unexpected shader flow outcome: " + diagnostic);
    Require(report.requestedFlow == request.flow && report.attempts.size() == attempts, "Unexpected flow attempts");
    Require(report.fallbackAttempted == (attempts == 2), "Incorrect fallback report");
    if (attempts) {
      const auto& selected = report.attempts.back();
      Require(selected.sourceLanguage == language && selected.succeeded == expectedSuccess, "Incorrect actual flow report");
      Require(report.elapsedMilliseconds >= selected.elapsedMilliseconds && selected.elapsedMilliseconds >= 0, "Invalid flow timings");
      if (expectedSuccess) {
        Require(selected.cacheHit == hit && artifact.cacheHit == hit, "Flow cache isolation failed");
        Require(!hit || selected.preparationMilliseconds == 0, "Warm flow performed preparation");
      }
    }
    Require(expectedSuccess || artifact.wgsl.empty(), "Failed flow leaked a partial artifact");
  };
  write(".wgsl", direct);
  write(".hlsl", hlsl);
  Require(request.flow == ShaderFlow::Auto, "Default shader flow is not auto");
  // `auto` treats the HLSL as the source of truth and only falls back to the twin, so
  // the water shaders cannot silently render without the code the engine actually
  // ships. Strict `wgsl` keeps the twins selectable, and strict `spirv` forces HLSL.
  load(true, 1, ShaderSourceLanguage::Hlsl);
  const auto translatedWgsl = artifact.wgsl;
  load(true, 1, ShaderSourceLanguage::Hlsl, true);
  request.flow = ShaderFlow::Spirv;
  load(true, 1, ShaderSourceLanguage::Hlsl, true);
  Require(artifact.wgsl == translatedWgsl, "Forced SPIR-V did not reuse the HLSL translation");
  request.flow = ShaderFlow::Wgsl;
  load(true, 1, ShaderSourceLanguage::Wgsl);
  const auto directWgsl = artifact.wgsl;
  Require(directWgsl != translatedWgsl, "Strict WGSL flow reused the HLSL translation");
  load(true, 1, ShaderSourceLanguage::Wgsl, true);
  write(".wgsl", "invalid WGSL\n");
  request.flow = ShaderFlow::Auto;
  load(true, 1, ShaderSourceLanguage::Hlsl, true);
  Require(!report.fallbackAttempted && diagnostic.empty(), "Auto flow consulted the twin while the HLSL compiled");
  request.flow = ShaderFlow::Wgsl;
  load(false, 1, ShaderSourceLanguage::Wgsl);
  write(".hlsl", "invalid HLSL\n");
  write(".wgsl", direct);
  request.flow = ShaderFlow::Auto;
  load(true, 2, ShaderSourceLanguage::Wgsl, true);
  Require(report.attempts.front().sourceLanguage == ShaderSourceLanguage::Hlsl
    && !report.attempts.front().diagnostic.empty() && diagnostic.find("WGSL twin") != std::string::npos,
    "Fallback failure reason missing");
  request.flow = ShaderFlow::Spirv;
  load(false, 1, ShaderSourceLanguage::Hlsl);
  write(".wgsl", "invalid WGSL\n");
  request.flow = ShaderFlow::Auto;
  load(false, 2, ShaderSourceLanguage::Wgsl);
  Require(diagnostic.find(stem + ".wgsl") != std::string::npos && diagnostic.find(stem + ".hlsl") != std::string::npos,
    "Both failure diagnostics must be retained");
  write(".wgsl", direct);
  write(".hlsl", hlsl);
  load(true, 1, ShaderSourceLanguage::Hlsl, true);
  Require(!report.fallbackAttempted && diagnostic.empty(), "Recovered HLSL retained fallback state");
  std::filesystem::remove(stem + ".hlsl");
  load(true, 2, ShaderSourceLanguage::Wgsl, true);
  request.flow = ShaderFlow::Spirv;
  load(false, 1, ShaderSourceLanguage::Hlsl);
  write(".hlsl", hlsl);
  request.flow = ShaderFlow::Auto;
  load(true, 1, ShaderSourceLanguage::Hlsl, true);
  std::filesystem::remove(stem + ".wgsl");
  load(true, 1, ShaderSourceLanguage::Hlsl, true);
  write(".wgsl", direct);
  write(".hlsl", hlsl);
  request.name = stem + ".hlsl";
  load(true, 1, ShaderSourceLanguage::Hlsl, true);
  request.flow = ShaderFlow::Spirv;
  request.name = stem + ".wgsl";
  load(true, 1, ShaderSourceLanguage::Hlsl, true);
  request.defines = "#define FLOW_VARIANT 1\n";
  request.flow = ShaderFlow::Auto;
  load(true, 1, ShaderSourceLanguage::Hlsl);
  request.flow = ShaderFlow::Wgsl;
  load(true, 1, ShaderSourceLanguage::Wgsl);
  request.stage = ShaderStage::Compute;
  load(false, 0, ShaderSourceLanguage::Wgsl);
  request.stage = ShaderStage::Fragment;
  request.flow = static_cast<ShaderFlow>(999);
  load(false, 0, ShaderSourceLanguage::Wgsl);
  ShaderFlow parsed = ShaderFlow::Auto;
  for (const auto flow : {ShaderFlow::Auto, ShaderFlow::Wgsl, ShaderFlow::Spirv}) {
    Require(ParseShaderFlow(ShaderFlowName(flow), parsed) && parsed == flow, "Flow option round trip failed");
  }
  Require(!ParseShaderFlow("invalid", parsed) && parsed == ShaderFlow::Spirv, "Invalid option changed flow");
  std::filesystem::remove_all(fixtureRoot);
  std::cout << "Shader flow PASS: HLSL source of truth, strict overrides, fallback/recovery, diagnostics, cache isolation\n";
}

void CheckBindings(const std::string& name, const ShaderArtifact& artifact) {
  const auto& resources = artifact.bindings;
  if (name == "CS_SeparableBlur.hlsl") {
    bool constants = false;
    bool input = false;
    bool output = false;
    for (const auto& resource : resources) {
      if (resource.group != 0) throw std::runtime_error("Unexpected compute group");
      constants |= resource.binding == 0 && resource.kind == ResourceKind::UniformBuffer && resource.minimumBufferSize == 16
        && resource.uniformMemberOffsets == std::vector<uint32_t>{0, 4, 8, 12};
      input |= resource.binding == 1 && resource.kind == ResourceKind::SampledTexture;
      output |= resource.binding == 2 && resource.kind == ResourceKind::WriteOnlyStorageTexture && resource.storageRgba16Float;
    }
    if (resources.size() != 3 || !constants || !input || !output || artifact.workgroupSize != std::array<uint32_t, 3>{8, 8, 1})
      throw std::runtime_error("Compute binding/format/workgroup contract mismatch\n" + artifact.wgsl);
    return;
  }
  if (name == "VS_tri.hlsl" || name == "FS_tri.hlsl" || name == "VS_Text.hlsl") {
    if (!resources.empty()) throw std::runtime_error("Unexpected active resource");
    return;
  }
  if (name != "FS_Text.hlsl") return;
  bool texture = false;
  bool sampler = false;
  bool uniform = false;
  for (const auto& resource : resources) {
    std::cout << "  group=" << resource.group << " binding=" << resource.binding
          << " type=" << static_cast<unsigned>(resource.kind)
          << " minimumBufferSize=" << resource.minimumBufferSize << '\n';
    if (resource.group != 0) throw std::runtime_error("Unexpected bind group");
    texture |= resource.binding == 0 && resource.kind == ResourceKind::SampledTexture;
    sampler |= resource.binding == 32 && resource.kind == ResourceKind::Sampler;
    uniform |= resource.binding == 64 && resource.kind == ResourceKind::UniformBuffer && resource.minimumBufferSize == 16;
  }
  if (resources.size() != 3 || !texture || !sampler || !uniform)
    throw std::runtime_error("Text binding layout does not match t0/s0/b0 mapping");
}
}

unsigned ParseCliPart(const char* text, const char* what) {
  const std::string value = text ? text : "";
  size_t used = 0;
  unsigned long parsed = 0;
  try {
    parsed = std::stoul(value, &used);
  } catch (const std::exception&) {
    Require(false, std::string("Invalid ") + what + ": " + value);
  }
  Require(used == value.size() && parsed >= 1 && parsed <= 64,
          std::string("Invalid ") + what + " (expected 1..64): " + value);
  return static_cast<unsigned>(parsed);
}

int main(int argc, char** argv) {
  if (argc < 3 || argc > 6) {
    std::cerr << "Usage: DawnShaderProbe <shader-directory> <cache-root> [flow [auto|wgsl|spirv] [shader-file]]\n"
      << "       DawnShaderProbe <shader-directory> <cache-root> <test|cold|warm|gpu|flow-test|compute-v1>\n"
      << "       DawnShaderProbe <shader-directory> <cache-root> <permutations|corpus> [part count]\n"
      << "       DawnShaderProbe <shader-directory> <partition-root> <permutations-sum|corpus-sum> <count>\n"
      << "       DawnShaderProbe <shader-directory> <scratch-root> partition-stale-test\n";
    return 1;
  }
  int exitCode = 0;
  try {
    const std::string mode = argc >= 4 ? argv[3] : "flow";
    Require(mode == "test" || mode == "cold" || mode == "warm" || mode == "gpu" ||
            mode == "permutations" || mode == "corpus" || mode == "permutations-sum" || mode == "corpus-sum" ||
            mode == "partition-stale-test" ||
            mode == "flow-test" || mode == "compute-v1" || mode == "flow", "Invalid test mode");
    unsigned partIndex = 1;
    unsigned partCount = 1;
    if (mode == "permutations" || mode == "corpus") {
      Require(argc <= 6, "Permutation partition mode accepts optional <part> <count> arguments only");
      if (argc >= 5) partIndex = ParseCliPart(argv[4], "part index");
      if (argc >= 6) partCount = ParseCliPart(argv[5], "part count");
      Require(partIndex <= partCount, "Partition part index exceeds part count");
    } else if (mode == "permutations-sum" || mode == "corpus-sum") {
      Require(argc == 5, "Partition sum mode requires only <part-count>");
      partCount = ParseCliPart(argv[4], "part count");
    } else if (mode == "partition-stale-test") {
      Require(argc == 4, "partition-stale-test accepts no extra arguments");
    } else {
      Require(mode == "flow" || argc <= 4, "Only flow mode accepts a flow and optional shader file");
    }
    auto cacheRoot = std::filesystem::path(argv[2]);
    if (mode == "test" || mode == "gpu") cacheRoot /= std::to_string(std::chrono::steady_clock::now().time_since_epoch().count());
    t850::ResourceLocator::Instance().SetBasePath(argv[1]);
    t850::ResourceLocator::Instance().SetCachePath(cacheRoot);
    if (mode == "flow") {
      ShaderFlow flow = ShaderFlow::Auto;
      Require(argc < 5 || ParseShaderFlow(argv[4], flow), "Invalid shader flow: expected auto, wgsl or spirv");
      return RunSelectedFlow(flow, argc == 6 ? argv[5] : "") ? 0 : 1;
    }
    if (mode == "flow-test") {
      CheckShaderFlows();
      return 0;
    }
    if (mode == "compute-v1") {
      return CheckComputeV1Shaders() ? 0 : 1;
    }
    if (mode == "permutations") {
      CheckVertexPermutations(cacheRoot, partIndex, partCount);
      return 0;
    }
    if (mode == "permutations-sum") {
      CheckVertexPermutationsSum(cacheRoot, partCount);
      return 0;
    }
    if (mode == "corpus") {
      CheckRecordedPermutations(cacheRoot, partIndex, partCount);
      return 0;
    }
    if (mode == "corpus-sum") {
      CheckRecordedPermutationsSum(cacheRoot, partCount);
      return 0;
    }
    if (mode == "partition-stale-test") {
      CheckPartitionStaleResult(cacheRoot, std::filesystem::path(argv[1]));
      return 0;
    }
    Require(t850::ShaderDiskCache::ContentHash("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d", "Cache digest known-answer failure");
    std::map<std::string, ShaderArtifact> artifacts;
    std::map<std::string, ShaderArtifact> directArtifacts;
    for (const std::string name : shaderFiles) {
      const bool vertex = name.starts_with("VS");
      const auto start = std::chrono::steady_clock::now();
      ShaderRequest request;
      request.name = name;
      Require(t850::ResourceLocator::Instance().ReadText(name, request.source), "Missing canonical shader: " + name);
      request.stage = vertex ? ShaderStage::Vertex : ShaderStage::Fragment;
      request.entryPoint = vertex ? "VS" : "FS";
      if (name.starts_with("CS_")) {
        request.stage = ShaderStage::Compute;
        request.layout = BindingLayout::BlurV1;
        request.entryPoint = "CS";
        if (mode == "test" || mode == "gpu") CheckNativeBlur(request);
      }
      auto artifact = Compile(request, mode == "warm");
      CheckBindings(name, artifact);
      if (mode == "test") CheckCache(request, artifact);
      auto directRequest = request;
      directRequest.name = std::filesystem::path(name).replace_extension(".wgsl").string();
      directRequest.sourceLanguage = ShaderSourceLanguage::Wgsl;
      Require(t850::ResourceLocator::Instance().ReadText(directRequest.name, directRequest.source), "Missing handwritten WGSL: " + directRequest.name);
      auto direct = Compile(directRequest, mode == "warm");
      CheckBindings(name, direct);
      auto expectedBindings = artifact.bindings;
      auto actualBindings = direct.bindings;
      const auto order = [](const ShaderBinding& left, const ShaderBinding& right) { return left.binding < right.binding; };
      std::sort(expectedBindings.begin(), expectedBindings.end(), order);
      std::sort(actualBindings.begin(), actualBindings.end(), order);
      Require(expectedBindings == actualBindings && artifact.workgroupSize == direct.workgroupSize, name + ": HLSL/WGSL reflection mismatch");
      if (mode == "test") CheckNativeContract(request, direct);
      if (mode == "test") CheckCache(directRequest, direct);
      directArtifacts.emplace(name, std::move(direct));
      const auto elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
      const auto& reported = directArtifacts.at(name);
      std::cout << directRequest.name << " PASS: mode=" << mode << " hit=" << reported.cacheHit << " wgslBytes=" << reported.wgsl.size()
        << " preparationMs=" << reported.translationMilliseconds
                << " elapsedMs=" << elapsed << '\n';
      artifacts.emplace(name, std::move(artifact));
    }
    if (mode == "gpu") {
      std::cout << "HLSL-derived pipelines:\n";
      CheckHardware(artifacts);
      std::cout << "Handwritten WGSL pipelines:\n";
      CheckHardware(directArtifacts, true);
    }
  } catch (const std::exception& error) {
    std::cerr << "Shader probe failed: " << error.what() << '\n';
    exitCode = 1;
  }
  return exitCode;
}