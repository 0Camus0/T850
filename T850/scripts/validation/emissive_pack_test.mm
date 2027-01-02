// Emissive packing test for the ios GBuffer COLOR4 (RGBA8 + shared exponent).
//
// Uses the real Assets/Shaders/include/GBufferEmissive.inc, concatenated
// verbatim into the test MSL (no copy of the helpers lives in this file), and
// compiles it with the engine's Metal options: MTLLanguageVersion3_0 and the
// default fast math (fastMathEnabled defaults to YES and is NOT disabled,
// matching MetalDriver::CompileMSLLibrary / MetalCompute).
//
// Build and run (from the T850/ source root):
//   xcrun clang++ -std=c++17 -fobjc-arc -framework Metal -framework Foundation \
//     scripts/validation/emissive_pack_test.mm -o build/metal-port/emissive_pack_test
//   ./build/metal-port/emissive_pack_test
//   ./build/metal-port/emissive_pack_test --root /path/to/T850
//
// --root is the T850 source root (the directory containing Assets/). When
// omitted it is derived from __FILE__ (scripts/validation -> T850 root),
// with the current directory as a fallback. Exit code is nonzero on any
// failure and a PASS summary is printed on success.

#import <Metal/Metal.h>
#import <Foundation/Foundation.h>

#include <array>
#include <mach-o/dyld.h>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
#include <set>
#include <sstream>
#include <string>
#include <vector>

