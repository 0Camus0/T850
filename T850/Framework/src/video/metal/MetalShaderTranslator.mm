/*********************************************************
* T850 Engine — Metal Backend
*
* MetalShaderTranslator.mm: HLSL -> SPIR-V (glslang HLSL frontend, same
* configuration as VulkanShader/VulkanCompute) -> MSL (SPIRV-Cross CompilerMSL,
* Metal 3 argument buffers) plus reflection into ArgMember / VertexInput.
*
* Generated MSL shape (verified with Apple's Metal compiler):
*   struct spvDescriptorSetBuffer0 {
*       texture2d<float> tex0 [[id(0)]];
*       sampler tex0Smplr [[id(1)]];
*       constant MeshMaterialCB_t* m_768 [[id(6)]];
*       device DepthBits_t* DepthBits [[id(1)]];
*   };
*   fragment FS_out FS(FS_in in [[stage_in]],
*                      constant spvDescriptorSetBuffer0& spvDescriptorSet0 [[buffer(0)]], ...)
*********************************************************/

#include <pch.h>
#include <video/metal/MetalShaderTranslator.h>
#include <video/BaseDriver.h>
#include <utils/Log.h>
#include <utils/SPIRVReflection.h>
#include <utils/ShaderPreprocessor.h>

#if !defined(T850_METAL_NATIVE_ONLY)
#include <glslang/Public/ResourceLimits.h>
#include <glslang/Public/ShaderLang.h>
#include <glslang/SPIRV/GlslangToSpv.h>

#include <spirv_cross/spirv_msl.hpp>
#endif

#include <algorithm>
#include <cctype>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace t850 {
namespace metal {
namespace {

// ══════════════════════════════════════════════════════
//  Small string helpers
// ══════════════════════════════════════════════════════

std::string Trim(const std::string& s) {
  size_t begin = 0;
  while (begin < s.size() && std::isspace(static_cast<unsigned char>(s[begin]))) ++begin;
  size_t end = s.size();
  while (end > begin && std::isspace(static_cast<unsigned char>(s[end - 1]))) --end;
  return s.substr(begin, end - begin);
}

bool StartsWith(const std::string& s, const char* prefix) {
  const size_t n = std::strlen(prefix);
  return s.size() >= n && s.compare(0, n, prefix) == 0;
}

bool EndsWith(const std::string& s, const char* suffix) {
  const size_t n = std::strlen(suffix);
  return s.size() >= n && s.compare(s.size() - n, n, suffix) == 0;
}

bool Contains(const std::string& s, const char* sub) {
  return s.find(sub) != std::string::npos;
}

std::vector<std::string> SplitWhitespace(const std::string& s) {
  std::vector<std::string> out;
  size_t i = 0;
  while (i < s.size()) {
    while (i < s.size() && std::isspace(static_cast<unsigned char>(s[i]))) ++i;
    size_t start = i;
    while (i < s.size() && !std::isspace(static_cast<unsigned char>(s[i]))) ++i;
    if (i > start) out.push_back(s.substr(start, i - start));
  }
  return out;
}

bool ParseUint(const std::string& s, size_t& pos, uint32_t& value) {
  size_t start = pos;
  uint64_t v = 0;
  while (pos < s.size() && std::isdigit(static_cast<unsigned char>(s[pos]))) {
    v = v * 10 + static_cast<uint64_t>(s[pos] - '0');
    if (v > 0xFFFFFFFFull) return false;
    ++pos;
  }
  if (pos == start) return false;
  value = static_cast<uint32_t>(v);
  return true;
}

void SetError(std::string* error, const std::string& message) {
  if (error) *error = message;
}

#if !defined(T850_METAL_NATIVE_ONLY)
// ══════════════════════════════════════════════════════
//  glslang: HLSL -> SPIR-V
// ══════════════════════════════════════════════════════

bool CompileHlslToSpirv(const std::string& source, EShLanguage stage, const char* entryPoint,
                        bool samplerTransform, const std::string& debugName,
                        std::vector<uint32_t>& spirv, std::string& error) {
  static std::once_flag initFlag;
  std::call_once(initFlag, [] { glslang::InitializeProcess(); });

  const char* src = source.c_str();
  const EShMessages messages = static_cast<EShMessages>(
      EShMsgDefault | EShMsgSpvRules | EShMsgVulkanRules | EShMsgReadHlsl);
  const char* debug = debugName.empty() ? entryPoint : debugName.c_str();

  glslang::TShader shader(stage);
  shader.setStrings(&src, 1);
  shader.setEntryPoint(entryPoint);
  shader.setSourceEntryPoint(entryPoint);
  shader.setEnvInput(glslang::EShSourceHlsl, stage, glslang::EShClientVulkan, 100);
  shader.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_0);
  shader.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_0);
  shader.setAutoMapBindings(true);
  shader.setAutoMapLocations(true);
  if (samplerTransform)
    shader.setTextureSamplerTransformMode(EShTexSampTransUpgradeTextureRemoveSampler);

  if (!shader.parse(GetDefaultResources(), 100, false, messages)) {
    error = std::string("glslang parse failed: ") + shader.getInfoLog();
    T8_LOG_ERROR("[Metal] Shader parse failed (%s): %s", debug, shader.getInfoLog());
    return false;
  }

  glslang::TProgram program;
  program.addShader(&shader);
  if (!program.link(messages)) {
    error = std::string("glslang link failed: ") + program.getInfoLog();
    T8_LOG_ERROR("[Metal] Program link failed (%s): %s", debug, program.getInfoLog());
    return false;
  }

  const glslang::TIntermediate* intermediate = program.getIntermediate(stage);
  if (!intermediate) {
    error = "glslang produced no intermediate";
    return false;
  }
  std::vector<unsigned int> generated;
  glslang::GlslangToSpv(*intermediate, generated);
  if (generated.empty()) {
    error = "glslang produced empty SPIR-V";
    return false;
  }
  spirv.assign(generated.begin(), generated.end());
  return true;
}

// ══════════════════════════════════════════════════════
//  SPIR-V helpers
// ══════════════════════════════════════════════════════

// OpExecutionMode LocalSize (same decode as VulkanCompute.cpp).
bool ReadLocalSize(const std::vector<uint32_t>& spirv, std::array<uint32_t, 3>& threadGroupSize) {
  constexpr uint16_t kOpExecutionMode = 16;
  constexpr uint32_t kExecutionModeLocalSize = 17;
  for (size_t word = 5; word < spirv.size();) {
    const uint16_t opcode = static_cast<uint16_t>(spirv[word] & 0xffffu);
    const uint16_t wordCount = static_cast<uint16_t>(spirv[word] >> 16u);
    if (!wordCount || word + wordCount > spirv.size()) return false;
    if (opcode == kOpExecutionMode && wordCount >= 6 && spirv[word + 2] == kExecutionModeLocalSize) {
      threadGroupSize = {spirv[word + 3], spirv[word + 4], spirv[word + 5]};
      return threadGroupSize[0] && threadGroupSize[1] && threadGroupSize[2];
    }
    word += wordCount;
  }
  return false;
}

// Rename SPIR-V OpName of every type id (OpType* 19..39) to "<name>_t".
// SPIRV-Cross reuses one MSL struct per element type and names it after the first
// SSBO variable; without the suffix Metal rejects `struct Positions` + member
// `Positions`. Rebuilds the module because the literal length changes.
void RenameTypeNames(std::vector<uint32_t>& spirv) {
  if (spirv.size() < 5) return;
  std::unordered_set<uint32_t> typeIds;
  for (size_t i = 5; i < spirv.size();) {
    const uint16_t opcode = static_cast<uint16_t>(spirv[i] & 0xffffu);
    const uint16_t wordCount = static_cast<uint16_t>(spirv[i] >> 16u);
    if (!wordCount || i + wordCount > spirv.size()) break;
    if (opcode >= 19 && opcode <= 39 && wordCount >= 2) typeIds.insert(spirv[i + 1]);
    i += wordCount;
  }
  if (typeIds.empty()) return;

  std::vector<uint32_t> out(spirv.begin(), spirv.begin() + 5);
  out.reserve(spirv.size() + 64);
  for (size_t i = 5; i < spirv.size();) {
    const uint16_t opcode = static_cast<uint16_t>(spirv[i] & 0xffffu);
    const uint16_t wordCount = static_cast<uint16_t>(spirv[i] >> 16u);
    if (!wordCount || i + wordCount > spirv.size()) break;
    if (opcode == 5 /* OpName */ && wordCount >= 3 && typeIds.count(spirv[i + 1])) {
      const char* p = reinterpret_cast<const char*>(&spirv[i + 2]);
      const size_t maxBytes = static_cast<size_t>(wordCount - 2) * 4;
      size_t len = 0;
      while (len < maxBytes && p[len]) ++len;
      std::string name(p, len);
      name += "_t";
      const size_t nameWords = (name.size() + 1 + 3) / 4;
      const uint32_t newWordCount = static_cast<uint32_t>(2 + nameWords);
      out.push_back((newWordCount << 16u) | 5u);
      out.push_back(spirv[i + 1]);
      const size_t base = out.size();
      out.resize(base + nameWords, 0);
      std::memcpy(&out[base], name.c_str(), name.size() + 1);
    } else {
      out.insert(out.end(), spirv.begin() + i, spirv.begin() + i + wordCount);
    }
    i += wordCount;
  }
  spirv.swap(out);
}

