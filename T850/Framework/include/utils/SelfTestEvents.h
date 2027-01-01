#ifndef T850_SELF_TEST_EVENTS_H
#define T850_SELF_TEST_EVENTS_H

#include <cstdint>

namespace t850 {

  // Event pump and progress heartbeat for self-tests that run their own loops outside
  // RootFramework::UpdateApplication() (compute, fluid and backyard water self-tests).
  //
  // It drains SDL events (window close / SDL_EVENT_QUIT) on SDL platforms and watches
  // SIGTERM/SIGINT on every platform, without depending on LinuxFramework or
  // Win32Framework. Android has no SDL headers/library (native ANativeWindow), so its
  // Poll() watches the signals only and the window-close quit request stays false. Long
  // loops call Tick() once per step: events/signals are polled every few steps (or 100 ms
  // at most), and an info-level `progress: stage=... step=N of M` line is logged about
  // every five seconds, never more often. Once a quit request arrives, Tick() returns true
  // so the caller can stop, call LogInterrupted() and return 130 (or 1 if a gate failed).
  class SelfTestEvents {
  public:
    // Exit code for an interrupted self-test that recorded no failure (128 + SIGINT,
    // used for every interruption: SIGINT, SIGTERM or window close). A recorded gate
    // failure keeps exit code 1; a clean PASS/SKIP is 0.
    static constexpr int kInterruptedExitCode = 130;

    // Returns 1 when a gate already failed, otherwise kInterruptedExitCode (130).
    static int InterruptedExitCode(int failureCount) {
      return failureCount > 0 ? 1 : kInterruptedExitCode;
    }
    explicit SelfTestEvents(const char* tag);
    ~SelfTestEvents();
    SelfTestEvents(const SelfTestEvents&) = delete;
    SelfTestEvents& operator=(const SelfTestEvents&) = delete;

    // Call once per loop step. Updates the last known stage/step/total, polls events and
    // signals (throttled), logs progress when the interval elapsed and returns true once
    // a quit request has been seen.
    bool Tick(const char* stage, uint64_t step, uint64_t total);

    // Polls SDL events and signal flags immediately; returns true if a quit request is
    // pending (window close or SIGTERM/SIGINT). Android has no SDL window events here, so
    // only SIGTERM/SIGINT can request a quit there.
    bool Poll();

    // Interruptible sleep in 50 ms slices with per-second progress ticks. Returns true if
    // a quit request interrupted the wait. The last stage/step/total are remembered for
    // LogInterrupted().
    bool WaitSeconds(double seconds, const char* stage);

    bool QuitRequested() const { return m_quit; }
    const char* QuitReason() const { return m_reason; }
    void SetProgressInterval(double seconds) { m_interval = seconds > 0.0 ? seconds : 5.0; }

    // Logs `<tag> interrupted (<reason>) at step N of M (stage: <stage>)` using the last
    // Tick()/WaitSeconds() position. Does not log PASS; the caller returns
    // InterruptedExitCode(failures): 1 when a failure was recorded, otherwise 130.
    void LogInterrupted() const;

  private:
    static constexpr unsigned kPollEveryTicks = 8;

    const char* m_tag = "[SelfTest]";
    bool m_quit = false;
    const char* m_reason = "";
    double m_interval = 5.0;
    double m_start = 0.0;
    double m_lastProgress = 0.0;
    double m_lastPoll = 0.0;
    unsigned m_ticksSincePoll = 0;
    const char* m_lastStage = "start";
    uint64_t m_lastStep = 0;
    uint64_t m_lastTotal = 0;
  };

} // namespace t850

#endif // T850_SELF_TEST_EVENTS_H
