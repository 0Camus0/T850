#pragma once

// Backyard8: the Backyard scene (index 7) running on a particle fluid instead of the
// Eulerian VOF solver.
//
// Everything shared - asset loading, cameras, the ball body model, picking, wind, the
// quick bar, the Dev GUI and the render graph - is inherited from BackyardScene. This
// scene overrides only the fluid lifecycle: TryInitialize, Step, Reset and the surface
// binding. See simulation/PbfFluid.h for the solver.
//
// Backyard (7) is untouched and keeps using FluidSimulation, so the two are directly
// comparable via --scene 7 / --scene 8.
//
// All tuning comes from Scenes/Backyard8Fluid.json (Backyard8FluidJson.h). Command-line
// flags override the file; the Dev GUI edits the live values.

#include <BackyardScene.h>
#include <Backyard8FluidJson.h>
#include <scene/ParticleSystem.h>
#include <simulation/PbfFluid.h>

#include <string>

class Backyard8Scene final : public BackyardScene {
public:
  Backyard8Scene();
  ~Backyard8Scene() override;

  // Startup loads the first scene through InitVars()/CreateAssets() directly (App::InitVars),
  // and later transitions go through OnLoadScene(). Both paths must start the particle
  // solver, so the hook is CreateAssets and InitPbf is idempotent.
  void CreateAssets() override;
  void OnLoadScene() override;
  void OnDestoryScene() override;
  void DestroyAssets() override;
  void OnUpdate(float deltaSeconds) override;
  void DrawDevGui(t850::DevGuiContext& gui) override;
  // Android: replace the inherited Backyard 7 quick bar (balls/wind) with the three
  // particle-fluid actions. Desktop keeps the inherited bar; its Dev GUI has the full set.
  void DrawGameplayGui(t850::DevGuiContext& gui) override;
  // Scene 8's opening is the WATER sphere. The scripted ball is a solid mesh, so drawing it
  // put an opaque ball where the water should be.
  bool StartModeUsesBall() const override { return false; }
  // This scene runs the particle solver, not the Eulerian one.
  bool UsesVofFluid() const override { return false; }

  // --backyard-start water|lake|balls, shared with Backyard 7's flag.
  static void SetStartMode(int mode) { s_startMode = mode; }
  // --pbf-iterations N / --pbf-substeps N / --pbf-radius M
  static void SetSolverIterations(int n) { s_solverIterations = (std::max)(n, 1); }
  static void SetSubsteps(int n) { s_substeps = (std::max)(n, 1); }
  static void SetParticleRadius(double r) { s_particleRadius = r; }
  // Retained for command-line compatibility; the particle scene has no overflow height.
  static void SetOverflowHeight(double) {}
  static void SetMassAuditFrames(int n) { s_diagFrames = (std::max)(n, 0); }
  static void SetArtPressure(double k, double n) { s_artK = k; if (n >= 0.0) s_artN = n; }
  static void SetViscosity(double c) { s_viscosity = c; }
  static void SetMaxVelocity(double v) { s_maxVelocity = v; }
  static void SetGravity(double g) { s_gravity = g; }
  // --pbf-wind <speed> <headingDegrees>: surface wind, heading measured from +X toward +Z.
  static void SetWind(double speed, double headingDeg);
  // --fluid-render splat|screen-space. -1 keeps the config file's value.
  static void SetRenderMode(int mode) { s_renderMode = mode; }
  // --fluid-config <path>.
  static void SetConfigPath(const char* path) { if (path && *path) s_configPath = path; }
  // --backyard8-quality full|quality|balanced|fast (also T850_BACKYARD8_QUALITY).
  // Validates before the config loads; returns false for an unknown name so
  // App can exit nonzero instead of silently falling back. full selects the
  // unmodified base profile; quality/balanced/fast select the tuned Deck levels.
  // The name only
  // selects a Deck level: LoadFluidConfig applies it when GetDeviceInfo()
  // reports a Steam Deck (or T850_BACKYARD8_FORCE_DECK=1 forces it for
  // off-Deck checks); desktop keeps the base profile and Android
  // keeps its android profile.
  static bool SetDeckQuality(const std::string& name,
                             const char* source = "--backyard8-quality");

private:
  bool LoadFluidConfig();
  bool InitPbf();
  bool ReinitializePbf();
  // Queue a PBF re-seed for the start of the next OnUpdate. GUI/quick-action callers use
  // this instead of reinitializing in place while the current frame is already recorded.
  bool RequestPbfRestart();
  // True when the pending WhitewaterSettings() differs from the live solver's buffer layout.
  bool WhitewaterLayoutWouldResize() const;
  void BuildSettings(t850::PbfSettings& out) const;
  void BuildParticleDesc();
  void RegisterParticleSystem();
  // renderMode 1, or the particle renderer's water style (renderMode 0, alpha blend, style 0):
  // the water shade of the screen-space pipeline.
  bool UsesWaterShade() const;
  // The particle renderer's water style: the screen-space pipeline with surfel splatting.
  bool UsesSurfels() const;
  void ApplyRenderModeToGraph();
  void ApplyStartMode();
  // Four panels: the solver (with the renderer combo), one per renderer (the two are
  // exclusive: only the selected renderer says ACTIVE), and the water shade, whose settings
  // both renderers' water paths draw with.
  void PerformSceneQuickAction(QuickBarAction action) override;
#ifdef OS_ANDROID
  // Bottom-centre bar: restart still, restart with the falling water ball, and switch
  // between screen-space and particle rendering.
  void DrawScene8QuickBar();
#endif
  void DrawSolverPanel(t850::DevGuiContext& gui);
  void DrawParticlePanel(t850::DevGuiContext& gui);
  void DrawScreenSpacePanel(t850::DevGuiContext& gui);
  void DrawWaterShadingPanel(t850::DevGuiContext& gui);
  // Debug instrument: T850_PBF_DUMP="60,300,1200" writes particle fields to T850_PBF_DUMP_DIR
  // (default: the working directory) and logs a Y histogram. Used to validate boundary
  // behaviour; it costs nothing when the variable is unset.
  void DumpParticleFieldsIfRequested();