struct SpvVarInfo {
  uint32_t id = 0;
  std::string name;
  uint32_t binding = ~0u;
  uint32_t set = 0;
  uint32_t storageClass = ~0u;
  uint32_t typeId = 0;
  bool nonWritable = false;
};

struct SpvVarTable {
  std::vector<SpvVarInfo> vars;

  const SpvVarInfo* ById(uint32_t id) const {
    for (const auto& v : vars) if (v.id == id) return &v;
    return nullptr;
  }
  const SpvVarInfo* ByName(const std::string& name) const {
    if (name.empty()) return nullptr;
    for (const auto& v : vars) if (v.name == name) return &v;
    return nullptr;
  }
};

bool ParseSpirvVariables(const std::vector<uint32_t>& spirv, SpvVarTable& table) {
  if (spirv.size() < 5 || spirv[0] != 0x07230203u) return false;
  std::unordered_map<uint32_t, std::string> names;
  std::unordered_map<uint32_t, uint32_t> bindings;
  std::unordered_map<uint32_t, uint32_t> sets;
  std::unordered_set<uint32_t> nonWritable;
  struct VarDecl { uint32_t typeId; uint32_t id; uint32_t storageClass; };
  std::vector<VarDecl> declarations;

  // Pass 1: names and decorations (may follow the variable declarations in the module).
  for (size_t i = 5; i < spirv.size();) {
    const uint16_t opcode = static_cast<uint16_t>(spirv[i] & 0xffffu);
    const uint16_t wordCount = static_cast<uint16_t>(spirv[i] >> 16u);
    if (!wordCount || i + wordCount > spirv.size()) return false;
    if (opcode == 5 /* OpName */ && wordCount >= 3) {
      const char* p = reinterpret_cast<const char*>(&spirv[i + 2]);
      const size_t maxBytes = static_cast<size_t>(wordCount - 2) * 4;
      size_t len = 0;
      while (len < maxBytes && p[len]) ++len;
      names[spirv[i + 1]] = std::string(p, len);
    } else if (opcode == 71 /* OpDecorate */ && wordCount >= 3) {
      const uint32_t target = spirv[i + 1];
      const uint32_t decoration = spirv[i + 2];
      if (decoration == 33 /* Binding */ && wordCount >= 4) bindings[target] = spirv[i + 3];
      else if (decoration == 34 /* DescriptorSet */ && wordCount >= 4) sets[target] = spirv[i + 3];
      else if (decoration == 24 /* NonWritable */) nonWritable.insert(target);
    } else if (opcode == 59 /* OpVariable */ && wordCount >= 4) {
      declarations.push_back({spirv[i + 1], spirv[i + 2], spirv[i + 3]});
    }
    i += wordCount;
  }

  // Pass 2: join variables with their names/decorations.
  table.vars.reserve(declarations.size());
  for (const VarDecl& decl : declarations) {
    SpvVarInfo v;
    v.typeId = decl.typeId;
    v.id = decl.id;
    v.storageClass = decl.storageClass;
    auto nit = names.find(v.id);
    if (nit != names.end()) v.name = nit->second;
    auto bit = bindings.find(v.id);
    if (bit != bindings.end()) v.binding = bit->second;
    auto sit = sets.find(v.id);
    if (sit != sets.end()) v.set = sit->second;
    v.nonWritable = nonWritable.count(v.id) != 0;
    table.vars.push_back(std::move(v));
  }
  return true;
}

// ══════════════════════════════════════════════════════
//  SPIRV-Cross: SPIR-V -> MSL (Metal 3 argument buffers)
// ══════════════════════════════════════════════════════

struct MslGenerated {
  std::string text;
  std::unordered_map<uint32_t, uint32_t> uboSizes; // SPIR-V variable id -> byte size
};

bool GenerateMsl(const std::vector<uint32_t>& spirv, MslGenerated& out, std::string& error) {
  try {
    spirv_cross::CompilerMSL msl(spirv.data(), spirv.size());
    spirv_cross::CompilerMSL::Options options;
    options.platform = spirv_cross::CompilerMSL::Options::macOS;
    options.set_msl_version(3, 0);
    options.argument_buffers = true;
    // Value matches MTLArgumentBuffersTier: Tier1 = 0, Tier2 = 1 (CLI --msl-argument-buffer-tier 1).
    options.argument_buffers_tier = spirv_cross::CompilerMSL::Options::ArgumentBuffersTier::Tier2;
    options.enable_base_index_zero = true; // HLSL zero-based SV_VertexID / SV_InstanceID
    msl.set_msl_options(options);
    out.text = msl.compile();

    const spirv_cross::ShaderResources resources = msl.get_shader_resources();
    for (const auto& ub : resources.uniform_buffers) {
      try {
        const spirv_cross::SPIRType& type = msl.get_type(ub.base_type_id);
        const size_t size = msl.get_declared_struct_size(type);
        if (size > 0) out.uboSizes[ub.id] = static_cast<uint32_t>(size);
      } catch (...) {
      }
    }
  } catch (const std::exception& e) {
    error = std::string("spirv-cross: ") + e.what();
    return false;
  } catch (...) {
    error = "spirv-cross: unknown error";
    return false;
  }
  return !out.text.empty();
}

// ── MSL text parsing ──────────────────────────────────

struct RawArgMember {
  uint32_t id = 0;
  std::string name;
  std::string decl; // type prefix, e.g. "texture2d<float>", "constant MeshMaterialCB_t*"
};

// Extract the body between "struct <name> {" and its closing "};".
bool FindStructBody(const std::string& text, const std::string& structName, std::string& body) {
  const std::string header = "struct " + structName;
  size_t pos = 0;
  while ((pos = text.find(header, pos)) != std::string::npos) {
    const size_t after = pos + header.size();
    if (after < text.size() && !std::isspace(static_cast<unsigned char>(text[after])) &&
        text[after] != '{') {
      pos = after;
      continue;
    }
    const size_t brace = text.find('{', after);
    if (brace == std::string::npos) return false;
    // Only whitespace may appear between the name and '{'.
    const std::string between = Trim(text.substr(after, brace - after));
    if (!between.empty()) { pos = after; continue; }
    int depth = 0;
    size_t end = std::string::npos;
    for (size_t i = brace; i < text.size(); ++i) {
      if (text[i] == '{') ++depth;
      else if (text[i] == '}') {
        --depth;
        if (depth == 0) { end = i; break; }
      }
    }
    if (end == std::string::npos) return false;
    body = text.substr(brace + 1, end - brace - 1);
    return true;
  }
  return false;
}

// Split a struct body into trimmed member lines (non-empty, ending with ';').
std::vector<std::string> StructLines(const std::string& body) {
  std::vector<std::string> lines;
  size_t start = 0;
  while (start <= body.size()) {
    size_t end = body.find('\n', start);
    if (end == std::string::npos) end = body.size();
    std::string line = Trim(body.substr(start, end - start));
    if (!line.empty() && line.back() == ';') lines.push_back(line);
    if (end == body.size()) break;
    start = end + 1;
  }
  return lines;
}

// Remove all [[...]] attribute groups; optionally parse the first matching attribute value.
std::string StripAttributes(const std::string& line, std::vector<std::string>* attrs) {
  std::string stripped;
  stripped.reserve(line.size());
  for (size_t i = 0; i < line.size();) {
    if (line[i] == '[' && i + 1 < line.size() && line[i + 1] == '[') {
      const size_t close = line.find("]]", i + 2);
      if (close == std::string::npos) {
        stripped += line.substr(i);
        break;
      }
      if (attrs) attrs->push_back(Trim(line.substr(i + 2, close - (i + 2))));
      i = close + 2;
      continue;
    }
    stripped += line[i];
    ++i;
  }
  stripped = Trim(stripped);
  while (!stripped.empty() && stripped.back() == ';') {
    stripped.pop_back();
    stripped = Trim(stripped);
  }
  return stripped;
}