namespace {

using Float3 = std::array<float, 3>;
using Bytes4 = std::array<uint8_t, 4>;

struct TestInput {
  Float3 value;
  std::string label;
  int desiredE = -1;        // exponent E (alpha byte) this input must encode to
  bool hasPowerE = false;   // scalar 2^powerE, for the monotonicity check
  int powerE = 0;
};

uint32_t FloatBits(float v) {
  uint32_t bits = 0;
  std::memcpy(&bits, &v, sizeof(bits));
  return bits;
}

float FloatFromBits(uint32_t bits) {
  float v = 0.0f;
  std::memcpy(&v, &bits, sizeof(v));
  return v;
}

// ---- CPU reference: same formula as GBufferEmissive.inc, in float ----

bool CpuIsNan(float v) { return (FloatBits(v) & 0x7fffffffu) > 0x7f800000u; }

float CpuClampEmissive(float v) {
  return CpuIsNan(v) ? 0.0f : std::clamp(v, 0.0f, 65504.0f);
}

Bytes4 CpuEncodeBytes(Float3 c) {
  Float3 clamped = {CpuClampEmissive(c[0]), CpuClampEmissive(c[1]), CpuClampEmissive(c[2])};
  const float m = std::max(clamped[0], std::max(clamped[1], clamped[2]));
  if (!(m > 0.0f)) return {0, 0, 0, 0};
  const float e = std::clamp(std::ceil(std::log2(m)), -63.0f, 16.0f);
  Bytes4 out{};
  for (int i = 0; i < 3; ++i) {
    const float mi = std::clamp(
        std::floor(clamped[i] * std::exp2(-e) * 255.0f + 0.5f), 0.0f, 255.0f);
    out[i] = static_cast<uint8_t>(mi);  // mi is integer-valued
  }
  out[3] = static_cast<uint8_t>(e + 64.0f);  // E in 1..80
  return out;
}

// Same encode, but with the encoder exponent forced. Used to accept the
// binade-boundary alternative: fast-math log2(nextafter(2^e)) may round to
// just above e (ceil -> e+1, brightest byte 128) while the host log2 rounds
// to exactly e (brightest byte 255). Both decode within 1/255 of the input.
Bytes4 CpuEncodeBytesWithExponent(Float3 c, int forcedE) {
  Float3 clamped = {CpuClampEmissive(c[0]), CpuClampEmissive(c[1]), CpuClampEmissive(c[2])};
  const float m = std::max(clamped[0], std::max(clamped[1], clamped[2]));
  if (!(m > 0.0f)) return {0, 0, 0, 0};
  const float e = static_cast<float>(forcedE - 64);
  Bytes4 out{};
  for (int i = 0; i < 3; ++i) {
    const float mi = std::clamp(
        std::floor(clamped[i] * std::exp2(-e) * 255.0f + 0.5f), 0.0f, 255.0f);
    out[i] = static_cast<uint8_t>(mi);
  }
  out[3] = static_cast<uint8_t>(forcedE);
  return out;
}

Float3 CpuDecodeBytes(const Bytes4& p) {
  const int exponent = std::min<int>(p[3], 80);
  if (exponent <= 0) return {0.0f, 0.0f, 0.0f};
  const float scale = std::exp2(static_cast<float>(exponent - 64));
  Float3 out{};
  for (int i = 0; i < 3; ++i)
    out[i] = (static_cast<float>(p[i]) / 255.0f) * scale;
  return out;
}

// ---- Input generation ----

void AddScalar(std::vector<TestInput>& inputs, float v, const std::string& label) {
  inputs.push_back(TestInput{{v, v, v}, label, -1, false, 0});
}

void AddSingle(std::vector<TestInput>& inputs, float r, const std::string& label) {
  inputs.push_back(TestInput{{r, 0.0f, 0.0f}, label, -1, false, 0});
}

void AddMixed(std::vector<TestInput>& inputs, Float3 v, const std::string& label) {
  inputs.push_back(TestInput{v, label, -1, false, 0});
}

uint64_t SplitMix64(uint64_t& state) {
  state += 0x9e3779b97f4a7c15ull;
  uint64_t z = state;
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ull;
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebull;
  return z ^ (z >> 31);
}

double RandomUniform01(uint64_t& state) {
  return static_cast<double>(SplitMix64(state) >> 11) * (1.0 / 9007199254740992.0);
}

std::vector<TestInput> BuildInputs() {
  std::vector<TestInput> inputs;
  const float nan = std::numeric_limits<float>::quiet_NaN();
  const float inf = std::numeric_limits<float>::infinity();
  const float negNan = FloatFromBits(0xffc00000u);  // negative quiet NaN
  const float nanPayload = FloatFromBits(0x7fc00001u);

  // Specials and scalar range.
  AddScalar(inputs, 0.0f, "0");
  AddScalar(inputs, -0.0f, "-0");
  AddScalar(inputs, -1.0f, "-1");
  AddScalar(inputs, -inf, "-inf");
  AddScalar(inputs, inf, "+inf");
  AddScalar(inputs, nan, "NaN");
  AddScalar(inputs, negNan, "negative-NaN");
  AddScalar(inputs, nanPayload, "NaN-payload");
  AddScalar(inputs, 1e-20f, "1e-20");
  AddSingle(inputs, std::ldexp(1.0f, -63), "2^-63 (r only)");
  AddScalar(inputs, std::ldexp(1.0f, -63), "2^-63");
  AddScalar(inputs, 1e-6f, "1e-6");
  AddScalar(inputs, 0.001f, "0.001");
  AddScalar(inputs, 0.25f, "0.25");
  AddScalar(inputs, 0.5f, "0.5");
  AddScalar(inputs, 1.0f, "1");
  AddScalar(inputs, 2.0f, "2");
  AddScalar(inputs, 3.5f, "3.5");
  AddScalar(inputs, 16.0f, "16");
  AddScalar(inputs, 100.0f, "100");
  AddScalar(inputs, 1000.0f, "1000");
  AddScalar(inputs, 65504.0f, "65504");
  AddScalar(inputs, 65505.0f, "65505");
  AddScalar(inputs, 65536.0f, "65536");
  AddScalar(inputs, 1e6f, "1e6");
  AddScalar(inputs, 1e20f, "1e20");
  AddScalar(inputs, -65504.0f, "-65504");
  AddSingle(inputs, std::ldexp(1.0f, -63) * 0.5f, "0.5*2^-63 (below writable binade)");
  AddSingle(inputs, std::ldexp(1.0f, -126), "2^-126 (smallest normal)");

  // Every power of two and the value just above it, for every writable e.
  for (int e = -63; e <= 16; ++e) {
    const float p = std::ldexp(1.0f, e);
    TestInput exact{{p, p, p}, "2^" + std::to_string(e), -1, true, e};
    inputs.push_back(exact);
    const float above = std::nextafter(p, inf);
    AddScalar(inputs, above, "nextafter(2^" + std::to_string(e) + ", +inf)");
    const float below = std::nextafter(p, -inf);
    AddScalar(inputs, below, "nextafter(2^" + std::to_string(e) + ", -inf)");
  }

  // Every writable exponent E = 1..80, via 0.75 * 2^(E-64): log2 is
  // e - 0.415, so ceil(log2) == e even if fast-math log2 is slightly off,
  // unlike an exact power which sits on the ceil() boundary.
  for (int e = -63; e <= 16; ++e) {
    TestInput in;
    in.value = {std::ldexp(0.75f, e), 0.0f, 0.0f};
    in.label = "exponent E=" + std::to_string(e + 64);
    in.desiredE = e + 64;
    inputs.push_back(in);
  }

  // Mixed channels.
  AddMixed(inputs, {1000.0f, 1e-3f, 1e-5f}, "mixed (1000, 1e-3, 1e-5)");
  AddMixed(inputs, {1e-5f, 1000.0f, 1e-3f}, "mixed (1e-5, 1000, 1e-3)");
  AddMixed(inputs, {1e-3f, 1e-5f, 1000.0f}, "mixed (1e-3, 1e-5, 1000)");
  AddMixed(inputs, {0.0f, 65504.0f, nan}, "mixed (0, 65504, NaN)");
  AddMixed(inputs, {negNan, 1000.0f, 0.25f}, "mixed (negative-NaN, 1000, 0.25)");
  AddMixed(inputs, {nan, 0.0f, -1.0f}, "mixed (NaN, 0, -1)");
  AddMixed(inputs, {-inf, 1.0f, 2.0f}, "mixed (-inf, 1, 2)");
  AddMixed(inputs, {1.0f, inf, 0.5f}, "mixed (1, +inf, 0.5)");
  AddMixed(inputs, {65504.0f, 65505.0f, 1e20f}, "mixed (65504, 65505, 1e20)");
  AddMixed(inputs, {0.5f, 2.0f, 16.0f}, "mixed (0.5, 2, 16)");
  AddMixed(inputs, {16.0f, 2.0f, 0.5f}, "mixed (16, 2, 0.5)");
  AddMixed(inputs, {1e20f, 1e-20f, 1.0f}, "mixed (1e20, 1e-20, 1)");
  AddMixed(inputs, {1e-20f, 1.0f, 1e20f}, "mixed (1e-20, 1, 1e20)");
  AddMixed(inputs, {std::ldexp(1.0f, -63), 1.0f, 65504.0f}, "mixed (2^-63, 1, 65504)");
  AddMixed(inputs, {65504.0f, std::ldexp(1.0f, -63), 1.0f}, "mixed (65504, 2^-63, 1)");
  AddMixed(inputs, {0.001f, 0.002f, 0.003f}, "mixed (0.001, 0.002, 0.003)");
  AddMixed(inputs, {999.9f, 0.001f, 12345.678f}, "mixed (999.9, 0.001, 12345.678)");
  AddMixed(inputs, {1.0f, 1e-6f, 1e-20f}, "mixed (1, 1e-6, 1e-20)");
  AddMixed(inputs, {1e-20f, 1e-6f, 1.0f}, "mixed (1e-20, 1e-6, 1)");
  AddMixed(inputs, {0.0f, 0.0f, 0.0f}, "mixed (0, 0, 0)");
  AddMixed(inputs, {0.0f, 0.0f, 1.0f}, "mixed (0, 0, 1)");
  AddMixed(inputs, {1.0f, 0.0f, 0.0f}, "mixed (1, 0, 0)");
  AddMixed(inputs, {0.0f, 1.0f, 0.0f}, "mixed (0, 1, 0)");

  // Deterministic random positive HDR triples.
  uint64_t rng = 0x544850373530ull;  // "T850"
  for (int i = 0; i < 128; ++i) {
    TestInput in;
    in.label = "random HDR #" + std::to_string(i);
    for (int c = 0; c < 3; ++c) {
      const double mantissa = 0.5 + RandomUniform01(rng) * 1.5;  // [0.5, 2)
      const int lo = (i < 32) ? -63 : -30;
      const int exponent = lo + static_cast<int>(RandomUniform01(rng) * static_cast<double>(16 - lo + 1));
      in.value[c] = std::ldexp(static_cast<float>(mantissa), exponent);
    }
    inputs.push_back(in);
  }
  return inputs;
}

std::filesystem::path FindInclude(const std::string& rootArg, std::vector<std::filesystem::path>* searched) {
  std::vector<std::filesystem::path> roots;
  if (!rootArg.empty()) {
    roots.push_back(rootArg);
    roots.push_back(std::filesystem::path(rootArg) / "T850");
  } else {
    std::error_code ec;
    std::filesystem::path fromFile = std::filesystem::absolute(std::filesystem::path(__FILE__), ec);
    if (!ec) {
      // .../T850/scripts/validation/emissive_pack_test.mm -> .../T850
      fromFile = fromFile.parent_path().parent_path().parent_path();
      roots.push_back(fromFile);
    }
    // Executable location: the documented build puts the binary at
    // T850/build/metal-port/emissive_pack_test, so parent/parent is the
    // T850 root regardless of the working directory.
    char exePath[4096];
    uint32_t exeSize = sizeof(exePath);
    if (_NSGetExecutablePath(exePath, &exeSize) == 0) {
      std::filesystem::path exeDir = std::filesystem::path(exePath).parent_path();
      roots.push_back(exeDir);
      roots.push_back(exeDir.parent_path());
      roots.push_back(exeDir.parent_path().parent_path());
    }
    roots.push_back(std::filesystem::current_path());
    roots.push_back(std::filesystem::current_path() / "T850");
  }
  for (const auto& root : roots) {
    const std::filesystem::path candidate =
        root / "Assets" / "Shaders" / "include" / "GBufferEmissive.inc";
    if (searched) searched->push_back(candidate);
    if (std::filesystem::is_regular_file(candidate)) return candidate;
  }
  return {};
}

std::string ReadFile(const std::filesystem::path& path) {
  std::ifstream in(path, std::ios::binary);
  std::ostringstream ss;
  ss << in.rdbuf();
  return ss.str();
}

id<MTLTexture> MakeRgba8Texture(id<MTLDevice> device, NSUInteger width, NSUInteger height) {
  MTLTextureDescriptor* desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                   width:width
                                                                                  height:height
                                                                               mipmapped:NO];
  desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
  desc.storageMode = MTLStorageModeShared;
  return [device newTextureWithDescriptor:desc];
}

