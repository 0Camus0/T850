#pragma once

#include <algorithm>
#include <chrono>
#include <exception>
#include <functional>
#include <mutex>
#include <string>
#include <utility>

#include <utils/Log.h>

namespace t850 {

// Thrown by LoadingProgress::RequestFrame when a quit request arrived while a loading frame was
// pumped. Callers wrap the load in a catch and shut down normally instead of finishing it.
struct LoadingCancelled {};

class LoadingProgress {
public:
  struct Snapshot {
    std::string phase;
    std::string item;
    std::string detail;
    float completed = 0.0f;
    float total = 1.0f;
    float percent = 0.0f;
    bool active = false;
  };

  using FrameCallback = std::function<void()>;

  class ScopedStep {
  public:
    ScopedStep(std::string phase, std::string item, float weight = 1.0f, bool pumpOnBegin = true)
      : m_weight(weight),
        m_active(LoadingProgress::BeginStep(std::move(phase), std::move(item), pumpOnBegin)) {
    }

    ScopedStep(const char* phase, const std::string& item, float weight = 1.0f, bool pumpOnBegin = true)
      : ScopedStep(std::string(phase ? phase : ""), item, weight, pumpOnBegin) {
    }

    ScopedStep(const ScopedStep&) = delete;
    ScopedStep& operator=(const ScopedStep&) = delete;

    ScopedStep(ScopedStep&& other) noexcept
      : m_weight(other.m_weight),
        m_active(other.m_active) {
      other.m_active = false;
    }

    ScopedStep& operator=(ScopedStep&& other) noexcept {
      if (this != &other) {
        Finish();
        m_weight = other.m_weight;
        m_active = other.m_active;
        other.m_active = false;
      }
      return *this;
    }

    ~ScopedStep() noexcept(false) {
      Finish();
    }

  private:
    void Finish() {
      if (!m_active) return;
      m_active = false;
      LoadingProgress::Advance(m_weight);
    }

    float m_weight = 0.0f;
    bool m_active = false;
  };

  static void Reset(float totalWeight, std::string phase = "Starting", std::string item = "", std::string detail = "") {
    std::lock_guard<std::mutex> lock(s_mutex);
    s_total = (std::max)(totalWeight, 1.0f);
    s_completed = 0.0f;
    s_phase = std::move(phase);
    s_item = std::move(item);
    s_detail = std::move(detail);
    s_active = true;
    s_cancelRequested = false;
    s_cancelled = false;
    s_progressEvents = 0;
    s_quitEventPushed = false;
    s_lastFrame = std::chrono::steady_clock::now() - std::chrono::seconds(1);
  }

  static void Clear() {
    int eventCount = 0;
    int quitAt = -1;
    bool pushQuit = false;
    {
      std::lock_guard<std::mutex> lock(s_mutex);
      eventCount = s_progressEvents;
      quitAt = s_quitAtProgress;
      // Count-only mode (quitAt == 0) and an out-of-range quitAt (loading finished before
      // reaching N) both raise the normal quit path once after logging the total, so a
      // counting/sample run exits cleanly without an arbitrary timeout.
      pushQuit = quitAt >= 0 && !s_quitEventPushed;
      if (pushQuit) s_quitEventPushed = true;
      s_active = false;
      s_completed = 0.0f;
      s_total = 1.0f;
      s_phase.clear();
      s_item.clear();
      s_detail.clear();
      s_cancelRequested = false;
      s_cancelled = false;
    }
    if (quitAt >= 0)
      T8_LOG_INFO("[LoadingProgress] progress events=%d (quitAt=%d)", eventCount, quitAt);
    if (pushQuit) PushQuitEvent();
  }

  // Hidden test hook (--loadingQuitAt N): N > 0 asks for a normal quit (SDL_EVENT_QUIT on
  // desktop; RequestCancel() on Android) at the Nth loading progress call; N == 0 only logs the
  // event count in Clear(). The SDL quit event is consumed by ProcessInput in the loading frame
  // callback, exactly like a window close, which sets m_alive=false and requests
  // LoadingProgress::RequestCancel().
  static void SetQuitAtProgress(int eventIndex) {
    std::lock_guard<std::mutex> lock(s_mutex);
    s_quitAtProgress = eventIndex;
    s_progressEvents = 0;
    s_quitEventPushed = false;
  }

  static int ProgressEventCount() {
    std::lock_guard<std::mutex> lock(s_mutex);
    return s_progressEvents;
  }

  // A quit request (window close, Escape, SIGINT/SIGTERM) arrived while loading. The next
  // RequestFrame that returns from its frame callback throws LoadingCancelled so the loader stops
  // instead of finishing a map that takes tens of seconds to load.
  static void RequestCancel() {
    std::lock_guard<std::mutex> lock(s_mutex);
    s_cancelRequested = true;
  }

  static bool IsCancelRequested() {
    std::lock_guard<std::mutex> lock(s_mutex);
    return s_cancelRequested;
  }

  static void SetFrameCallback(FrameCallback callback) {
    std::lock_guard<std::mutex> lock(s_mutex);
    s_frameCallback = std::move(callback);
  }