bool ParseAttributeUint(const std::vector<std::string>& attrs, const char* prefix, uint32_t& value) {
  const size_t n = std::strlen(prefix);
  for (const auto& attr : attrs) {
    if (attr.size() > n + 1 && attr.compare(0, n, prefix) == 0 && attr[n] == '(') {
      size_t pos = n + 1;
      if (ParseUint(attr, pos, value) && pos < attr.size() && attr[pos] == ')') return true;
    }
  }
  return false;
}

std::string StripArraySuffix(std::string token) {
  const size_t bracket = token.find('[');
  if (bracket != std::string::npos) token = token.substr(0, bracket);
  return token;
}

bool ParseDescriptorSetMembers(const std::string& msl, std::vector<RawArgMember>& members,
                               std::string& error) {
  std::string body;
  if (!FindStructBody(msl, "spvDescriptorSetBuffer0", body)) {
    // No resources referenced by this stage: legal, the MSL has no argument-buffer struct.
    return true;
  }
  for (const std::string& line : StructLines(body)) {
    std::vector<std::string> attrs;
    const std::string decl = StripAttributes(line, &attrs);
    RawArgMember member;
    if (!ParseAttributeUint(attrs, "id", member.id)) {
      error = "argument buffer member without [[id(n)]]: " + line;
      return false;
    }
    const size_t space = decl.find_last_of(" \t");
    if (space == std::string::npos) {
      error = "malformed argument buffer member: " + line;
      return false;
    }
    member.name = StripArraySuffix(Trim(decl.substr(space + 1)));
    member.decl = Trim(decl.substr(0, space));
    if (member.name.empty() || member.decl.empty()) {
      error = "malformed argument buffer member: " + line;
      return false;
    }
    members.push_back(std::move(member));
  }
  return true;
}

struct SignatureInfo {
  std::string entryPoint;
  uint32_t setBufferIndex = 0;
  std::string stageInType;
};

bool ParseEntrySignature(const std::string& msl, SignatureInfo& info) {
  std::string signature;
  for (size_t lineStart = 0; lineStart < msl.size();) {
    size_t lineEnd = msl.find('\n', lineStart);
    if (lineEnd == std::string::npos) lineEnd = msl.size();
    const std::string line = Trim(msl.substr(lineStart, lineEnd - lineStart));
    if (StartsWith(line, "vertex ") || StartsWith(line, "fragment ") || StartsWith(line, "kernel ")) {
      size_t begin = lineStart;
      while (begin < lineEnd && std::isspace(static_cast<unsigned char>(msl[begin]))) ++begin;
      int depth = 0;
      bool seen = false;
      for (size_t i = begin; i < msl.size(); ++i) {
        if (msl[i] == '(') { ++depth; seen = true; }
        else if (msl[i] == ')') {
          --depth;
          if (seen && depth == 0) {
            signature = msl.substr(begin, i - begin + 1);
            break;
          }
        }
      }
      break;
    }
    if (lineEnd == msl.size()) break;
    lineStart = lineEnd + 1;
  }
  if (signature.empty()) return false;

  const size_t paren = signature.find('(');
  if (paren == std::string::npos) return false;
  size_t nameEnd = paren;
  while (nameEnd > 0 && std::isspace(static_cast<unsigned char>(signature[nameEnd - 1]))) --nameEnd;
  size_t nameStart = nameEnd;
  while (nameStart > 0) {
    const unsigned char c = static_cast<unsigned char>(signature[nameStart - 1]);
    if (!std::isalnum(c) && c != '_') break;
    --nameStart;
  }
  info.entryPoint = signature.substr(nameStart, nameEnd - nameStart);
  if (info.entryPoint.empty()) return false;

  // [[buffer(n)]] of the spvDescriptorSetBuffer0 argument.
  size_t setPos = signature.find("spvDescriptorSet0");
  if (setPos == std::string::npos) setPos = signature.find("spvDescriptorSetBuffer0");
  if (setPos != std::string::npos) {
    const size_t bufPos = signature.find("[[buffer(", setPos);
    if (bufPos != std::string::npos) {
      size_t pos = bufPos + std::strlen("[[buffer(");
      uint32_t index = 0;
      if (ParseUint(signature, pos, index)) info.setBufferIndex = index;
    }
  }

  // Vertex [[stage_in]] struct type: "<ret> <fn>(<type> <param> [[stage_in]]...".
  const size_t stageInPos = signature.find("[[stage_in]]");
  if (stageInPos != std::string::npos) {
    std::string prefix = Trim(signature.substr(0, stageInPos));
    const size_t paramSpace = prefix.find_last_of(" \t\n");
    if (paramSpace != std::string::npos) prefix = Trim(prefix.substr(0, paramSpace));
    const size_t open = prefix.find_last_of('(');
    if (open != std::string::npos) {
      const std::vector<std::string> tokens = SplitWhitespace(prefix.substr(open + 1));
      if (!tokens.empty()) info.stageInType = tokens.back();
    }
  }
  return true;
}

#endif

uint32_t ComponentsFromType(std::string type) {
  if (StartsWith(type, "packed_")) type = type.substr(7);
  if (type.empty()) return 1;
  const char c = type.back();
  if (c >= '2' && c <= '4') return static_cast<uint32_t>(c - '0');
  return 1;
}

// ── Token-level MSL helpers (tolerant of simplecpp token spacing) ──

std::vector<std::string> TokenizeMsl(const std::string& text) {
  std::vector<std::string> out;
  size_t i = 0, n = text.size();
  while (i < n) {
    const unsigned char c = static_cast<unsigned char>(text[i]);
    if (std::isspace(c)) { ++i; continue; }
    if (c == '/' && i + 1 < n && text[i + 1] == '/') {
      while (i < n && text[i] != '\n') ++i;
      continue;
    }
    if (c == '/' && i + 1 < n && text[i + 1] == '*') {
      i += 2;
      while (i + 1 < n && !(text[i] == '*' && text[i + 1] == '/')) ++i;
      i = (i + 1 < n) ? i + 2 : n;
      continue;
    }
    if (std::isalpha(c) || c == '_') {
      size_t start = i++;
      while (i < n && (std::isalnum(static_cast<unsigned char>(text[i])) || text[i] == '_')) ++i;
      out.push_back(text.substr(start, i - start));
      continue;
    }
    if (std::isdigit(c)) {
      size_t start = i++;
      while (i < n && (std::isalnum(static_cast<unsigned char>(text[i])) || text[i] == '_' ||
                       text[i] == '.')) ++i;
      out.push_back(text.substr(start, i - start));
      continue;
    }
    out.push_back(std::string(1, text[i]));
    ++i;
  }
  return out;
}

bool IsMslIdent(const std::string& t) {
  if (t.empty()) return false;
  const unsigned char c = static_cast<unsigned char>(t[0]);
  return std::isalpha(c) || c == '_';
}

bool ParseMslDecimal(const std::string& t, uint32_t& value) {
  if (t.empty()) return false;
  uint64_t v = 0;
  for (char c : t) {
    if (c < '0' || c > '9') return false;
    v = v * 10 + static_cast<uint64_t>(c - '0');
    if (v > 0xFFFFFFFFull) return false;
  }
  value = static_cast<uint32_t>(v);
  return true;
}

bool MatchMslPair(const std::vector<std::string>& tok, size_t open, const char* openTok,
                  const char* closeTok, size_t& close) {
  int depth = 0;
  for (size_t i = open; i < tok.size(); ++i) {
    if (tok[i] == openTok) ++depth;
    else if (tok[i] == closeTok) {
      --depth;
      if (depth == 0) { close = i; return true; }
    }
  }
  return false;
}

bool FindStructTokens(const std::vector<std::string>& tok, const std::string& name,
                      size_t& bodyBegin, size_t& bodyEnd) {
  for (size_t i = 0; i + 2 < tok.size(); ++i) {
    if (tok[i] == "struct" && tok[i + 1] == name && tok[i + 2] == "{") {
      size_t close = 0;
      if (!MatchMslPair(tok, i + 2, "{", "}", close)) return false;
      bodyBegin = i + 3;
      bodyEnd = close;
      return true;
    }
  }
  return false;
}