id<MTLBuffer> MakeSharedBuffer(id<MTLDevice> device, const void* bytes, NSUInteger length) {
  return [device newBufferWithBytes:bytes length:length options:MTLResourceStorageModeShared];
}

void DispatchKernel(id<MTLCommandQueue> queue, id<MTLComputePipelineState> pso,
                    id<MTLTexture> texture, id<MTLBuffer> buffer0, id<MTLBuffer> countBuffer,
                    uint32_t count) {
  id<MTLCommandBuffer> cmd = [queue commandBuffer];
  id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
  [enc setComputePipelineState:pso];
  if (buffer0) [enc setBuffer:buffer0 offset:0 atIndex:0];
  [enc setBuffer:countBuffer offset:0 atIndex:1];
  if (texture) [enc setTexture:texture atIndex:0];
  const NSUInteger group = 128;
  MTLSize groups = MTLSizeMake(static_cast<NSUInteger>((count + group - 1) / group), 1, 1);
  MTLSize threads = MTLSizeMake(group, 1, 1);
  [enc dispatchThreadgroups:groups threadsPerThreadgroup:threads];
  [enc endEncoding];
  [cmd commit];
  [cmd waitUntilCompleted];
  if (cmd.status != MTLCommandBufferStatusCompleted) {
    std::cerr << "FAIL: command buffer status " << (int)cmd.status << "\n";
    std::exit(1);
  }
}

