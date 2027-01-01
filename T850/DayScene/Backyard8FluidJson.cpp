#include <pch.h>

#include <Backyard8FluidJson.h>

#include <utils/DeviceInfo.h>
#include <utils/Log.h>
#include <utils/ResourceLocator.h>

#include <cmath>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <limits>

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
  if (name == "full") { out = Backyard8DeckQuality::Full; return true; }
  if (name == "quality") { out = Backyard8DeckQuality::Quality; return true; }
  if (name == "balanced") { out = Backyard8DeckQuality::Balanced; return true; }
  if (name == "fast") { out = Backyard8DeckQuality::Fast; return true; }
  return false;
}

const char* Backyard8DeckQualityName(Backyard8DeckQuality quality) {
  switch (quality) {
    case Backyard8DeckQuality::Full: return "full";
    case Backyard8DeckQuality::Quality: return "quality";
    case Backyard8DeckQuality::Balanced: return "balanced";
    case Backyard8DeckQuality::Fast: return "fast";
  }
  return "quality";
}

const Backyard8DeviceOverride& Backyard8DeckOverrideFor(const Backyard8DeckConfig& deck,
                                                        Backyard8DeckQuality quality) {
  switch (quality) {
    case Backyard8DeckQuality::Full: {
      // full means "no override": an all-sentinel set leaves the base profile in force.
      static const Backyard8DeviceOverride kFull;
      return kFull;
    }
    case Backyard8DeckQuality::Quality: return deck.quality;
    case Backyard8DeckQuality::Balanced: return deck.balanced;
    case Backyard8DeckQuality::Fast: return deck.fast;
  }
  return deck.quality;
}

bool ResolveBackyard8DeckQuality(const std::string& explicitName,
                                 const std::string& jsonDefault,
                                 Backyard8DeckQuality& out, std::string& resolvedName) {
  // CLI (explicit) wins over the JSON default; App.cpp folds the
  // T850_BACKYARD8_QUALITY env var into the explicit name before the scene
  // loads, so it sits between the two here. Empty means "not supplied".
  const std::string winner = !explicitName.empty() ? explicitName : jsonDefault;
  if (winner.empty()) {
    out = Backyard8DeckQuality::Quality;
    resolvedName = "quality";
    return true;
  }
  resolvedName = winner;
  return ParseBackyard8DeckQuality(winner, out);
}

bool IsValidBackyard8RestDensityScale(float scale) {
  return std::isfinite(scale) && scale > 0.0f && scale <= 2.0f;
}

bool ValidateBackyard8FluidConfig(const Backyard8FluidConfig& config, std::string& error) {
  error.clear();
  const auto rejectScale = [&error](const char* field, float scale) {
    if (IsValidBackyard8RestDensityScale(scale)) return true;
    char value[64];
    std::snprintf(value, sizeof(value), "%.9g", static_cast<double>(scale));
    error = std::string(field) + " must be finite and in (0, 2], got " + value;
    return false;
  };
  if (!rejectScale("solver.restDensityScale", config.solver.restDensityScale)) return false;
  const auto checkOverride = [&](const char* label, const Backyard8DeviceOverride& level) {
    if (!level.restDensityScale.has_value()) return true;
    return rejectScale((std::string("deck.") + label + ".restDensityScale").c_str(),
                       *level.restDensityScale);
  };
  if (config.android.restDensityScale.has_value() &&
      !rejectScale("android.restDensityScale", *config.android.restDensityScale))
    return false;
  if (!checkOverride("quality", config.deck.quality)) return false;
  if (!checkOverride("balanced", config.deck.balanced)) return false;
  if (!checkOverride("fast", config.deck.fast)) return false;
  if (!config.deck.defaultQuality.empty()) {
    Backyard8DeckQuality ignored;
    if (!ParseBackyard8DeckQuality(config.deck.defaultQuality, ignored)) {
      error = "deck.defaultQuality '" + config.deck.defaultQuality +
              "' is not 'full', 'quality', 'balanced' or 'fast'";
      return false;
    }
  }
  return true;
}