  static void ClearFrameCallback() {
    std::lock_guard<std::mutex> lock(s_mutex);
    s_frameCallback = nullptr;
  }

  static void SetCurrent(std::string phase, std::string item, bool pumpFrame = true) {
    SetCurrent(std::move(phase), std::move(item), std::string(), pumpFrame);
  }

  static void SetCurrent(std::string phase, std::string item, std::string detail, bool pumpFrame = true) {
    if (!RecordProgressEvent()) return;
    {
      std::lock_guard<std::mutex> lock(s_mutex);
      s_phase = std::move(phase);
      s_item = std::move(item);
      s_detail = std::move(detail);
    }
    if (pumpFrame) RequestFrame();
  }

  static void SetDetail(std::string detail, bool pumpFrame = true) {
    if (!RecordProgressEvent()) return;
    {
      std::lock_guard<std::mutex> lock(s_mutex);
      s_detail = std::move(detail);
    }
    if (pumpFrame) RequestFrame();
  }

  static void Advance(float weight, bool pumpFrame = true) {
    if (!RecordProgressEvent()) return;
    {
      std::lock_guard<std::mutex> lock(s_mutex);
      s_completed = std::clamp(s_completed + (std::max)(weight, 0.0f), 0.0f, s_total);
    }
    if (pumpFrame) RequestFrame();
  }

  static void Complete(std::string phase = "Ready", std::string item = "") {
    if (!RecordProgressEvent()) return;
    {
      std::lock_guard<std::mutex> lock(s_mutex);
      s_completed = s_total;
      s_phase = std::move(phase);
      s_item = std::move(item);
      s_detail.clear();
    }
    RequestFrame(true);
  }

  static Snapshot GetSnapshot() {
    std::lock_guard<std::mutex> lock(s_mutex);
    Snapshot snapshot;
    snapshot.phase = s_phase;
    snapshot.item = s_item;
    snapshot.detail = s_detail;
    snapshot.completed = s_completed;
    snapshot.total = (std::max)(s_total, 1.0f);
    snapshot.percent = std::clamp((snapshot.completed / snapshot.total) * 100.0f, 0.0f, 100.0f);
    snapshot.active = s_active;
    return snapshot;
  }

  static bool IsActive() {
    std::lock_guard<std::mutex> lock(s_mutex);
    return s_active;
  }

  static void RequestFrame(bool force = false) {
    FrameCallback callback;
    {
      std::lock_guard<std::mutex> lock(s_mutex);
      if (s_cancelled) return;
      callback = s_frameCallback;
      if (!callback) return;
      const auto now = std::chrono::steady_clock::now();
      if (!force && now - s_lastFrame < std::chrono::milliseconds(33)) return;
      s_lastFrame = now;
      if (s_pumping) return;
      s_pumping = true;
    }

    callback();
    bool cancel = false;
    {
      std::lock_guard<std::mutex> lock(s_mutex);
      s_pumping = false;
      cancel = s_cancelRequested;
      if (cancel) s_cancelled = true;
    }
    // A destructor running during stack unwinding must not throw again; s_cancelled stops the
    // remaining ScopedStep destructors from pumping another frame.
    if (cancel && std::uncaught_exceptions() == 0) throw LoadingCancelled{};
  }

private:
  // Defined in LoadingProgress.cpp so this header has no SDL include (Android compiles it
  // without SDL3 include paths). Android uses RequestCancel() for the quit request.
  static void PushQuitEvent();

  // Counts one loading progress call and raises the normal SDL quit event when the hidden
  // --loadingQuitAt index is reached. Returns false when loading is not active.
  static bool RecordProgressEvent() {
    int quitEventAt = 0;
    {
      std::lock_guard<std::mutex> lock(s_mutex);
      if (!s_active) return false;
      ++s_progressEvents;
      if (s_quitAtProgress > 0 && s_progressEvents == s_quitAtProgress && !s_quitEventPushed) {
        s_quitEventPushed = true;
        quitEventAt = s_progressEvents;
      }
    }
    if (quitEventAt > 0) {
      T8_LOG_INFO("[LoadingProgress] requesting quit at progress event %d", quitEventAt);
      PushQuitEvent();
    }
    return true;
  }

  static bool BeginStep(std::string phase, std::string item, bool pumpFrame) {
    if (!RecordProgressEvent()) return false;
    {
      std::lock_guard<std::mutex> lock(s_mutex);
      s_phase = std::move(phase);
      s_item = std::move(item);
      s_detail.clear();
    }
    if (pumpFrame) RequestFrame();
    return true;
  }

  inline static std::mutex s_mutex;
  inline static FrameCallback s_frameCallback;
  inline static bool s_pumping = false;
  inline static bool s_active = false;
  inline static bool s_cancelRequested = false;
  inline static bool s_cancelled = false;
  inline static float s_completed = 0.0f;
  inline static float s_total = 1.0f;
  inline static std::chrono::steady_clock::time_point s_lastFrame = std::chrono::steady_clock::now();
  inline static std::string s_phase;
  inline static std::string s_item;
  inline static std::string s_detail;
  inline static int s_quitAtProgress = -1;
  inline static int s_progressEvents = 0;
  inline static bool s_quitEventPushed = false;
};

} // namespace t850
