#pragma once

namespace t850 {

// In Windows Debug builds with --unattended active (`g_config.unattended`),
// suppress the CRT abort/error/warning message boxes: writes them to stderr
// and selects Retry programmatically for assertions so an attached debugger
// receives the assert breakpoint immediately. Call after the command line and
// config have been applied. No-op on other platforms, Release builds, and
// without --unattended.
void InstallUnattendedCrtReportHook();

} // namespace t850