void SplitMslAttributes(const std::vector<std::string>& tok, size_t begin, size_t end,
                        std::vector<std::string>& plain,
                        std::vector<std::vector<std::string>>& attrs) {
  plain.clear();
  attrs.clear();
  size_t i = begin;
  while (i < end) {
    if (tok[i] == "[" && i + 1 < end && tok[i + 1] == "[") {
      size_t j = i + 2;
      std::vector<std::string> attr;
      while (j + 1 < end && !(tok[j] == "]" && tok[j + 1] == "]")) {
        attr.push_back(tok[j]);
        ++j;
      }
      if (j + 1 < end) {
        attrs.push_back(std::move(attr));
        i = j + 2;
        continue;
      }
    }
    plain.push_back(tok[i]);
    ++i;
  }
}

bool FindMslAttrCall(const std::vector<std::vector<std::string>>& attrs, const char* name,
                     uint32_t& value) {
  for (const auto& attr : attrs) {
    for (size_t i = 0; i + 3 < attr.size(); ++i) {
      if (attr[i] == name && attr[i + 1] == "(" && attr[i + 3] == ")") {
        if (ParseMslDecimal(attr[i + 2], value)) return true;
      }
    }
  }
  return false;
}

bool MslAttrHasToken(const std::vector<std::vector<std::string>>& attrs, const char* name) {
  for (const auto& attr : attrs) {
    for (const auto& t : attr) if (t == name) return true;
  }
  return false;
}

bool ParseVertexInputs(const std::string& msl, const std::string& structType,
                       std::vector<VertexInput>& inputs, uint32_t& stride, std::string& error) {
  inputs.clear();
  stride = 0;
  if (structType.empty()) return true;
  const std::vector<std::string> tok = TokenizeMsl(msl);
  size_t bodyBegin = 0, bodyEnd = 0;
  if (!FindStructTokens(tok, structType, bodyBegin, bodyEnd)) {
    error = "vertex stage_in struct '" + structType + "' not found in MSL";
    return false;
  }
  uint32_t previousLocation = 0;
  bool havePrevious = false;
  size_t stmtStart = bodyBegin;
  for (size_t i = bodyBegin; i <= bodyEnd; ++i) {
    if (i < bodyEnd && tok[i] != ";") continue;
    if (i > stmtStart) {
      std::vector<std::string> plain;
      std::vector<std::vector<std::string>> attrs;
      SplitMslAttributes(tok, stmtStart, i, plain, attrs);
      uint32_t location = 0;
      if (FindMslAttrCall(attrs, "attribute", location) && !plain.empty()) {
        std::vector<std::string> idents;
        for (const auto& t : plain) if (IsMslIdent(t)) idents.push_back(t);
        if (idents.size() < 2) {
          error = "malformed vertex input member '" + structType + "'";
          return false;
        }
        if (havePrevious && location <= previousLocation) {
          error = "vertex attributes in '" + structType + "' are not in ascending [[attribute(n)]] order (" +
                  std::to_string(location) + " after " + std::to_string(previousLocation) + ")";
          return false;
        }
        previousLocation = location;
        havePrevious = true;
        VertexInput input;
        input.location = location;
        input.components = ComponentsFromType(idents.front());
        input.name = idents.back();
        input.offset = stride;
        stride += input.components * 4;
        inputs.push_back(std::move(input));
      }
    }
    stmtStart = i + 1;
  }
  return true;
}

// ── ArgMember resolution ──────────────────────────────

#if !defined(T850_METAL_NATIVE_ONLY)
struct ArgResolveContext {
  const SpvVarTable* vars = nullptr;
  const std::unordered_map<uint32_t, uint32_t>* uboSizes = nullptr;
  const SPIRVReflection* gfxRefl = nullptr; // graphics stages only
  // Compute only: reflection layout keyed by Binding decoration (= bindingIndex).
  const std::unordered_map<uint32_t, const ComputeBindingLayoutDesc*>* computeLayouts = nullptr;
};

bool BuildArgs(const std::vector<RawArgMember>& members, const ArgResolveContext& ctx,
               std::vector<ArgMember>& args, bool& usesDepthCompare, std::string& error) {
  args.clear();
  usesDepthCompare = false;

  for (const RawArgMember& raw : members) {
    ArgMember arg;
    arg.id = raw.id;
    arg.name = raw.name;

    // Classify from the MSL declaration.
    bool declConstDevice = false;
    if (Contains(raw.decl, "texture") || Contains(raw.decl, "depth2d") ||
        Contains(raw.decl, "depthcube")) {
      arg.kind = ArgKind::Texture;
      arg.isCube = Contains(raw.decl, "texturecube") || Contains(raw.decl, "depthcube");
      arg.depthCompare = Contains(raw.decl, "depth2d") || Contains(raw.decl, "depthcube");
      arg.writeAccess = Contains(raw.decl, "access::write") ||
                        Contains(raw.decl, "access::read_write");
      arg.textureDimension = arg.isCube ? 1 : (Contains(raw.decl, "texture3d") ? 2 : 0);
    } else if (Contains(raw.decl, "sampler")) {
      arg.kind = ArgKind::Sampler;
    } else if (Contains(raw.decl, "constant") && Contains(raw.decl, "*")) {
      arg.kind = ArgKind::UniformBuffer;
    } else if (Contains(raw.decl, "device") && Contains(raw.decl, "*")) {
      declConstDevice = Contains(raw.decl, "const device");
      arg.kind = declConstDevice ? ArgKind::ReadOnlyBuffer : ArgKind::ReadWriteBuffer;
      arg.writeAccess = !declConstDevice;
    } else {
      error = "unrecognized argument buffer member: " + raw.decl + " " + raw.name;
      return false;
    }

    bool resolved = false;
    if (arg.kind == ArgKind::UniformBuffer) {
      if (StartsWith(raw.name, "m_")) {
        size_t pos = 2;
        uint32_t varId = 0;
        if (ParseUint(raw.name, pos, varId) && pos == raw.name.size()) {
          if (const SpvVarInfo* v = ctx.vars->ById(varId)) {
            arg.spirvVariableId = varId;
            if (v->binding != ~0u) {
              arg.binding = v->binding;
              resolved = true;
            }
          }
          if (!resolved && ctx.gfxRefl) {
            for (const auto& ub : ctx.gfxRefl->uniformBuffers) {
              if (ub.id == varId) {
                arg.spirvVariableId = varId;
                arg.binding = ub.binding;
                resolved = true;
                break;
              }
            }
          }
        }
      }
    } else if (arg.kind == ArgKind::Texture) {
      if (ctx.gfxRefl) {
        for (const auto& si : ctx.gfxRefl->sampledImages) {
          if (si.name == raw.name) {
            arg.spirvVariableId = si.id;
            arg.binding = si.binding;
            arg.isCube = arg.isCube || si.isCubemap;
            resolved = true;
            break;
          }
        }
      }
      if (!resolved) {
        if (const SpvVarInfo* v = ctx.vars->ByName(raw.name); v && v->binding != ~0u) {
          arg.spirvVariableId = v->id;
          arg.binding = v->binding;
          resolved = true;
        }
      }
    } else if (arg.kind == ArgKind::ReadOnlyBuffer || arg.kind == ArgKind::ReadWriteBuffer) {
      if (const SpvVarInfo* v = ctx.vars->ByName(raw.name); v && v->binding != ~0u) {
        arg.spirvVariableId = v->id;
        arg.binding = v->binding;
        resolved = true;
        if (!declConstDevice && v->nonWritable) arg.kind = ArgKind::ReadOnlyBuffer;
      }
    } else if (arg.kind == ArgKind::Sampler) {
      resolved = true; // resolved in the pairing pass below
    }

    if (!resolved) {
      error = "unable to resolve SPIR-V binding for MSL member '" + raw.name + "' (" +
              raw.decl + ")";
      return false;
    }
    args.push_back(std::move(arg));
  }

  // Samplers: graphics SPIRV-Cross splits a combined image sampler into
  // `<texture>` + `<texture>Smplr`; compute kernels declare standalone samplers.
  auto findTexture = [&](const std::string& name) -> const ArgMember* {
    for (const auto& a : args)
      if (a.kind == ArgKind::Texture && a.name == name) return &a;
    return nullptr;
  };
  for (size_t i = 0; i < args.size(); ++i) {
    ArgMember& arg = args[i];
    if (arg.kind != ArgKind::Sampler) continue;
    const bool smplrSuffix = EndsWith(arg.name, "Smplr") && arg.name.size() > 5;
    const std::string stripped = smplrSuffix ? arg.name.substr(0, arg.name.size() - 5) : std::string();
    const ArgMember* paired = smplrSuffix ? findTexture(stripped) : nullptr;

    bool resolved = false;
    if (ctx.computeLayouts) {
      // Compute: standalone sampler variable carries its own binding decoration.
      if (const SpvVarInfo* v = ctx.vars->ByName(arg.name); v && v->binding != ~0u) {
        arg.spirvVariableId = v->id;
        arg.binding = v->binding;
        resolved = true;
      }
    }
    if (!resolved && paired) {
      arg.binding = paired->binding;
      arg.spirvVariableId = paired->spirvVariableId;
      arg.depthCompare = arg.depthCompare || paired->depthCompare;
      resolved = true;
    }
    if (!resolved && ctx.gfxRefl) {
      if (const SpvVarInfo* v = ctx.vars->ByName(arg.name); v && v->binding != ~0u) {
        arg.spirvVariableId = v->id;
        arg.binding = v->binding;
        resolved = true;
      }
    }
    if (paired) {
      arg.pairedTexture = paired->name;
      arg.depthCompare = arg.depthCompare || paired->depthCompare;
    }
    if (!resolved) {
      error = "unable to resolve SPIR-V binding for sampler member '" + arg.name + "'";
      return false;
    }
  }

  // Compute reflection is authoritative for kind / access / dimension.
  if (ctx.computeLayouts) {
    for (auto& arg : args) {
      auto it = ctx.computeLayouts->find(arg.binding);
      if (it == ctx.computeLayouts->end()) {
        error = "no compute reflection layout for MSL member '" + arg.name + "' (binding " +
                std::to_string(arg.binding) + ")";
        return false;
      }
      const ComputeBindingLayoutDesc* layout = it->second;
      switch (layout->type) {
        case ComputeBindingType::Constants32:
          arg.kind = ArgKind::UniformBuffer;
          if (arg.uniformSize == 0) arg.uniformSize = layout->constantCount * 4;
          break;
        case ComputeBindingType::ReadOnlyBuffer:
          arg.kind = ArgKind::ReadOnlyBuffer;
          arg.writeAccess = false;
          break;
        case ComputeBindingType::ReadWriteBuffer:
          arg.kind = ArgKind::ReadWriteBuffer;
          arg.writeAccess = true;
          break;
        case ComputeBindingType::ReadOnlyTexture:
          arg.kind = ArgKind::Texture;
          arg.writeAccess = false;
          arg.isCube = layout->dimension == ComputeTextureDimension::Cube;
          arg.textureDimension = arg.isCube ? 1 : (layout->dimension == ComputeTextureDimension::Tex3D ? 2 : 0);
          break;
        case ComputeBindingType::ReadWriteTexture:
          arg.kind = ArgKind::Texture;
          arg.writeAccess = true;
          arg.isCube = layout->dimension == ComputeTextureDimension::Cube;
          arg.textureDimension = arg.isCube ? 1 : (layout->dimension == ComputeTextureDimension::Tex3D ? 2 : 0);
          break;
        case ComputeBindingType::Sampler:
          arg.kind = ArgKind::Sampler;
          break;
      }
    }
  }

  // Uniform buffer sizes and depth-comparison flag.
  for (auto& arg : args) {
    if (arg.kind == ArgKind::UniformBuffer && arg.uniformSize == 0 && ctx.uboSizes) {
      auto it = ctx.uboSizes->find(arg.spirvVariableId);
      if (it != ctx.uboSizes->end()) arg.uniformSize = it->second;
    }
    if (arg.depthCompare) usesDepthCompare = true;
  }
  if (ctx.gfxRefl && ctx.gfxRefl->usesDepthComparison) usesDepthCompare = true;
  return true;
}