std::vector<uint8_t> ReadTextureBytes(id<MTLDevice> device, id<MTLCommandQueue> queue,
                                      id<MTLTexture> texture) {
  const NSUInteger w = texture.width;
  const NSUInteger h = texture.height;
  std::vector<uint8_t> bytes(w * h * 4, 0);
  // Keep the destination buffer alive until after waitUntilCompleted: a
  // temporary buffer expression is not reliably retained by the encoder.
  id<MTLBuffer> destination = [device newBufferWithLength:bytes.size() options:MTLResourceStorageModeShared];
  id<MTLCommandBuffer> cmd = [queue commandBuffer];
  id<MTLBlitCommandEncoder> enc = [cmd blitCommandEncoder];
  MTLOrigin origin = {0, 0, 0};
  MTLSize region = MTLSizeMake(w, h, 1);
  [enc copyFromTexture:texture
           sourceSlice:0
           sourceLevel:0
           sourceOrigin:origin
           sourceSize:region
              toBuffer:destination
      destinationOffset:0
      destinationBytesPerRow:w * 4
      destinationBytesPerImage:w * h * 4];
  [enc endEncoding];
  [cmd commit];
  [cmd waitUntilCompleted];
  if (cmd.status != MTLCommandBufferStatusCompleted) {
    std::cerr << "FAIL: readback command buffer status " << (int)cmd.status << "\n";
    std::exit(1);
  }
  std::memcpy(bytes.data(), destination.contents, bytes.size());
  return bytes;
}

}  // namespace