void ApplyBackyard8DeviceOverride(Backyard8FluidConfig& config,
                                  const Backyard8DeviceOverride& override) {
  // Shared by Android and the Deck levels: zero / negative keeps the base
  // value, so a level only lists the fields it actually changes. The optional
  // restDensityScale is distinct because 0 is not a valid scale.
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
  if (override.restDensityScale.has_value())
    config.solver.restDensityScale = *override.restDensityScale;
  if (override.fixedStep > 0.0f) config.scene.fixedStep = override.fixedStep;
  if (override.anisotropy >= 0) config.screenSpace.anisotropy = override.anisotropy != 0;
  if (override.whitewater >= 0) config.whitewater.enabled = override.whitewater != 0;
}

namespace {
void LogDeviceOverride(const char* label, const Backyard8FluidConfig& out) {
  T8_LOG_INFO("[Backyard8] %s: %d substeps x %d iterations, rest density %.4f, "
              "%.3f m spacing, draw %.3f m, depth bias %.3f m, %d smoothing pass(es), "
              "thickness downsample %d, fixed step %.4f s, max steps/frame %d",
              label, out.solver.substeps, out.solver.solverIterations,
              out.solver.restDensityScale, out.solver.particleRadius,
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
  if (!ValidateBackyard8FluidConfig(parsed, error)) {
    T8_LOG_ERROR("[Backyard8] Invalid '%s': %s", path, error.c_str());
    return false;
  }
  // An explicit name is validated even off-Deck: a typo must not silently
  // become the default on the first run and a Deck profile on the next.
  if (!explicitQuality.empty()) {
    Backyard8DeckQuality ignored;
    if (!ParseBackyard8DeckQuality(explicitQuality, ignored)) {
      error = "invalid Steam Deck quality '" + explicitQuality +
              "' (expected full, quality, balanced or fast)";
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
              "' (expected full, quality, balanced or fast)";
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
  const auto nearlyEqual = [](float a, float b) { return std::fabs(a - b) <= 1e-4f; };
  // Name parsing.
  Backyard8DeckQuality q;
  check(ParseBackyard8DeckQuality("full", q) && q == Backyard8DeckQuality::Full, "parse full");
  check(ParseBackyard8DeckQuality("quality", q) && q == Backyard8DeckQuality::Quality,
        "parse quality");
  check(ParseBackyard8DeckQuality("balanced", q) && q == Backyard8DeckQuality::Balanced,
        "parse balanced");
  check(ParseBackyard8DeckQuality("fast", q) && q == Backyard8DeckQuality::Fast, "parse fast");
  check(!ParseBackyard8DeckQuality("ultra", q), "reject ultra");
  check(!ParseBackyard8DeckQuality("Balanced", q), "reject capitalised Balanced");
  check(!ParseBackyard8DeckQuality("", q), "reject empty name");
  // Precedence: explicit > JSON default; all empty -> quality.
  std::string resolved;
  check(ResolveBackyard8DeckQuality("fast", "quality", q, resolved) &&
        q == Backyard8DeckQuality::Fast && resolved == "fast", "explicit beats JSON default");
  check(ResolveBackyard8DeckQuality("", "balanced", q, resolved) &&
        q == Backyard8DeckQuality::Balanced, "JSON default used without explicit");
  check(ResolveBackyard8DeckQuality("full", "quality", q, resolved) &&
        q == Backyard8DeckQuality::Full && resolved == "full", "explicit full accepted");
  check(ResolveBackyard8DeckQuality("", "", q, resolved) &&
        q == Backyard8DeckQuality::Quality && resolved == "quality",
        "all empty resolves to quality");
  check(!ResolveBackyard8DeckQuality("ultra", "balanced", q, resolved) && resolved == "ultra",
        "invalid explicit is rejected, not fallen back");
  // Rest density scale validation shared by solver and overrides.
  check(IsValidBackyard8RestDensityScale(0.8742f) &&
        IsValidBackyard8RestDensityScale(0.8981f) &&
        IsValidBackyard8RestDensityScale(0.904f) &&
        IsValidBackyard8RestDensityScale(0.907f) &&
        IsValidBackyard8RestDensityScale(1.0f) &&
        IsValidBackyard8RestDensityScale(2.0f),
        "restDensityScale accepts finite values in (0, 2]");
  check(!IsValidBackyard8RestDensityScale(0.0f) &&
        !IsValidBackyard8RestDensityScale(-0.1f) &&
        !IsValidBackyard8RestDensityScale(std::numeric_limits<float>::quiet_NaN()) &&
        !IsValidBackyard8RestDensityScale(std::numeric_limits<float>::infinity()) &&
        !IsValidBackyard8RestDensityScale(2.0001f),
        "restDensityScale rejects 0, negative, NaN, Inf and > 2");
  {
    // The shipped values pass, and invalid solver/override/defaultQuality
    // values are rejected by the pure validator the loader calls.
    Backyard8FluidConfig cfg;
    cfg.solver.restDensityScale = 0.907f;
    cfg.deck.quality.restDensityScale = 0.8742f;
    cfg.deck.balanced.restDensityScale = 0.8981f;
    cfg.deck.fast.restDensityScale = 0.904f;
    std::string error;
    const bool valid = ValidateBackyard8FluidConfig(cfg, error);

    Backyard8FluidConfig badSolver = cfg;
    badSolver.solver.restDensityScale = 0.0f;
    std::string solverError;
    const bool rejectsSolver = !ValidateBackyard8FluidConfig(badSolver, solverError) &&
                               solverError.find("solver.restDensityScale") != std::string::npos;

    Backyard8FluidConfig badQuality = cfg;
    badQuality.deck.quality.restDensityScale = 2.5f;
    std::string qualityError;
    const bool rejectsQuality =
        !ValidateBackyard8FluidConfig(badQuality, qualityError) &&
        qualityError.find("deck.quality.restDensityScale") != std::string::npos;

    Backyard8FluidConfig badBalanced = cfg;
    badBalanced.deck.balanced.restDensityScale = std::numeric_limits<float>::quiet_NaN();
    std::string balancedError;
    const bool rejectsBalanced =
        !ValidateBackyard8FluidConfig(badBalanced, balancedError) &&
        balancedError.find("deck.balanced.restDensityScale") != std::string::npos;

    Backyard8FluidConfig badFast = cfg;
    badFast.deck.fast.restDensityScale = -0.1f;
    std::string fastError;
    const bool rejectsFast =
        !ValidateBackyard8FluidConfig(badFast, fastError) &&
        fastError.find("deck.fast.restDensityScale") != std::string::npos;

    Backyard8FluidConfig badAndroid = cfg;
    badAndroid.android.restDensityScale = 0.0f;
    std::string androidError;
    const bool rejectsAndroid =
        !ValidateBackyard8FluidConfig(badAndroid, androidError) &&
        androidError.find("android.restDensityScale") != std::string::npos;

    Backyard8FluidConfig badDefault = cfg;
    badDefault.deck.defaultQuality = "ultra";
    std::string defaultError;
    const bool rejectsDefault =
        !ValidateBackyard8FluidConfig(badDefault, defaultError) &&
        defaultError.find("deck.defaultQuality") != std::string::npos;

    check(valid && rejectsSolver && rejectsQuality && rejectsBalanced && rejectsFast &&
          rejectsAndroid && rejectsDefault,
          "config validation accepts shipped scales and rejects invalid solver/override/default");
  }
  // An all-sentinel override leaves a prepared config untouched.
  {
    Backyard8FluidConfig cfg;
    const Backyard8FluidConfig before = cfg;
    ApplyBackyard8DeviceOverride(cfg, Backyard8DeviceOverride{});
    check(cfg.solver.solverIterations == before.solver.solverIterations &&
          cfg.solver.substeps == before.solver.substeps &&
          cfg.solver.particleRadius == before.solver.particleRadius &&
          cfg.solver.restDensityScale == before.solver.restDensityScale &&
          cfg.particles.radius == before.particles.radius &&
          cfg.particles.depthBias == before.particles.depthBias &&
          cfg.scene.fixedStep == before.scene.fixedStep &&
          cfg.screenSpace.anisotropy == before.screenSpace.anisotropy &&
          cfg.whitewater.enabled == before.whitewater.enabled,
          "empty override keeps base values");
  }
  // restDensityScale is applied only when present; absent keeps the base value.
  {
    Backyard8FluidConfig cfg;
    cfg.solver.restDensityScale = 0.907f;
    Backyard8DeviceOverride override;
    override.restDensityScale = 0.8742f;
    ApplyBackyard8DeviceOverride(cfg, override);
    const bool applied = nearlyEqual(cfg.solver.restDensityScale, 0.8742f);
    Backyard8DeviceOverride absent;
    ApplyBackyard8DeviceOverride(cfg, absent);
    check(applied && nearlyEqual(cfg.solver.restDensityScale, 0.8742f),
          "restDensityScale override applied when present, absent keeps base");
  }
  // Shipped JSON, platform-aware. Run from the DayScene output directory
  // (Scenes/ junction) as other self-tests do.
  const char* kPath = "Scenes/Backyard8Fluid.json";
  {
    // Loader-level check on temp JSON copies: an absent level restDensityScale
    // keeps solver.restDensityScale, and an invalid present value is rejected.
    std::string shipped;
    const bool readShipped = ResourceLocator::Instance().ReadText(kPath, shipped);
    const auto replaceOnce = [](std::string& text, const std::string& from,
                                const std::string& to) {
      const size_t pos = text.find(from);
      if (pos == std::string::npos) return false;
      text.replace(pos, from.size(), to);
      return true;
    };
    std::string missing = shipped;
    const bool erased =
        replaceOnce(missing, "\"restDensityScale\": 0.8742,", "") &&
        replaceOnce(missing, "\"restDensityScale\": 0.8981,", "") &&
        replaceOnce(missing, "\"restDensityScale\": 0.904,", "");
    const std::string missingPath = "backyard8_selftest_missing_scale.json";
    {
      std::ofstream out(missingPath, std::ios::binary | std::ios::trunc);
      out << missing;
    }
    Backyard8FluidConfig missingCfg;
    std::string missingError, missingActive;
    const bool missingLoaded = LoadBackyard8FluidConfig(
        missingPath.c_str(), missingCfg, missingError, "quality", true, missingActive);
    std::remove(missingPath.c_str());

    std::string invalid = shipped;
    const bool replaced = replaceOnce(invalid, "\"restDensityScale\": 0.8742",
                                      "\"restDensityScale\": 0");
    const std::string invalidPath = "backyard8_selftest_bad_scale.json";
    {
      std::ofstream out(invalidPath, std::ios::binary | std::ios::trunc);
      out << invalid;
    }
    Backyard8FluidConfig invalidCfg;
    std::string invalidError, invalidActive;
    const bool invalidRejected = !LoadBackyard8FluidConfig(
        invalidPath.c_str(), invalidCfg, invalidError, "quality", true, invalidActive);
    std::remove(invalidPath.c_str());
#if defined(OS_ANDROID)
    const char* expectedActive = "android";
#else
    const char* expectedActive = "quality";
#endif
    check(readShipped && erased && missingLoaded && missingActive == expectedActive &&
          !missingCfg.deck.quality.restDensityScale.has_value() &&
          nearlyEqual(missingCfg.solver.restDensityScale, 0.907f),
          "JSON missing level restDensityScale keeps the solver value");
    check(replaced && invalidRejected &&
          invalidError.find("deck.quality.restDensityScale") != std::string::npos,
          "JSON invalid level restDensityScale is rejected with the field in the error");
  }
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
           nearlyEqual(cfg.particles.radius / cfg.solver.particleRadius, baseParticleRatio) &&
           nearlyEqual(cfg.particles.depthBias / cfg.solver.particleRadius, baseDepthRatio);
  };
  const auto androidApplied = [&](const Backyard8FluidConfig& cfg, const std::string& active) {
    const Backyard8DeviceOverride& a = cfg.android;
    return active == "android" && cfg.solver.solverIterations == a.solverIterations &&
           cfg.solver.substeps == a.substeps && cfg.solver.particleRadius == a.particleRadius &&
           nearlyEqual(cfg.solver.restDensityScale, 0.907f) &&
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
    check(loaded && cfg.deck.quality.restDensityScale.has_value() &&
          nearlyEqual(*cfg.deck.quality.restDensityScale, 0.8742f) &&
          cfg.deck.balanced.restDensityScale.has_value() &&
          nearlyEqual(*cfg.deck.balanced.restDensityScale, 0.8981f) &&
          cfg.deck.fast.restDensityScale.has_value() &&
          nearlyEqual(*cfg.deck.fast.restDensityScale, 0.904f),
          "Android finds the per-level restDensityScale values");
  }
  for (const char* name : {"full", "quality", "balanced", "fast"}) {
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
  // set only radius + restDensityScale + solver cadence; the omitted
  // smoothing/thickness/anisotropy/whitewater fields are sentinels and must
  // keep the base.
  const Backyard8FluidConfig baseDefaults;
  Backyard8FluidConfig baseCfg;
  bool baseLoaded = false;
  {
    std::string error, active;
    baseLoaded = LoadBackyard8FluidConfig(kPath, baseCfg, error, "", false, active);
    check(baseLoaded && active == "base" && baseCfg.solver.solverIterations == 6 &&
          baseCfg.solver.substeps == 2 && nearlyEqual(baseCfg.solver.restDensityScale, 0.907f) &&
          baseCfg.screenSpace.smoothingIterations == 6 &&
          baseCfg.deck.quality.particleRadius > 0.0f &&
          baseCfg.deck.fast.particleRadius > 0.0f,
          "non-Deck load keeps base (6x2, rest density 0.907, smoothing 6) and finds deck block");
    check(baseLoaded && nearlyEqual(baseCfg.particles.radius, baseDefaults.particles.radius) &&
          nearlyEqual(baseCfg.particles.depthBias, baseDefaults.particles.depthBias),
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
          level.restDensityScale.has_value() &&
          nearlyEqual(cfg.solver.restDensityScale, *level.restDensityScale) &&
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
           "' applies radius + restDensityScale + 6x2 and keeps base rendering")
              .c_str());
    check(ok && baseCfg.solver.particleRadius > 0.0f && cfg.solver.particleRadius > 0.0f &&
          nearlyEqual(cfg.particles.radius / cfg.solver.particleRadius, baseParticleRatio) &&
          nearlyEqual(cfg.particles.depthBias / cfg.solver.particleRadius, baseDepthRatio) &&
          nearlyEqual(cfg.particles.radius,
               baseCfg.particles.radius * (cfg.solver.particleRadius /
                                            baseCfg.solver.particleRadius)) &&
          nearlyEqual(cfg.particles.depthBias,
               baseCfg.particles.depthBias * (cfg.solver.particleRadius /
                                              baseCfg.solver.particleRadius)),
          (std::string("Deck level '") + name +
           "' scales particle radius and depth bias with the solver radius")
              .c_str());
  }
  {
    // full on a Steam Deck selects the unmodified base profile and names itself active.
    Backyard8FluidConfig cfg;
    std::string error, active;
    check(LoadBackyard8FluidConfig(kPath, cfg, error, "full", true, active) &&
          active == "full" &&
          cfg.solver.solverIterations == baseCfg.solver.solverIterations &&
          cfg.solver.substeps == baseCfg.solver.substeps &&
          cfg.solver.particleRadius == baseCfg.solver.particleRadius &&
          nearlyEqual(cfg.solver.restDensityScale, baseCfg.solver.restDensityScale) &&
          cfg.scene.fixedStep == baseCfg.scene.fixedStep &&
          cfg.scene.maxStepsPerFrame == baseCfg.scene.maxStepsPerFrame &&
          nearlyEqual(cfg.particles.radius, baseCfg.particles.radius) &&
          nearlyEqual(cfg.particles.depthBias, baseCfg.particles.depthBias),
          "Deck level 'full' keeps the unmodified base settings");
  }
  {
    Backyard8FluidConfig cfg;
    std::string error, active;
    check(LoadBackyard8FluidConfig(kPath, cfg, error, "", true, active) &&
          cfg.deck.defaultQuality == "quality" && active == "quality" &&
          cfg.deck.quality.restDensityScale.has_value() &&
          nearlyEqual(cfg.solver.restDensityScale, *cfg.deck.quality.restDensityScale),
          "Deck without a name uses deck.defaultQuality (quality)");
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
          cfg.deck.quality.whitewater == -1 &&
          cfg.deck.quality.restDensityScale.has_value() &&
          nearlyEqual(*cfg.deck.quality.restDensityScale, 0.8742f) &&
          cfg.deck.balanced.restDensityScale.has_value() &&
          nearlyEqual(*cfg.deck.balanced.restDensityScale, 0.8981f) &&
          cfg.deck.fast.restDensityScale.has_value() &&
          nearlyEqual(*cfg.deck.fast.restDensityScale, 0.904f),
          "levels differ by radius (0.13/0.145/0.16) and restDensityScale "
          "(0.8742/0.8981/0.904) at shared 6x2, rendering at base");
  }
#endif
  std::cout << "[Backyard8QualitySelfTest] " << (failures == 0 ? "PASS" : "FAIL")
            << " (failures=" << failures << ")\n";
  return failures == 0 ? 0 : 1;
}

}  // namespace t850
