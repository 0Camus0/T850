/*********************************************************
* T850 Engine — Metal Backend
*
* MetalShaderTranslator.h: HLSL -> SPIR-V (glslang) -> MSL (SPIRV-Cross, Metal3
* argument buffers) translation and reflection for the native Metal backend.
*
* The output MSL targets Apple GPUs (macOS, Metal 3 argument buffers, MSL 3.0):
* every stage takes one `constant spvDescriptorSetBuffer0& spvDescriptorSet0
* [[buffer(0)]]` argument whose members are described by `StageResult::args`.
*********************************************************/

#ifndef T800_METAL_SHADER_TRANSLATOR_H
#define T800_METAL_SHADER_TRANSLATOR_H

#include <array>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace t850 {
namespace metal {

enum class ArgKind : uint32_t {
  Unknown = 0,
  UniformBuffer,     // constant T* (cbuffer / UBO)             -> MTLDataTypePointer, read-only
  ReadOnlyBuffer,    // const device T* (SRV structured buffer)  -> MTLDataTypePointer, read
  ReadWriteBuffer,   // device T* (UAV structured buffer)        -> MTLDataTypePointer, read/write
  Texture,           // texture2d/cube<T>                        -> MTLDataTypeTexture
  Sampler,           // sampler                                  -> MTLDataTypeSampler
};

struct ArgMember {
  uint32_t id = 0;               // [[id(n)]] value in spvDescriptorSetBuffer0
  ArgKind kind = ArgKind::Unknown;
  std::string name;              // MSL member name ("tex0", "tex0Smplr", "m_26", "DepthBits", ...)
  uint32_t binding = 0;          // SPIR-V Binding decoration (graphics UBOs are shifted by +32)
  uint32_t spirvVariableId = 0;  // SPIR-V result id of the variable that produced the member
  bool isCube = false;           // texture member: texturecube
  uint8_t textureDimension = 0;  // Texture only: 0 = 2D, 1 = Cube, 2 = 3D
  bool depthCompare = false;     // sampler/depth texture with Dref comparison
  bool writeAccess = false;      // device pointer / texture with write access
  uint32_t uniformSize = 0;      // UniformBuffer: byte size from reflection (0 if unknown)
  std::string pairedTexture;     // Sampler: name of the Texture member it samples (name minus "Smplr")
  bool hlslSamplerRegister = false; // Native graphics Sampler: binding is the HLSL sampler register sN
};

struct VertexInput {
  uint32_t location = 0;         // [[attribute(location)]]
  uint32_t components = 4;       // 1..4 -> MTLVertexFormat Float..Float4
  uint32_t offset = 0;           // accumulated byte offset in the interleaved vertex buffer
  std::string name;              // MSL attribute variable name
};

struct StageResult {
  bool valid = false;
  std::string msl;               // complete MSL source for this stage
  std::string entryPoint;        // MSL function name ("VS", "FS", "CS" or main entry)
  uint32_t setBufferIndex = 0;   // [[buffer(n)]] index of the spvDescriptorSetBuffer0 argument
  std::vector<ArgMember> args;   // members of spvDescriptorSetBuffer0 in MSL declaration order
  std::vector<VertexInput> inputs; // VS only: [[stage_in]] attributes
  uint32_t vertexStride = 0;     // VS only: accumulated input bytes
  bool usesStageIn = false;
  bool usesDepthCompare = false;
  std::array<uint32_t, 3> localSize{}; // compute only: threadgroup size
  std::string debugName;
};

struct GraphicsResult {
  StageResult vs;
  StageResult fs;
};

// Translate a vertex+fragment HLSL pair. The HLSL strings are complete sources: the
// caller has already prepended its #define permutation header (ShaderBase::CreateShader
// does this before calling CreateShaderAPI). Uses the same glslang configuration as
// VulkanShader.cpp (HLSL frontend, auto-map bindings/locations, Spv1.0) and shifts UBO
// bindings by +32 (SPIRVReflection::ShiftUBOBindings) exactly like VulkanShader.
// Returns false and fills *error (when non-null) on any parse/link/translation failure.
bool TranslateGraphicsShader(const std::string& vsHlsl, const std::string& fsHlsl,
                             const std::string& vsName, const std::string& fsName,
                             GraphicsResult& out, std::string* error);

// Translate a compute kernel. `defines` are emitted as "#define <define>" lines after
// "#define T850_VULKAN 1" / "#define T850_SPIRV 1", exactly like VulkanCompute.cpp.
// `entryPoint` is the HLSL entry function name (usually "CS").
bool TranslateComputeShader(const std::string& hlsl, const std::string& entryPoint,
                            const std::vector<std::string>& defines,
                            const std::string& debugName,
                            StageResult& out, std::string* error);

// ── Native Metal (.metal) parsing + preprocessing ─────────────────────────────

// Reads an included shader path (exactly as written between the quotes, e.g.
// "include/FS_MeshCommon.inc") and returns the file text in `out`.
using NativeIncludeReader = std::function<bool(const std::string& path, std::string& out)>;

// Preprocess a native .metal source: strips the required `#include <metal_stdlib>` line,
// expands double-quoted `#include "include/...inc"` lines recursively through `readInclude`
// (paths relative to the Shaders asset root, include-once, depth limit 16, cycle checks),
// prepends "#define T850_METAL 1" and the engine defines (same "#define ...\n" string the
// HLSL path uses), runs t850::PreprocessShader (simplecpp) and re-emits
// "#include <metal_stdlib>\n" + preprocessed text. Rejects #pragma and other #include forms.
bool PreprocessNativeMetal(const std::string& source, const std::string& name,
                           const std::string& defines, std::string& output,
                           std::string& diagnostic,
                           const NativeIncludeReader& readInclude = {});

// Parse the raw `// T850-THREADGROUP: X Y Z` comment from a native compute source.
bool ParseNativeThreadgroup(const std::string& rawSource, std::array<uint32_t, 3>& localSize,
                            std::string* error);

// Parse preprocessed native MSL for a VS/FS pair (no #ifdefs left in the text).
// Fills StageResult for both stages: valid, msl (= input text), entryPoint, setBufferIndex,
// args (graphics binding: uboN -> 32+N, texN/smpN/roN/rwN -> N; ids dense 0..K-1;
// native graphics samplers set hlslSamplerRegister with smpN = HLSL sampler register sN),
// inputs/vertexStride/usesStageIn (VS stage_in struct), usesDepthCompare.
bool ParseNativeGraphicsStages(const std::string& vsMsl, const std::string& fsMsl,
                               const std::string& vsName, const std::string& fsName,
                               GraphicsResult& out, std::string* error);

// Parse preprocessed native MSL for a compute kernel. Binding = name suffix N for all kinds
// (no graphics +32 UBO offset); localSize = passed value; entryPoint from the kernel signature;
// setBufferIndex from [[buffer(n)]].
bool ParseNativeComputeStage(const std::string& msl, const std::string& name,
                             const std::array<uint32_t, 3>& localSize,
                             StageResult& out, std::string* error);

} // namespace metal
} // namespace t850

#endif // T800_METAL_SHADER_TRANSLATOR_H
