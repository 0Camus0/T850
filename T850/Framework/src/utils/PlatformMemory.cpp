#include <pch.h>
#include <utils/PlatformMemory.h>

#include <cstdio>
#include <cstdlib>

#if defined(OS_MAC) || defined(OS_IOS)
  #include <mach/mach.h>
  #include <malloc/malloc.h>
#elif defined(OS_WINDOWS)
  #define WIN32_LEAN_AND_MEAN
  #include <windows.h>
  #include <psapi.h>
#elif defined(__GLIBC__)
  #include <malloc.h>
  #include <unistd.h>
  #include <fstream>
  #include <string>
#endif

namespace t850::platform {

  std::size_t ReleaseFreeMemory() {
#if defined(OS_MAC) || defined(OS_IOS)
    return malloc_zone_pressure_relief(nullptr, 0);
#elif defined(__GLIBC__)
    malloc_trim(0);
    return 0;
#else
    return 0;
#endif
  }

  std::size_t GetProcessMemoryBytes() {
#if defined(OS_MAC) || defined(OS_IOS)
    task_vm_info_data_t info{};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    const kern_return_t result = task_info(
        mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count);
    if (result != KERN_SUCCESS) return 0;
    return static_cast<std::size_t>(info.phys_footprint);
#elif defined(OS_WINDOWS)
    PROCESS_MEMORY_COUNTERS pmc{};
    if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof(pmc)))
      return static_cast<std::size_t>(pmc.WorkingSetSize);
    return 0;
#elif defined(__GLIBC__)
    std::ifstream file("/proc/self/status");
    std::string line;
    while (std::getline(file, line)) {
      if (line.rfind("VmRSS:", 0) == 0) {
        std::size_t kb = 0;
        if (sscanf(line.c_str(), "VmRSS: %zu kB", &kb) == 1)
          return kb * 1024u;
      }
    }
    return 0;
#else
    return 0;
#endif
  }

  std::size_t GetLiveMallocBytes() {
#if defined(OS_MAC) || defined(OS_IOS)
    malloc_statistics_t stats{};
    malloc_zone_statistics(malloc_default_zone(), &stats);
    return static_cast<std::size_t>(stats.size_in_use);
#elif defined(__GLIBC__) && (__GLIBC__ > 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ >= 33))
    const struct mallinfo2 info = mallinfo2();
    return static_cast<std::size_t>(info.uordblks);
#elif defined(__GLIBC__)
    const struct mallinfo info = mallinfo();
    return static_cast<std::size_t>(info.uordblks);
#else
    return 0;
#endif
  }

}
