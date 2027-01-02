// Test aid: load with DYLD_INSERT_LIBRARIES. On a crash it prints the call stack and exits with 128+signal,
// so macOS writes no crash report and shows no dialog.
#include <execinfo.h>
#include <signal.h>
#include <unistd.h>
static void on_crash(int s) { void* a[96]; int n = backtrace(a, 96); static const char m[] = "\n[CRASH] call stack:\n"; write(2, m, sizeof m - 1); backtrace_symbols_fd(a, n, 2); _exit(128 + s); }
__attribute__((constructor)) static void install(void) { int g[] = {SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE}; for (int i = 0; i < 6; ++i) signal(g[i], on_crash); }
