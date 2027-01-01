#include <pch.h>

#include <Backyard8FluidJson.h>

#include <utils/DeviceInfo.h>
#include <utils/Log.h>
#include <utils/ResourceLocator.h>

#include <cmath>
#include <iostream>

#ifdef _MSC_VER
#pragma warning(push)
#pragma warning(disable: 4267 4244)
#endif
#include <glaze/glaze.hpp>
#ifdef _MSC_VER
#pragma warning(pop)
#endif

namespace t850 {

bool ParseBackyard8DeckQuality(const std::string& name, Backyard8DeckQuality& out) {
  if (name == "quality") { out = Backyard8DeckQuality::Quality; return true; }
  if (name == "balanced") { out = Backyard8DeckQuality::Balanced; return true; }
  if (name == "fast") { out = Backyard8DeckQuality::Fast; return true; }
  return false;
}

const char* Backyard8DeckQualityName(Backyard8DeckQuality quality) {
  switch (quality) {
    case Backyard8DeckQuality::Quality: return "quality";
    case Backyard8DeckQuality::Balanced: return "balanced";
    case Backyard8DeckQuality::Fast: return "fast";
  }
  return "balanced";
}

const Backyard8DeviceOverride& Backyard8DeckOverrideFor(const Backyard8DeckConfig& deck,
                                                        Backyard8DeckQuality quality) {
  switch (quality) {
    case Backyard8DeckQuality::Quality: return deck.quality;
    case Backyard8DeckQuality::Balanced: return deck.balanced;
    case Backyard8DeckQuality::Fast: return deck.fast;
  }
  return deck.balanced;
}

bool ResolveBackyard8DeckQuality(const std::string& explicitName,
                                 const std::string& jsonDefault,
                                 Backyard8DeckQuality& out, std::string& resolvedName) {
  // CLI (explicit) wins over the JSON default; App.cpp folds the
  // T850_BACKYARD8_QUALITY env var into the explicit name before the scene
  // loads, so it sits between the two here. Empty means "not supplied".
  const std::string winner = !explicitName.empty() ? explicitName : jsonDefault;
  if (winner.empty()) {
    out = Backyard8DeckQuality::Balanced;
    resolvedName = "balanced";
    return true;
  }
  resolvedName = winner;
  return ParseBackyard8DeckQuality(winner, out);
}

void ApplyBackyard8DeviceOverride(Backyard8FluidConfig& config,
                                  const Backyard8DeviceOverride& override) {
  // Shared by Android and the Deck levels: zero / negative keeps the base
  // value, so a level only lists the fields it actually changes.
  if (override.solverIterations > 0) config.solver.solverIterations = override.solverIterations;
  if (override.substeps > 0) config.solver.substeps = override.substeps;
  if (override.smoothingIterations >= 0)
    config.screenSpace.smoothingIterations = override.smoothingIterations;
  if (override.thicknessDownsample >= 0)
    config.screenSpace.thicknessDownsample = override.thicknessDownsample;
  if (override.maxStepsPerFrame > 0) config.scene.maxStepsPerFrame = override.maxStepsPerFrame;
  if (override.particleRadius > 0.0f) {
    // The drawn particle size follows the solver spacing: scale the draw radius
    // and depth bias by the same ratio as the solver radius. Levels list only
    // solver.particleRadius; the render radius slider edits the scaled value.
    const float baseRadius = config.solver.particleRadius;
    if (baseRadius > 0.0f) {
      const float scale = override.particleRadius / baseRadius;
      config.particles.radius *= scale;
      config.particles.depthBias *= scale;
    }
    config.solver.particleRadius = override.particleRadius;
  }
  if (override.fixedStep > 0.0f) config.scene.fixedStep = override.fixedStep;
  if (override.anisotropy >= 0) config.screenSpace.anisotropy = override.anisotropy != 0;
  if (override.whitewater >= 0) config.whitewater.enabled = override.whitewater != 0;
}

namespace {
void LogDeviceOverride(const char* label, const Backyard8FluidConfig& out) {
  T8_LOG_INFO("[Backyard8] %s: %d substeps x %d iterations, %.3f m spacing, "
              "draw %.3f m, depth bias %.3f m, %d smoothing pass(es), thickness downsample %d, "
              "fixed step %.4f s, max steps/frame %d",
              label, out.solver.substeps, out.solver.solverIterations, out.solver.particleRadius,
              out.particles.radius, out.particles.depthBias,
              out.screenSpace.smoothingIterations, out.screenSpace.thicknessDownsample,
              out.scene.fixedStep, out.scene.maxStepsPerFrame);
}
}  // namespace

bool LoadBackyard8FluidConfig(const char* path, Backyard8FluidConfig& out, std::string& error) {
  std::string activeQuality;
  return LoadBackyard8FluidConfig(path, out, error, "", GetDeviceInfo().steamDeck, activeQuality);
}

bool LoadBackyard8FluidConfig(const char* path, Backyard8FluidConfig& out, std::string& error,
                              const std::string& explicitQuality, bool isSteamDeck,
                              std::string& activeQuality) {
  error.clear();
  activeQuality = "base";
  if (!path || !*path) return true;
  std::string json;
  if (!ResourceLocator::Instance().ReadText(path, json)) {
    T8_LOG_INFO("[Backyard8] No fluid config at '%s'; using the built-in defaults", path);
    return true;
  }
  Backyard8FluidConfig parsed;
  const auto ec = glz::read<glz::opts{.error_on_unknown_keys = true}>(parsed, json);
  if (ec) {
    error = glz::format_error(ec, json);
    T8_LOG_ERROR("[Backyard8] Cannot parse '%s': %s", path, error.c_str());
    return false;
  }
  if (parsed.version != 1) {
    error = "unsupported version";
    T8_LOG_ERROR("[Backyard8] '%s' has unsupported version %d", path, parsed.version);
    return false;
  }
  // An explicit name is validated even off-Deck: a typo must not silently
  // become the default on the first run and a Deck profile on the next.
  if (!explicitQuality.empty()) {
    Backyard8DeckQuality ignored;
    if (!ParseBackyard8DeckQuality(explicitQuality, ignored)) {
      error = "invalid Steam Deck quality '" + explicitQuality +
              "' (expected quality, balanced or fast)";
      T8_LOG_ERROR("[Backyard8] %s", error.c_str());
      return false;
    }
  }
  out = parsed;
#if defined(OS_ANDROID)
  // Mobile profile: the tablet is fill-rate and compute limited at its native resolution.
  // The JSON values are conservative; every field is optional.
  ApplyBackyard8DeviceOverride(out, out.android);
  activeQuality = "android";
  LogDeviceOverride("Android profile quality=android", out);
#else
  if (isSteamDeck) {
    Backyard8DeckQuality quality;
    std::string resolvedName;
    if (!ResolveBackyard8DeckQuality(explicitQuality, parsed.deck.defaultQuality,
                                     quality, resolvedName)) {
      error = "invalid Steam Deck quality '" + resolvedName +
              "' (expected quality, balanced or fast)";
      T8_LOG_ERROR("[Backyard8] %s", error.c_str());
      return false;
    }
    ApplyBackyard8DeviceOverride(out, Backyard8DeckOverrideFor(parsed.deck, quality));
    activeQuality = Backyard8DeckQualityName(quality);
    char label[64];
    std::snprintf(label, sizeof(label), "Deck profile quality=%s", activeQuality.c_str());
    LogDeviceOverride(label, out);
  } else if (!explicitQuality.empty()) {
    // No Deck impact on desktop: the name is recorded, but the base
    // profile stays in force. (Android is in the #if branch above and
    // keeps its android profile instead.)
    T8_LOG_INFO("[Backyard8] Deck quality '%s' selected but this is not a Steam Deck; "
                "using the base profile", explicitQuality.c_str());
  }
#endif
  T8_LOG_INFO("[Backyard8] Fluid config '%s': %d particles max, sphere %.2f m at %.2f, "
              "%s renderer, %d smoothing iteration(s), quality=%s",
              path, out.solver.maxParticles, out.solver.sphereRadius, out.solver.sphereHeight,
              out.particles.renderMode == 1 ? "screen-space" : "splat",
              out.screenSpace.smoothingIterations, activeQuality.c_str());
  return true;
}

int RunBackyard8QualitySelfTest() {
  int failures = 0;
  const auto check = [&failures](bool ok, const char* name) {
    std::cout << (ok ? "[Backyard8QualitySelfTest] PASS: " : "[Backyard8QualitySelfTest] FAIL: ")
              << name << "\n";
    if (!ok) ++failures;
  };
  const auto near = [](float a, float b) { return std::fabs(a - b) <= 1e-4f; };
  // Name parsing.
  Backyard8DeckQuality q;
  check(ParseBackyard8DeckQuality("quality", q) && q == Backyard8DeckQuality::Quality,
        "parse quality");
  check(ParseBackyard8DeckQuality("balanced", q) && q == Backyard8DeckQuality::Balanced,
        "parse balanced");
  check(ParseBackyard8DeckQuality("fast", q) && q == Backyard8DeckQuality::Fast, "parse fast");
  check(!ParseBackyard8DeckQuality("ultra", q), "reject ultra");
  check(!ParseBackyard8DeckQuality("Balanced", q), "reject capitalised Balanced");
  check(!ParseBackyard8DeckQuality("", q), "reject empty name");
  // Precedence: explicit > JSON default; all empty -> balanced.
  std::string resolved;
  check(ResolveBackyard8DeckQuality("fast", "quality", q, resolved) &&
        q == Backyard8DeckQuality::Fast && resolved == "fast", "explicit beats JSON default");
  check(ResolveBackyard8DeckQuality("", "quality", q, resolved) &&
        q == Backyard8DeckQuality::Quality, "JSON default used without explicit");
  check(ResolveBackyard8DeckQuality("", "", q, resolved) &&
        q == Backyard8DeckQuality::Balanced, "all empty resolves to balanced");
  check(!ResolveBackyard8DeckQuality("ultra", "balanced", q, resolved) && resolved == "ultra",
        "invalid explicit is rejected, not fallen back");
  // An all-sentinel override leaves a prepared config untouched.
  {
    Backyard8FluidConfig cfg;
    const Backyard8FluidConfig before = cfg;
    ApplyBackyard8DeviceOverride(cfg, Backyard8DeviceOverride{});
    check(cfg.solver.solverIterations == before.solver.solverIterations &&
          cfg.solver.substeps == before.solver.substeps &&
          cfg.solver.particleRadius == before.solver.particleRadius &&
          cfg.particles.radius == before.particles.radius &&
          cfg.particles.depthBias == before.particles.depthBias &&
          cfg.scene.fixedStep == before.scene.fixedStep &&
          cfg.screenSpace.anisotropy == before.screenSpace.anisotropy &&
          cfg.whitewater.enabled == before.whitewater.enabled,
          "empty override keeps base values");
  }
  // Shipped JSON, platform-aware. Run from the DayScene output directory
  // (Scenes/ junction) as other self-tests do.
  const char* kPath = "Scenes/Backyard8Fluid.json";
#if defined(OS_ANDROID)
  // Android: the loader always applies the android block and reports
  // active="android", whatever the isSteamDeck flag or explicit deck name,
  // so the Deck-level expectations below must not be used here.
  const Backyard8FluidConfig baseDefaults;
  const float baseParticleRatio =
      baseDefaults.particles.radius / baseDefaults.solver.particleRadius;
  const float baseDepthRatio =
      baseDefaults.particles.depthBias / baseDefaults.solver.particleRadius;
  const auto androidScaled = [&](const Backyard8FluidConfig& cfg) {
    return cfg.solver.particleRadius > 0.0f &&
           near(cfg.particles.radius / cfg.solver.particleRadius, baseParticleRatio) &&
           near(cfg.particles.depthBias / cfg.solver.particleRadius, baseDepthRatio);
  };
  const auto androidApplied = [&](const Backyard8FluidConfig& cfg, const std::string& active) {
    const Backyard8DeviceOverride& a = cfg.android;
    return active == "android" && cfg.solver.solverIterations == a.solverIterations &&
           cfg.solver.substeps == a.substeps && cfg.solver.particleRadius == a.particleRadius &&
           cfg.screenSpace.smoothingIterations == a.smoothingIterations &&
           cfg.screenSpace.thicknessDownsample == a.thicknessDownsample &&
           cfg.scene.maxStepsPerFrame == a.maxStepsPerFrame &&
           cfg.scene.fixedStep == a.fixedStep &&
           cfg.screenSpace.anisotropy == (a.anisotropy != 0) &&
           cfg.whitewater.enabled == (a.whitewater != 0) && androidScaled(cfg);
  };
  {
    Backyard8FluidConfig cfg;
    std::string error, active;
    const bool loaded = LoadBackyard8FluidConfig(kPath, cfg, error, "", false, active);
    check(loaded && androidApplied(cfg, active) &&
          cfg.deck.quality.particleRadius > 0.0f && cfg.deck.fast.particleRadius > 0.0f,
          "Android load applies the android block (and finds the deck block)");
    check(loaded && androidScaled(cfg),
          "Android scales particle radius and depth bias with the solver radius");
  }
  for (const char* name : {"quality", "balanced", "fast"}) {
    Backyard8FluidConfig cfg;
    std::string error, active;
    check(LoadBackyard8FluidConfig(kPath, cfg, error, name, true, active) &&
          androidApplied(cfg, active),
          (std::string("Android keeps the android profile for explicit '") + name + "'")
              .c_str());
  }
  {
    Backyard8FluidConfig cfg;
    std::string error, active;
    check(LoadBackyard8FluidConfig(kPath, cfg, error, "", true, active) &&
          androidApplied(cfg, active),
          "Android load without a name uses the android profile");
    Backyard8FluidConfig rejected;
    std::string rejectedError, rejectedActive;
    check(!LoadBackyard8FluidConfig(kPath, rejected, rejectedError, "ultra", true,
                                    rejectedActive) &&
          rejectedError.find("ultra") != std::string::npos,
          "Android load rejects invalid name with the name in the error");
    check(cfg.deck.quality.particleRadius < cfg.deck.balanced.particleRadius &&
          cfg.deck.balanced.particleRadius < cfg.deck.fast.particleRadius &&
          cfg.deck.quality.solverIterations == 6 && cfg.deck.balanced.solverIterations == 6 &&
          cfg.deck.fast.solverIterations == 6 && cfg.deck.quality.substeps == 2 &&
          cfg.deck.balanced.substeps == 2 && cfg.deck.fast.substeps == 2 &&
          cfg.deck.quality.smoothingIterations == -1 && cfg.deck.quality.anisotropy == -1 &&
          cfg.deck.quality.whitewater == -1,
          "levels differ only by radius (0.13/0.145/0.16) at shared 6x2, rendering at base");
  }
#else
  // Non-Android: non-Deck keeps the base, each Deck level applies its own
  // fields, and the JSON default is used when no name is given. The levels
  // set only radius + solver cadence; the omitted smoothing/thickness/
  // anisotropy/whitewater fields are sentinels and must keep the base.
  const Backyard8FluidConfig baseDefaults;
  Backyard8FluidConfig baseCfg;
  bool baseLoaded = false;
  {
    std::string error, active;
    baseLoaded = LoadBackyard8FluidConfig(kPath, baseCfg, error, "", false, active);
    check(baseLoaded && active == "base" && baseCfg.solver.solverIterations == 6 &&
          baseCfg.solver.substeps == 2 && baseCfg.screenSpace.smoothingIterations == 6 &&
          baseCfg.deck.quality.particleRadius > 0.0f &&
          baseCfg.deck.fast.particleRadius > 0.0f,
          "non-Deck load keeps base (6x2, smoothing 6) and finds deck block");
    check(baseLoaded && near(baseCfg.particles.radius, baseDefaults.particles.radius) &&
          near(baseCfg.particles.depthBias, baseDefaults.particles.depthBias),
          "non-Deck base keeps particle radius and depth bias unchanged");
  }
  const float baseParticleRatio = baseCfg.solver.particleRadius > 0.0f
      ? baseCfg.particles.radius / baseCfg.solver.particleRadius : 0.0f;
  const float baseDepthRatio = baseCfg.solver.particleRadius > 0.0f
      ? baseCfg.particles.depthBias / baseCfg.solver.particleRadius : 0.0f;
  for (const char* name : {"quality", "balanced", "fast"}) {
    Backyard8FluidConfig cfg;
    std::string error, active;
    Backyard8DeckQuality parsed;
    ParseBackyard8DeckQuality(name, parsed);
    const bool ok = LoadBackyard8FluidConfig(kPath, cfg, error, name, true, active) &&
                    active == name;
    const Backyard8DeviceOverride& level = Backyard8DeckOverrideFor(cfg.deck, parsed);
    check(ok && cfg.solver.solverIterations == level.solverIterations &&
          cfg.solver.substeps == level.substeps &&
          cfg.solver.particleRadius == level.particleRadius &&
          cfg.screenSpace.smoothingIterations == baseCfg.screenSpace.smoothingIterations &&
          cfg.screenSpace.thicknessDownsample ==
              baseCfg.screenSpace.thicknessDownsample &&
          cfg.scene.maxStepsPerFrame == level.maxStepsPerFrame &&
          cfg.scene.fixedStep == level.fixedStep &&
          cfg.screenSpace.anisotropy == baseCfg.screenSpace.anisotropy &&
          cfg.whitewater.enabled == baseCfg.whitewater.enabled &&
          level.smoothingIterations == -1 && level.thicknessDownsample == -1 &&
          level.anisotropy == -1 && level.whitewater == -1,
          (std::string("Deck level '") + name +
           "' applies radius + 6x2 and keeps base rendering")
              .c_str());
    check(ok && baseCfg.solver.particleRadius > 0.0f && cfg.solver.particleRadius > 0.0f &&
          near(cfg.particles.radius / cfg.solver.particleRadius, baseParticleRatio) &&
          near(cfg.particles.depthBias / cfg.solver.particleRadius, baseDepthRatio) &&
          near(cfg.particles.radius,
               baseCfg.particles.radius * (cfg.solver.particleRadius /
                                            baseCfg.solver.particleRadius)) &&
          near(cfg.particles.depthBias,
               baseCfg.particles.depthBias * (cfg.solver.particleRadius /
                                              baseCfg.solver.particleRadius)),
          (std::string("Deck level '") + name +
           "' scales particle radius and depth bias with the solver radius")
              .c_str());
  }
  {
    Backyard8FluidConfig cfg;
    std::string error, active;
    check(LoadBackyard8FluidConfig(kPath, cfg, error, "", true, active) &&
          active == cfg.deck.defaultQuality,
          "Deck without a name uses deck.defaultQuality");
    Backyard8FluidConfig rejected;
    std::string rejectedError, rejectedActive;
    check(!LoadBackyard8FluidConfig(kPath, rejected, rejectedError, "ultra", true,
                                    rejectedActive) &&
          rejectedError.find("ultra") != std::string::npos,
          "Deck load rejects invalid name with the name in the error");
    check(cfg.deck.quality.particleRadius < cfg.deck.balanced.particleRadius &&
          cfg.deck.balanced.particleRadius < cfg.deck.fast.particleRadius &&
          cfg.deck.quality.solverIterations == 6 && cfg.deck.balanced.solverIterations == 6 &&
          cfg.deck.fast.solverIterations == 6 && cfg.deck.quality.substeps == 2 &&
          cfg.deck.balanced.substeps == 2 && cfg.deck.fast.substeps == 2 &&
          cfg.deck.quality.smoothingIterations == -1 && cfg.deck.quality.anisotropy == -1 &&
          cfg.deck.quality.whitewater == -1,
          "levels differ only by radius (0.13/0.145/0.16) at shared 6x2, rendering at base");
  }
#endif
  std::cout << "[Backyard8QualitySelfTest] " << (failures == 0 ? "PASS" : "FAIL")
            << " (failures=" << failures << ")\n";
  return failures == 0 ? 0 : 1;
}

}  // namespace t850