// ══════════════════════════════════════════════════════
//  Stage translation
// ══════════════════════════════════════════════════════

bool TranslateGraphicsStage(const std::string& hlsl, EShLanguage stage, const char* entryPoint,
                            bool isVertex, const std::string& debugName, StageResult& out,
                            std::string& error) {
  const std::string label = isVertex ? "vertex" : "fragment";
  std::vector<uint32_t> spirv;
  if (!CompileHlslToSpirv(hlsl, stage, entryPoint, true /* sampler transform */, debugName, spirv,
                          error)) {
    error = label + ": " + error;
    return false;
  }
  // Same binding remap as VulkanShader: UBO binding = 32 + slot, textures = slot.
  SPIRVReflection::ShiftUBOBindings(spirv.data(), spirv.size(), 32);

  SPIRVReflection refl;
  if (!refl.Parse(spirv.data(), spirv.size())) {
    error = label + ": SPIR-V reflection failed";
    return false;
  }
  SpvVarTable vars;
  if (!ParseSpirvVariables(spirv, vars)) {
    error = label + ": SPIR-V variable scan failed";
    return false;
  }

  std::vector<uint32_t> renamed = spirv;
  RenameTypeNames(renamed);

  MslGenerated mslGen;
  if (!GenerateMsl(renamed, mslGen, error)) {
    error = label + ": " + error;
    return false;
  }

  std::vector<RawArgMember> rawMembers;
  if (!ParseDescriptorSetMembers(mslGen.text, rawMembers, error)) {
    error = label + ": " + error;
    return false;
  }
  ArgResolveContext ctx;
  ctx.vars = &vars;
  ctx.uboSizes = &mslGen.uboSizes;
  ctx.gfxRefl = &refl;

  StageResult result;
  bool usesDepth = false;
  if (!BuildArgs(rawMembers, ctx, result.args, usesDepth, error)) {
    error = label + ": " + error;
    return false;
  }
  SignatureInfo sig;
  if (!ParseEntrySignature(mslGen.text, sig)) {
    error = label + ": cannot find MSL entry point signature";
    return false;
  }
  result.msl = std::move(mslGen.text);
  result.entryPoint = sig.entryPoint;
  result.setBufferIndex = sig.setBufferIndex;
  result.usesDepthCompare = usesDepth;
  result.debugName = debugName;
  if (isVertex) {
    if (!ParseVertexInputs(result.msl, sig.stageInType, result.inputs, result.vertexStride, error)) {
      error = label + ": " + error;
      return false;
    }
    result.usesStageIn = !result.inputs.empty();
  }
  result.valid = true;
  out = std::move(result);
  return true;
}

#endif
} // namespace

#if !defined(T850_METAL_NATIVE_ONLY)
// ══════════════════════════════════════════════════════
//  Public interface
// ══════════════════════════════════════════════════════

bool TranslateGraphicsShader(const std::string& vsHlsl, const std::string& fsHlsl,
                             const std::string& vsName, const std::string& fsName,
                             GraphicsResult& out, std::string* error) {
  out = GraphicsResult{};
  try {
    std::string err;
    if (!TranslateGraphicsStage(vsHlsl, EShLangVertex, "VS", true, vsName, out.vs, err)) {
      SetError(error, err);
      out = GraphicsResult{};
      return false;
    }
    if (!TranslateGraphicsStage(fsHlsl, EShLangFragment, "FS", false, fsName, out.fs, err)) {
      SetError(error, err);
      out = GraphicsResult{};
      return false;
    }
    return true;
  } catch (const std::exception& e) {
    SetError(error, std::string("exception: ") + e.what());
    out = GraphicsResult{};
    return false;
  } catch (...) {
    SetError(error, "unknown exception");
    out = GraphicsResult{};
    return false;
  }
}