int main(int argc, const char* argv[]) {
  std::string rootArg;
  for (int i = 1; i < argc; ++i) {
    std::string arg = argv[i];
    if (arg == "--help") {
      std::cout << "Usage: " << argv[0] << " [--root T850-source-root]\n";
      return 0;
    } else if (arg == "--root" && i + 1 < argc) {
      rootArg = argv[++i];
    } else if (arg.rfind("--root=", 0) == 0) {
      rootArg = arg.substr(7);
    } else {
      std::cerr << "FAIL: unknown argument: " << arg << "\n";
      return 1;
    }
  }

  std::vector<std::filesystem::path> searched;
  const std::filesystem::path incPath = FindInclude(rootArg, &searched);
  if (incPath.empty()) {
    std::cerr << "FAIL: GBufferEmissive.inc not found; searched:\n";
    for (const auto& p : searched) std::cerr << "  " << p.string() << "\n";
    std::cerr << "Pass --root <T850 source root> (the directory containing Assets/).\n";
    return 1;
  }
  const std::string inc = ReadFile(incPath);
  for (const char* needle : {"T850EncodeEmissive", "T850DecodeEmissive", "T850IsNan", "as_type<uint>"}) {
    if (inc.find(needle) == std::string::npos) {
      std::cerr << "FAIL: real include " << incPath.string() << " is missing " << needle << "\n";
      return 1;
    }
  }
  std::cout << "Using real include: " << incPath.string() << " (" << inc.size() << " bytes)\n";

  // Build the test MSL by concatenating the real include verbatim.
  std::string msl = "#include <metal_stdlib>\nusing namespace metal;\n\n";
  msl += inc;
  msl += R"MSL(

kernel void t850_pack_emissive(device const float4* inputs [[buffer(0)]],
                               texture2d<float, access::write> out [[texture(0)]],
                               constant uint& count [[buffer(1)]],
                               uint gid [[thread_position_in_grid]]) {
    if (gid >= count) return;
    // float4, not float3: MSL arrays of float3 are stride-16 (padded to
    // float4 alignment), so a host array<float,3> would shift every texel.
    out.write(T850EncodeEmissive(inputs[gid].xyz), uint2(gid, 0u));
}

kernel void t850_decode_emissive(texture2d<float, access::read> packed [[texture(0)]],
                                 device float4* out [[buffer(0)]],
                                 constant uint& count [[buffer(1)]],
                                 uint gid [[thread_position_in_grid]]) {
    if (gid >= count) return;
    float3 decoded = T850DecodeEmissive(packed.read(uint2(gid, 0u)));
    out[gid] = float4(decoded, 0.0f);
}
)MSL";
  if (msl.find("T850EncodeEmissive") == std::string::npos ||
      msl.find("T850DecodeEmissive") == std::string::npos) {
    std::cerr << "FAIL: generated MSL does not use the engine include helpers\n";
    return 1;
  }

  const std::vector<TestInput> inputs = BuildInputs();
  const uint32_t count = static_cast<uint32_t>(inputs.size());

  id<MTLDevice> device = MTLCreateSystemDefaultDevice();
  if (!device) {
    std::cerr << "FAIL: no default Metal device\n";
    return 1;
  }
  std::cout << "Device: " << [[device name] UTF8String] << "\n";

  // Engine compiler options: language 3.0, fast math left at its default
  // (YES) -- do not disable it, so a fast-math-optimized NaN check is
  // exercised exactly as in MetalDriver::CompileMSLLibrary.
  MTLCompileOptions* options = [MTLCompileOptions new];
  options.languageVersion = MTLLanguageVersion3_0;
  std::cout << "Compile options: languageVersion=MTLLanguageVersion3_0 "
               "fastMathEnabled(default, not disabled)="
            << (options.fastMathEnabled ? "YES" : "NO") << "\n";

  NSError* error = nil;
  id<MTLLibrary> library =
      [device newLibraryWithSource:[NSString stringWithUTF8String:msl.c_str()] options:options error:&error];
  if (!library) {
    std::filesystem::path dump = std::filesystem::temp_directory_path() / "emissive_pack_test_fail.msl";
    std::ofstream(dump) << msl;
    std::cerr << "FAIL: MSL compile: " << (error ? [[error localizedDescription] UTF8String] : "unknown")
              << " (source: " << dump.string() << ")\n";
    return 1;
  }
  id<MTLFunction> packFn = [library newFunctionWithName:@"t850_pack_emissive"];
  id<MTLFunction> decodeFn = [library newFunctionWithName:@"t850_decode_emissive"];
  if (!packFn || !decodeFn) {
    std::cerr << "FAIL: pack/decode kernel not found in compiled library\n";
    return 1;
  }
  id<MTLComputePipelineState> packPso = [device newComputePipelineStateWithFunction:packFn error:&error];
  id<MTLComputePipelineState> decodePso = [device newComputePipelineStateWithFunction:decodeFn error:&error];
  if (!packPso || !decodePso) {
    std::cerr << "FAIL: pipeline state: " << (error ? [[error localizedDescription] UTF8String] : "unknown") << "\n";
    return 1;
  }
  id<MTLCommandQueue> queue = [device newCommandQueue];
  if (!queue) {
    std::cerr << "FAIL: no command queue\n";
    return 1;
  }

  // Inputs / decoded outputs as float4 arrays (stride 16, matching MSL).
  using Float4 = std::array<float, 4>;
  std::vector<Float4> inputData(count);
  for (uint32_t i = 0; i < count; ++i) {
    inputData[i] = {inputs[i].value[0], inputs[i].value[1], inputs[i].value[2], 0.0f};
  }
  std::vector<Float4> decodedData(count, {0.0f, 0.0f, 0.0f, 0.0f});
  const uint32_t countValue = count;
  id<MTLBuffer> inputBuffer = MakeSharedBuffer(device, inputData.data(), inputData.size() * sizeof(inputData[0]));
  id<MTLBuffer> decodedBuffer = MakeSharedBuffer(device, decodedData.data(), decodedData.size() * sizeof(decodedData[0]));
  id<MTLBuffer> countBuffer = MakeSharedBuffer(device, &countValue, sizeof(countValue));

  id<MTLTexture> packedTexture = MakeRgba8Texture(device, count, 1);
  if (!packedTexture) {
    std::cerr << "FAIL: could not create RGBA8Unorm packed texture\n";
    return 1;
  }
  DispatchKernel(queue, packPso, packedTexture, inputBuffer, countBuffer, count);
  const std::vector<uint8_t> packedBytes = ReadTextureBytes(device, queue, packedTexture);
  DispatchKernel(queue, decodePso, packedTexture, decodedBuffer, countBuffer, count);
  std::memcpy(decodedData.data(), decodedBuffer.contents, decodedData.size() * sizeof(decodedData[0]));
  if (std::getenv("EMISSIVE_DEBUG")) {
    for (uint32_t i = 0; i < count && i < 24; ++i) {
      std::cout << "debug[" << i << "] " << inputs[i].label
                << " in=(" << inputs[i].value[0] << "," << inputs[i].value[1] << "," << inputs[i].value[2]
                << ") packed=(" << static_cast<int>(packedBytes[i * 4 + 0]) << ","
                << static_cast<int>(packedBytes[i * 4 + 1]) << "," << static_cast<int>(packedBytes[i * 4 + 2])
                << "," << static_cast<int>(packedBytes[i * 4 + 3]) << ")"
                << " decoded=(" << decodedData[i][0] << "," << decodedData[i][1] << "," << decodedData[i][2]
                << ")\n";
    }
  }

  std::vector<std::string> failures;
  auto fail = [&](const std::string& msg) {
    if (failures.size() < 100) failures.push_back(msg);
    else if (failures.size() == 100) failures.push_back("... (further failures truncated)");
  };

  std::set<int> seenExponents;
  for (uint32_t i = 0; i < count; ++i) {
    const TestInput& in = inputs[i];
    const Float3 decoded = {decodedData[i][0], decodedData[i][1], decodedData[i][2]};
    const Bytes4 packed = {packedBytes[i * 4 + 0], packedBytes[i * 4 + 1],
                           packedBytes[i * 4 + 2], packedBytes[i * 4 + 3]};

    for (int c = 0; c < 3; ++c) {
      if (!std::isfinite(decoded[c]))
        fail(in.label + ": decoded channel " + std::to_string(c) + " is not finite");
      if (decoded[c] < 0.0f || decoded[c] > 65536.0f)
        fail(in.label + ": decoded channel " + std::to_string(c) + " out of [0, 65536]: " +
             std::to_string(decoded[c]));
      if ((CpuIsNan(in.value[c]) || in.value[c] <= 0.0f) && decoded[c] != 0.0f)
        fail(in.label + ": 0/negative/-inf/NaN channel " + std::to_string(c) +
             " must decode exactly zero, got " + std::to_string(decoded[c]));
      if ((std::isinf(in.value[c]) && in.value[c] > 0.0f) || in.value[c] > 65504.0f) {
        if (decoded[c] < 65280.0f || decoded[c] > 65536.0f)
          fail(in.label + ": +inf/>65504 channel " + std::to_string(c) + " must clamp to max, got " +
               std::to_string(decoded[c]));
      }
    }

    Float3 clamped{};
    for (int c = 0; c < 3; ++c) clamped[c] = CpuClampEmissive(in.value[c]);
    const float clampedMax = std::max(clamped[0], std::max(clamped[1], clamped[2]));

    if (clampedMax == 0.0f) {
      for (int b = 0; b < 4; ++b)
        if (packed[b] != 0) fail(in.label + ": zero input must pack to all-zero bytes");
      for (int c = 0; c < 3; ++c)
        if (decoded[c] != 0.0f) fail(in.label + ": zero input must decode exactly zero");
    } else {
      if (packed[3] == 0) fail(in.label + ": positive input packed with exponent byte 0");
      const int e = static_cast<int>(packed[3]) - 64;
      const double scale = std::pow(2.0, e);
      const double bound = 0.5 * scale / 255.0;
      const double tol = bound + 1e-4 * scale + 1e-30;
      for (int c = 0; c < 3; ++c) {
        const double diff = std::fabs(static_cast<double>(decoded[c]) - static_cast<double>(clamped[c]));
        if (diff > tol)
          fail(in.label + ": channel " + std::to_string(c) + " abs error " + std::to_string(diff) +
               " exceeds 0.5*2^" + std::to_string(e) + "/255 bound " + std::to_string(bound));
      }
      if (clampedMax >= std::ldexp(1.0, -63)) {
        int brightest = 0;
        for (int c = 1; c < 3; ++c)
          if (clamped[c] > clamped[brightest]) brightest = c;
        const double rel =
            std::fabs(static_cast<double>(decoded[brightest]) - static_cast<double>(clamped[brightest])) /
            static_cast<double>(clampedMax);
        if (rel > 1.0 / 255.0 + 1e-6)
          fail(in.label + ": brightest channel relative error " + std::to_string(rel) + " exceeds 1/255");
      }
      // GPU decode vs CPU decode of the exact bytes the GPU stored.
      const Float3 cpuDecoded = CpuDecodeBytes(packed);
      for (int c = 0; c < 3; ++c) {
        if (cpuDecoded[c] == 0.0f && decoded[c] != 0.0f)
          fail(in.label + ": GPU decode nonzero where CPU decode of stored bytes is zero");
        else if (cpuDecoded[c] != 0.0f &&
                 std::fabs(static_cast<double>(decoded[c]) - static_cast<double>(cpuDecoded[c])) >
                     1e-4 * std::fabs(static_cast<double>(cpuDecoded[c])) + 1e-30)
          fail(in.label + ": GPU decode disagrees with CPU decode of stored bytes, channel " +
               std::to_string(c));
      }
      // Packed bytes vs CPU reference encode, allowing the adjacent-binade
      // encoding at a power-of-two boundary (see CpuEncodeBytesWithExponent).
      const Bytes4 cpuPacked = CpuEncodeBytes(in.value);
      const Bytes4 altPacked = CpuEncodeBytesWithExponent(in.value, static_cast<int>(packed[3]));
      if (cpuPacked != packed && altPacked != packed)
        fail(in.label + ": packed bytes (" + std::to_string(packed[0]) + "," + std::to_string(packed[1]) +
             "," + std::to_string(packed[2]) + "," + std::to_string(packed[3]) + ") differ from CPU reference (" +
             std::to_string(cpuPacked[0]) + "," + std::to_string(cpuPacked[1]) + "," +
             std::to_string(cpuPacked[2]) + "," + std::to_string(cpuPacked[3]) + ") and its binade alternative");
    }

    if (in.desiredE != -1) {
      seenExponents.insert(static_cast<int>(packed[3]));
      if (static_cast<int>(packed[3]) != in.desiredE)
        fail(in.label + ": expected exponent byte " + std::to_string(in.desiredE) + ", got " +
             std::to_string(static_cast<int>(packed[3])));
      if (!(decoded[0] > 0.0f))
        fail(in.label + ": exponent case must decode to a positive value");
    }
  }

  // NaN detection must cover both signs.
  bool sawPositiveNan = false, sawNegativeNan = false;
  for (const auto& in : inputs) {
    if (FloatBits(in.value[0]) == 0x7fc00000u) sawPositiveNan = true;
    if (FloatBits(in.value[0]) == 0xffc00000u) sawNegativeNan = true;
  }
  if (!sawPositiveNan || !sawNegativeNan) fail("inputs must include both a positive and a negative NaN");

  // Every writable exponent E = 1..80 must be reachable.
  if (seenExponents.size() != 80) {
    std::ostringstream msg;
    msg << "reachable exponents: " << seenExponents.size() << " (expected 80)";
    fail(msg.str());
  } else {
    for (int expected = 1; expected <= 80; ++expected)
      if (!seenExponents.count(expected)) fail("exponent E=" + std::to_string(expected) + " not reachable");
  }

  // Decoded scalar powers of two are monotonic in e.
  float previous = 0.0f;
  bool firstPower = true;
  for (uint32_t i = 0; i < count; ++i) {
    if (!inputs[i].hasPowerE) continue;
    if (!firstPower && decodedData[i][0] < previous)
      fail(inputs[i].label + ": decoded powers of two are not monotonic");
    previous = decodedData[i][0];
    firstPower = false;
  }

  // Cleared RGBA8 COLOR4 target: render-pass clear to (0,0,0,0), then
  // decode through the same .read() path. Every pixel must be exactly zero.
  constexpr NSUInteger kClearWidth = 16;
  id<MTLTexture> clearedTexture = MakeRgba8Texture(device, kClearWidth, 1);
  if (!clearedTexture) {
    fail("could not create cleared RGBA8 texture");
  } else {
    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = clearedTexture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> cmd = [queue commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:pass];
    [enc endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    if (cmd.status != MTLCommandBufferStatusCompleted) fail("clear command buffer did not complete");

    std::vector<Float4> clearedDecoded(kClearWidth, {0.0f, 0.0f, 0.0f, 0.0f});
    const uint32_t clearCount = static_cast<uint32_t>(kClearWidth);
    id<MTLBuffer> clearedBuffer =
        MakeSharedBuffer(device, clearedDecoded.data(), clearedDecoded.size() * sizeof(clearedDecoded[0]));
    id<MTLBuffer> clearCountBuffer =
        MakeSharedBuffer(device, &clearCount, sizeof(clearCount));
    DispatchKernel(queue, decodePso, clearedTexture, clearedBuffer, clearCountBuffer, clearCount);
    std::memcpy(clearedDecoded.data(), clearedBuffer.contents,
                clearedDecoded.size() * sizeof(clearedDecoded[0]));
    for (uint32_t i = 0; i < clearCount; ++i) {
      for (int c = 0; c < 3; ++c)
        if (clearedDecoded[i][c] != 0.0f)
          fail("cleared pixel " + std::to_string(i) + " channel " + std::to_string(c) +
               " decoded to " + std::to_string(clearedDecoded[i][c]) + ", expected exactly 0");
    }
    const std::vector<uint8_t> clearBytes = ReadTextureBytes(device, queue, clearedTexture);
    for (uint8_t b : clearBytes)
      if (b != 0) {
        fail("cleared RGBA8 texture contains a nonzero byte");
        break;
      }
  }

  if (!failures.empty()) {
    std::cerr << "FAIL: " << failures.size() << " failure(s) over " << count << " inputs:\n";
    for (const auto& f : failures) std::cerr << "  - " << f << "\n";
    return 1;
  }
  std::cout << "PASS: emissive packing over " << count << " inputs, 80/80 exponents (E=1..80), "
            << "powers 2^-63..2^16 and nextafter above/below each, NaN (incl. negative NaN), "
            << "+/-inf, 65504 clamp, cleared RGBA8 target decodes exactly zero\n";
  return 0;
}
