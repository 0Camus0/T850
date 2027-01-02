#include <pch.h>

#include <debug/LoadingProgress.h>

#include <utils/Log.h>

#if !defined(OS_ANDROID)
#include <SDL3/SDL.h>
#endif

namespace t850 {

void LoadingProgress::PushQuitEvent() {
#if defined(OS_ANDROID)
  // Android does not link SDL3; use the same cancel request as the desktop fallback.
  RequestCancel();
#else
  if ((SDL_WasInit(SDL_INIT_VIDEO) & SDL_INIT_VIDEO) != 0) {
    SDL_Event quitEvent{};
    quitEvent.type = SDL_EVENT_QUIT;
    if (!SDL_PushEvent(&quitEvent))
      T8_LOG_ERROR("[LoadingProgress] SDL_PushEvent(SDL_EVENT_QUIT) failed: %s", SDL_GetError());
  } else {
    // No SDL video queue (headless/unit context): fall back to the same cancel request.
    RequestCancel();
  }
#endif
}

} // namespace t850