bool TranslateComputeShader(const std::string& hlsl, const std::string& entryPoint,
                            const std::vector<std::string>& defines,
                            const std::string& debugName, StageResult& out, std::string* error) {
  out = StageResult{};
  try {
    std::string combined = "#define T850_VULKAN 1\n#define T850_SPIRV 1\n";
    for (const std::string& define : defines)
      if (!define.empty()) combined += "#define " + define + "\n";
    combined += hlsl;

    std::vector<uint32_t> spirv;
    std::string err;
    if (!CompileHlslToSpirv(combined, EShLangCompute, entryPoint.c_str(),
                            false /* no sampler transform */, debugName, spirv, err)) {
      SetError(error, "compute: " + err);
      return false;
    }

    std::array<uint32_t, 3> localSize{};
    if (!ReadLocalSize(spirv, localSize)) {
      err = "compute: shader '" + debugName + "' has an invalid thread-group size";
      T8_LOG_ERROR("[Metal] %s", err.c_str());
      SetError(error, err);
      return false;
    }

    // Same reflection the Vulkan compute backend validates against.
    ComputePipelineDesc desc;
    desc.source = hlsl;
    desc.entryPoint = entryPoint;
    desc.debugName = debugName;
    desc.defines = defines;
    std::vector<ComputeBindingLayoutDesc> reflected;
    std::array<uint32_t, 3> groupSize{};
    if (!ReflectComputeBindings(spirv, desc, reflected, groupSize, false)) {
      err = "compute: ReflectComputeBindings failed for '" + debugName + "'";
      T8_LOG_ERROR("[Metal] %s", err.c_str());
      SetError(error, err);
      return false;
    }
    std::unordered_map<uint32_t, const ComputeBindingLayoutDesc*> layoutMap;
    layoutMap.reserve(reflected.size());
    for (const auto& layout : reflected) layoutMap[layout.bindingIndex] = &layout;

    SPIRVReflection refl;
    if (!refl.Parse(spirv.data(), spirv.size())) {
      err = "compute: SPIR-V reflection failed";
      SetError(error, err);
      return false;
    }
    SpvVarTable vars;
    if (!ParseSpirvVariables(spirv, vars)) {
      err = "compute: SPIR-V variable scan failed";
      SetError(error, err);
      return false;
    }

    std::vector<uint32_t> renamed = spirv;
    RenameTypeNames(renamed);

    MslGenerated mslGen;
    if (!GenerateMsl(renamed, mslGen, err)) {
      SetError(error, "compute: " + err);
      return false;
    }
    std::vector<RawArgMember> rawMembers;
    if (!ParseDescriptorSetMembers(mslGen.text, rawMembers, err)) {
      SetError(error, "compute: " + err);
      return false;
    }
    ArgResolveContext ctx;
    ctx.vars = &vars;
    ctx.uboSizes = &mslGen.uboSizes;
    ctx.computeLayouts = &layoutMap;

    StageResult result;
    bool usesDepth = false;
    if (!BuildArgs(rawMembers, ctx, result.args, usesDepth, err)) {
      SetError(error, "compute: " + err);
      return false;
    }
    SignatureInfo sig;
    if (!ParseEntrySignature(mslGen.text, sig)) {
      SetError(error, "compute: cannot find MSL kernel signature");
      return false;
    }
    result.msl = std::move(mslGen.text);
    result.entryPoint = sig.entryPoint;
    result.setBufferIndex = sig.setBufferIndex;
    result.usesDepthCompare = usesDepth;
    result.localSize = localSize;
    result.debugName = debugName;
    result.valid = true;
    out = std::move(result);
    return true;
  } catch (const std::exception& e) {
    SetError(error, std::string("compute exception: ") + e.what());
    out = StageResult{};
    return false;
  } catch (...) {
    SetError(error, "compute: unknown exception");
    out = StageResult{};
    return false;
  }
}


#endif

// ══════════════════════════════════════════════════════
//  Native Metal (.metal) preprocessing + parsing
// ══════════════════════════════════════════════════════

