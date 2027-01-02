#include <pch.h>

#include <video/SpirvTypeRename.h>

#include <cstring>
#include <string>
#include <unordered_set>

namespace t850 {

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

} // namespace t850
