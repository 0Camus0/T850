#include <pch.h>

#include <utils/SelfTestEvents.h>
#include <utils/Log.h>

// Android builds the Framework without SDL3 headers or library (the native
// ANativeWindow path owns the window), so SDL is included and polled only off Android.
// On Android Poll() has no window events to drain: the window-close quit request stays
// false and only SIGINT/SIGTERM (handled below) can request a quit; everything else is
// unchanged.
#if !defined(OS_ANDROID)
#include <SDL3/SDL.h>
#endif

#include <algorithm>
#include <chrono>
#include <cmath>
#include <csignal>
#include <thread>

namespace t850 {
namespace {

  volatile std::sig_atomic_t g_selfTestSignal = 0;
  int g_selfTestSignalRefs = 0;
#if !defined(__EMSCRIPTEN__)
  using SignalHandler = void (*)(int);
  SignalHandler g_previousSigInt = SIG_DFL;
  SignalHandler g_previousSigTerm = SIG_DFL;

  void SelfTestSignalHandler(int signalNumber) {
    g_selfTestSignal = signalNumber;
  }
#endif

  double NowSeconds() {
    return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
  }

} // namespace

  SelfTestEvents::SelfTestEvents(const char* tag)
    : m_tag(tag ? tag : "[SelfTest]") {
    m_start = NowSeconds();
    m_lastProgress = m_start;
    m_lastPoll = 0.0;
#if !defined(__EMSCRIPTEN__)
    if (g_selfTestSignalRefs++ == 0) {
      g_selfTestSignal = 0;
      g_previousSigInt = std::signal(SIGINT, SelfTestSignalHandler);
      g_previousSigTerm = std::signal(SIGTERM, SelfTestSignalHandler);
    }
#endif
  }

  SelfTestEvents::~SelfTestEvents() {
#if !defined(__EMSCRIPTEN__)
    if (--g_selfTestSignalRefs == 0) {
      std::signal(SIGINT, g_previousSigInt);
      std::signal(SIGTERM, g_previousSigTerm);
      g_selfTestSignal = 0;
    }
#endif
  }

  bool SelfTestEvents::Poll() {
    if (!m_quit) {
#if !defined(__EMSCRIPTEN__)
      const int signalNumber = static_cast<int>(g_selfTestSignal);
      if (signalNumber != 0) {
        m_quit = true;
        if (signalNumber == SIGINT) m_reason = "SIGINT";
        else if (signalNumber == SIGTERM) m_reason = "SIGTERM";
        else m_reason = "signal";
      }
#endif
    }
#if !defined(OS_ANDROID)
    if (!m_quit && (SDL_WasInit(SDL_INIT_VIDEO) & SDL_INIT_VIDEO) != 0) {
      SDL_PumpEvents();
      SDL_Event event;
      while (SDL_PollEvent(&event)) {
        if (event.type == SDL_EVENT_QUIT || event.type == SDL_EVENT_WINDOW_CLOSE_REQUESTED) {
          if (!m_quit) {
            m_quit = true;
            m_reason = "window close";
          }
        }
      }
    }
#else
    // Android has no SDL window events here; the window-close quit request stays
    // false, and only the SIGINT/SIGTERM flag above can set m_quit.
#endif
    m_lastPoll = NowSeconds();
    m_ticksSincePoll = 0;
    return m_quit;
  }

  bool SelfTestEvents::Tick(const char* stage, uint64_t step, uint64_t total) {
    if (stage) m_lastStage = stage;
    m_lastStep = step;
    m_lastTotal = total;
    ++m_ticksSincePoll;
    const double now = NowSeconds();
    if (m_ticksSincePoll >= kPollEveryTicks || now - m_lastPoll >= 0.1) {
      Poll();
    }
    if (m_quit) return true;
    if (now - m_lastProgress >= m_interval) {
      m_lastProgress = now;
      T8_LOG_INFO("%s progress: stage=%s step=%llu of %llu", m_tag, m_lastStage,
                  static_cast<unsigned long long>(m_lastStep),
                  static_cast<unsigned long long>(m_lastTotal));
    }
    return false;
  }

  bool SelfTestEvents::WaitSeconds(double seconds, const char* stage) {
    const uint64_t totalSeconds = seconds > 0.0
      ? static_cast<uint64_t>(std::ceil(seconds)) : 0;
    m_lastStage = stage ? stage : "wait";
    m_lastStep = 0;
    m_lastTotal = totalSeconds;
    if (seconds <= 0.0) return Poll();
    const double start = NowSeconds();
    for (;;) {
      if (Poll()) return true;
      const double elapsed = NowSeconds() - start;
      if (elapsed >= seconds) {
        Tick(m_lastStage, totalSeconds, totalSeconds);
        return QuitRequested();
      }
      const uint64_t second = static_cast<uint64_t>(elapsed) + 1;
      if (second > m_lastStep) {
        if (Tick(m_lastStage, second, totalSeconds)) return true;
      }
      const double remaining = seconds - (NowSeconds() - start);
      if (remaining > 0.0) {
        std::this_thread::sleep_for(
          std::chrono::duration<double>((std::min)(remaining, 0.05)));
      }
    }
  }

  void SelfTestEvents::LogInterrupted() const {
    T8_LOG_INFO("%s interrupted (%s) at step %llu of %llu (stage: %s)", m_tag,
                (m_reason && *m_reason) ? m_reason : "quit request",
                static_cast<unsigned long long>(m_lastStep),
                static_cast<unsigned long long>(m_lastTotal),
                m_lastStage ? m_lastStage : "?");
  }

} // namespace t850
