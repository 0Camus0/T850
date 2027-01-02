#include <pch.h>

#include <debug/CrashDiagnostics.h>
#include <core/Config.h>

#if defined(OS_WINDOWS) && defined(_DEBUG) && defined(_MSC_VER)
#include <crtdbg.h>
#include <cstdio>
#include <cstring>
#include <stdlib.h>
#include <windows.h>
#endif

namespace t850 {

#if defined(OS_WINDOWS) && defined(_DEBUG) && defined(_MSC_VER)
namespace {

// Handles every CRT report class when --unattended is active: assertions,
// errors and warnings are written to stderr (and the debugger output) and the
// CRT message box is suppressed. Without --unattended the hook is not
// installed and the CRT behaviour is unchanged.
int __cdecl UnattendedCrtReportHook(int reportType, char* message, int* returnValue) {
  if (!t850::g_config.unattended) return FALSE;
  if (message) {
    std::fputs(message, stderr);
    const std::size_t length = std::strlen(message);
    if (length == 0 || message[length - 1] != '\n') std::fputc('\n', stderr);
    std::fflush(stderr);
    OutputDebugStringA(message);
  }
  if (reportType == _CRT_ASSERT && returnValue)
    *returnValue = 1; // Retry: invoke _CrtDbgBreak without showing the dialog.
  return TRUE;
}

} // namespace
#endif

void InstallUnattendedCrtReportHook() {
#if defined(OS_WINDOWS) && defined(_DEBUG) && defined(_MSC_VER)
  if (!t850::g_config.unattended) return;
  // Suppress the abort message box / Watson reportfault and send CRT error
  // output to stderr instead of a dialog.
  _set_abort_behavior(0, _WRITE_ABORT_MSG | _CALL_REPORTFAULT);
  _set_error_mode(_OUT_TO_STDERR);
  _CrtSetReportMode(_CRT_ASSERT, _CRTDBG_MODE_FILE);
  _CrtSetReportFile(_CRT_ASSERT, _CRTDBG_FILE_STDERR);
  _CrtSetReportMode(_CRT_ERROR, _CRTDBG_MODE_FILE);
  _CrtSetReportFile(_CRT_ERROR, _CRTDBG_FILE_STDERR);
  _CrtSetReportMode(_CRT_WARN, _CRTDBG_MODE_FILE);
  _CrtSetReportFile(_CRT_WARN, _CRTDBG_FILE_STDERR);
  _CrtSetReportHook2(_CRT_RPTHOOK_INSTALL, UnattendedCrtReportHook);
#endif
}

} // namespace t850
