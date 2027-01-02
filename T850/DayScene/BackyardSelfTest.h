#pragma once

#include <video/BaseDriver.h>

namespace t850 {

  struct BackyardSelfTestOptions {
    // Steps per gate run. The still-pool gate needs ~2 s, the mass gate ~10 s.
    uint32_t frames = 900;
    // Deterministic step. Fixed rather than the real frame delta so two runs are
    // comparable; the interactive path uses real dt and cannot be compared to itself.
    //
    // 1/300 is chosen deliberately: the still-pool residual scales roughly linearly
    // with dt (measured rms 21.9 mm at 1/60, 19.3 mm at 1/120, 10.4 mm at 1/200,
    // 3.6 mm at 1/400, mean speed 67 / 47 / 30 / 17 mm/s), so a coarse fixed step
    // measures the solver's O(dt) hydrostatic residual rather than a regression. The
    // gate must run at a dt representative of production, where the same pool reads
    // 0.1 mm.
    float fixedDt = 1.0f / 300.0f;
    // Pressure sweeps. Must match production (60): at 20 sweeps the pressure solve
    // leaves residual divergence and the pool drifts instead of staying still, which
    // made the still-pool gate measure convergence depth rather than surface shape.
    // Sweeps per substep for the gates. Kept equal to WaterTunables and to
    // Scenes/BackyardWater.json so the gates validate the configuration that ships:
    // conservation depends on projection convergence (+29.6 cells lost at 60, +4.4 at 120,
    // +0.1 at 240 on the still pool).
    // Sweeps per substep for the gates. 0 keeps `WaterTunables::EffectivePressureIterations()`
    // (120 on desktop, capped on mobile/web) so the gates validate the configuration that
    // ships; `--backyard-iterations N` forces a value to measure another platform's setting.
    uint32_t pressureIterations = 0;
    // Skip the drop gates and run only the still-pool and mass gates.
    bool skipBall = false;
    // Requested cell size in metres; 0 keeps the WaterTunables default. The grid follows.
    float cellSize = 0.0f;
    // Air rise speed in m/s; negative keeps the WaterTunables default (W-29).
    float airRiseSpeed = -1.0f;
    // Substeps. `substepCeiling` is the longest substep in seconds, 0 keeps
    // WaterTunables::maxSubstepDt; `adaptiveSubsteps` is -1 for the WaterTunables default, 0 or 1
    // forces it. Together these are how W-31 compared the old fixed ceiling against the measured
    // one: gates 11 and 13 are the two that run at a production-sized frame step.
    float substepCeiling = 0.0f;
    int adaptiveSubsteps = -1;
  };

  // Runs the backyard water gates against a standalone solver on the real pool grid,
  // with no renderer. Returns 0 when every gate passes, 1 otherwise. Long loops pump
  // window-close/SIGTERM events and log progress every ~5 s at info; a quit request
  // stops cleanly with a `[BackyardSelfTest] interrupted ...` log and returns 130 when
  // no gate failed yet, or 1 if a failure was already recorded.
  //
  // The gates exist because the previous "verified" pass on this branch could not
  // fail: it measured volume and wall penetration but never the surface shape, so a
  // kernel that read its grid row from the wrong dispatch axis survived untouched.
  int RunBackyardSelfTest(BaseDriver* driver, const BackyardSelfTestOptions& options);

} // namespace t850
