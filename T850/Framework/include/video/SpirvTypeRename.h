#pragma once

#include <cstdint>
#include <vector>

namespace t850 {

// Rename SPIR-V OpName of every type id (OpType* 19..39) to "<name>_t".
// SPIRV-Cross reuses one MSL struct per element type and names it after the first
// SSBO variable; without the suffix Metal rejects `struct Positions` + member
// `Positions`. Rebuilds the module because the literal length changes.
void RenameTypeNames(std::vector<uint32_t>& spirv);

} // namespace t850