namespace {

struct NativeEntryInfo {
  bool found = false;
  std::string name;
  bool hasArgsParam = false;
  uint32_t setBufferIndex = 0;
  std::string stageInType;
};

bool ParseNativeEntrySignature(const std::vector<std::string>& tok, const char* keyword,
                               NativeEntryInfo& info, std::string& error) {
  for (size_t i = 0; i < tok.size(); ++i) {
    if (tok[i] != keyword) continue;
    size_t p = i + 1;
    while (p < tok.size() && tok[p] != "(" && tok[p] != ";" && tok[p] != "{" && tok[p] != "}") ++p;
    if (p >= tok.size() || tok[p] != "(") continue;
    if (p == 0 || !IsMslIdent(tok[p - 1])) continue;
    size_t close = 0;
    if (!MatchMslPair(tok, p, "(", ")", close)) {
      error = std::string("unterminated ") + keyword + " entry parameter list";
      return false;
    }
    info.found = true;
    info.name = tok[p - 1];
    size_t paramStart = p + 1;
    int parenDepth = 0, bracketDepth = 0, braceDepth = 0, angleDepth = 0;
    auto handleParam = [&](size_t begin, size_t end) {
      std::vector<std::string> plain;
      std::vector<std::vector<std::string>> attrs;
      SplitMslAttributes(tok, begin, end, plain, attrs);
      if (plain.empty()) return;
      bool hasArgsType = false;
      std::vector<std::string> idents;
      for (const auto& t : plain) {
        if (t == "T850Args") hasArgsType = true;
        if (IsMslIdent(t)) idents.push_back(t);
      }
      if (hasArgsType) {
        info.hasArgsParam = true;
        uint32_t bufferIndex = 0;
        if (FindMslAttrCall(attrs, "buffer", bufferIndex)) info.setBufferIndex = bufferIndex;
      }
      if (MslAttrHasToken(attrs, "stage_in") && idents.size() >= 2) {
        info.stageInType = idents[idents.size() - 2];
      }
    };
    for (size_t k = paramStart; k <= close; ++k) {
      const bool atEnd = (k == close);
      if (!atEnd) {
        const std::string& t = tok[k];
        if (t == "(") ++parenDepth;
        else if (t == ")") { if (parenDepth > 0) --parenDepth; }
        else if (t == "[") ++bracketDepth;
        else if (t == "]") { if (bracketDepth > 0) --bracketDepth; }
        else if (t == "{") ++braceDepth;
        else if (t == "}") { if (braceDepth > 0) --braceDepth; }
        else if (t == "<") ++angleDepth;
        else if (t == ">") { if (angleDepth > 0) --angleDepth; }
      }
      if (atEnd || (tok[k] == "," && parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 &&
                    angleDepth == 0)) {
        if (k > paramStart) handleParam(paramStart, k);
        paramStart = k + 1;
      }
    }
    return true;
  }
  error = std::string("missing ") + keyword + " entry point";
  return false;
}

bool ParseNativeArgsStruct(const std::vector<std::string>& tok, bool compute,
                           std::vector<ArgMember>& args, std::string& error) {
  args.clear();
  size_t bodyBegin = 0, bodyEnd = 0;
  if (!FindStructTokens(tok, "T850Args", bodyBegin, bodyEnd)) return true; // no resources
  std::unordered_set<std::string> names;
  std::vector<uint32_t> suffixes;
  uint32_t expectedId = 0;
  size_t stmtStart = bodyBegin;
  int braceDepth = 0;
  for (size_t i = bodyBegin; i <= bodyEnd; ++i) {
    const bool atEnd = (i == bodyEnd);
    if (!atEnd) {
      if (tok[i] == "{") ++braceDepth;
      else if (tok[i] == "}") { if (braceDepth > 0) --braceDepth; }
    }
    if (!atEnd && !(tok[i] == ";" && braceDepth == 0)) continue;
    if (i > stmtStart) {
      std::vector<std::string> plain;
      std::vector<std::vector<std::string>> attrs;
      SplitMslAttributes(tok, stmtStart, i, plain, attrs);
      if (!plain.empty()) {
        // Strip trailing array dimensions (not used by the convention, tolerated anyway).
        size_t plainEnd = plain.size();
        while (plainEnd >= 2 && plain[plainEnd - 1] == "]") {
          size_t j = plainEnd - 1;
          int depth = 0;
          bool matched = false;
          while (j > 0) {
            --j;
            if (plain[j] == "]") ++depth;
            else if (plain[j] == "[") {
              if (depth == 0) { matched = true; break; }
              --depth;
            }
          }
          if (!matched) break;
          plainEnd = j;
        }
        if (plainEnd < 2 || !IsMslIdent(plain[plainEnd - 1])) {
          error = "malformed T850Args member declaration";
          return false;
        }
        const std::string name = plain[plainEnd - 1];
        uint32_t id = 0;
        if (!FindMslAttrCall(attrs, "id", id)) {
          error = "T850Args member '" + name + "' is missing [[id(n)]]";
          return false;
        }
        if (id != expectedId) {
          error = "T850Args member '" + name + "' has [[id(" + std::to_string(id) +
                  ")]] out of order (expected id " + std::to_string(expectedId) + ")";
          return false;
        }
        if (!names.insert(name).second) {
          error = "duplicate T850Args member name '" + name + "'";
          return false;
        }
        size_t prefixEnd = 0;
        while (prefixEnd < name.size() &&
               std::islower(static_cast<unsigned char>(name[prefixEnd]))) ++prefixEnd;
        const std::string prefix = name.substr(0, prefixEnd);
        uint32_t suffix = 0;
        if (!ParseMslDecimal(name.substr(prefixEnd), suffix)) {
          error = "invalid T850Args member name '" + name + "'";
          return false;
        }
        int prefixKind = -1; // 0 ubo, 1 ro, 2 rw, 3 tex, 4 smp
        if (prefix == "ubo") prefixKind = 0;
        else if (prefix == "ro") prefixKind = 1;
        else if (prefix == "rw") prefixKind = 2;
        else if (prefix == "tex") prefixKind = 3;
        else if (prefix == "smp") prefixKind = 4;
        else {
          error = "invalid T850Args member name '" + name +
                  "' (expected ubo/ro/rw/tex/smp followed by an index)";
          return false;
        }
        const uint32_t maxSuffix = compute ? 31u : (prefixKind == 0 ? 7u : 31u);
        if (suffix > maxSuffix) {
          error = "T850Args member '" + name + "' index " + std::to_string(suffix) +
                  " is out of range (max " + std::to_string(maxSuffix) + ")";
          return false;
        }
        std::string decl;
        for (size_t k = 0; k + 1 < plainEnd; ++k) decl += plain[k];
        ArgKind kind = ArgKind::Unknown;
        bool isCube = false, depthCompare = false, writeAccess = false;
        uint8_t dimension = 0;
        if (Contains(decl, "texture") || Contains(decl, "depth2d") || Contains(decl, "depthcube")) {
          kind = ArgKind::Texture;
          isCube = Contains(decl, "texturecube") || Contains(decl, "depthcube");
          depthCompare = Contains(decl, "depth2d") || Contains(decl, "depthcube");
          writeAccess = Contains(decl, "access::write") || Contains(decl, "access::read_write");
          dimension = isCube ? 1 : (Contains(decl, "texture3d") ? 2 : 0);
        } else if (Contains(decl, "sampler")) {
          kind = ArgKind::Sampler;
        } else if (Contains(decl, "constant") && Contains(decl, "*")) {
          kind = ArgKind::UniformBuffer;
        } else if (Contains(decl, "device") && Contains(decl, "*")) {
          const bool constDevice = Contains(decl, "constdevice");
          kind = constDevice ? ArgKind::ReadOnlyBuffer : ArgKind::ReadWriteBuffer;
          writeAccess = !constDevice;
        } else {
          error = "unsupported T850Args member declaration for '" + name + "'";
          return false;
        }
        const ArgKind expectedKind = prefixKind == 0 ? ArgKind::UniformBuffer
                                   : prefixKind == 1 ? ArgKind::ReadOnlyBuffer
                                   : prefixKind == 2 ? ArgKind::ReadWriteBuffer
                                   : prefixKind == 3 ? ArgKind::Texture
                                                     : ArgKind::Sampler;
        if (kind != expectedKind) {
          error = "T850Args member '" + name + "' declaration does not match its name prefix";
          return false;
        }
        ArgMember arg;
        arg.id = id;
        arg.kind = kind;
        arg.name = name;
        arg.binding = compute ? suffix : (kind == ArgKind::UniformBuffer ? 32u + suffix : suffix);
        arg.spirvVariableId = 0;
        arg.isCube = isCube;
        arg.textureDimension = dimension;
        arg.depthCompare = depthCompare;
        arg.writeAccess = writeAccess;
        arg.uniformSize = 0;
        // Native graphics samplers follow the HLSL sampler register convention (smpN = sN).
        // Translated graphics samplers stay paired per texture and compute samplers keep their
        // manifest binding index.
        arg.hlslSamplerRegister = (!compute && kind == ArgKind::Sampler);
        args.push_back(std::move(arg));
        suffixes.push_back(suffix);
        ++expectedId;
      }
    }
    stmtStart = i + 1;
  }
  // Pair samplers with tex<N> (for native graphics smpN is HLSL register sN; the pair is
  // retained as a fallback hint when register N is unbound).
  for (size_t idx = 0; idx < args.size(); ++idx) {
    if (args[idx].kind != ArgKind::Sampler) continue;
    const std::string texName = "tex" + std::to_string(suffixes[idx]);
    const ArgMember* paired = nullptr;
    for (const auto& a : args) {
      if (a.kind == ArgKind::Texture && a.name == texName) { paired = &a; break; }
    }
    if (paired) {
      args[idx].pairedTexture = texName;
      if (paired->depthCompare) args[idx].depthCompare = true;
    } else if (!compute) {
      args[idx].pairedTexture = texName;
    }
  }
  return true;
}

bool ParseNativeGraphicsStageText(const std::string& msl, bool isVertex,
                                  const std::string& debugName, StageResult& out,
                                  std::string& error) {
  out = StageResult{};
  const std::string label = isVertex ? "vertex" : "fragment";
  const std::vector<std::string> tok = TokenizeMsl(msl);
  NativeEntryInfo entry;
  std::string err;
  if (!ParseNativeEntrySignature(tok, isVertex ? "vertex" : "fragment", entry, err)) {
    error = label + ": " + err;
    return false;
  }
  std::vector<ArgMember> args;
  if (!ParseNativeArgsStruct(tok, false, args, err)) {
    error = label + ": " + err;
    return false;
  }
  bool usesDepth = false;
  for (const auto& a : args) if (a.depthCompare) usesDepth = true;
  StageResult result;
  result.msl = msl;
  result.entryPoint = entry.name;
  result.setBufferIndex = entry.setBufferIndex;
  result.args = std::move(args);
  result.usesDepthCompare = usesDepth;
  result.debugName = debugName;
  if (isVertex) {
    if (!ParseVertexInputs(msl, entry.stageInType, result.inputs, result.vertexStride, err)) {
      error = label + ": " + err;
      return false;
    }
    result.usesStageIn = !result.inputs.empty();
  }
  result.valid = true;
  out = std::move(result);
  return true;
}

bool ParseThreeUints(const std::string& text, std::array<uint32_t, 3>& out) {
  const std::string t = Trim(text);
  size_t pos = 0;
  for (int i = 0; i < 3; ++i) {
    while (pos < t.size() && (t[pos] == ' ' || t[pos] == '\t')) ++pos;
    size_t start = pos;
    uint64_t v = 0;
    while (pos < t.size() && t[pos] >= '0' && t[pos] <= '9') {
      v = v * 10 + static_cast<uint64_t>(t[pos] - '0');
      if (v > 0xFFFFFFFFull) return false;
      ++pos;
    }
    if (pos == start) return false;
    out[i] = static_cast<uint32_t>(v);
  }
  while (pos < t.size() && (t[pos] == ' ' || t[pos] == '\t')) ++pos;
  if (pos != t.size()) return false;
  return out[0] && out[1] && out[2];
}

bool IsValidNativeIncludePath(const std::string& path, std::string& reason) {
  if (path.empty()) {
    reason = "empty path";
    return false;
  }
  if (path.front() == '/') {
    reason = "leading '/' is not allowed";
    return false;
  }
  if (path.find('\\') != std::string::npos) {
    reason = "use forward slashes only";
    return false;
  }
  static const std::string kPrefix = "include/";
  if (path.size() <= kPrefix.size() + 4 ||
      path.compare(0, kPrefix.size(), kPrefix) != 0) {
    reason = "path must start with 'include/' and name a file";
    return false;
  }
  if (path.compare(path.size() - 4, 4, ".inc") != 0) {
    reason = "path must end with '.inc'";
    return false;
  }
  size_t start = 0;
  while (start <= path.size()) {
    const size_t slash = path.find('/', start);
    const std::string part =
        path.substr(start, slash == std::string::npos ? std::string::npos : slash - start);
    if (part.empty() || part == "." || part == "..") {
      reason = "path must not contain empty, '.' or '..' components";
      return false;
    }
    if (slash == std::string::npos) break;
    start = slash + 1;
  }
  return true;
}

bool ExpandNativeIncludes(const std::string& source, const std::string& displayName,
                          bool isStage, const NativeIncludeReader& readInclude, int depth,
                          std::vector<std::string>& includeStack,
                          std::unordered_set<std::string>& includedOnce, std::string& out,
                          std::string& diagnostic) {
  static const int kMaxIncludeDepth = 16;
  bool foundStdlib = false;
  size_t pos = 0;
  int lineNo = 0;
  while (pos < source.size()) {
    size_t eol = source.find('\n', pos);
    const size_t end = (eol == std::string::npos) ? source.size() : eol;
    std::string line = source.substr(pos, end - pos);
    ++lineNo;
    if (!line.empty() && line.back() == '\r') line.pop_back();
    const std::string trimmed = Trim(line);
    if (!trimmed.empty() && trimmed[0] == '#') {
      size_t p = 1;
      while (p < trimmed.size() && (trimmed[p] == ' ' || trimmed[p] == '\t')) ++p;
      size_t w = p;
      while (w < trimmed.size() && std::isalpha(static_cast<unsigned char>(trimmed[w]))) ++w;
      const std::string word = trimmed.substr(p, w - p);
      const std::string here = displayName + ":" + std::to_string(lineNo);
      if (word == "pragma") {
        diagnostic = here + ": #pragma is not allowed in native .metal sources";
        return false;
      }
      if (word == "include") {
        std::string rest = trimmed.substr(w);
        const size_t comment = rest.find("//");
        if (comment != std::string::npos) rest = rest.substr(0, comment);
        rest = Trim(rest);
        if (rest == "<metal_stdlib>") {
          foundStdlib = true;
        } else if (rest.size() >= 2 && rest.front() == '"' && rest.back() == '"') {
          const std::string includePath = rest.substr(1, rest.size() - 2);
          std::string reason;
          if (!IsValidNativeIncludePath(includePath, reason)) {
            diagnostic = here + ": invalid include path '" + includePath + "' (" + reason + ")";
            return false;
          }
          if (!readInclude) {
            diagnostic = here + ": cannot resolve include '" + includePath +
                         "' (no include reader)";
            return false;
          }
          if (std::find(includeStack.begin(), includeStack.end(), includePath) !=
              includeStack.end()) {
            std::string chain;
            for (const auto& entry : includeStack) {
              if (!chain.empty()) chain += " -> ";
              chain += entry;
            }
            chain += " -> " + includePath;
            diagnostic = here + ": include cycle: " + chain;
            return false;
          }
          if (includedOnce.find(includePath) == includedOnce.end()) {
            if (depth >= kMaxIncludeDepth) {
              diagnostic = here + ": include nesting exceeds depth " +
                           std::to_string(kMaxIncludeDepth) + " for '" + includePath + "'";
              return false;
            }
            std::string contents;
            if (!readInclude(includePath, contents)) {
              diagnostic = here + ": missing include '" + includePath + "'";
              return false;
            }
            includedOnce.insert(includePath);
            includeStack.push_back(includePath);
            std::string expanded;
            std::string nestedDiagnostic;
            const bool nestedOk = ExpandNativeIncludes(
                contents, includePath, false, readInclude, depth + 1, includeStack, includedOnce,
                expanded, nestedDiagnostic);
            includeStack.pop_back();
            if (!nestedOk) {
              diagnostic = nestedDiagnostic.empty()
                               ? (includePath + ": preprocessing failed")
                               : nestedDiagnostic;
              return false;
            }
            out += expanded;
          }
        } else if (!rest.empty() && rest.front() == '<' && rest.back() == '>') {
          diagnostic = here + ": unsupported #include '" + rest +
                       "' (only <metal_stdlib> and quoted \"include/...inc\" includes are allowed)";
          return false;
        } else {
          diagnostic = here + ": invalid #include '" + rest +
                       "' (expected <metal_stdlib> or a quoted \"include/...inc\" path)";
          return false;
        }
        pos = (eol == std::string::npos) ? source.size() : eol + 1;
        continue;
      }
    }
    out += line;
    out += '\n';
    pos = (eol == std::string::npos) ? source.size() : eol + 1;
  }
  if (isStage && !foundStdlib) {
    diagnostic = displayName + ": missing '#include <metal_stdlib>'";
    return false;
  }
  return true;
}

} // namespace

