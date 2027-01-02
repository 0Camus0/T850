#pragma once

#include <cstddef>

namespace t850::platform {

  // Ask the C allocator to return already-free pages to the operating system.
  // Apple: malloc_zone_pressure_relief(nullptr, 0); glibc: malloc_trim(0);
  // elsewhere: no-op. Returns the number of bytes the platform reports as
  // reclaimed (Apple), or 0 when the platform does not report a byte count.
  std::size_t ReleaseFreeMemory();

  // Current process memory use in bytes, 0 when unavailable.
  // Apple uses task_info(TASK_VM_INFO).phys_footprint, the value iOS memory
  // limits account as footprint; Windows uses WorkingSetSize; Linux VmRSS.
  std::size_t GetProcessMemoryBytes();

  // Bytes currently allocated from the process C allocator (not free pages),
  // 0 when unavailable. Used by --scene-reload-test to log live malloc.
  std::size_t GetLiveMallocBytes();

}