  static int s_startMode;
  static int s_solverIterations;
  static int s_substeps;
  static double s_particleRadius;
  static int s_diagFrames;
  static double s_artK, s_artN, s_viscosity, s_maxVelocity, s_gravity;
  static double s_windSpeed, s_windHeading;
  static int s_renderMode;
  static const char* s_configPath;
  static std::string s_quality;  // empty = not supplied; validated by SetDeckQuality

  // [Backyard8][timing] cadence: accumulate sim/wall/steps and log every
  // 5 s of wall time on every device, so slow motion is visible off-Deck too.
  void AccumulateTiming(float deltaSeconds, int steps, bool capped, float stepSeconds);

  t850::Backyard8FluidConfig m_config;
  bool m_configLoaded = false;
  std::string m_activeQuality = "base";  // "base", "android" or a Deck level name
  bool m_deckProfileApplied = false;
  float m_timingWall = 0.0f;
  float m_timingSim = 0.0f;
  int m_timingSteps = 0;
  int m_timingCapped = 0;
  int m_timingFrames = 0;
  t850::ParticleSystemDesc m_particleDesc;
  t850::PbfFluid m_pbf;
  t850::PbfFluid::Diagnostics m_lastDiag;
  bool m_diagValid = false;
  int m_diagCounter = 0;
  // Fixed-timestep accumulator. A variable dt from a hitch is larger than the position
  // projection can absorb; clamp and step from the config.
  float m_pbfAccumulator = 0.0f;
  bool m_settlePending = false;   // a resting pool was seeded: settle it before the next frame
  // Seeding sliders re-seed on release, not every frame of a drag (-1 = no pending re-seed).
  float m_reseedDelay = -1.0f;
  bool m_pendingRestart = false;
  bool m_pendingWhitewaterApply = false;
  bool m_pendingWhitewaterResize = false;
  bool m_anisotropyErrorLogged = false;
  bool m_whitewaterErrorLogged = false;
  // Names and settings of the solver's whitewater; call before PbfFluid::TryInitialize.
  void ConfigureWhitewater();
  // The solver's whitewater settings built from the config, with the solver's own clamps
  // (maxDiffuse 64..1<<20, wetResolution 16..2048, wetTexel >= 0.01) applied up front.
  t850::PbfWhitewaterSettings WhitewaterSettings() const;
};