bool PreprocessNativeMetal(const std::string& source, const std::string& name,
                           const std::string& defines, std::string& output,
                           std::string& diagnostic,
                           const NativeIncludeReader& readInclude) {
  output.clear();
  diagnostic.clear();
  try {
    std::string stripped;
    stripped.reserve(source.size());
    std::vector<std::string> includeStack;
    std::unordered_set<std::string> includedOnce;
    if (!ExpandNativeIncludes(source, name, true, readInclude, 0, includeStack, includedOnce,
                              stripped, diagnostic)) {
      return false;
    }
    std::string allDefines = "#define T850_METAL 1\n";
    if (!defines.empty()) {
      allDefines += defines;
      if (defines.back() != '\n') allDefines += '\n';
    }
    std::string processed;
    std::string preprocessDiagnostic;
    if (!t850::PreprocessShader(stripped, name, allDefines, processed, preprocessDiagnostic)) {
      diagnostic = preprocessDiagnostic.empty() ? (name + ": preprocessing failed")
                                                : preprocessDiagnostic;
      return false;
    }
    output = "#include <metal_stdlib>\n" + processed;
    return true;
  } catch (const std::exception& e) {
    diagnostic = name + ": " + e.what();
    return false;
  } catch (...) {
    diagnostic = name + ": unknown preprocessing error";
    return false;
  }
}

bool ParseNativeThreadgroup(const std::string& rawSource, std::array<uint32_t, 3>& localSize,
                            std::string* error) {
  try {
    size_t pos = 0;
    int lineNo = 0;
    while (pos < rawSource.size()) {
      size_t eol = rawSource.find('\n', pos);
      const size_t end = (eol == std::string::npos) ? rawSource.size() : eol;
      const std::string line = rawSource.substr(pos, end - pos);
      ++lineNo;
      const size_t comment = line.find("//");
      if (comment != std::string::npos) {
        const std::string rest = Trim(line.substr(comment + 2));
        static const char kPrefix[] = "T850-THREADGROUP:";
        if (rest.rfind(kPrefix, 0) == 0) {
          std::array<uint32_t, 3> parsed{};
          if (!ParseThreeUints(rest.substr(sizeof(kPrefix) - 1), parsed)) {
            SetError(error, "invalid T850-THREADGROUP comment at line " + std::to_string(lineNo) +
                                " (expected 'X Y Z' positive integers)");
            return false;
          }
          localSize = parsed;
          return true;
        }
      }
      pos = (eol == std::string::npos) ? rawSource.size() : eol + 1;
    }
    SetError(error, "missing '// T850-THREADGROUP: X Y Z' comment");
    return false;
  } catch (...) {
    SetError(error, "failed to parse T850-THREADGROUP comment");
    return false;
  }
}

bool ParseNativeGraphicsStages(const std::string& vsMsl, const std::string& fsMsl,
                               const std::string& vsName, const std::string& fsName,
                               GraphicsResult& out, std::string* error) {
  out = GraphicsResult{};
  try {
    std::string err;
    StageResult vs;
    if (!ParseNativeGraphicsStageText(vsMsl, true, vsName, vs, err)) {
      SetError(error, err);
      out = GraphicsResult{};
      return false;
    }
    StageResult fs;
    if (!ParseNativeGraphicsStageText(fsMsl, false, fsName, fs, err)) {
      SetError(error, err);
      out = GraphicsResult{};
      return false;
    }
    out.vs = std::move(vs);
    out.fs = std::move(fs);
    return true;
  } catch (const std::exception& e) {
    SetError(error, std::string("native graphics parse exception: ") + e.what());
    out = GraphicsResult{};
    return false;
  } catch (...) {
    SetError(error, "native graphics parse: unknown exception");
    out = GraphicsResult{};
    return false;
  }
}

bool ParseNativeComputeStage(const std::string& msl, const std::string& name,
                             const std::array<uint32_t, 3>& localSize, StageResult& out,
                             std::string* error) {
  out = StageResult{};
  try {
    const std::vector<std::string> tok = TokenizeMsl(msl);
    NativeEntryInfo entry;
    std::string err;
    if (!ParseNativeEntrySignature(tok, "kernel", entry, err)) {
      SetError(error, "compute: " + err);
      return false;
    }
    std::vector<ArgMember> args;
    if (!ParseNativeArgsStruct(tok, true, args, err)) {
      SetError(error, "compute: " + err);
      return false;
    }
    bool usesDepth = false;
    for (const auto& a : args) if (a.depthCompare) usesDepth = true;
    StageResult result;
    result.msl = msl;
    result.entryPoint = entry.name;
    result.setBufferIndex = entry.setBufferIndex;
    result.args = std::move(args);
    result.usesDepthCompare = usesDepth;
    result.localSize = localSize;
    result.debugName = name;
    result.valid = true;
    out = std::move(result);
    return true;
  } catch (const std::exception& e) {
    SetError(error, std::string("native compute parse exception: ") + e.what());
    out = StageResult{};
    return false;
  } catch (...) {
    SetError(error, "native compute parse: unknown exception");
    out = StageResult{};
    return false;
  }
}

} // namespace metal
} // namespace t850
