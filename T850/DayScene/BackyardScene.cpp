#include <pch.h>

#include <BackyardScene.h>

#include <core/Config.h>
#include <core/EngineContext.h>
#include <BackyardWaterJson.h>
#include <imgui/DevGuiContext.h>
#include <scene/IBLResources.h>
#include <scene/RenderMesh.h>
#include <scene/SceneDescriptor.h>
#include <scene/PrimitiveManager.h>
#include <utils/Log.h>
#include <utils/ResourceLocator.h>

#include <array>
#include <chrono>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#ifdef OS_ANDROID
#include <android/input.h>
#endif

namespace {
  // The descriptor and render-graph paths are members (m_descriptorPath /
  // m_renderGraphPath) so Backyard8Scene can inherit every loader and point them at its
  // own copies of the JSON. See BackyardScene::BackyardScene().
  // W-11: the water tunables file. Separate from the scene descriptor because glaze
  // cannot be included in SceneDescriptor.h without breaking DayScene.cpp (see
  // BackyardWaterJson.h).
  // Water tunables and ball palette paths are members too (m_waterTunablesPath /
  // m_ballPalettePath).
  // Mouse drag limits: the steering speed bounds the solver's boundary velocity and its
  // substep count; the ceiling keeps a held ball within sight of the pool.
  constexpr float kMaxDragSpeed = 6.0f;          // m/s
  constexpr float kMaxDragHeightAboveWater = 2.5f; // m

  // Compass name for a wind heading in degrees, measured from +X toward +Z. Shared by the
  // debug panel and the quick bar so the two readouts cannot drift apart.
  const char* WindCompassLabel(float headingDeg) {
    if (headingDeg < 22.5f || headingDeg >= 337.5f) return "+X (east)";
    if (headingDeg < 67.5f) return "+X+Z";
    if (headingDeg < 112.5f) return "+Z (south)";
    if (headingDeg < 157.5f) return "-X+Z";
    if (headingDeg < 202.5f) return "-X (west)";
    if (headingDeg < 247.5f) return "-X-Z";
    if (headingDeg < 292.5f) return "-Z (north)";
    return "+X-Z";
  }

#ifdef OS_ANDROID
  // Touch layout helpers. Local to this translation unit: DayScene keeps its own copy for its
  // virtual controls, and six lines of circle maths are not worth a shared header.
  bool PointInsideCircle(float x, float y, const ImVec2& center, float radius) {
    const float dx = x - center.x;
    const float dy = y - center.y;
    return (dx * dx + dy * dy) <= radius * radius;
  }

  XVECTOR2 StickAxisFromPoint(float x, float y, const ImVec2& center, float radius) {
    constexpr float kDeadZone = 0.12f;
    const float dx = x - center.x;
    const float dy = y - center.y;
    const float length = std::sqrt(dx * dx + dy * dy);
    if (length <= radius * kDeadZone) return XVECTOR2(0.0f, 0.0f);
    const float scale = 1.0f / (std::max)(radius, 1.0f);
    XVECTOR2 axis(dx * scale, dy * scale);
    const float axisLength = axis.Length();
    if (axisLength > 1.0f) axis /= axisLength;
    return axis;
  }

  int FindPointerIndex(AInputEvent* event, int pointerId) {
    if (pointerId < 0 || !event) return -1;
    const size_t count = AMotionEvent_getPointerCount(event);
    for (size_t index = 0; index < count; ++index) {
      if (AMotionEvent_getPointerId(event, index) == pointerId) return static_cast<int>(index);
    }
    return -1;
  }

  void DrawTouchCircle(ImDrawList* drawList, const ImVec2& center, float radius, const char* label) {
    drawList->AddCircleFilled(center, radius, IM_COL32(12, 16, 20, 96), 32);
    drawList->AddCircle(center, radius, IM_COL32(232, 238, 244, 150), 32, 2.0f);
    if (label) {
      const ImVec2 size = ImGui::CalcTextSize(label);
      drawList->AddText(ImVec2(center.x - size.x * 0.5f, center.y - size.y * 0.5f),
                        IM_COL32(240, 244, 248, 220), label);
    }
  }
#endif

  struct BackyardAsset {
    const char* path;
    const char* label;
  };

  // Emitted by scripts/blender/build_backyard.py. Each glTF node already
  // carries its authored world transform, so instances stay at the origin.
  constexpr std::array<BackyardAsset, 7> kBackyardAssets = {{
    {"Models/Backyard/Backyard_Ground.glb", "ground"},
    {"Models/Backyard/Backyard_House.glb", "house"},
    {"Models/Backyard/Backyard_Pool.glb", "pool"},
    {"Models/Backyard/Backyard_Wall.glb", "wall"},
    {"Models/Backyard/Backyard_Props.glb", "props"},
    {"Models/Backyard/Backyard_Water.glb", "water"},
    // Unit-radius sphere at the origin, emitted by scripts/models/build_ball.py.
    // The scene positions and scales it every frame from the simulated body, so
    // the asset carries no placement of its own.
    {"Models/Backyard/Backyard_Ball.glb", "ball"},
  }};
}

int BackyardScene::s_spawnOnStart = 0;
bool BackyardScene::s_hudHidden = false;
uint32_t BackyardScene::s_spawnSeed = 0;
int BackyardScene::s_massAuditFrames = 0;
int BackyardScene::s_restartTestFrames = 0;
int BackyardScene::s_ballProbeFrames = 0;
bool BackyardScene::s_pickTest = false;
bool BackyardScene::s_padTest = false;
BackyardScene::CameraOverride BackyardScene::s_cameraOverride;
bool BackyardScene::s_cameraOverrideEnabled = false;

BackyardScene::BackyardScene()
    : BackyardScene("Scenes/BackyardScene.json", "Scenes/BackyardScene_RenderGraph.json",
                    "Scenes/BackyardWater.json", "Scenes/BackyardBallMaterials.json") {}

BackyardScene::BackyardScene(const char* descriptorPath, const char* renderGraphPath,
                             const char* waterTunablesPath, const char* ballPalettePath)
    : m_descriptorPath(descriptorPath ? descriptorPath : ""),
      m_renderGraphPath(renderGraphPath ? renderGraphPath : ""),
      m_waterTunablesPath(waterTunablesPath ? waterTunablesPath : ""),
      m_ballPalettePath(ballPalettePath ? ballPalettePath : "") {}

void BackyardScene::InitVars() {
  m_deltaSeconds = 0.0f;
  m_pendingRebuildFluid = false;
  m_restartTestFrame = 0;
  m_restartTestToggle = 0;
  m_assetsCreated = false;
  m_primitiveIndices.clear();
  m_instances.clear();
  m_envMaps = t850::EnvironmentMapSet{};
  m_envMapTexture = -1;
  m_diffuseIBLTexture = -1;
  m_specularIBLTexture = -1;
  m_brdfLUTTexture = -1;
  m_sheenIBLTexture = -1;
  m_charlieLUTTexture = -1;
  m_sheenELUTTexture = -1;

  SceneProp = SceneProps{};
  if (!m_sceneSetup.Load(m_descriptorPath.c_str())) {
    throw std::runtime_error(std::string("Backyard scene requires a valid descriptor: ") + m_descriptorPath);
  }
  // W-11: the water tunables come from Scenes/BackyardWater.json (see BackyardWaterJson.h
  // for why they are not inline in the scene descriptor). A bad key is fatal so a typo
  // never silently falls back to a default.
  if (!t850::LoadBackyardWaterTunables(m_waterTunablesPath.c_str(), SceneProp.Water)) {
    throw std::runtime_error(std::string("Backyard scene has an invalid water tunables file: ") +
                             m_waterTunablesPath);
  }
  // W-22: a non-zero spawnSeed reproduces a spawn sequence; 0 draws a fresh seed so
  // each run differs. --backyard-spawn-seed overrides the JSON value for tests.
  if (s_spawnSeed != 0) SceneProp.Water.spawnSeed = static_cast<int32_t>(s_spawnSeed);
  m_spawnRng = SceneProp.Water.spawnSeed != 0
      ? static_cast<uint32_t>(SceneProp.Water.spawnSeed)
      : static_cast<uint32_t>(std::chrono::steady_clock::now().time_since_epoch().count());
  m_ballMaterialBag.Reset(m_spawnRng ^ 0x9E3779B9u);
  m_extraBallHandles.clear();
  m_dragBody = -1;
  m_cursorFreed = false;
  m_pickTestInput = InputManager{};
  m_pickTestFrame = 0;
  m_pickTestTarget = -1;
  m_pickTestVictim = -1;
  m_pickTestFailures = 0;
  m_pickTestDone = false;
  if (m_sceneSetup.cameras.empty() || m_sceneSetup.lightCameras.empty()) {
    throw std::runtime_error("Backyard scene requires at least one camera and one light camera");
  }

  m_sceneSetup.Apply(SceneProp);
  m_sceneSetup.ApplyInputSettings(SceneProp);
  m_camera = *m_sceneSetup.GetCamera();
  // --backyard-camera: override the authored camera before AttachCamera activates the
  // FreeFly profile, which would otherwise overwrite the authored transform.
  if (s_cameraOverrideEnabled) {
    const CameraOverride& c = s_cameraOverride;
    m_camera.Eye = XVECTOR3(c.x, c.y, c.z);
    m_camera.Pitch = c.pitch;
    m_camera.Yaw = c.yaw;
    m_camera.Update(0.0f);
    T8_LOG_INFO("[Backyard] Camera override applied: eye=(%.3f, %.3f, %.3f) pitch=%.3f yaw=%.3f",
                c.x, c.y, c.z, c.pitch, c.yaw);
  }
  m_lightCamera = *m_sceneSetup.GetLightCamera();
  SceneProp.pCameras = {&m_camera};
  SceneProp.pLightCameras = {&m_lightCamera};
  // Profile must be selected before attaching: AttachCamera activates the
  // current profile, and the default Orbit profile overwrites the authored
  // camera transform.
  m_cameraController.SetActiveProfile(t850::CameraProfileType::FreeFly);
  m_cameraController.AttachCamera(&m_camera);
  m_cameraController.Update(0.0f, t850::CameraUpdateContext{});
  m_lightCamera.Update(0.0f);

  t850::FrameDumperConfig dumpConfig;
  dumpConfig.dumpEnabled = t850::g_config.flags.dumpEnabled;
  dumpConfig.dumpByFrame = t850::g_config.flags.dumpByFrame;
  dumpConfig.dumpFrame = t850::g_config.dumpFrame;
  dumpConfig.dumpSeconds = t850::g_config.dumpSeconds;
  dumpConfig.debugFrames = t850::g_config.flags.debugFrames;
  dumpConfig.keepRunning = t850::g_config.flags.keepRunning;
  dumpConfig.replaySnapshotPath = t850::g_config.replaySnapshotPath;
  dumpConfig.sceneIndex = kSceneIndex;
  m_dumper.Init(dumpConfig);

  T8_LOG_INFO("[Backyard] Descriptor '%s' ready: %zu camera(s), %zu light camera(s), %d light(s)",
              m_descriptorPath.c_str(),
              m_sceneSetup.cameras.size(),
              m_sceneSetup.lightCameras.size(),
              SceneProp.ActiveLights);
}

void BackyardScene::CreateAssets() {
  if (m_assetsCreated || !pFramework || !pFramework->pVideoDriver) return;
  t850::BaseDriver* driver = pFramework->pVideoDriver;

  SceneProp.SSAOKernel.InitTexture();

  XMATRIX44 identity;
  XMatIdentity(identity);
  PrimitiveMgr.SetEngineContext(pEngineContext);
  PrimitiveMgr.Init();
  PrimitiveMgr.SetVP(&identity);

  t850::RenderContainerDesc descriptor;
  descriptor.name = m_sceneSetup.name.empty() ? "Backyard" : m_sceneSetup.name;
  descriptor.renderGraphPath = m_renderGraphPath;
  descriptor.width = driver->width;
  descriptor.height = driver->height;
  descriptor.sceneProps = &SceneProp;
  if (!m_renderContainer.Initialize(driver, pEngineContext, descriptor)) {
    T8_LOG_ERROR("[Backyard] Render container initialization failed for '%s'", m_renderGraphPath.c_str());
    return;
  }
  m_renderContainer.SetMainCamera(&m_camera);
  m_renderContainer.SetLightCamera(&m_lightCamera);
  if (!SceneProp.ToogleDOF) {
    m_renderContainer.Graph().SetPassEnabled("CoC", false);
    m_renderContainer.Graph().SetPassEnabled("Combine CoC", false);
    m_renderContainer.Graph().SetPassEnabled("DOF", false);
    m_renderContainer.Graph().SetPassEnabled("DOF 2", false);
  }
  if (!SceneProp.ToogleShadow) m_renderContainer.Graph().DisablePass("Shadow Depth");
  if (!SceneProp.ToogleSSAO) m_renderContainer.Graph().DisablePass("Shadow Accumulation");

  m_envMapTexture = driver->CreateTexture(m_sceneSetup.environmentMap);
  m_envMaps.SetFallback(m_envMapTexture);
  t850::LoadEnvironmentIBLResources(
      driver,
      {m_sceneSetup.environmentDiffuseIBL, m_sceneSetup.environmentSpecularIBL,
       m_sceneSetup.environmentBrdfLUT, m_sceneSetup.environmentSheenIBL,
       m_sceneSetup.environmentCharlieLUT, m_sceneSetup.environmentSheenELUT},
      m_envMaps, m_diffuseIBLTexture, m_specularIBLTexture, m_brdfLUTTexture,
      m_sheenIBLTexture, m_charlieLUTTexture, m_sheenELUTTexture);
  t850::UpdateSceneIBLSettings(SceneProp, driver, m_envMaps);
  m_renderContainer.SetEnvironmentMaps(m_envMaps);

  for (const BackyardAsset& asset : kBackyardAssets) {
    const int primitive = PrimitiveMgr.CreateMesh(asset.path);
    if (primitive < 0) {
      T8_LOG_ERROR("[Backyard] Failed to load '%s' (%s)", asset.path, asset.label);
      continue;
    }
    t850::PrimitiveInst instance;
    instance.CreateInstance(PrimitiveMgr.GetPrimitive(primitive), &identity);
    if (std::string(asset.label) == "water") {
      // FLUID_SURFACE is NOT set here. It selects the displacement/foam shader
      // permutation, and that permutation is only compiled once the compute solver
      // is up. Setting it at mesh-load time made every backend that has no working
      // solver (GL, WebGPU) request a permutation that was never compiled, so the
      // draw was skipped and the water plane rendered invisible. The bit is now
      // applied in RebuildFluid() strictly after TryInitialize() succeeds, and
      // cleared whenever the solver is torn down.
      //
      // Keep the transparent water out of the depth-writing GBuffer and shadow
      // passes. If it wrote GBuffer depth, SceneDepthTex would hold the water
      // itself and screen-space reflections would have nothing behind it.
      instance.DrawPassMask = ~((1ull << t850::PassType::GBUFFER) |
                                (1ull << t850::PassType::SHADOW_MAP));
    }
    instance.Update();
    const t850::RenderInstanceHandle handle = m_renderContainer.AddMeshInstance(instance);
    if (!handle.IsValid()) {
      T8_LOG_ERROR("[Backyard] Could not add '%s' (%s) to the render container", asset.path, asset.label);
      continue;
    }
    m_primitiveIndices.push_back(static_cast<unsigned int>(primitive));
    m_instances.push_back(handle);
    if (std::string(asset.label) == "water") m_waterHandle = handle;
    if (std::string(asset.label) == "ball") { m_ballHandle = handle; m_ballPrimitive = primitive; }
    T8_LOG_INFO("[Backyard] Loaded '%s' (%s) primitive=%d instance=%u",
                asset.path, asset.label, primitive, handle.index);
  }

  PrimitiveMgr.SetSceneProps(&SceneProp);
  m_assetsCreated = m_instances.size() == kBackyardAssets.size();
  if (!m_assetsCreated) {
    T8_LOG_ERROR("[Backyard] Only %zu/%zu assets loaded", m_instances.size(), kBackyardAssets.size());
  } else {
    T8_LOG_INFO("[Backyard] Ready: %zu mesh instances", m_instances.size());
  }

  LoadBallPalette();
  if (m_ballHandle.IsValid()) {
    if (t850::PrimitiveInst* ball = m_renderContainer.GetMesh(m_ballHandle)) {
      if (const char* material = AssignBallMaterial(*ball))
        T8_LOG_INFO("[Backyard] Scripted ball material: %s", material);
    }
  }

  // Grid matches the pool basin: 9.0 m (X) x 1.6 m (Y) x 4.5 m (Z) at a
  // 9 cm cell. The surface UV space therefore maps 1:1 onto the pool mesh.
  RebuildFluid();

  // Test hook (--backyard-spawn): drop N balls as soon as the solver exists, so the
  // multi-body path can be exercised deterministically without the GUI.
  for (int i = 0; i < s_spawnOnStart && m_fluidReady; ++i) {
    if (!SpawnBall()) break;
  }
}

bool BackyardScene::RebuildFluid() {
  // Backyard8 inherits everything but the fluid: it must never build the VOF solver
  // (that would allocate the 3D volumes and overwrite the particle surface binding).
  if (!UsesVofFluid()) return false;
  if (!pFramework || !pFramework->pVideoDriver) return false;
  t850::BaseDriver* driver = pFramework->pVideoDriver;
  EndBallDrag();

  // Tear the solver down while the driver is idle. A texture still referenced by
  // an in-flight command list must never be destroyed.
  driver->FlushGPUResources();
  m_fluid.Shutdown(driver);
  m_fluidReady = false;
  SetWaterFluidFeature(false);
  m_windArrow.Destroy();
  m_windArrowReady = false;
  if (m_waterSurfaceRT >= 0) {
    driver->DestroyRT(m_waterSurfaceRT);
    m_waterSurfaceRT = -1;
  }

  const t850::FluidSettings fluidSettings = MakeFluidSettings();

  if (!m_fluid.TryInitialize(driver, fluidSettings)) {
    T8_LOG_INFO("[Backyard] Fluid solver unavailable; water renders as a flat plane "
                "with the ordinary material permutation (no FLUID_SURFACE)");
    SetWaterFluidFeature(false);
    return false;
  }
  // The solver derives its grid height and fill level from the pool layout JSON,
  // so read the applied values back rather than trusting the request.
  {
    const t850::FluidSettings& applied = m_fluid.Settings();
    m_appliedGridWidth = static_cast<int>(applied.width);
    m_appliedGridHeight = static_cast<int>(applied.height);
    m_appliedGridDepth = static_cast<int>(applied.depth);
    // Write the derived dims back into the tunables. OnUpdate() rebuilds the
    // solver whenever the requested grid differs from the applied one, so leaving
    // the tunable at its literal default made that fire EVERY frame and silently
    // re-seed the simulation before it could ever accumulate. This was why the
    // water never appeared to move.
    SceneProp.Water.gridWidth = m_appliedGridWidth;
    SceneProp.Water.gridHeight = m_appliedGridHeight;
    SceneProp.Water.gridDepth = m_appliedGridDepth;
    // The solver snaps the cell size so the pool length is a whole number of cells.
    m_appliedCellSize = applied.cellSize;
    SceneProp.Water.cellSize = applied.cellSize;
    m_gridEditCell = applied.cellSize;
    // Same for the fill level. LoadPoolLayout() derives it so the still surface
    // lands exactly on the authored water plane; leaving the tunable at its literal
    // default meant OnUpdate() re-imposed the wrong value, and a reset would re-seed
    // the pool at 96% instead of the derived 78.8%.
    SceneProp.Water.surfaceLevel = applied.surfaceLevel;
  }
  m_fluidReady = true;
  // Start from a motionless pool; Seed() writes a self-test velocity pattern.
  if (!m_fluid.ResetToRest(driver))
    T8_LOG_ERROR("[Backyard] Fluid reset to rest failed");

  // Initialise the dropped sphere from JSON-driven values: released after a delay
  // from a configured height above the water plane.
  {
    t850::FluidSphere& sphere = m_fluid.DroppedSphere();
    sphere.radius = SceneProp.Water.sphereRadius;
    sphere.densityRatio = SceneProp.Water.sphereDensityRatio;
    sphere.dragCoefficient = SceneProp.Water.sphereDragCoefficient;
    sphere.airDragCoefficient = SceneProp.Water.sphereAirDragCoefficient;
    sphere.restitution = SceneProp.Water.sphereRestitution;
    sphere.heaveDamping = SceneProp.Water.sphereHeaveDamping;
    sphere.x = SceneProp.Water.sphereDropX;
    sphere.z = SceneProp.Water.sphereDropZ;
    sphere.y = SceneProp.Water.sphereDropHeight;
    sphere.vx = SceneProp.Water.sphereInitialVX;
    sphere.vy = SceneProp.Water.sphereInitialVY;
    sphere.vz = SceneProp.Water.sphereInitialVZ;
    sphere.enabled = false;  // released after the delay
    m_sphereReleaseDelay = SceneProp.Water.sphereReleaseDelay;
  }

  // Bind a stable surface target onto the water instance at slot 23 (t23).
  // No render-graph RT involved: a graph target written by an out-of-graph
  // dispatch did not survive readback, so the RT is owned by the driver here.
  m_waterSurfaceRT = driver->CreateRT(1, t850::BaseRT::RGBA16F, t850::BaseRT::NOTHING,
                                     m_appliedGridWidth, m_appliedGridDepth, false, true);
  t850::Texture* surface = m_waterSurfaceRT >= 0
    ? driver->GetRTTexture(m_waterSurfaceRT, t850::BaseDriver::COLOR0_ATTACHMENT) : nullptr;
  if (!surface || !m_waterHandle.IsValid()) {
    T8_LOG_ERROR("[Backyard] Cannot bind the water surface texture");
    SetWaterFluidFeature(false);
    return false;
  }

  m_fluid.SetSurfaceOutput(surface);
  if (t850::PrimitiveInst* water = m_renderContainer.GetMesh(m_waterHandle)) {
    water->SetTexture(surface, 23);
    // Fabricated tiling ripple normal map (scripts/textures/build_water_normal.py).
    // Bound at slot 22 rather than the material normal-map slot 3, which crashes
    // the D3D12 path when the material itself has no normal map.
    const int normalTextureIndex = driver->CreateTexture("Backyard/WaterNormal.png");
    t850::Texture* normalTexture = normalTextureIndex >= 0
      ? driver->GetTexture(normalTextureIndex) : nullptr;
    if (normalTexture) {
      water->SetTexture(normalTexture, 22);
      T8_LOG_INFO("[Backyard] Water normal map bound (%dx%d)", normalTexture->x, normalTexture->y);
    } else {
      T8_LOG_ERROR("[Backyard] Cannot load Textures/Backyard/WaterNormal.png");
    }
    // Per-column static floor height, so absorption uses the real depth over the
    // steps (0.26-0.86 m) instead of one constant 1.56 m.
    if (BindFloorHeightTexture(driver, water))
      SceneProp.Water.floorTextureBound = true;
    else
      SceneProp.Water.floorTextureBound = false;
    WaterUVMatchesSolver(water);
    // Only now — with a live solver and a bound surface texture — may the
    // displacement permutation be selected.
    water->PersistentFeatureBits |= t850::ShaderKey::FLUID_SURFACE;
    water->Update();
    T8_LOG_INFO("[Backyard] Water surface bound to solver texture (%dx%d), FLUID_SURFACE enabled",
                surface->x, surface->y);
  }
  EnsureWaterShaderPermutations(driver);
  {
    const t850::WaterTunables& water = SceneProp.Water;
    const char* cap = water.PressureIterationsCapReason();
    std::string capNote;
    if (cap && *cap) capNote = std::string(" (") + cap + ")";
    T8_LOG_INFO("[Backyard] Fluid solver running on %dx%dx%d, %d pressure iterations%s",
                m_appliedGridWidth, m_appliedGridHeight, m_appliedGridDepth,
                water.EffectivePressureIterations(), capNote.c_str());
  }
  return true;
}

t850::FluidSettings BackyardScene::MakeFluidSettings() const {
  const t850::WaterTunables& w = SceneProp.Water;
  t850::FluidSettings settings;
  settings.width = static_cast<uint32_t>((std::max)(w.gridWidth, 8));
  settings.height = static_cast<uint32_t>((std::max)(w.gridHeight, 4));
  settings.depth = static_cast<uint32_t>((std::max)(w.gridDepth, 8));
  settings.pressureIterations = static_cast<uint32_t>(w.EffectivePressureIterations());
  settings.cellSize = (std::max)(w.cellSize, 0.001f);
  settings.deltaTime = (std::max)(w.deltaTime, 1.0f / 1000.0f);
  settings.gravity = w.gravity;
  settings.viscosity = (std::max)(w.viscosity, 0.0f);
  settings.windX = w.windX;
  settings.windY = w.windY;
  settings.windZ = w.windZ;
  settings.damping = w.damping;
  settings.surfaceLevel = (std::min)((std::max)(w.surfaceLevel, 0.02f), 0.99f);
  settings.sorOmega = (std::min)((std::max)(w.sorOmega, 1.0f), 1.99f);
  settings.forcingAmplitude = (std::max)(w.forcingAmplitude, 0.0f);
  // Let the solver derive its row count and fill level from the pool layout JSON,
  // so the basin gets real freeboard above the waterline and nothing about the
  // pool placement is a literal.
  settings.deriveGridFromLayout = true;
  settings.waterPlaneY = w.waterPlaneY;
  settings.freeboard = w.freeboard;
  // The pool's ceiling is 0.42 m of real air, so the top of the domain must vent
  // rather than act as a wall. The solver keeps this off by default so the
  // synthetic closed-box tests stay closed.
  settings.openCeiling = w.openCeiling;
  // W-11: solver values that were literals before, now data-driven.
  settings.maxSubstepDt = (std::max)(w.maxSubstepDt, 1.0f / 1000.0f);
  settings.adaptiveSubsteps = w.adaptiveSubsteps;
  settings.cflNumber = (std::min)((std::max)(w.cflNumber, 0.1f), 1.0f);
  settings.minCflSpeed = (std::max)(w.minCflSpeed, 0.05f);
  settings.maxSubstepsPerFrame = static_cast<uint32_t>((std::max)(w.maxSubstepsPerFrame, 1));
  settings.alphaCompression = (std::min)((std::max)(w.alphaCompression, 0.0f), 1.0f);
  settings.airRiseSpeed = (std::max)(w.airRiseSpeed, 0.0f);
  return settings;
}

void BackyardScene::DestroyAssets() {
  // Cleanup must not depend on m_assetsCreated/m_fluidReady/m_windArrowReady: CreateAssets
  // or RebuildFluid can be interrupted by LoadingCancelled (or fail) after allocating GPU
  // resources but before those flags are set. Every member Destroy/Shutdown is idempotent
  // and safe on a half-built object.
  EndBallDrag();
  m_pendingRebuildFluid = false;
  if (pFramework && pFramework->pVideoDriver) {
    m_fluid.Shutdown(pFramework->pVideoDriver);
  }
  m_fluidReady = false;
  m_fluidDebug.Destroy();
  m_fluidDebugMeshBound = false;
  m_windArrow.Destroy();
  m_windArrowReady = false;
  if (m_waterSurfaceRT >= 0 && pFramework && pFramework->pVideoDriver)
    pFramework->pVideoDriver->DestroyRT(m_waterSurfaceRT);
  m_waterSurfaceRT = -1;
  if (m_waterFloorTexture >= 0 && pFramework && pFramework->pVideoDriver)
    pFramework->pVideoDriver->DestroyTexture(m_waterFloorTexture);
  m_waterFloorTexture = -1;
  m_waterFloorWidth = 0;
  m_waterFloorDepth = 0;
  DestroyBallMaterials();
  SceneProp.Water.floorTextureBound = false;
  m_instances.clear();
  m_primitiveIndices.clear();
  PrimitiveMgr.DestroyPrimitives();
  if (pFramework && pFramework->pVideoDriver)
    t850::ReleaseEnvironmentIBLResources(pFramework->pVideoDriver, m_envMaps);
  m_envMaps = t850::EnvironmentMapSet{};
  if (pFramework && pFramework->pVideoDriver) {
    m_renderContainer.Destroy(pFramework->pVideoDriver);
  }
  SceneProp.SSAOKernel.Destroy();
  m_assetsCreated = false;
}

bool BackyardScene::BindFloorHeightTexture(t850::BaseDriver* driver, t850::PrimitiveInst* water) {
  if (!driver || !water) return false;
  const t850::FluidSettings& fs = m_fluid.Settings();
  const uint32_t width = fs.width;
  const uint32_t depth = fs.depth;
  const uint32_t rows = fs.height;
  // The authored mask is static, so an existing texture with the same dimensions is
  // still correct: rebind it rather than churning a new one on every slider release.
  if (m_waterFloorTexture >= 0 && m_waterFloorWidth == width && m_waterFloorDepth == depth) {
    if (t850::Texture* existing = driver->GetTexture(m_waterFloorTexture)) {
      water->SetTexture(existing, 24);
      water->Update();
      return true;
    }
    m_waterFloorTexture = -1;
  }
  const std::vector<uint32_t>& mask = m_fluid.BaseMask();
  if (mask.size() != static_cast<size_t>(width) * rows * depth) {
    T8_LOG_ERROR("[Backyard] Floor height texture: mask holds %zu cells, expected %ux%ux%u",
                 mask.size(), width, rows, depth);
    return false;
  }
  // One texel per solver column, holding the world Y of the floor. The floor is the
  // top of the solid run that starts at the basin bottom: the submerged steps are
  // solid from the floor up, and an open water column has no solid there at all.
  // Built from the AUTHORED mask, so the floating body (which is stamped into a
  // separate working mask) can never move the floor.
  std::vector<float> texels(static_cast<size_t>(width) * depth * 4, 0.0f);
  float lowest = 0.0f;
  float highest = 0.0f;
  bool first = true;
  for (uint32_t z = 0; z < depth; ++z) {
    for (uint32_t x = 0; x < width; ++x) {
      uint32_t solidRun = 0;
      for (uint32_t y = 0; y < rows; ++y) {
        const size_t index = x + static_cast<size_t>(width) * (y + static_cast<size_t>(rows) * z);
        if (mask[index] == 0u) break;
        ++solidRun;
      }
      const float floorY = fs.basinMinY + static_cast<float>(solidRun) * fs.cellSize;
      const size_t out = (static_cast<size_t>(x) + static_cast<size_t>(width) * z) * 4;
      texels[out] = floorY;
      if (first) { lowest = highest = floorY; first = false; }
      else { lowest = (std::min)(lowest, floorY); highest = (std::max)(highest, floorY); }
    }
  }
  const int textureIndex = driver->CreateFloatTexture(static_cast<int>(width),
                                                      static_cast<int>(depth), texels.data());
  t850::Texture* texture = textureIndex >= 0 ? driver->GetTexture(textureIndex) : nullptr;
  if (!texture) {
    T8_LOG_ERROR("[Backyard] Cannot create the floor height texture (%ux%u)", width, depth);
    return false;
  }
  water->SetTexture(texture, 24);
  water->Update();
  if (m_waterFloorTexture >= 0 && m_waterFloorTexture != textureIndex)
    driver->DestroyTexture(m_waterFloorTexture);
  m_waterFloorTexture = textureIndex;
  m_waterFloorWidth = width;
  m_waterFloorDepth = depth;
  T8_LOG_INFO("[Backyard] Floor height texture bound (%ux%u), floor Y %.3f .. %.3f "
              "(water plane %.3f, so depth %.3f .. %.3f m)",
              width, depth, lowest, highest, fs.waterPlaneY,
              fs.waterPlaneY - highest, fs.waterPlaneY - lowest);
  return true;
}

float BackyardScene::NextSpawnRandom() {
  // Deterministic LCG (Numerical Recipes constants). spawnSeed != 0 makes a whole
  // spawn sequence reproducible, which the acceptance test relies on.
  m_spawnRng = m_spawnRng * 1664525u + 1013904223u;
  return static_cast<float>((m_spawnRng >> 8) & 0x00FFFFFFu) / 16777216.0f;
}

void BackyardScene::LoadBallPalette() {
  DestroyBallMaterials();
  if (!t850::LoadBackyardBallPalette(m_ballPalettePath.c_str(), m_ballPalette)) {
    m_ballPalette = t850::BackyardBallPalette{};
    return;
  }
  // The texture files are fetched by scripts/DownloadTextures.ps1, not committed, so a
  // set missing on disk is dropped once here instead of failing at every spawn.
  const auto& locator = t850::ResourceLocator::Instance();
  const t850::BackyardBallMaps& maps = m_ballPalette.maps;
  const size_t listed = m_ballPalette.materials.size();
  std::erase_if(m_ballPalette.materials, [&](const t850::BackyardBallMaterial& material) {
    const std::string folder = "Textures/Ball/" + material.id + "/";
    return !locator.Exists(folder + maps.color) || !locator.Exists(folder + maps.normal) ||
           !locator.Exists(folder + maps.orm);
  });
  m_ballMaterialMaps.assign(m_ballPalette.materials.size(), BallMaterialMaps{});
  if (m_ballPalette.materials.size() < listed) {
    T8_LOG_INFO("[Backyard] Ball palette: only %zu of %zu materials are on disk; run "
                "scripts/DownloadTextures.ps1 to fetch the rest", m_ballPalette.materials.size(), listed);
  } else {
    T8_LOG_INFO("[Backyard] Ball palette: %zu materials from '%s'", listed, m_ballPalettePath.c_str());
  }
}

void BackyardScene::DestroyBallMaterials() {
  t850::BaseDriver* driver = pFramework ? pFramework->pVideoDriver : nullptr;
  if (driver) {
    for (const BallMaterialMaps& maps : m_ballMaterialMaps) {
      for (int index : {maps.colorIndex, maps.normalIndex, maps.ormIndex})
        if (index >= 0) driver->DestroyTexture(index);
    }
  }
  m_ballMaterialMaps.clear();
  m_ballMaterialBag.Reset(m_spawnRng ^ 0x9E3779B9u);
}

const char* BackyardScene::AssignBallMaterial(t850::PrimitiveInst& inst) {
  t850::BaseDriver* driver = pFramework ? pFramework->pVideoDriver : nullptr;
  const uint32_t count = static_cast<uint32_t>(m_ballMaterialMaps.size());
  if (!driver || count == 0) return nullptr;
  // A set that fails to load is skipped; at most one full pass over the palette.
  for (uint32_t attempt = 0; attempt < count; ++attempt) {
    uint32_t index = 0;
    if (!m_ballMaterialBag.Next(count, index)) return nullptr;

    BallMaterialMaps& maps = m_ballMaterialMaps[index];
    if (!maps.attempted) {
      maps.attempted = true;
      const std::string folder = "Ball/" + m_ballPalette.materials[index].id + "/";
      auto load = [&](const std::string& file, int& slot) -> t850::Texture* {
        slot = driver->CreateTexture(folder + file);
        return slot >= 0 ? driver->GetTexture(slot) : nullptr;
      };
      maps.color = load(m_ballPalette.maps.color, maps.colorIndex);
      maps.normal = load(m_ballPalette.maps.normal, maps.normalIndex);
      maps.orm = load(m_ballPalette.maps.orm, maps.ormIndex);
    }
    if (maps.color && maps.normal && maps.orm) {
      inst.SetTexture(maps.color, 0);
      inst.SetTexture(maps.normal, 3);
      inst.SetTexture(maps.orm, 6);
      inst.InstanceMaterialMaps = true;
      return m_ballPalette.materials[index].label.c_str();
    }
  }
  return nullptr;
}

t850::Ray BackyardScene::CursorRay(float mouseX, float mouseY) const {
  const t850::BaseDriver* driver = pFramework ? pFramework->pVideoDriver : nullptr;
  const float width = static_cast<float>((std::max)(driver ? driver->width : 1, 1));
  const float height = static_cast<float>((std::max)(driver ? driver->height : 1, 1));
  XMATRIX44 viewProjection = m_camera.VP;
  XMATRIX44 inverseViewProjection;
  viewProjection.Inverse(&inverseViewProjection);
  // Unproject a mid-depth point and aim from the eye: correct for standard and reverse-Z
  // depth alike, where ScreenPointToRay assumes NDC z = 0 is the near plane.
  const float ndcX = 2.0f * ((mouseX + 0.5f) / width) - 1.0f;
  const float ndcY = 1.0f - 2.0f * ((mouseY + 0.5f) / height);
  const XVECTOR3 point = t850::TransformPoint(XVECTOR3(ndcX, ndcY, 0.5f), inverseViewProjection);
  XVECTOR3 direction(point.x - m_camera.Eye.x, point.y - m_camera.Eye.y, point.z - m_camera.Eye.z);
  direction.Normalize();
  t850::Ray ray;
  ray.origin = XVECTOR3(m_camera.Eye.x, m_camera.Eye.y, m_camera.Eye.z);
  ray.direction = direction;
  return ray;
}

bool BackyardScene::ProjectToScreen(const XVECTOR3& world, float& x, float& y) const {
  const t850::BaseDriver* driver = pFramework ? pFramework->pVideoDriver : nullptr;
  const float width = static_cast<float>((std::max)(driver ? driver->width : 1, 1));
  const float height = static_cast<float>((std::max)(driver ? driver->height : 1, 1));
  const XMATRIX44& vp = m_camera.VP;
  const float w = world.x * vp.m[0][3] + world.y * vp.m[1][3] + world.z * vp.m[2][3] + vp.m[3][3];
  if (w <= 1e-6f) return false;   // behind the eye
  const XVECTOR3 ndc = t850::TransformPoint(world, vp);
  // Exact inverse of the pixel-to-NDC mapping in CursorRay.
  x = (ndc.x + 1.0f) * 0.5f * width - 0.5f;
  y = (1.0f - ndc.y) * 0.5f * height - 0.5f;
  return x >= 0.0f && y >= 0.0f && x < width && y < height;
}

void BackyardScene::UpdateDragTargetFromScreen(float screenX, float screenY) {
  const t850::Ray ray = CursorRay(screenX, screenY);
  m_dragTarget = XVECTOR3(ray.origin.x + ray.direction.x * m_dragDistance + m_dragOffset.x,
                          ray.origin.y + ray.direction.y * m_dragDistance + m_dragOffset.y,
                          ray.origin.z + ray.direction.z * m_dragDistance + m_dragOffset.z);
}

bool BackyardScene::HandleBallDrag(InputManager* input, bool imguiWantsMouse, bool ctrlDown) {
  const float mouseX = static_cast<float>(input->mouseX);
  const float mouseY = static_cast<float>(input->mouseY);
  if (m_gamepadGrab || m_touchGrab) return false;   // another input owns this drag
  if (m_dragBody >= 0) {
    if (!input->PressedMouseButton(0) || !m_fluidReady ||
        static_cast<uint32_t>(m_dragBody) >= m_fluid.BodyCount()) {
      EndBallDrag();
      return false;
    }
    if (input->scrollDelta != 0.0f)
      m_dragDistance = (std::max)(m_dragDistance * (1.0f + 0.1f * input->scrollDelta), 0.5f);
    UpdateDragTargetFromScreen(mouseX, mouseY);
    return true;
  }

  // Consume the click even over the GUI, so a press that starts on a panel never turns
  // into a grab when the cursor later crosses a ball. Without Ctrl the click is the
  // camera's, never a pick. A touch screen has no Ctrl: there, a press that starts on a ball
  // grabs it and a press anywhere else is the camera's, which is the same rule the pointer
  // devices follow once the modifier is out of the way.
#if defined(OS_ANDROID) || defined(__EMSCRIPTEN__)
  const bool pickAllowed = true;
#else
  const bool pickAllowed = ctrlDown;
#endif
  const bool clicked = input->PressedOnceMouseButton(0);
  if (!clicked || !pickAllowed || imguiWantsMouse || !m_fluidReady) return false;

  const t850::Ray ray = CursorRay(mouseX, mouseY);
  float along = 0.0f;
  const int best = PickBallAlongRay(ray, along);
  if (best < 0) return false;
  BeginBallDrag(best, ray, along);
  return true;
}

t850::Ray BackyardScene::CrosshairRay() const {
  t850::Ray ray;
  ray.origin = XVECTOR3(m_camera.Eye.x, m_camera.Eye.y, m_camera.Eye.z);
  XVECTOR3 direction = m_camera.Look;
  if (s_padTest && m_padTestAim) {
    // The pad test aims at a chosen ball instead of the camera axis, so the grab is
    // deterministic and does not depend on the free-fly orientation.
    direction = XVECTOR3(m_padTestAimPoint.x - ray.origin.x, m_padTestAimPoint.y - ray.origin.y,
                         m_padTestAimPoint.z - ray.origin.z);
  }
  direction.Normalize();
  ray.direction = direction;
  return ray;
}

int BackyardScene::PickBallAlongRay(const t850::Ray& ray, float& along) const {
  int best = -1;
  float bestDistance = FLT_MAX;
  for (uint32_t index = 0; index < m_fluid.BodyCount(); ++index) {
    const t850::FluidSphere& body = m_fluid.Bodies()[index];
    if (!body.enabled || (index == 0 && !SceneProp.Water.sphereEnabled)) continue;
    t850::BoundingSphere sphere;
    sphere.center = XVECTOR3(body.x, body.y, body.z);
    sphere.radius = body.radius;
    float distance = 0.0f;
    if (t850::RayIntersectsSphere(ray, sphere, distance) && distance < bestDistance) {
      bestDistance = distance;
      best = static_cast<int>(index);
    }
  }
  along = bestDistance;
  return best;
}

void BackyardScene::BeginBallDrag(int bodyIndex, const t850::Ray& ray, float along) {
  t850::FluidSphere* body = m_fluid.Body(static_cast<uint32_t>(bodyIndex));
  if (!body) return;
  // Re-project the centre on the ray so the ball does not jump when it is grabbed.
  const float alongBody = (body->x - ray.origin.x) * ray.direction.x +
                          (body->y - ray.origin.y) * ray.direction.y +
                          (body->z - ray.origin.z) * ray.direction.z;
  m_dragDistance = (std::max)(alongBody > 0.0f ? alongBody : along, 0.5f);
  m_dragOffset = XVECTOR3(body->x - (ray.origin.x + ray.direction.x * m_dragDistance),
                          body->y - (ray.origin.y + ray.direction.y * m_dragDistance),
                          body->z - (ray.origin.z + ray.direction.z * m_dragDistance));
  m_dragTarget = XVECTOR3(body->x, body->y, body->z);
  body->held = true;
  body->vx = body->vy = body->vz = 0.0f;
  m_dragBody = bodyIndex;
  T8_LOG_INFO("[Backyard] Holding ball %d (radius %.2f m) at (%.2f, %.2f, %.2f)",
              bodyIndex, body->radius, body->x, body->y, body->z);
}

bool BackyardScene::HandleGamepadGrab(InputManager* input) {
  const GamepadInputState& pad = input->Gamepad;
  const bool aiming = pad.connected && pad.enabled && pad.rightTrigger > 0.4f;
  m_gamepadAiming = aiming;
  if (!aiming) {
    if (m_gamepadGrab) EndBallDrag();   // release RT = drop, keeping the steering velocity
    return false;
  }
  if (!m_fluidReady) return false;
  if (m_dragBody < 0) {
    const t850::Ray ray = CrosshairRay();
    float along = 0.0f;
    const int index = PickBallAlongRay(ray, along);
    if (index < 0) return false;
    BeginBallDrag(index, ray, along);
    m_gamepadGrab = true;
    return true;
  }
  if (!m_gamepadGrab) return false;   // the mouse owns this drag; let it run

  // Left stick pans over the ground, relative to where the camera looks; the left trigger
  // lifts. ApplyBallDrag clamps the result to the basin, so the ball cannot be steered
  // through a wall.
  constexpr float kPanSpeed = 3.0f;   // m/s
  constexpr float kLiftSpeed = 1.5f;  // m/s
  // The left stick rests slightly off centre on a Deck, so ignore small deflections.
  auto deadZone = [](float value) {
    constexpr float kDeadZone = 0.15f;
    return std::fabs(value) < kDeadZone ? 0.0f : value;
  };
  float lookX = m_camera.Look.x;
  float lookZ = m_camera.Look.z;
  const float groundLength = std::sqrt(lookX * lookX + lookZ * lookZ);
  if (groundLength > 1e-4f) {
    lookX /= groundLength;
    lookZ /= groundLength;
  } else {
    lookX = 0.0f;
    lookZ = 1.0f;
  }
  // Right on the ground plane is the look direction rotated -90 degrees about Y.
  const float rightX = lookZ;
  const float rightZ = -lookX;
  const float dt = m_deltaSeconds;
  const float panAlong = -deadZone(pad.leftY) * kPanSpeed * dt;
  const float panSide = deadZone(pad.leftX) * kPanSpeed * dt;
  const float lift = (std::max)(pad.leftTrigger, 0.0f) * kLiftSpeed * dt;
  m_dragTarget = XVECTOR3(m_dragTarget.x + rightX * panSide + lookX * panAlong,
                          m_dragTarget.y + lift,
                          m_dragTarget.z + rightZ * panSide + lookZ * panAlong);
  return true;
}

void BackyardScene::ApplyBallDrag(float dt) {
  t850::FluidSphere* body = m_fluid.Body(static_cast<uint32_t>(m_dragBody));
  if (!body || !body->held || dt <= 0.0f) return;
  const t850::FluidSettings& fs = m_fluid.Settings();
  const float radius = body->radius;
  // The basin walls stop the ball anyway; clamping the target too keeps the steering
  // velocity from pushing into a wall forever.
  const float targetX = (std::clamp)(m_dragTarget.x, fs.basinMinX + radius, (std::max)(fs.basinMaxX - radius, fs.basinMinX + radius));
  const float targetY = (std::clamp)(m_dragTarget.y, fs.basinMinY + radius, fs.waterPlaneY + kMaxDragHeightAboveWater);
  const float targetZ = (std::clamp)(m_dragTarget.z, fs.basinMinZ + radius, (std::max)(fs.basinMaxZ - radius, fs.basinMinZ + radius));
  float vx = (targetX - body->x) / dt;
  float vy = (targetY - body->y) / dt;
  float vz = (targetZ - body->z) / dt;
  const float speed = std::sqrt(vx * vx + vy * vy + vz * vz);
  if (speed > kMaxDragSpeed) {
    const float scale = kMaxDragSpeed / speed;
    vx *= scale;
    vy *= scale;
    vz *= scale;
  }
  body->vx = vx;
  body->vy = vy;
  body->vz = vz;
}

void BackyardScene::EndBallDrag() {
  if (m_dragBody < 0) {
    m_gamepadGrab = false;
    return;
  }
  if (t850::FluidSphere* body = m_fluid.Body(static_cast<uint32_t>(m_dragBody))) {
    body->held = false;
    T8_LOG_INFO("[Backyard] Released ball %d at (%.2f, %.2f, %.2f), velocity (%.2f, %.2f, %.2f) m/s",
                m_dragBody, body->x, body->y, body->z, body->vx, body->vy, body->vz);
  }
  m_dragBody = -1;
  m_gamepadGrab = false;
  m_touchGrab = false;
}

void BackyardScene::UpdateExtraBallTransforms() {
  for (size_t index = 0; index < m_extraBallHandles.size(); ++index) {
    const uint32_t bodyIndex = static_cast<uint32_t>(index + 1);   // body 0 is the scripted ball
    if (bodyIndex >= m_fluid.BodyCount()) break;
    t850::PrimitiveInst* inst = m_renderContainer.GetMesh(m_extraBallHandles[index]);
    if (!inst) continue;
    const t850::FluidSphere& body = m_fluid.Bodies()[bodyIndex];
    inst->SetVisible(body.enabled);
    inst->TranslateAbsolute(body.x, body.y, body.z);
    inst->ScaleAbsolute(body.radius, body.radius, body.radius);
    inst->Update();
  }
}

void BackyardScene::ClearSpawnedBalls() {
  EndBallDrag();
  for (t850::RenderInstanceHandle handle : m_extraBallHandles) {
    if (handle.IsValid()) m_renderContainer.RemoveMesh(handle);
  }
  m_extraBallHandles.clear();
  // Body 0 is the scripted ball and must survive.
  m_fluid.RemoveBodiesFrom(1);
  T8_LOG_INFO("[Backyard] Spawned balls cleared; %u body remains", m_fluid.BodyCount());
}

bool BackyardScene::SpawnBall() {
  if (!m_fluidReady) {
    T8_LOG_ERROR("[Backyard] Cannot spawn a ball: the fluid solver is not running on this API");
    return false;
  }
  const t850::WaterTunables& w = SceneProp.Water;
  const t850::FluidSettings& fs = m_fluid.Settings();
  if (m_ballPrimitive < 0) {
    T8_LOG_ERROR("[Backyard] Cannot spawn a ball: the ball primitive is unavailable");
    return false;
  }

  // The basin comes from the solver settings, never from literals, so a pool layout
  // change moves the spawn area with it.
  const float cell = (std::max)(fs.cellSize, 0.001f);
  const float margin = cell;
  // Clamp the radius band so a ball is always resolved by the grid (>= 1.2 cells).
  float radiusMin = (std::max)(w.spawnRadiusMin, 1.2f * cell);
  float radiusMax = (std::max)(w.spawnRadiusMax, radiusMin);
  const float densityMin = (std::max)(w.spawnDensityMin, 0.02f);
  const float densityMax = (std::max)(w.spawnDensityMax, densityMin);
  const float heightMin = (std::max)(w.spawnHeightMin, 0.05f);
  const float heightMax = (std::max)(w.spawnHeightMax, heightMin);

  t850::FluidSphere body = m_fluid.DroppedSphere();   // inherit drag, restitution, damping
  body.enabled = true;
  body.held = false;
  body.vx = body.vy = body.vz = 0.0f;
  body.submerged = 0.0f;

  bool placed = false;
  for (int attempt = 0; attempt < 32 && !placed; ++attempt) {
    const float t = NextSpawnRandom();
    body.radius = radiusMin + (radiusMax - radiusMin) * t;
    body.densityRatio = densityMin + (densityMax - densityMin) * NextSpawnRandom();

    const float loX = fs.basinMinX + body.radius + margin;
    const float hiX = fs.basinMaxX - body.radius - margin;
    const float loZ = fs.basinMinZ + body.radius + margin;
    const float hiZ = fs.basinMaxZ - body.radius - margin;
    if (hiX <= loX || hiZ <= loZ) continue;   // basin too small for this radius
    body.x = loX + (hiX - loX) * NextSpawnRandom();
    body.z = loZ + (hiZ - loZ) * NextSpawnRandom();
    // Straight drop from above the surface, so it always lands inside the walls.
    body.y = fs.waterPlaneY + body.radius + heightMin +
             (heightMax - heightMin) * NextSpawnRandom();

    // Reject if it would start inside another body (the stamp would then overlap and
    // the later index would silently win).
    placed = true;
    for (uint32_t other = 0; other < m_fluid.BodyCount() && placed; ++other) {
      const t850::FluidSphere& existing = m_fluid.Bodies()[other];
      if (!existing.enabled) continue;
      const float dx = body.x - existing.x;
      const float dy = body.y - existing.y;
      const float dz = body.z - existing.z;
      const float minGap = body.radius + existing.radius + margin;
      if (dx * dx + dy * dy + dz * dz < minGap * minGap) placed = false;
    }
  }
  if (!placed) {
    // The air above the pool is crowded: keep the last drawn x, z and drop the ball from
    // above every body it would touch, so a spawn never fails for lack of room.
    float top = body.y;
    for (const t850::FluidSphere& existing : m_fluid.Bodies()) {
      if (!existing.enabled) continue;
      const float dx = body.x - existing.x;
      const float dz = body.z - existing.z;
      const float reach = body.radius + existing.radius + margin;
      if (dx * dx + dz * dz < reach * reach)
        top = (std::max)(top, existing.y + existing.radius + body.radius + margin);
    }
    body.y = top;
    placed = true;
  }

  const int index = m_fluid.AddBody(body);

  // One render instance per body, sharing the ball primitive.
  XMATRIX44 identity;
  XMatIdentity(identity);
  t850::PrimitiveInst instance;
  instance.CreateInstance(PrimitiveMgr.GetPrimitive(static_cast<unsigned int>(m_ballPrimitive)), &identity);
  instance.TranslateAbsolute(body.x, body.y, body.z);
  instance.ScaleAbsolute(body.radius, body.radius, body.radius);
  instance.Update();
  const char* material = AssignBallMaterial(instance);
  const t850::RenderInstanceHandle handle = m_renderContainer.AddMeshInstance(instance);
  if (!handle.IsValid()) {
    T8_LOG_ERROR("[Backyard] Cannot add the render instance for a spawned ball");
    m_fluid.RemoveBodiesFrom(m_fluid.BodyCount() - 1u);
    return false;
  }
  m_extraBallHandles.push_back(handle);

  T8_LOG_INFO("[Backyard] Spawned ball %d: position (%.2f, %.2f, %.2f) radius %.2f m, "
              "density %.2f x water, mass %.2f kg, material %s; %u bodies",
              index, body.x, body.y, body.z, body.radius, body.densityRatio,
              body.densityRatio * w.sphereWaterDensity * (4.0f / 3.0f) * 3.14159265f *
              body.radius * body.radius * body.radius,
              material ? material : "GLB default",
              m_fluid.BodyCount());
  return true;
}

int BackyardScene::SpawnBalls(int count) {
  int spawned = 0;
  for (int i = 0; i < count; ++i) {
    if (!m_fluidReady || m_ballPrimitive < 0) break;
    if (!SpawnBall()) break;
    ++spawned;
  }
  return spawned;
}

float BackyardScene::CurrentWindSpeed() const {
  const t850::WaterTunables& w = SceneProp.Water;
  return std::sqrt(w.windX * w.windX + w.windZ * w.windZ);
}

float BackyardScene::CurrentWindHeadingDeg() const {
  const t850::WaterTunables& w = SceneProp.Water;
  // Sticky at zero speed: atan2(0, 0) has no direction to report, and dragging the speed
  // to 0 and back must not silently rotate the wind.
  if (CurrentWindSpeed() <= 1e-4f) return m_windHeadingDeg;
  constexpr float kRadToDeg = 57.29577951308232f;
  float heading = std::atan2(w.windZ, w.windX) * kRadToDeg;
  if (heading < 0.0f) heading += 360.0f;
  return heading;
}

void BackyardScene::ApplyWind(float speed, float headingDeg) {
  constexpr float kDegToRad = 0.017453292519943295f;
  t850::WaterTunables& w = SceneProp.Water;
  const float clampedSpeed = (std::min)((std::max)(speed, 0.0f), 20.0f);
  float heading = std::fmod(headingDeg, 360.0f);
  if (heading < 0.0f) heading += 360.0f;
  m_windHeadingDeg = heading;
  w.windX = clampedSpeed * std::cos(heading * kDegToRad);
  w.windZ = clampedSpeed * std::sin(heading * kDegToRad);
  // Keep the components exact rather than leaving 1e-8 residue at 0 or 90 degrees.
  if (std::fabs(w.windX) < 1e-6f) w.windX = 0.0f;
  if (std::fabs(w.windZ) < 1e-6f) w.windZ = 0.0f;
}

void BackyardScene::AdjustWindSpeed(float delta) {
  ApplyWind(CurrentWindSpeed() + delta, CurrentWindHeadingDeg());
}

void BackyardScene::AdjustWindHeading(float deltaDeg) {
  ApplyWind(CurrentWindSpeed(), CurrentWindHeadingDeg() + deltaDeg);
}

bool BackyardScene::ResetArmed() const {
  return m_resetArmedUntil > 0.0f && m_elapsedSeconds <= m_resetArmedUntil;
}

void BackyardScene::RequestReset() {
  // The arm timer rides on m_elapsedSeconds, which only advances while the solver runs, so
  // arming on an API without the solver would leave the button stuck on "Reset?".
  if (!m_fluidReady) return;
  if (ResetArmed()) {
    m_resetArmedUntil = 0.0f;
    ResetSimulation();
    return;
  }
  m_resetArmedUntil = m_elapsedSeconds + kResetArmSeconds;
}

bool BackyardScene::WaterUVMatchesSolver(t850::PrimitiveInst* water) const {
  auto* mesh = water ? dynamic_cast<t850::RenderMesh*>(water->pBase) : nullptr;
  if (!mesh || !mesh->xFile || mesh->xFile->XMeshDataBase.empty() || !mesh->xFile->XMeshDataBase[0])
    return true;
  float zAtMinV = 0.0f, zAtMaxV = 0.0f;
  float minV = 0.0f, maxV = 0.0f;
  bool any = false;
  for (const xF::xMeshGeometry& geom : mesh->xFile->XMeshDataBase[0]->Geometry) {
    const std::vector<XVECTOR2>& uv = geom.TexCoordinates[0];
    if (uv.size() != geom.Positions.size()) continue;
    for (size_t v = 0; v < uv.size(); ++v) {
      if (!any || uv[v].y < minV) { minV = uv[v].y; zAtMinV = geom.Positions[v].z; }
      if (!any || uv[v].y > maxV) { maxV = uv[v].y; zAtMaxV = geom.Positions[v].z; }
      any = true;
    }
  }
  if (!any || zAtMinV <= zAtMaxV) return true;
  T8_LOG_ERROR("[Backyard] Water mesh UV is mirrored in Z (v=%.2f at z=%.2f, v=%.2f at z=%.2f): "
               "waves and the ball's footprint draw on the wrong side of the pool. Regenerate "
               "Backyard_Water.glb with scripts/blender/build_backyard.py",
               minV, zAtMinV, maxV, zAtMaxV);
  return false;
}

void BackyardScene::SetWaterFluidFeature(bool enabled) {  if (!m_waterHandle.IsValid()) return;
  t850::PrimitiveInst* water = m_renderContainer.GetMesh(m_waterHandle);
  if (!water) return;
  const uint64_t bit = t850::ShaderKey::FLUID_SURFACE;
  const uint64_t before = water->PersistentFeatureBits;
  water->PersistentFeatureBits = enabled ? (before | bit) : (before & ~bit);
  if (water->PersistentFeatureBits != before) water->Update();
}

void BackyardScene::EnsureWaterShaderPermutations(t850::BaseDriver* driver) {
  if (!driver) return;
  // RenderMesh only pre-compiles permutations derived from the material key, so
  // a draw-time instance flag (FLUID_SURFACE) has no compiled program and the
  // draw is skipped. Create the exact keys the water mesh needs here.
  std::string vertexSource, fragmentSource;
  // Match RenderMesh::GatherInfo: GL loads the GLSL twins, and the family hash includes
  // the source text and the basenames, so both must be the same spelling.
  const bool useGLSL = driver->UsesGLSL();
  const char* vertexPath = useGLSL ? "Shaders/VS_Mesh.glsl" : "Shaders/VS_Mesh.hlsl";
  const char* fragmentPath = useGLSL ? "Shaders/FS_Mesh.glsl" : "Shaders/FS_Mesh.hlsl";
  const char* vertexName = useGLSL ? "VS_Mesh.glsl" : "VS_Mesh.hlsl";
  const char* fragmentName = useGLSL ? "FS_Mesh.glsl" : "FS_Mesh.hlsl";
  if (!t850::ResourceLocator::Instance().ReadText(vertexPath, vertexSource) ||
      !t850::ResourceLocator::Instance().ReadText(fragmentPath, fragmentSource)) {
    T8_LOG_ERROR("[Backyard] Cannot read mesh shader sources for the water permutation");
    return;
  }
  // Water material: normals, tangents, binormals, uv0 + glTF tangent space.
  const uint64_t baseBits =
    t850::ShaderKey::HAS_NORMALS | t850::ShaderKey::HAS_TANGENTS |
    t850::ShaderKey::HAS_BINORMALS | t850::ShaderKey::HAS_TEXCOORD0 |
    t850::ShaderKey::GLTF_TANGENT_SPACE;
  // GatherInfo decided the NO_ALPHA_TEST variant from the water material's alphaMode.
  // Read the same alphaMode from the loaded water mesh; if its material is not known
  // here, prewarm both variants.
  bool waterMask = false;
  bool waterNoAlphaTest = false;
  if (t850::PrimitiveInst* water = m_renderContainer.GetMesh(m_waterHandle)) {
    if (auto* mesh = dynamic_cast<t850::RenderMesh*>(water->pBase)) {
      for (const auto& meshInfo : mesh->Info) {
        for (const auto& subset : meshInfo.SubSets) {
          const uint8_t alphaMode = subset.matAsset
            ? subset.matAsset->params.alphaMode
            : static_cast<uint8_t>(subset.AlphaMode);
          if (alphaMode == 1) waterMask = true;
          else waterNoAlphaTest = true;
        }
      }
    }
  }
  const bool waterAlphaKnown = waterMask || waterNoAlphaTest;
  for (uint8_t pass : {t850::PassType::FORWARD, t850::PassType::GBUFFER,
                       t850::PassType::SHADOW_MAP, t850::PassType::RADIAL_DEPTH}) {
    T8_LOG_INFO("[Backyard] Precompiling water permutation pass=%u", static_cast<unsigned>(pass));
    // Names must match RenderMesh exactly: the shader family hash includes the
    // source text and these basenames, not the resource path.
    auto createWaterVariant = [&](bool noAlphaTest) {
      t850::ShaderKey key(baseBits | t850::ShaderKey::FLUID_SURFACE);
      key.setPass(pass);
      if (noAlphaTest) key.bits |= t850::ShaderKey::NO_ALPHA_TEST;
      driver->CreateShader(vertexSource, fragmentSource, key, vertexName, fragmentName);
    };
    if (!waterAlphaKnown) {
      // The material was not resolved from the loaded mesh: keep both variants.
      createWaterVariant(false);
      createWaterVariant(true);
    } else {
      if (waterMask) createWaterVariant(false);
      if (waterNoAlphaTest) createWaterVariant(true);
    }
  }
}

void BackyardScene::OnLoadScene() {
  InitVars();
  CreateAssets();
}

void BackyardScene::OnDestoryScene() {
  DestroyAssets();
}

void BackyardScene::ResetSimulation() {
  if (!m_fluidReady || !pFramework || !pFramework->pVideoDriver) return;
  t850::BaseDriver* driver = pFramework->pVideoDriver;
  const t850::WaterTunables& w = SceneProp.Water;

  // W-22: a reset also clears the spawned balls, so a new drop height is retested from
  // the same single-body state the gates assume.
  ClearSpawnedBalls();

  if (!m_fluid.ResetToRest(driver)) {
    T8_LOG_ERROR("[Backyard] Reset failed: the solver could not be cleared");
    return;
  }

  // Re-arm the body at the configured height. Parameters are NOT reset: the whole
  // point is to retest a changed drop height from an identical initial condition.
  t850::FluidSphere& sphere = m_fluid.DroppedSphere();
  sphere.radius = w.sphereRadius;
  sphere.densityRatio = w.sphereDensityRatio;
  sphere.dragCoefficient = w.sphereDragCoefficient;
  sphere.airDragCoefficient = w.sphereAirDragCoefficient;
  sphere.restitution = w.sphereRestitution;
  sphere.heaveDamping = w.sphereHeaveDamping;
  sphere.x = w.sphereDropX;
  sphere.z = w.sphereDropZ;
  sphere.y = w.sphereDropHeight;
  sphere.vx = w.sphereInitialVX;
  sphere.vy = w.sphereInitialVY;
  sphere.vz = w.sphereInitialVZ;
  sphere.submerged = 0.0f;
  sphere.enabled = false;   // re-armed: the release delay applies again

  m_elapsedSeconds = 0.0f;
  m_sphereReleaseDelay = w.sphereReleaseDelay;

  T8_LOG_INFO("[Backyard] Simulation reset: pool at rest, ball armed at y=%.2f r=%.2f density=%.2f (mass %.2f kg)",
              sphere.y, sphere.radius, sphere.densityRatio, w.SphereMassKg());
}

void BackyardScene::RequestFluidRebuild() {
  if (!UsesVofFluid() || !pFramework || !pFramework->pVideoDriver) return;
  m_pendingRebuildFluid = true;
}

void BackyardScene::OnUpdate(float deltaSeconds) {
  // Carry out GUI requests at the start of the update, before anything of this frame is
  // recorded. RebuildFluid flushes the GPU before destroying the old surface/solver.
  if (m_pendingRebuildFluid) {
    m_pendingRebuildFluid = false;
    RebuildFluid();
  }
  m_deltaSeconds = deltaSeconds;
  // The authored camera is 16:9; a resized window or an upright phone would stretch the view, so
  // the projection follows the render target (as in MinecraftScene).
  if (pFramework && pFramework->pVideoDriver && pFramework->pVideoDriver->width > 0 &&
      pFramework->pVideoDriver->height > 0) {
    const float aspect = static_cast<float>(pFramework->pVideoDriver->width) /
                         static_cast<float>(pFramework->pVideoDriver->height);
    if (m_camera.AspectRatio != aspect) m_camera.SetRatio(aspect);
  }
  // The camera update itself happens at the end of ProcessSceneInput: ApplyMouseLook
  // consumes the current frame's deltas, and updating here first would apply the PREVIOUS
  // frame's input. That one-frame mismatch made mouse look feel inconsistent, especially
  // when a motion burst and its camera update landed in different frames.
  m_lightCamera.Update(0.0f);
  if (s_pickTest && !m_pickTestDone) RunPickTestStep();
  if (s_padTest && !m_padTestDone) RunPadTestStep();
  // A grid change needs new 3D textures; everything else can be retuned in place.
  const t850::WaterTunables& w = SceneProp.Water;
  if (m_fluidReady && UsesVofFluid() &&
      (std::fabs(w.cellSize - m_appliedCellSize) > 1e-6f ||
       w.gridWidth != m_appliedGridWidth || w.gridHeight != m_appliedGridHeight ||
       w.gridDepth != m_appliedGridDepth)) {
    RebuildFluid();
  }
  if (m_fluidReady && UsesVofFluid() && pFramework && pFramework->pVideoDriver) {
    m_fluid.SetPressureIterations(static_cast<uint32_t>(w.EffectivePressureIterations()));
    m_fluid.SetSurfaceLevel((std::min)((std::max)(w.surfaceLevel, 0.02f), 0.99f));
    m_fluid.SetSOROmega((std::min)((std::max)(w.sorOmega, 1.0f), 1.99f));
    // W-11: the three promoted solver values, pushed live like their neighbours.
    m_fluid.SetMaxSubstepDt((std::max)(w.maxSubstepDt, 1.0f / 1000.0f));
    m_fluid.SetAdaptiveSubsteps(w.adaptiveSubsteps);
    m_fluid.SetCflNumber((std::min)((std::max)(w.cflNumber, 0.1f), 1.0f));
    m_fluid.SetMinCflSpeed((std::max)(w.minCflSpeed, 0.05f));
    m_fluid.SetMaxSubstepsPerFrame(static_cast<uint32_t>((std::max)(w.maxSubstepsPerFrame, 1)));
    m_fluid.SetAlphaCompression((std::min)((std::max)(w.alphaCompression, 0.0f), 1.0f));
    m_fluid.SetAirRiseSpeed((std::max)(w.airRiseSpeed, 0.0f));
    m_fluid.SetVolumeCheckInterval(static_cast<uint32_t>((std::max)(w.volumeCheckInterval, 1)));
    m_fluid.SetForcingAmplitude((std::max)(w.forcingAmplitude, 0.0f));
    m_fluid.SetViscosity((std::max)(w.viscosity, 0.0f));
    m_fluid.SetGravity(w.gravity);
    m_fluid.SetDamping((std::max)(w.damping, 0.0f));
    m_fluid.SetWind(w.windX, w.windY, w.windZ);

    // Release the sphere once the configured delay has elapsed.
    m_elapsedSeconds += deltaSeconds;
    {
      t850::FluidSphere& sphere = m_fluid.DroppedSphere();
      if (!sphere.enabled && w.sphereEnabled && StartModeUsesBall() &&
          m_elapsedSeconds >= m_sphereReleaseDelay) {
        sphere.enabled = true;
        T8_LOG_INFO("[Backyard] Sphere released at y=%.2f radius=%.2f density=%.2f mass=%.2f kg (impact speed %.2f m/s)",
                    sphere.y, sphere.radius, sphere.densityRatio, w.SphereMassKg(),
                    std::sqrt(2.0f * 9.81f * std::max(0.0f, sphere.y)));
      }
      // Keep the visible ball welded to the simulated body. Without this the
      // physics responds but there is nothing on screen to see doing it.
      if (m_ballHandle.IsValid()) {
        if (t850::PrimitiveInst* ball = m_renderContainer.GetMesh(m_ballHandle)) {
          if (w.sphereEnabled && StartModeUsesBall()) {
            ball->SetVisible(true);
            ball->TranslateAbsolute(sphere.x, sphere.y, sphere.z);
            ball->ScaleAbsolute(sphere.radius, sphere.radius, sphere.radius);
            ball->Update();
          } else {
            ball->SetVisible(false);
          }
        }
      }
      // W-22: the spawned balls follow their own bodies the same way.
      UpdateExtraBallTransforms();
    }

    // Advance by REAL elapsed time. Stepping a fixed 1/60 s once per rendered frame tied the water's
    // speed to the frame rate: at 721 fps the simulation ran 12x faster than real time.
    //
    // W-31: maxDeltaTime is a HITCH clamp, not the stability mechanism. The substep count comes from
    // the measured velocity (FluidSimulation::Step), so a slow frame no longer has to be squeezed
    // into 1/30 s and the water can run in real time on a device. The old comment cited the von
    // Neumann bound h^2/(6*nu) = 0.0675 s, which is the bound for nu = 0.02, not the 1e-6 this build
    // ships (that bound is ~1350 s).
    float fluidDelta = w.fixedTimeStep ? w.deltaTime : deltaSeconds * w.timeScale;
    fluidDelta = (std::min)((std::max)(fluidDelta, 0.0f), (std::max)(w.maxDeltaTime, 1.0f / 1000.0f));
    if (m_dragBody >= 0) ApplyBallDrag(fluidDelta);
    m_fluid.SetDeltaTime(fluidDelta);
    if (!m_fluid.Step(pFramework->pVideoDriver)) {
      T8_LOG_ERROR("[Backyard] Fluid step failed; disabling the solver for this scene");
      m_fluidReady = false;
    } else {
      // Shading time follows the solver clock so the ripple and foam scroll match
      // the simulated water speed instead of running at frame rate.
      SceneProp.TimeSeconds = m_fluid.SimulationTime();
      // Report the ratio now and then: 1.00 means the water is running in real
      // time. Also tracks total alpha so mass conservation is measurable in the
      // live scene, not just in the test harness.
      static float reportedWall = 0.0f;
      static float reportedSim = 0.0f;
      static int reportFrames = 0;
      static float initialVolume = -1.0f;
      // W-31 accumulators: substeps actually simulated, and frames the budget cut short.
      static int reportFramesCount = 0;
      static float reportedSubsteps = 0.0f;
      static int reportedLimited = 0;
      reportedWall += deltaSeconds;
      reportedSim += fluidDelta;
      reportedSubsteps += static_cast<float>(m_fluid.LastFrameSubsteps());
      if (m_fluid.LastFrameBudgetLimited()) ++reportedLimited;
      ++reportFramesCount;
      if (++reportFrames == 600) {
        // W-31: substeps per frame and how often the budget cut the simulation short. A non-zero
        // budget-limited share with a sim/wall below 1 is the honest signal that this device cannot
        // afford the flow at real time.
        const float substepsPerFrame = reportedSubsteps / static_cast<float>(reportFramesCount);
        const float budgetShare = 100.0f * reportedLimited / static_cast<float>(reportFramesCount);
        float volume = 0.0f;
        // The measurement is a full readback stall, so only pay it when the line is logged.
        if (t850::Log::GetMaxLevel() >= t850::Log::LVL_INFO &&
            m_fluid.MeasureVolumeFraction(pFramework->pVideoDriver, volume)) {
          if (initialVolume < 0.0f) initialVolume = volume;
          T8_LOG_INFO("[Backyard][timing] sim/wall = %.2f (%d frames), substeps %.1f/frame, "
                      "budget-limited %.0f%%; alpha volume = %.0f cells (%+.3f%% vs start)",
                      reportedWall > 0.0f ? reportedSim / reportedWall : 0.0f,
                      reportFramesCount, substepsPerFrame, budgetShare, volume,
                      initialVolume > 0.0f ? 100.0f * (volume - initialVolume) / initialVolume : 0.0f);
        } else {
          T8_LOG_INFO("[Backyard][timing] sim/wall = %.2f (%d frames), substeps %.1f/frame, "
                      "budget-limited %.0f%%",
                      reportedWall > 0.0f ? reportedSim / reportedWall : 0.0f, reportFramesCount,
                      substepsPerFrame, budgetShare);
        }
        reportFrames = 0;
        reportedWall = 0.0f;
        reportedSim = 0.0f;
        reportFramesCount = 0;
        reportedSubsteps = 0.0f;
        reportedLimited = 0;
      }
      // W-03 acceptance audit: mass, bulk dilution and surface width, on a cadence.
      // A full readback per sample, so it is opt-in (--backyard-mass-audit N).
      if (s_massAuditFrames > 0 && m_fluidReady && ++m_massAuditCounter >= s_massAuditFrames) {
        m_massAuditCounter = 0;
        t850::FluidSimulation::MassAudit audit;
        if (m_fluid.AuditMass(pFramework->pVideoDriver, audit)) {
          T8_LOG_INFO("[Backyard][mass] t=%.2f total=%.0f gpuTotal=%.0f ref=%.0f deficit=%+.1f cells | bulk mean=%.4f min=%.4f "
                      "below98=%u of %u | interface width mean=%.2f max=%.2f over %u columns | div rms=%.4f max=%.3f 1/s "
                      "saturated=%u",
                      m_fluid.SimulationTime(), audit.totalAlpha, audit.totalAlphaGpu, audit.referenceAlpha,
                      audit.deficit, audit.bulkMeanAlpha, audit.bulkMinAlpha, audit.bulkBelow98, audit.bulkCells,
                      audit.interfaceWidthMean, audit.interfaceWidthMax, audit.interfaceColumns,
                      audit.divergenceRms, audit.divergenceMax, audit.saturatedCells);
        } else {
          T8_LOG_ERROR("[Backyard][mass] audit readback failed");
        }
      }
      // W-06 / W-07 acceptance probe: the ball's own vertical state plus the radial
      // surface profile around it. The mass audit averages the whole pool and cannot see
      // the ~2 cm moat a floating body leaves, which is exactly what W-06 and W-07 are
      // judged on. Reads the same surface texture the renderer draws (opt-in: N frames).
      if (s_ballProbeFrames > 0 && m_fluidReady && ++m_ballProbeCounter >= s_ballProbeFrames) {
        m_ballProbeCounter = 0;
        std::vector<float> surface;
        const t850::FluidSphere& ball = m_fluid.Bodies()[0];
        const t850::FluidSettings& fs = m_fluid.Settings();
        if (ball.enabled && m_fluid.ReadSurface(pFramework->pVideoDriver, surface) &&
            surface.size() >= static_cast<size_t>(fs.width) * fs.depth * 4u) {
          const float h = fs.cellSize;
          const float r = ball.radius;
          constexpr int kBands = 8;
          double farSum = 0.0, ringSum = 0.0;
          uint32_t farCount = 0, ringCount = 0;
          float coveredMin = 0.0f;
          bool haveCovered = false;
          double bandSum[kBands] = {};
          uint32_t bandCount[kBands] = {};
          for (uint32_t z = 0; z < fs.depth; ++z) {
            for (uint32_t x = 0; x < fs.width; ++x) {
              const float dx = fs.basinMinX + (static_cast<float>(x) + 0.5f) * h - ball.x;
              const float dz = fs.basinMinZ + (static_cast<float>(z) + 0.5f) * h - ball.z;
              const float dist = std::sqrt(dx * dx + dz * dz);
              const float value =
                  surface[(static_cast<size_t>(x) + static_cast<size_t>(fs.width) * z) * 4];
              if (dist >= 1.0f && dist <= 1.5f) { farSum += value; ++farCount; }
              if (dist >= r + 0.5f * h && dist <= r + 1.5f * h) { ringSum += value; ++ringCount; }
              if (dist <= r - 0.5f * h && (!haveCovered || value < coveredMin)) {
                coveredMin = value;
                haveCovered = true;
              }
              const int band = static_cast<int>(dist / 0.1f);
              if (band < kBands) { bandSum[band] += value; ++bandCount[band]; }
            }
          }
          if (farCount > 0 && ringCount > 0 && haveCovered) {
            const float farLevel = static_cast<float>(farSum / farCount);
            const float ringLevel = static_cast<float>(ringSum / ringCount);
            std::string profile;
            char cell[24];
            for (int b = 0; b < kBands; ++b) {
              std::snprintf(cell, sizeof(cell), " %+.1f",
                            bandCount[b] == 0 ? 0.0f
                                              : 100.0f * (static_cast<float>(bandSum[b] / bandCount[b]) - farLevel));
              profile += cell;
            }
            // Running extremes over the whole run, so a transient rim or moat is not
            // missed between samples: rim = the highest ring cell seen, moat = the lowest.
            const float rim = ringLevel - farLevel;
            m_probeRimPeak = (std::max)(m_probeRimPeak, rim);
            m_probeMoatMin = (std::min)(m_probeMoatMin, coveredMin - ringLevel);
            T8_LOG_INFO("[Backyard][ball] t=%.2f y=%+.3f vy=%+.3f level=%+.3f plane=%+.3f submerged=%.2f "
                        "flow=(%+.3f %+.3f) xz=(%+.3f %+.3f) vxz=(%+.3f %+.3f)",
                        m_fluid.SimulationTime(), ball.y, ball.vy,
                        ball.hasSimulatedLevel ? ball.simulatedLevel : fs.waterPlaneY,
                        fs.waterPlaneY, ball.submerged, ball.flowX, ball.flowZ,
                        ball.x, ball.z, ball.vx, ball.vz);
            T8_LOG_INFO("[Backyard][ball] far=%+.4f ring-far=%+.4f covered min-ring=%+.4f "
                        "rimPeak=%+.4f moatMin=%+.4f bands(cm):%s",
                        farLevel, ringLevel - farLevel, coveredMin - ringLevel,
                        m_probeRimPeak, m_probeMoatMin, profile.c_str());
            // Every body, so a spawned ball that floats on the authored plane shows up.
            uint32_t withLevel = 0;
            float maxFlow = 0.0f, levelMin = 1e9f, levelMax = -1e9f;
            for (uint32_t b = 0; b < m_fluid.BodyCount(); ++b) {
              const t850::FluidSphere* body = m_fluid.Body(b);
              if (!body || !body->enabled || !body->hasSimulatedLevel) continue;
              ++withLevel;
              maxFlow = (std::max)(maxFlow, std::sqrt(body->flowX * body->flowX + body->flowZ * body->flowZ));
              levelMin = (std::min)(levelMin, body->simulatedLevel - fs.waterPlaneY);
              levelMax = (std::max)(levelMax, body->simulatedLevel - fs.waterPlaneY);
            }
            T8_LOG_INFO("[Backyard][ball] bodies=%u withLevel=%u level-plane=%+.4f..%+.4f maxFlow=%.3f",
                        m_fluid.BodyCount(), withLevel, withLevel ? levelMin : 0.0f,
                        withLevel ? levelMax : 0.0f, maxFlow);
          }
        }
      }
    }
  }
  m_dumper.UpdateReplayState();
}

void BackyardScene::OnInput(InputManager* input) {
  if (!input) return;
  // The in-process pick test (--backyard-pick-test) drives its own synthetic InputManager from
  // RunPickTestStep. Forwarding the real one as well ends every synthetic drag on the next frame,
  // because HandleBallDrag sees the physical button up, which is what made the hold checks fail.
  if (s_pickTest || s_padTest) return;
  bool imguiWantsMouse = false;
#ifndef OS_ANDROID
  // Only let ImGui own the mouse while the runtime GUI is actually open. WantCaptureMouse
  // can remain true for a frame (or longer, if NewFrame has not run) after the GUI closes;
  // with relative mode active that silently disabled camera look while the cursor was
  // hidden, which felt like the camera randomly stopping.
  imguiWantsMouse = m_runtimeGuiOpen && ImGui::GetCurrentContext() &&
                    ImGui::GetIO().WantCaptureMouse;
#endif
  ProcessSceneInput(input, imguiWantsMouse);
}

void BackyardScene::ProcessSceneInput(InputManager* input, bool imguiWantsMouse) {
#ifdef __EMSCRIPTEN__
  m_browserTouch = input->Gamepad.name == "Browser touch";
#endif
  // Ctrl frees the cursor (AllowsMouseCapture) and turns a left click into a pick.
  const bool ctrlDown = input->PressedKey(T800K_LCTRL) || input->PressedKey(T800K_RCTRL);
  // The pad grabs with RT and picks down the camera's crosshair, so both paths end up in the
  // same drag code; the pad has to run first, or the mouse release test would end its drag.
  const bool gamepadDragging = HandleGamepadGrab(input);
  const bool draggingBall = gamepadDragging || HandleBallDrag(input, imguiWantsMouse, ctrlDown);

  // Quick actions on the pad, mirroring the quick bar: X adds ten balls, Y resets (twice),
  // the shoulders step the air speed, left/right on the d-pad the heading, up the arrow.
  // Skipped while the runtime GUI is open, without consuming the edges: there LB/RB switch
  // panels and the d-pad moves the focus.
  if (!m_runtimeGuiOpen) {
    if (input->ConsumeGamepadWestPress()) {
      const int spawned = SpawnBalls(10);
      T8_LOG_INFO("[Backyard] Pad +10 spawned %d ball(s); %u bodies", spawned, m_fluid.BodyCount());
    }
    if (input->ConsumeGamepadNorthPress()) RequestReset();
    if (input->ConsumeGamepadLeftShoulderPress()) AdjustWindSpeed(-0.5f);
    if (input->ConsumeGamepadRightShoulderPress()) AdjustWindSpeed(0.5f);
    if (input->ConsumeGamepadDpadLeftPress()) AdjustWindHeading(-15.0f);
    if (input->ConsumeGamepadDpadRightPress()) AdjustWindHeading(15.0f);
    if (input->ConsumeGamepadDpadUpPress()) m_showWind = !m_showWind;
  }

  // Quick actions on the keyboard. The debug panel stays hidden by default, so these must
  // exist as plain keys: K drops ten balls, R resets (two presses), the arrow keys steer the
  // wind, V the wind arrow. Letters and arrows are used instead of [ ] , . because those
  // punctuation keys move with the keyboard layout. Skipped only while a text field owns the
  // keyboard: WantCaptureKeyboard is true for the always-on quick bar itself, which would
  // eat them.
  const bool typing = ImGui::GetCurrentContext() && ImGui::GetIO().WantTextInput;
  if (!typing) {
    if (input->PressedOnceKey(T800K_k)) {
      const int spawned = SpawnBalls(10);
      T8_LOG_INFO("[Backyard] K spawned %d ball(s); %u bodies", spawned, m_fluid.BodyCount());
    }
    if (input->PressedOnceKey(T800K_r)) RequestReset();
    if (input->PressedOnceKey(T800K_UP)) AdjustWindSpeed(0.5f);
    if (input->PressedOnceKey(T800K_DOWN)) AdjustWindSpeed(-0.5f);
    if (input->PressedOnceKey(T800K_LEFT)) AdjustWindHeading(-15.0f);
    if (input->PressedOnceKey(T800K_RIGHT)) AdjustWindHeading(15.0f);
    if (input->PressedOnceKey(T800K_v)) m_showWind = !m_showWind;
  }

  m_cursorFreed = ctrlDown || draggingBall;
  t850::CameraInputState state;
  state.moveForward = input->PressedKey(T800K_w);
  state.moveBackward = input->PressedKey(T800K_s);
  state.moveLeft = input->PressedKey(T800K_a);
  state.moveRight = input->PressedKey(T800K_d);
  state.jump = input->PressedKey(T800K_SPACE);
  state.sprint = input->PressedKey(T800K_LSHIFT);
  // Look only while a mouse button is held. Stray window-focus deltas would
  // otherwise rotate the camera without user intent. Only the vertical axis is
  // inverted. Ctrl, a held ball and the GUI own the mouse, so none turns the camera.
  state.mouseLook = !ctrlDown && !draggingBall && !imguiWantsMouse &&
      (input->PressedMouseButton(0) || input->PressedMouseButton(2));
  // Relative mode discards the compositor warp and focus changes reset the baseline, so
  // this is only a sanity bound. 200 px/frame silently ate fast flicks and the first frames
  // after a hitch; 4096 keeps the clamp without making the sensitivity frame-rate dependent.
  state.mouseDeltaX = (std::clamp)(static_cast<float>(input->xDelta), -4096.0f, 4096.0f);
  state.mouseDeltaY = (std::clamp)(static_cast<float>(input->yDelta), -4096.0f, 4096.0f);
  state.scrollDelta = (draggingBall || imguiWantsMouse) ? 0.0f : input->scrollDelta;
  const t850::CameraInputState beforePad = state;
  t850::ApplyGamepadToCameraInput(state, *input, m_deltaSeconds, true);
  if (m_gamepadGrab) {
    // The left stick steers the held ball, so it must not fly the camera at the same time.
    state.moveForwardAmount = beforePad.moveForwardAmount;
    state.moveRightAmount = beforePad.moveRightAmount;
    state.moveForward = beforePad.moveForward;
    state.moveBackward = beforePad.moveBackward;
    state.moveLeft = beforePad.moveLeft;
    state.moveRight = beforePad.moveRight;
    state.sprint = beforePad.sprint;
  }
#ifdef OS_ANDROID
  // Virtual sticks: left moves, right looks. The look deltas use the same pixel-per-second
  // scale as the pad so the feel matches between the tablet and the Deck.
  {
    constexpr float kLookYawPerSecond = 520.0f;
    constexpr float kLookPitchPerSecond = 440.0f;
    constexpr float kAxisThreshold = 0.02f;
    if (std::fabs(m_androidMoveAxis.y) > kAxisThreshold)
      state.moveForwardAmount = (std::max)(-1.0f, (std::min)(1.0f,
          state.moveForwardAmount - m_androidMoveAxis.y));
    if (std::fabs(m_androidMoveAxis.x) > kAxisThreshold)
      state.moveRightAmount = (std::max)(-1.0f, (std::min)(1.0f,
          state.moveRightAmount + m_androidMoveAxis.x));
    if (std::fabs(m_androidLookAxis.x) > kAxisThreshold ||
        std::fabs(m_androidLookAxis.y) > kAxisThreshold) {
      state.mouseLook = true;
      state.mouseDeltaX += m_androidLookAxis.x * kLookYawPerSecond * m_deltaSeconds;
      state.mouseDeltaY += m_androidLookAxis.y * kLookPitchPerSecond * m_deltaSeconds;
    }
    state.jump = state.jump || m_androidJump;
    // Full deflection on the move stick is the tablet's sprint, the same way the pad uses the
    // stick click.
    state.sprint = state.sprint || std::fabs(m_androidMoveAxis.y) > 0.85f;
  }
#endif
  // Free Fly climbs on moveUp/moveDown only; every input path sets jump (Space, pad A, touch Up)
  // and crouch (pad B, touch Down), so they never moved the camera before. Q/E as in the other scenes.
  state.moveUp = state.jump || input->PressedKey(T800K_q);
  state.moveDown = state.crouch || input->PressedKey(T800K_e);
  m_cameraController.HandleInput(state);
  // Apply the input we just built in this same frame. This is intentionally here rather
  // than at the start of OnUpdate: the App calls OnUpdate before OnInput, so an update
  // there consumed the previous frame's deltas and made look feel one frame behind.
  if (!m_dumper.SkipCameraUpdates()) {
    m_cameraController.Update(m_deltaSeconds, t850::CameraUpdateContext{});
  }
}

void BackyardScene::RunPickTestStep() {
  constexpr int kSettleFrames = 600;   // let the spawned balls land before picking
  constexpr int kDragFrames = 300;
  constexpr int kHoldFrames = 300;
  constexpr int kRegrabFrames = 150;
  constexpr int kGrab = kSettleFrames + 2;
  constexpr int kDragStart = kGrab + 1;
  constexpr int kHoldEnd = kDragStart + kDragFrames + kHoldFrames;
  constexpr int kRegrab = kHoldEnd + 1;
  constexpr int kEnd = kRegrab + 1 + kRegrabFrames;
  const int frame = m_pickTestFrame++;
  InputManager& in = m_pickTestInput;

  auto check = [&](bool ok, const char* what) {
    if (ok) {
      T8_LOG_INFO("[BackyardPickTest] ok: %s", what);
    } else {
      ++m_pickTestFailures;
      T8_LOG_ERROR("[BackyardPickTest] FAIL: %s", what);
    }
    return ok;
  };
  auto finish = [&]() {
    m_pickTestDone = true;
    T8_LOG_INFO("[BackyardPickTest] %s (%d failure(s))", m_pickTestFailures ? "FAIL" : "PASS",
                m_pickTestFailures);
    m_dumper.RequestDump();
  };
  auto setCursor = [&](float x, float y) {
    in.mouseX = static_cast<int>(std::lround(x));
    in.mouseY = static_cast<int>(std::lround(y));
  };
  auto setButton = [&](bool down) {
    in.MouseButtonStates[0][0] = down;
    if (!down) in.MouseButtonStates[1][0] = false;
  };
  auto position = [&](int index) {
    const t850::FluidSphere& body = m_fluid.Bodies()[static_cast<uint32_t>(index)];
    return XVECTOR3(body.x, body.y, body.z);
  };
  // Perpendicular distance from a body's centre to the ray under the synthetic cursor.
  auto offRay = [&](int index) {
    const t850::Ray ray = CursorRay(static_cast<float>(in.mouseX), static_cast<float>(in.mouseY));
    const XVECTOR3 p = position(index);
    const float dx = p.x - ray.origin.x, dy = p.y - ray.origin.y, dz = p.z - ray.origin.z;
    const float along = dx * ray.direction.x + dy * ray.direction.y + dz * ray.direction.z;
    const float px = dx - along * ray.direction.x, py = dy - along * ray.direction.y,
                pz = dz - along * ray.direction.z;
    return std::sqrt(px * px + py * py + pz * pz);
  };

  if (!m_fluidReady) {
    if (pFramework && pFramework->pVideoDriver && pFramework->pVideoDriver->SupportsComputeTextures3D()) {
      ++m_pickTestFailures;
      T8_LOG_ERROR("[BackyardPickTest] FAIL: the API supports 3D compute storage but the fluid solver is not ready");
    } else {
      T8_LOG_INFO("[BackyardPickTest] SKIP: no fluid solver (and so no balls) on this API");
    }
    m_pickTestDone = true;
    m_dumper.RequestDump();
    return;
  }

  if (frame == kSettleFrames) {
    // Target: the enabled ball nearest the eye with its centre on screen, so no other
    // ball can be in front of it. Victim: the ball nearest the target.
    const XVECTOR3 eye(m_camera.Eye.x, m_camera.Eye.y, m_camera.Eye.z);
    float best = FLT_MAX;
    for (uint32_t index = 0; index < m_fluid.BodyCount(); ++index) {
      const t850::FluidSphere& body = m_fluid.Bodies()[index];
      float sx = 0.0f, sy = 0.0f;
      if (!body.enabled || (index == 0 && !SceneProp.Water.sphereEnabled) ||
          !ProjectToScreen(XVECTOR3(body.x, body.y, body.z), sx, sy)) continue;
      const float d = (body.x - eye.x) * (body.x - eye.x) + (body.y - eye.y) * (body.y - eye.y) +
                      (body.z - eye.z) * (body.z - eye.z);
      if (d < best) { best = d; m_pickTestTarget = static_cast<int>(index); }
    }
    best = FLT_MAX;
    for (uint32_t index = 0; m_pickTestTarget >= 0 && index < m_fluid.BodyCount(); ++index) {
      const t850::FluidSphere& body = m_fluid.Bodies()[index];
      if (static_cast<int>(index) == m_pickTestTarget || !body.enabled ||
          (index == 0 && !SceneProp.Water.sphereEnabled)) continue;
      const XVECTOR3 t = position(m_pickTestTarget);
      const float d = (body.x - t.x) * (body.x - t.x) + (body.y - t.y) * (body.y - t.y) +
                      (body.z - t.z) * (body.z - t.z);
      if (d < best) { best = d; m_pickTestVictim = static_cast<int>(index); }
    }
    if (!check(m_pickTestTarget >= 0 && m_pickTestVictim >= 0,
               "two balls are in view (pick-test default is --backyard-spawn 6)")) {
      finish();
      return;
    }
    ProjectToScreen(position(m_pickTestTarget), m_pickTestFrom[0], m_pickTestFrom[1]);
    T8_LOG_INFO("[BackyardPickTest] target ball %d at pixel (%.0f, %.0f), victim ball %d",
                m_pickTestTarget, m_pickTestFrom[0], m_pickTestFrom[1], m_pickTestVictim);
    setCursor(m_pickTestFrom[0], m_pickTestFrom[1]);
    setButton(true);
    ProcessSceneInput(&in, false);
    check(m_dragBody < 0, "a left click without Ctrl does not pick a ball");
    return;
  }
  if (frame == kSettleFrames + 1) {
    setButton(false);
    ProcessSceneInput(&in, false);
    return;
  }
  if (frame == kGrab || frame == kRegrab) {
    float x = 0.0f, y = 0.0f;
    ProjectToScreen(position(m_pickTestTarget), x, y);
    setCursor(x, y);
    in.KeyStates[0][T800K_LCTRL] = true;
    setButton(true);
    ProcessSceneInput(&in, false);
    if (!check(m_dragBody == m_pickTestTarget, "Ctrl + left click picks the ball under the cursor")) {
      finish();
      return;
    }
    check(!AllowsMouseCapture(), "the cursor is free (no mouse capture) while Ctrl is held");
    m_pickTestFrom[0] = x;
    m_pickTestFrom[1] = y;
    if (frame == kGrab) {
      m_pickTestVictimStart = position(m_pickTestVictim);
      ProjectToScreen(m_pickTestVictimStart, m_pickTestTo[0], m_pickTestTo[1]);
    } else {
      m_pickTestTo[0] = x;
      m_pickTestTo[1] = y - 80.0f;   // lift it in view for the frame dump
    }
    return;
  }
  if ((frame >= kDragStart && frame < kHoldEnd) || (frame > kRegrab && frame < kEnd)) {
    const bool regrab = frame > kRegrab;
    const int moveFrames = regrab ? kRegrabFrames : kDragFrames;
    const float t = (std::min)(static_cast<float>(frame - (regrab ? kRegrab + 1 : kDragStart)) /
                               static_cast<float>(moveFrames), 1.0f);
    in.KeyStates[0][T800K_LCTRL] = false;
    in.scrollDelta = 0.0f;
    if (frame == kDragStart) {
      // The real wheel path moves the ball to the victim's depth along the cursor ray.
      const XVECTOR3 v = m_pickTestVictimStart;
      const float eyeToVictim = std::sqrt((v.x - m_camera.Eye.x) * (v.x - m_camera.Eye.x) +
                                          (v.y - m_camera.Eye.y) * (v.y - m_camera.Eye.y) +
                                          (v.z - m_camera.Eye.z) * (v.z - m_camera.Eye.z));
      in.scrollDelta = (eyeToVictim / (std::max)(m_dragDistance, 0.5f) - 1.0f) / 0.1f;
    }
    setCursor(m_pickTestFrom[0] + (m_pickTestTo[0] - m_pickTestFrom[0]) * t,
              m_pickTestFrom[1] + (m_pickTestTo[1] - m_pickTestFrom[1]) * t);
    ProcessSceneInput(&in, false);
    if (frame == kDragStart)
      check(!AllowsMouseCapture(), "the cursor stays free while a ball is held after Ctrl is released");
    if (m_dragBody != m_pickTestTarget) {
      check(false, "the ball stays held while the button is down");
      finish();
      return;
    }
    if (regrab && frame == kEnd - 1) {
      const t850::FluidSphere& held = m_fluid.Bodies()[static_cast<uint32_t>(m_pickTestTarget)];
      check(offRay(m_pickTestTarget) < held.radius, "the held ball sits under the cursor");
      T8_LOG_INFO("[BackyardPickTest] dump frame shows ball %d held at pixel (%d, %d), radius %.2f m",
                  m_pickTestTarget, in.mouseX, in.mouseY, held.radius);
      finish();
    }
    return;
  }
  if (frame == kHoldEnd) {
    const t850::FluidSphere& held = m_fluid.Bodies()[static_cast<uint32_t>(m_pickTestTarget)];
    const XVECTOR3 heldPos = position(m_pickTestTarget);
    const XVECTOR3 victimPos = position(m_pickTestVictim);
    const float victimRadius = m_fluid.Bodies()[static_cast<uint32_t>(m_pickTestVictim)].radius;
    const float pushed = std::sqrt((victimPos.x - m_pickTestVictimStart.x) * (victimPos.x - m_pickTestVictimStart.x) +
                                   (victimPos.y - m_pickTestVictimStart.y) * (victimPos.y - m_pickTestVictimStart.y) +
                                   (victimPos.z - m_pickTestVictimStart.z) * (victimPos.z - m_pickTestVictimStart.z));
    const float separation = std::sqrt((victimPos.x - heldPos.x) * (victimPos.x - heldPos.x) +
                                       (victimPos.y - heldPos.y) * (victimPos.y - heldPos.y) +
                                       (victimPos.z - heldPos.z) * (victimPos.z - heldPos.z));
    const float contact = held.radius + victimRadius;
    T8_LOG_INFO("[BackyardPickTest] after the drag: held ball %.3f m off the cursor ray, victim pushed "
                "%.3f m, separation %.3f m (contact %.3f m)",
                offRay(m_pickTestTarget), pushed, separation, contact);
    check(offRay(m_pickTestTarget) < held.radius, "the dragged ball follows the cursor");
    check(pushed > 0.5f * contact, "the dragged ball pushes the ball it is moved into");
    check(separation > 0.9f * contact, "the two balls do not interpenetrate");
    setButton(false);
    ProcessSceneInput(&in, false);
    check(m_dragBody < 0 && !held.held, "releasing the button drops the ball");
    check(AllowsMouseCapture() == SceneProp.MouseCaptureAllowed,
          "the scene's mouse capture policy returns after the release");
  }
}

void BackyardScene::RunPadTestStep() {
  // Frame plan: settle, grab with RT, pan with the left stick, lift with LT, release, then one
  // frame per quick action. Frame counts rather than seconds, because this runs on real time.
  constexpr int kSettleFrames = 600;
  constexpr int kGrab = kSettleFrames + 1;
  constexpr int kPanEnd = kGrab + 90;
  constexpr int kLiftEnd = kPanEnd + 60;
  constexpr int kRelease = kLiftEnd + 1;
  constexpr int kClimbEnd = kRelease + 30;
  constexpr int kSinkEnd = kClimbEnd + 30;
  constexpr int kWestAction = kSinkEnd + 1;
  constexpr int kShoulderUp = kWestAction + 1;
  constexpr int kShoulderDown = kShoulderUp + 1;
  constexpr int kDpadRight = kShoulderDown + 1;
  constexpr int kDpadLeft = kDpadRight + 1;
  constexpr int kArrowToggle = kDpadLeft + 1;
  constexpr int kResetOne = kArrowToggle + 1;
  constexpr int kResetTwo = kResetOne + 1;
  constexpr int kEnd = kResetTwo + 1;

  const int frame = m_padTestFrame++;
  InputManager& in = m_padTestInput;

  auto check = [&](bool ok, const char* what) {
    if (ok) {
      T8_LOG_INFO("[BackyardPadTest] ok: %s", what);
    } else {
      ++m_padTestFailures;
      T8_LOG_ERROR("[BackyardPadTest] FAIL: %s", what);
    }
    return ok;
  };
  auto finish = [&]() {
    m_padTestDone = true;
    T8_LOG_INFO("[BackyardPadTest] %s (%d failure(s))", m_padTestFailures ? "FAIL" : "PASS",
                m_padTestFailures);
    m_dumper.RequestDump();
  };
  auto bodyPosition = [&](int index) {
    const t850::FluidSphere& body = m_fluid.Bodies()[static_cast<uint32_t>(index)];
    return XVECTOR3(body.x, body.y, body.z);
  };
  auto step = [&]() { ProcessSceneInput(&in, false); };

  in.Gamepad.connected = true;
  in.Gamepad.enabled = true;
  in.Gamepad.name = "Synthetic pad";

  if (!m_fluidReady) {
    if (pFramework && pFramework->pVideoDriver && pFramework->pVideoDriver->SupportsComputeTextures3D()) {
      ++m_padTestFailures;
      T8_LOG_ERROR("[BackyardPadTest] FAIL: the API supports 3D compute storage but the fluid solver is not ready");
    } else {
      T8_LOG_INFO("[BackyardPadTest] SKIP: no fluid solver (and so no balls) on this API");
    }
    m_padTestDone = true;
    m_dumper.RequestDump();
    return;
  }

  if (frame == kSettleFrames) {
    // Aim at the nearest enabled ball in front of the eye, then let the next frame grab it.
    const XVECTOR3 eye(m_camera.Eye.x, m_camera.Eye.y, m_camera.Eye.z);
    float best = FLT_MAX;
    for (uint32_t index = 0; index < m_fluid.BodyCount(); ++index) {
      const t850::FluidSphere& body = m_fluid.Bodies()[index];
      if (!body.enabled || (index == 0 && !SceneProp.Water.sphereEnabled)) continue;
      const float d = (body.x - eye.x) * (body.x - eye.x) + (body.y - eye.y) * (body.y - eye.y) +
                      (body.z - eye.z) * (body.z - eye.z);
      if (d < best) { best = d; m_padTestTarget = static_cast<int>(index); }
    }
    if (!check(m_padTestTarget >= 0, "a ball is available to grab (run with --backyard-spawn 2 or more)")) {
      finish();
      return;
    }
    m_padTestAimPoint = bodyPosition(m_padTestTarget);
    m_padTestAim = true;
    T8_LOG_INFO("[BackyardPadTest] aiming at ball %d at (%.2f, %.2f, %.2f), radius %.2f m",
                m_padTestTarget, m_padTestAimPoint.x, m_padTestAimPoint.y, m_padTestAimPoint.z,
                m_fluid.Bodies()[static_cast<uint32_t>(m_padTestTarget)].radius);
    return;
  }

  if (frame == kGrab) {
    in.Gamepad.rightTrigger = 1.0f;
    step();
    if (!check(m_dragBody == m_padTestTarget && m_gamepadGrab,
               "RT grabs the ball under the crosshair")) {
      finish();
      return;
    }
    check(m_gamepadAiming, "the crosshair is shown while RT is held");
    m_padTestStartWindSpeed = CurrentWindSpeed();
    m_padTestStartHeading = CurrentWindHeadingDeg();
    m_padTestEyeAtGrab = XVECTOR3(m_camera.Eye.x, m_camera.Eye.y, m_camera.Eye.z);
    return;
  }

  if (frame > kGrab && frame < kPanEnd) {
    // Pan with the left stick; the target moves, ApplyBallDrag steers the body after it.
    in.Gamepad.leftX = 1.0f;
    step();
    if (m_dragBody != m_padTestTarget) {
      check(false, "the ball stays held while RT is down");
      finish();
      return;
    }
    return;
  }

  if (frame == kPanEnd) {
    in.Gamepad.leftX = 0.0f;
    step();
    const XVECTOR3 moved = bodyPosition(m_padTestTarget);
    const float dx = moved.x - m_padTestAimPoint.x;
    const float dz = moved.z - m_padTestAimPoint.z;
    const float travelled = std::sqrt(dx * dx + dz * dz);
    T8_LOG_INFO("[BackyardPadTest] left stick moved the ball %.3f m horizontally", travelled);
    check(travelled > 0.15f, "the left stick pans the held ball over the ground");
    const float eyeDx = m_camera.Eye.x - m_padTestEyeAtGrab.x;
    const float eyeDz = m_camera.Eye.z - m_padTestEyeAtGrab.z;
    const float eyeTravel = std::sqrt(eyeDx * eyeDx + eyeDz * eyeDz);
    T8_LOG_INFO("[BackyardPadTest] the camera moved %.3f m while the stick steered the ball", eyeTravel);
    check(eyeTravel < 0.02f, "the left stick does not fly the camera while a ball is held");
    m_padTestAimPoint = moved;   // the lift check starts from here
    return;
  }

  if (frame > kPanEnd && frame < kLiftEnd) {
    in.Gamepad.leftTrigger = 1.0f;
    step();
    return;
  }

  if (frame == kLiftEnd) {
    in.Gamepad.leftTrigger = 0.0f;
    step();
    const XVECTOR3 lifted = bodyPosition(m_padTestTarget);
    const float dy = lifted.y - m_padTestAimPoint.y;
    T8_LOG_INFO("[BackyardPadTest] left trigger lifted the ball %.3f m", dy);
    check(dy > 0.05f, "the left trigger lifts the held ball");
    return;
  }

  if (frame == kRelease) {
    in.Gamepad.rightTrigger = 0.0f;
    step();
    const t850::FluidSphere& body = m_fluid.Bodies()[static_cast<uint32_t>(m_padTestTarget)];
    check(m_dragBody < 0 && !m_gamepadGrab && !body.held, "releasing RT drops the ball");
    check(!m_gamepadAiming, "the crosshair hides when RT is released");
    return;
  }

  // A climbs and B sinks. Free Fly reads only moveUp/moveDown, which nothing used to set, so
  // Space, A and the browser's Fly up button never moved the camera.
  if (frame > kRelease && frame < kClimbEnd) {
    if (frame == kRelease + 1) m_padTestEyeY = m_camera.Eye.y;
    in.Gamepad.buttonSouth = true;
    step();
    return;
  }

  if (frame == kClimbEnd) {
    in.Gamepad.buttonSouth = false;
    step();
    const float rise = m_camera.Eye.y - m_padTestEyeY;
    T8_LOG_INFO("[BackyardPadTest] A raised the camera %.3f m", rise);
    check(rise > 0.1f, "A flies the camera up");
    m_padTestEyeY = m_camera.Eye.y;
    return;
  }

  if (frame > kClimbEnd && frame < kSinkEnd) {
    in.Gamepad.buttonEast = true;
    step();
    return;
  }

  if (frame == kSinkEnd) {
    in.Gamepad.buttonEast = false;
    step();
    const float drop = m_padTestEyeY - m_camera.Eye.y;
    T8_LOG_INFO("[BackyardPadTest] B lowered the camera %.3f m", drop);
    check(drop > 0.1f, "B flies the camera down");
    return;
  }

  if (frame == kWestAction) {
    const uint32_t before = m_fluid.BodyCount();
    in.Gamepad.buttonWest = true;
    in.Gamepad.buttonWestPressed = true;
    step();
    in.Gamepad.buttonWest = false;
    const uint32_t after = m_fluid.BodyCount();
    T8_LOG_INFO("[BackyardPadTest] X took the body count %u -> %u", before, after);
    check(after > before, "X adds balls");
    return;
  }

  if (frame == kShoulderUp) {
    in.Gamepad.rightShoulder = true;
    in.Gamepad.rightShoulderPressed = true;
    step();
    in.Gamepad.rightShoulder = false;
    check(CurrentWindSpeed() > m_padTestStartWindSpeed + 0.25f, "RB raises the air speed");
    m_padTestStartWindSpeed = CurrentWindSpeed();
    return;
  }

  if (frame == kShoulderDown) {
    in.Gamepad.leftShoulder = true;
    in.Gamepad.leftShoulderPressed = true;
    step();
    in.Gamepad.leftShoulder = false;
    check(CurrentWindSpeed() < m_padTestStartWindSpeed - 0.25f, "LB lowers the air speed");
    m_padTestStartWindSpeed = CurrentWindSpeed();
    m_padTestStartHeading = CurrentWindHeadingDeg();
    return;
  }

  if (frame == kDpadRight) {
    in.Gamepad.dpadRight = true;
    in.Gamepad.dpadRightPressed = true;
    step();
    in.Gamepad.dpadRight = false;
    const float heading = CurrentWindHeadingDeg();
    const float turn = std::fmod(heading - m_padTestStartHeading + 360.0f, 360.0f);
    T8_LOG_INFO("[BackyardPadTest] d-pad right turned the wind %.0f -> %.0f deg", m_padTestStartHeading, heading);
    check(turn > 10.0f && turn < 20.0f, "d-pad right turns the wind by 15 degrees");
    m_padTestStartHeading = heading;
    return;
  }

  if (frame == kDpadLeft) {
    in.Gamepad.dpadLeft = true;
    in.Gamepad.dpadLeftPressed = true;
    step();
    in.Gamepad.dpadLeft = false;
    const float heading = CurrentWindHeadingDeg();
    const float turn = std::fmod(m_padTestStartHeading - heading + 360.0f, 360.0f);
    check(turn > 10.0f && turn < 20.0f, "d-pad left turns the wind back by 15 degrees");
    return;
  }

  if (frame == kArrowToggle) {
    const bool before = m_showWind;
    in.Gamepad.dpadUp = true;
    in.Gamepad.dpadUpPressed = true;
    step();
    in.Gamepad.dpadUp = false;
    check(m_showWind != before, "d-pad up toggles the wind arrow");
    return;
  }

  if (frame == kResetOne) {
    in.Gamepad.buttonNorth = true;
    in.Gamepad.buttonNorthPressed = true;
    step();
    in.Gamepad.buttonNorth = false;
    check(ResetArmed(), "Y arms the reset");
    check(m_fluid.BodyCount() > 1, "arming the reset keeps the spawned balls");
    return;
  }

  if (frame == kResetTwo) {
    in.Gamepad.buttonNorthPressed = true;
    step();
    in.Gamepad.buttonNorth = false;
    T8_LOG_INFO("[BackyardPadTest] after Y twice the body count is %u", m_fluid.BodyCount());
    check(m_fluid.BodyCount() == 1, "a second Y clears the spawned balls");
    check(!ResetArmed(), "the reset disarms itself");
    return;
  }

  if (frame >= kEnd) {
    finish();
  }
}

void BackyardScene::DrawFluidDebug() {
  if (!m_fluidReady || !m_fluidDebugView.Any()) return;
  t850::BaseDriver* driver = pFramework->pVideoDriver;
  if (!m_fluidDebug.IsReady() && !m_fluidDebug.Create()) return;
  t850::PrimitiveInst* water = m_renderContainer.GetMesh(m_waterHandle);
  if (m_fluidDebugView.meshWireframe && !m_fluidDebugMeshBound && water) {
    if (auto* mesh = dynamic_cast<t850::RenderMesh*>(water->pBase))
      m_fluidDebugMeshBound = m_fluidDebug.SetWaterMesh(*mesh);
  }
  const t850::WaterTunables& w = SceneProp.Water;
  m_fluidDebugView.displacementScale = w.displacementScale;
  m_fluidDebugView.rippleOctaves = w.fakeRipplesEnabled;
  m_fluidDebugView.rippleScale = w.vertexWaveScale;
  m_fluidDebugView.rippleTime = SceneProp.TimeSeconds;
  // GBuffer depth holds the opaque scene only (the water is kept out of it), so voxels
  // under the surface stay visible while the house, coping and ball still occlude.
  t850::Texture* depth = nullptr;
  const int gbuffer = m_renderContainer.Graph().GetRTHandle("GBuffer");
  if (gbuffer >= 0 && gbuffer < static_cast<int>(driver->RTs.size()) && driver->RTs[gbuffer])
    depth = driver->RTs[gbuffer]->pDepthTexture;
  XMATRIX44 meshWorld;
  meshWorld.Identity();
  if (water) meshWorld = water->Final;
  m_fluidDebug.Draw(driver, m_fluid, m_fluidDebugView, meshWorld, m_camera.VP, m_camera.FPlane,
                    depth, driver->width, driver->height);
}

void BackyardScene::DrawWindGizmo() {
  if (!m_showWind || !m_assetsCreated || !pFramework || !pFramework->pVideoDriver) return;
  t850::BaseDriver* driver = pFramework->pVideoDriver;
  // One ring plus one shaft reads as a single arrow; the shared primitive builds a circle at the
  // tail and rays along its local -Y, and Draw() points that at the direction we hand it.
  if (!m_windArrowReady) {
    m_windArrow.Create(12, 1);
    m_windArrowReady = true;
  }
  const t850::WaterTunables& w = SceneProp.Water;
  const float speed = std::sqrt(w.windX * w.windX + w.windZ * w.windZ);
  // Calm has no direction to draw, and a zero-length arrow would just be a ring sitting in the pool.
  if (speed <= 1e-3f) return;

  // Anchor above the middle of the basin, so the arrow is readable against the water and does not
  // sit inside the solver's grid where the debug voxels draw.
  float anchorX = 0.0f, anchorZ = -6.5f, planeY = w.waterPlaneY;
  if (m_fluidReady) {
    const t850::FluidSettings& fs = m_fluid.Settings();
    anchorX = 0.5f * (fs.basinMinX + fs.basinMaxX);
    anchorZ = 0.5f * (fs.basinMinZ + fs.basinMaxZ);
    planeY = fs.waterPlaneY;
  }
  // Length is the velocity: metres of arrow per m/s, with a floor so a 0.7 m/s wind is still visible.
  const float scale = (std::max)(m_windArrowScale, 0.01f);
  const float length = (std::max)(speed * scale, 0.35f);

  driver->SetDepthStencilState(t850::BaseDriver::NONE);
  driver->SetBlendState(t850::BaseDriver::BLEND_DEFAULT);
  // The ring stays 0.4 m across so the arrow reads as an arrow at any speed; only the shaft grows,
  // by length / (2 * ringRadius) because the primitive's shaft is 2 units long. Cyan so it reads as
  // an overlay against the sky, the water and the deck.
  constexpr float kRingRadius = 0.20f;
  m_windArrow.Draw(m_camera.VP, XVECTOR3(anchorX, planeY + 1.1f, anchorZ),
                   XVECTOR3(w.windX, 0.0f, w.windZ), kRingRadius,
                   XVECTOR3(0.15f, 1.0f, 1.0f, 1.0f), length / (2.0f * kRingRadius));
}

void BackyardScene::OnDraw() {
  if (m_assetsCreated) {
    if (t850::PrimitiveInst* water = m_renderContainer.GetMesh(m_waterHandle))
      water->SetVisible(!m_hideWater);
    m_renderContainer.Execute(pFramework->pVideoDriver, m_deltaSeconds);
#ifdef OS_ANDROID
    if (m_fluidDebugView.Any() || m_showWind)
      pFramework->pVideoDriver->SetPrePresentOverlayCallback([this]() { DrawFluidDebug(); DrawWindGizmo(); });
#else
    DrawFluidDebug();
    DrawWindGizmo();
#endif

    // The probe's readbacks stall the GPU, so skip them when nothing would be logged.
    if (m_fluidReady && t850::Log::GetMaxLevel() >= t850::Log::LVL_INFO) {
      static int probeFrame = 0;
      if (++probeFrame % 60 == 0) {
        t850::FluidSimulation::Diagnostics diagnostics;
        if (m_fluid.ReadDiagnostics(pFramework->pVideoDriver, diagnostics))
          T8_LOG_INFO("[Backyard][fluid] samples=%u meanSpeed=%.4f maxSpeed=%.4f nonFinite=%u",
                      diagnostics.samples, diagnostics.meanSpeed, diagnostics.maxSpeed, diagnostics.nonFinite);
        const t850::FluidSphere& s = m_fluid.DroppedSphere();
        T8_LOG_INFO("[Backyard][sphere] y=%.3f vy=%.3f submerged=%.2f enabled=%d t=%.2f",
                    s.y, s.vy, s.submerged, s.enabled ? 1 : 0, m_fluid.SimulationTime());
        // Rendered surface elevation relative to the authored water plane, read from the
        // texture the vertex shader displaces with. The profile is the only way to tell a
        // dimple that tracks the body apart from waves that propagate: a rendered frame
        // cannot show the difference.
        std::vector<float> surface;
        if (m_fluid.ReadSurface(pFramework->pVideoDriver, surface)) {
          const t850::FluidSettings& fs = m_fluid.Settings();
          const uint32_t w = fs.width, dep = fs.depth;
          auto delta = [&](uint32_t x, uint32_t z) {
            return surface[(x + static_cast<size_t>(w) * z) * 4];
          };
          float minH = 1e9f, maxH = -1e9f, sum = 0.0f, sumSq = 0.0f;
          for (uint32_t z = 0; z < dep; ++z) {
            for (uint32_t x = 0; x < w; ++x) {
              const float d = delta(x, z);
              minH = (std::min)(minH, d);
              maxH = (std::max)(maxH, d);
              sum += d;
              sumSq += d * d;
            }
          }
          const float count = static_cast<float>(w * dep);
          const float mean = sum / count;
          T8_LOG_INFO("[Backyard][surface] delta vs water plane (m): min=%.4f max=%.4f mean=%.4f rms=%.4f",
                      minH, maxH, mean, std::sqrt((std::max)(sumSq / count - mean * mean, 0.0f)));
          const float rowF = (s.z - fs.basinMinZ) / fs.cellSize;
          const uint32_t row = static_cast<uint32_t>((std::min)((std::max)(rowF, 0.0f), static_cast<float>(dep - 1)));
          char line[32];
          std::string profile;
          for (uint32_t x = 0; x < w; x += 4) {
            std::snprintf(line, sizeof(line), " %+.0f", delta(x, row) * 100.0f);
            profile += line;
          }
          T8_LOG_INFO("[Backyard][columns] surface delta (cm) along X, z=%u:%s", row, profile.c_str());
        }
      }
    }
  }

  if (m_dumper.ShouldDump(m_deltaSeconds)) {
    std::vector<t850::RTDumpEntry> targets = {
        {m_renderContainer.Graph().GetRTHandle("GBuffer"), t850::BaseDriver::COLOR0_ATTACHMENT, "GBuffer_Albedo"},
        {m_renderContainer.Graph().GetRTHandle("GBuffer"), t850::BaseDriver::COLOR1_ATTACHMENT, "GBuffer_Normals"},
        {m_renderContainer.Graph().GetRTHandle("Deferred"), t850::BaseDriver::COLOR0_ATTACHMENT, "Deferred"},
        {m_renderContainer.Graph().GetRTHandle("ExtraHelper"), t850::BaseDriver::COLOR0_ATTACHMENT, "HDR_Final"},
        // Scene 8 draws the fluid through the particle pass; dumping its target is the only
        // way to tell "the splat wrote nothing" from "the composite dropped it".
        {m_renderContainer.Graph().GetRTHandle("FluidParticles"), t850::BaseDriver::COLOR0_ATTACHMENT, "FluidParticles"},
        // W-10: the forward pass draws the water into Deferred's own depth buffer, so
        // this holds exactly the visible water surface (opaque depth is GBuffer:DEPTH).
        // CoC takes the nearer of the two. With DOF on, the DOF pass re-pushes Deferred
        // and clears it before this end-of-frame dump, so dump it with DOF off.
        {m_renderContainer.Graph().GetRTHandle("Deferred"), t850::BaseDriver::DEPTH_ATTACHMENT, "WaterDepth"}};
    m_dumper.DumpFrame(
        pFramework->pVideoDriver, m_camera, m_lightCamera, SceneProp, targets, m_deltaSeconds);
  }
  // The in-process input tests end through a dump request. Exit as soon as the dump
  // is written even if --keepRunning is set, so a finished pick/pad test never waits
  // for a window loop; normal dumps keep using ShouldExit(). A failed test exits 1
  // while ordinary dumps and passing/SKIP tests keep exit 0.
  const bool pickTestDone = s_pickTest && m_pickTestDone;
  const bool padTestDone = s_padTest && m_padTestDone;
  if (m_dumper.ShouldExit() || pickTestDone || padTestDone) {
    const bool testFailed = (pickTestDone && m_pickTestFailures != 0) ||
                            (padTestDone && m_padTestFailures != 0);
    std::exit(testFailed ? 1 : 0);
  }
}

void BackyardScene::DrawGameplayGui(t850::DevGuiContext&) {
  // Called every frame just before DrawDevGui, which only runs while the runtime GUI is open.
  m_runtimeGuiOpen = m_devGuiDrawnThisFrame;
  m_devGuiDrawnThisFrame = false;
  // --backyard-restart-test N: request a restart from the GUI phase every N frames. The
  // request is queued and carried out at the start of the next OnUpdate, like the GUI button.
  if (UsesVofFluid() && s_restartTestFrames > 0) {
    ++m_restartTestFrame;
    if (m_restartTestFrame % s_restartTestFrames == 0) {
      T8_LOG_INFO("[Backyard][restart-test] frame %d: requesting VOF solver rebuild from the "
                  "GUI phase (deferred)", m_restartTestFrame);
      RequestFluidRebuild();
    }
  }
  // Hidden on request (--backyard-no-hud) so the water fills the frame unobstructed.
  if (s_hudHidden) return;
  DrawGrabCrosshair();
  DrawQuickBar();
#ifdef OS_ANDROID
  DrawAndroidTouchControls();
#endif
}

#ifdef OS_ANDROID
BackyardScene::AndroidTouchLayout BackyardScene::BuildAndroidTouchLayout(float width, float height) const {
  AndroidTouchLayout layout;
  width = (std::max)(width, 1.0f);
  height = (std::max)(height, 1.0f);
  const float shortest = (std::max)(1.0f, (std::min)(width, height));
  layout.stickRadius = (std::min)((std::max)(shortest * 0.12f, 64.0f), shortest * 0.18f);
  layout.knobRadius = layout.stickRadius * 0.38f;
  layout.buttonRadius = layout.stickRadius * 0.46f;
  const float margin = layout.stickRadius * 1.35f;
  const float centerY = height - margin;
  layout.moveX = margin;
  layout.moveY = centerY;
  layout.lookX = width - margin;
  layout.lookY = centerY;
  layout.jumpX = layout.lookX;
  layout.jumpY = centerY - layout.stickRadius * 1.75f;
  return layout;
}

void BackyardScene::DrawAndroidTouchControls() {
  if (!m_assetsCreated || !ImGui::GetCurrentContext()) return;
  ImDrawList* drawList = ImGui::GetForegroundDrawList();
  if (!drawList) return;
  ImGuiIO& io = ImGui::GetIO();
  float width = io.DisplaySize.x;
  float height = io.DisplaySize.y;
  if (pFramework && pFramework->pVideoDriver) {
    if (pFramework->pVideoDriver->width > 0) width = static_cast<float>(pFramework->pVideoDriver->width);
    if (pFramework->pVideoDriver->height > 0) height = static_cast<float>(pFramework->pVideoDriver->height);
  }
  if (width <= 1.0f || height <= 1.0f) return;
  const AndroidTouchLayout layout = BuildAndroidTouchLayout(width, height);
  const ImVec2 moveCenter(layout.moveX, layout.moveY);
  const ImVec2 lookCenter(layout.lookX, layout.lookY);
  const ImVec2 jumpCenter(layout.jumpX, layout.jumpY);
  const ImU32 knobColor = IM_COL32(120, 220, 255, 190);
  auto knob = [&](const ImVec2& center, const XVECTOR2& axis) {
    const ImVec2 offset(axis.x * layout.stickRadius * 0.55f, axis.y * layout.stickRadius * 0.55f);
    drawList->AddCircleFilled(ImVec2(center.x + offset.x, center.y + offset.y), layout.knobRadius,
                              knobColor, 24);
  };
  DrawTouchCircle(drawList, moveCenter, layout.stickRadius, nullptr);
  knob(moveCenter, m_androidMoveAxis);
  DrawTouchCircle(drawList, lookCenter, layout.stickRadius, nullptr);
  knob(lookCenter, m_androidLookAxis);
  DrawTouchCircle(drawList, jumpCenter, layout.buttonRadius, "Jump");
  const ImU32 hintColor = IM_COL32(230, 236, 242, 190);
  drawList->AddText(ImVec2(moveCenter.x - 18.0f, moveCenter.y + layout.stickRadius + 6.0f),
                    hintColor, "move");
  drawList->AddText(ImVec2(lookCenter.x - 14.0f, lookCenter.y + layout.stickRadius + 6.0f),
                    hintColor, "look");
  // Grab hint: any press that starts on a ball picks it up, everywhere outside these controls.
  drawList->AddText(ImVec2(width * 0.5f - 150.0f, height * 0.16f), hintColor,
                    m_touchGrab ? "holding a ball: drag to steer, second finger to push/pull"
                                : "touch a ball to grab it");
}

bool BackyardScene::AndroidVirtualControlsActive() const {
  return m_androidMovePointer >= 0 || m_androidLookPointer >= 0 || m_androidJumpPointer >= 0 ||
         m_androidGrabPointer >= 0 || m_androidDepthPointer >= 0 || m_androidQuickBarPointer >= 0;
}

void BackyardScene::ResetAndroidVirtualControls() {
  m_androidMovePointer = -1;
  m_androidLookPointer = -1;
  m_androidJumpPointer = -1;
  m_androidMoveAxis = XVECTOR2(0.0f, 0.0f);
  m_androidLookAxis = XVECTOR2(0.0f, 0.0f);
  m_androidJump = false;
  // The App calls this while the GUI overlay owns the touches; the grab's release would never
  // arrive, so the held ball has to be let go here.
  if (m_touchGrab) EndBallDrag();
  m_androidGrabPointer = -1;
  m_androidDepthPointer = -1;
  m_androidQuickBarPointer = -1;
}

bool BackyardScene::HandleAndroidVirtualControls(AInputEvent* event) {
  if (!event || AInputEvent_getType(event) != AINPUT_EVENT_TYPE_MOTION) return false;
  ImGuiIO& io = ImGui::GetIO();
  float width = io.DisplaySize.x;
  float height = io.DisplaySize.y;
  if (pFramework && pFramework->pVideoDriver) {
    if (pFramework->pVideoDriver->width > 0) width = static_cast<float>(pFramework->pVideoDriver->width);
    if (pFramework->pVideoDriver->height > 0) height = static_cast<float>(pFramework->pVideoDriver->height);
  }
  if (width <= 1.0f || height <= 1.0f) return false;
  const AndroidTouchLayout layout = BuildAndroidTouchLayout(width, height);
  const ImVec2 moveCenter(layout.moveX, layout.moveY);
  const ImVec2 lookCenter(layout.lookX, layout.lookY);
  const ImVec2 jumpCenter(layout.jumpX, layout.jumpY);

  const int32_t rawAction = AMotionEvent_getAction(event);
  const int32_t action = rawAction & AMOTION_EVENT_ACTION_MASK;
  int32_t actionIndex = (rawAction & AMOTION_EVENT_ACTION_POINTER_INDEX_MASK) >>
                        AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT;
  const size_t pointerCount = AMotionEvent_getPointerCount(event);
  if (pointerCount == 0) {
    ResetAndroidVirtualControls();
    return false;
  }
  if (actionIndex < 0 || actionIndex >= static_cast<int32_t>(pointerCount)) actionIndex = 0;

  if (action == AMOTION_EVENT_ACTION_CANCEL) {
    ResetAndroidVirtualControls();
    return true;
  }

  if (action == AMOTION_EVENT_ACTION_UP || action == AMOTION_EVENT_ACTION_POINTER_UP) {
    const int pointerId = AMotionEvent_getPointerId(event, actionIndex);
    bool consumed = false;
    if (pointerId == m_androidQuickBarPointer) {
      m_androidQuickBarPointer = -1;
      consumed = true;
    }
    if (pointerId == m_androidGrabPointer) {
      EndBallDrag();
      m_androidGrabPointer = -1;
      consumed = true;
    }
    if (pointerId == m_androidDepthPointer) {
      m_androidDepthPointer = -1;
      consumed = true;
    }
    if (pointerId == m_androidMovePointer) {
      m_androidMovePointer = -1;
      m_androidMoveAxis = XVECTOR2(0.0f, 0.0f);
      consumed = true;
    }
    if (pointerId == m_androidLookPointer) {
      m_androidLookPointer = -1;
      m_androidLookAxis = XVECTOR2(0.0f, 0.0f);
      consumed = true;
    }
    if (pointerId == m_androidJumpPointer) {
      m_androidJumpPointer = -1;
      m_androidJump = false;
      consumed = true;
    }
    if (action == AMOTION_EVENT_ACTION_UP) {
      ResetAndroidVirtualControls();
      return true;
    }
    return consumed;
  }

  if (action == AMOTION_EVENT_ACTION_DOWN || action == AMOTION_EVENT_ACTION_POINTER_DOWN) {
    const int pointerId = AMotionEvent_getPointerId(event, actionIndex);
    const float x = AMotionEvent_getX(event, actionIndex);
    const float y = AMotionEvent_getY(event, actionIndex);

    // 1) The quick bar. It is drawn by ImGui but the runtime overlay is hidden on Android, so
    // ImGui never sees these touches; the bar records its button rects while it draws instead.
    for (int i = 0; i < m_quickBarHitCount; ++i) {
      const QuickBarHit& hit = m_quickBarHits[i];
      if (x >= hit.minX && x <= hit.maxX && y >= hit.minY && y <= hit.maxY) {
        PerformQuickAction(hit.action);
        m_androidQuickBarPointer = pointerId;
        return true;
      }
    }

    // 2) The sticks and the jump button own their zones.
    if (m_androidJumpPointer < 0 &&
        PointInsideCircle(x, y, jumpCenter, layout.buttonRadius * 1.25f)) {
      m_androidJumpPointer = pointerId;
      m_androidJump = true;
      return true;
    }
    if (m_androidMovePointer < 0 &&
        PointInsideCircle(x, y, moveCenter, layout.stickRadius * 1.45f)) {
      m_androidMovePointer = pointerId;
      m_androidMoveAxis = StickAxisFromPoint(x, y, moveCenter, layout.stickRadius);
      return true;
    }
    if (m_androidLookPointer < 0 &&
        PointInsideCircle(x, y, lookCenter, layout.stickRadius * 1.45f)) {
      m_androidLookPointer = pointerId;
      m_androidLookAxis = StickAxisFromPoint(x, y, lookCenter, layout.stickRadius);
      return true;
    }

    // 3) A second finger while a ball is held pushes or pulls it. The framework's own pinch
    // would cancel the drag, which is why the depth axis lives here.
    if (m_touchGrab) {
      m_androidDepthPointer = pointerId;
      m_androidDepthStartY = y;
      m_androidDepthStartDistance = m_dragDistance;
      return true;
    }

    // 4) A press that starts on a ball grabs it; anything else falls through to the framework's
    // look drag, which is the "press elsewhere looks" half of the same rule.
    if (m_fluidReady) {
      const t850::Ray ray = CursorRay(x, y);
      float along = 0.0f;
      const int index = PickBallAlongRay(ray, along);
      if (index >= 0) {
        BeginBallDrag(index, ray, along);
        m_touchGrab = true;
        m_androidGrabPointer = pointerId;
        m_androidGrabScreenX = x;
        m_androidGrabScreenY = y;
        return true;
      }
    }
    return false;
  }

  if (action != AMOTION_EVENT_ACTION_MOVE) return true;

  bool consumed = FindPointerIndex(event, m_androidQuickBarPointer) >= 0;
  const int moveIndex = FindPointerIndex(event, m_androidMovePointer);
  if (moveIndex >= 0) {
    m_androidMoveAxis = StickAxisFromPoint(AMotionEvent_getX(event, moveIndex),
                                           AMotionEvent_getY(event, moveIndex),
                                           moveCenter, layout.stickRadius);
    consumed = true;
  } else if (m_androidMovePointer >= 0) {
    m_androidMovePointer = -1;
    m_androidMoveAxis = XVECTOR2(0.0f, 0.0f);
  }

  const int lookIndex = FindPointerIndex(event, m_androidLookPointer);
  if (lookIndex >= 0) {
    m_androidLookAxis = StickAxisFromPoint(AMotionEvent_getX(event, lookIndex),
                                           AMotionEvent_getY(event, lookIndex),
                                           lookCenter, layout.stickRadius);
    consumed = true;
  } else if (m_androidLookPointer >= 0) {
    m_androidLookPointer = -1;
    m_androidLookAxis = XVECTOR2(0.0f, 0.0f);
  }

  const int jumpIndex = FindPointerIndex(event, m_androidJumpPointer);
  if (jumpIndex >= 0) {
    m_androidJump = PointInsideCircle(AMotionEvent_getX(event, jumpIndex),
                                      AMotionEvent_getY(event, jumpIndex),
                                      jumpCenter, layout.buttonRadius * 1.25f);
    if (!m_androidJump) m_androidJumpPointer = -1;
    consumed = true;
  }

  const int grabIndex = FindPointerIndex(event, m_androidGrabPointer);
  if (grabIndex >= 0) {
    m_androidGrabScreenX = AMotionEvent_getX(event, grabIndex);
    m_androidGrabScreenY = AMotionEvent_getY(event, grabIndex);
    UpdateDragTargetFromScreen(m_androidGrabScreenX, m_androidGrabScreenY);
    consumed = true;
  }

  const int depthIndex = FindPointerIndex(event, m_androidDepthPointer);
  if (depthIndex >= 0) {
    // Half a screen of vertical travel doubles or halves the distance.
    const float travel = (AMotionEvent_getY(event, depthIndex) - m_androidDepthStartY) / (height * 0.5f);
    m_dragDistance = (std::min)((std::max)(m_androidDepthStartDistance * (1.0f + travel), 0.5f), 20.0f);
    UpdateDragTargetFromScreen(m_androidGrabScreenX, m_androidGrabScreenY);
    consumed = true;
  }

  return consumed;
}
#endif

void BackyardScene::DrawGrabCrosshair() {
  if (!m_gamepadAiming || !ImGui::GetCurrentContext()) return;
  ImDrawList* drawList = ImGui::GetForegroundDrawList();
  const ImGuiViewport* viewport = ImGui::GetMainViewport();
  if (!drawList || !viewport) return;
  const ImVec2 center(viewport->WorkPos.x + viewport->WorkSize.x * 0.5f,
                      viewport->WorkPos.y + viewport->WorkSize.y * 0.5f);
  // Bright while a ball is held, plain while the trigger is only being held down looking for
  // one, so it is obvious whether the grab took.
  const ImU32 color = m_gamepadGrab ? IM_COL32(120, 220, 255, 235) : IM_COL32(240, 240, 240, 190);
  drawList->AddCircle(center, 11.0f, IM_COL32(10, 12, 14, 200), 28, 3.0f);
  drawList->AddCircle(center, 11.0f, color, 28, 1.8f);
  drawList->AddCircleFilled(center, m_gamepadGrab ? 4.0f : 2.0f, color, 16);
}

void BackyardScene::PerformQuickAction(QuickBarAction action) {
  switch (action) {
    case QuickBarAction::SpawnTen: {
      const int spawned = SpawnBalls(10);
      T8_LOG_INFO("[Backyard] Quick bar spawned %d ball(s); %u bodies", spawned, m_fluid.BodyCount());
      break;
    }
    case QuickBarAction::Reset:
      RequestReset();
      break;
    case QuickBarAction::WindSpeedDown:
      AdjustWindSpeed(-0.5f);
      break;
    case QuickBarAction::WindSpeedUp:
      AdjustWindSpeed(0.5f);
      break;
    case QuickBarAction::HeadingDown:
      AdjustWindHeading(-15.0f);
      break;
    case QuickBarAction::HeadingUp:
      AdjustWindHeading(15.0f);
      break;
    case QuickBarAction::ToggleArrow:
      m_showWind = !m_showWind;
      break;
    case QuickBarAction::RestartStill:
    case QuickBarAction::RestartDrop:
    case QuickBarAction::ToggleRenderer:
      PerformSceneQuickAction(action);
      break;
    case QuickBarAction::Count:
      break;
  }
}

void BackyardScene::DrawQuickBar() {
  if (!m_assetsCreated || !ImGui::GetCurrentContext()) return;
  ImGuiViewport* viewport = ImGui::GetMainViewport();
  if (!viewport) return;
  m_quickBarHitCount = 0;

  // Bottom-centre, one row. Always visible on every platform: the debug panel stays
  // hidden, but these four actions must never need it. On Android the touch sticks own the
  // bottom corners, so the bar sits above them.
  constexpr float kMargin = 14.0f;
  float bottomInset = 0.0f;
#ifdef OS_ANDROID
  bottomInset = BuildAndroidTouchLayout(viewport->WorkSize.x, viewport->WorkSize.y).stickRadius * 2.3f;
#endif
  // A phone held upright is too narrow for one row, so the wind controls wrap to a second.
  const bool narrow = viewport->WorkSize.x < 720.0f;
  const float anchorY = m_browserTouch ? viewport->WorkPos.y + kMargin
                                       : viewport->WorkPos.y + viewport->WorkSize.y - kMargin - bottomInset;
  ImGui::SetNextWindowPos(ImVec2(viewport->WorkPos.x + viewport->WorkSize.x * 0.5f, anchorY),
                          ImGuiCond_Always, ImVec2(0.5f, m_browserTouch ? 0.0f : 1.0f));
  ImGui::SetNextWindowBgAlpha(0.72f);
  ImGui::PushStyleVar(ImGuiStyleVar_WindowRounding, 10.0f);
  ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(12.0f, 8.0f));
  ImGui::PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0.0f);
  ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(8.0f, 6.0f));
  ImGui::PushStyleVar(ImGuiStyleVar_FrameRounding, 6.0f);
  const ImGuiWindowFlags flags = ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoMove |
      ImGuiWindowFlags_NoSavedSettings | ImGuiWindowFlags_NoDocking |
      ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoFocusOnAppearing;
  if (ImGui::Begin("##BackyardQuickBar", nullptr, flags)) {
    char label[64];
    auto record = [this](QuickBarAction action) {
      if (m_quickBarHitCount >= kQuickBarMaxHits) return;
      const ImVec2 min = ImGui::GetItemRectMin();
      const ImVec2 max = ImGui::GetItemRectMax();
      QuickBarHit& hit = m_quickBarHits[m_quickBarHitCount++];
      hit.minX = min.x;
      hit.minY = min.y;
      hit.maxX = max.x;
      hit.maxY = max.y;
      hit.action = action;
    };

    ImGui::BeginDisabled(!m_fluidReady);
    if (ImGui::Button("+10 balls")) PerformQuickAction(QuickBarAction::SpawnTen);
    ImGui::EndDisabled();
    record(QuickBarAction::SpawnTen);
    if (ImGui::IsItemHovered(ImGuiHoveredFlags_AllowWhenDisabled)) {
      std::snprintf(label, sizeof(label), "%u balls in the pool", m_fluid.BodyCount());
      ImGui::SetTooltip("%s", label);
    }

    ImGui::SameLine();
    // Reset clears the spawned balls, so it takes two presses; the label says so.
    const bool resetArmed = ResetArmed();
    ImGui::BeginDisabled(!m_fluidReady);
    if (resetArmed) ImGui::PushStyleColor(ImGuiCol_Button, ImVec4(0.62f, 0.20f, 0.16f, 0.90f));
    if (ImGui::Button(resetArmed ? "Reset?" : "Reset")) PerformQuickAction(QuickBarAction::Reset);
    if (resetArmed) ImGui::PopStyleColor();
    ImGui::EndDisabled();
    record(QuickBarAction::Reset);
    if (ImGui::IsItemHovered(ImGuiHoveredFlags_AllowWhenDisabled)) {
      ImGui::SetTooltip(resetArmed ? "Press again to clear the spawned balls and restart the pool"
                                   : "Clear the spawned balls and restart the pool (two presses)");
    }

    if (!narrow) {
      ImGui::SameLine();
      ImGui::TextUnformatted("|");
      ImGui::SameLine();
    }

    // Wind: speed and heading, the same two values the debug panel edits.
    if (ImGui::Button("-##windSpeed")) PerformQuickAction(QuickBarAction::WindSpeedDown);
    record(QuickBarAction::WindSpeedDown);
    ImGui::SameLine();
    std::snprintf(label, sizeof(label), "wind %.1f m/s @ %03.0f", CurrentWindSpeed(),
                  CurrentWindHeadingDeg());
    ImGui::TextUnformatted(label);
    ImGui::SameLine();
    if (ImGui::Button("+##windSpeed")) PerformQuickAction(QuickBarAction::WindSpeedUp);
    record(QuickBarAction::WindSpeedUp);
    ImGui::SameLine();
    if (ImGui::Button("<<##windHeading")) PerformQuickAction(QuickBarAction::HeadingDown);
    record(QuickBarAction::HeadingDown);
    ImGui::SameLine();
    if (ImGui::Button(">>##windHeading")) PerformQuickAction(QuickBarAction::HeadingUp);
    record(QuickBarAction::HeadingUp);
    ImGui::SameLine();
    ImGui::Checkbox("arrow", &m_showWind);
    record(QuickBarAction::ToggleArrow);
    if (ImGui::IsItemHovered()) ImGui::SetTooltip("Show the wind arrow: direction = heading, length = speed");

#ifndef OS_ANDROID
    if (!m_browserTouch && !narrow) {
      ImGui::SameLine();
      ImGui::TextDisabled("K +10  R reset  arrows wind  V arrow");
    }
#endif
    // The bar is clickable with a mouse only while the camera has released the cursor, and
    // that is not obvious, so it says so on hover.
    if (ImGui::IsWindowHovered(ImGuiHoveredFlags_AllowWhenBlockedByActiveItem) &&
        !ImGui::IsAnyItemHovered()) {
      ImGui::SetTooltip("Keyboard: K +10 balls, R reset (twice), arrows wind, V arrow.\n"
                        "Pad: RT grab, LS move, LT lift, X +10, Y reset, LB/RB speed, "
                        "d-pad left/right heading, d-pad up arrow.\n"
                        "Mouse: hold Ctrl to free the cursor and click these buttons.");
    }
  }
  ImGui::End();
  ImGui::PopStyleVar(5);
}

void BackyardScene::DrawDevGui(t850::DevGuiContext& gui) {
  m_devGuiDrawnThisFrame = true;
  if (!gui.BeginPanel("Backyard Water")) {
    return;
  }

  t850::WaterTunables& w = SceneProp.Water;

  // One line per knob: build a SliderDesc inline and hand the value by reference,
  // so an edit lands in SceneProps immediately and rides to the shader on the
  // next draw (or to the solver on the next dispatch).
  auto slider = [&gui](const char* name, const char* label, float& value,
                       float minValue, float maxValue, float step) {
    t850::SliderDesc desc;
    desc.name = name;
    desc.label = label;
    desc.min_val = minValue;
    desc.max_val = maxValue;
    desc.step = step;
    desc.default_val = value;
    return gui.Slider(desc, value);
  };
  auto sliderInt = [&gui](const char* name, const char* label, int& value,
                          float minValue, float maxValue, float step) {
    t850::SliderDesc desc;
    desc.name = name;
    desc.label = label;
    desc.min_val = minValue;
    desc.max_val = maxValue;
    desc.step = step;
    desc.default_val = static_cast<float>(value);
    return gui.SliderInt(desc, value);
  };

  if (gui.BeginSection("Solver")) {
    // Cells are cubes and the pool size is fixed, so one cell size decides width, depth and
    // height together. The three controls are linked views of it; the grid rebuilds on release.
    const t850::FluidSimulation::LayoutExtent& pool = m_fluid.PoolExtent();
    if (m_fluidReady && pool.sizeX > 0.0f && pool.sizeZ > 0.0f) {
      constexpr float kMinCell = 0.03f;
      constexpr float kMaxCell = 0.30f;
      if (m_gridEditCell <= 0.0f) m_gridEditCell = w.cellSize;
      using Grid = t850::FluidSimulation::DerivedGrid;
      Grid preview = t850::FluidSimulation::DeriveGrid(pool, m_gridEditCell);
      int gridW = static_cast<int>(preview.width);
      int gridD = static_cast<int>(preview.depth);
      bool commit = false;
      if (sliderInt("water_grid_w", "grid width (X cells)", gridW,
                    std::ceil(pool.sizeX / kMaxCell), std::floor(pool.sizeX / kMinCell), 1.0f))
        m_gridEditCell = pool.sizeX / static_cast<float>(gridW);
      commit |= ImGui::IsItemDeactivatedAfterEdit();
      if (sliderInt("water_grid_d", "grid depth (Z cells)", gridD,
                    std::ceil(pool.sizeZ / kMaxCell), std::floor(pool.sizeZ / kMinCell), 1.0f))
        m_gridEditCell = pool.sizeZ / static_cast<float>(gridD);
      commit |= ImGui::IsItemDeactivatedAfterEdit();
      slider("water_cell", "cell size (m)", m_gridEditCell, kMinCell, kMaxCell, 0.001f);
      commit |= ImGui::IsItemDeactivatedAfterEdit();
      m_gridEditCell = (std::min)((std::max)(m_gridEditCell, kMinCell), kMaxCell);
      preview = t850::FluidSimulation::DeriveGrid(pool, m_gridEditCell);

      char line[192];
      const t850::FluidSettings& applied = m_fluid.Settings();
      std::snprintf(line, sizeof(line), "grid height (Y cells) %u: pool floor to %.2f m above the water",
                    preview.height, pool.domainHeight - (applied.waterPlaneY - applied.basinMinY));
      gui.Text(line);
      const double cells = static_cast<double>(preview.width) * preview.height * preview.depth;
      const double running = static_cast<double>(m_appliedGridWidth) * m_appliedGridHeight * m_appliedGridDepth;
      // Work per step scales with the cell count; the CFL limit adds substeps as cells shrink.
      const double cost = running > 0.0 && preview.cellSize > 0.0f
          ? cells / running * (m_appliedCellSize / preview.cellSize) : 1.0;
      std::snprintf(line, sizeof(line), "%u x %u x %u = %.0f cells @ %.4f m  (~%.1fx solver cost)%s",
                    preview.width, preview.height, preview.depth, cells, preview.cellSize, cost,
                    std::fabs(preview.cellSize - m_appliedCellSize) > 1e-6f ? "  - release to rebuild" : "");
      gui.Text(line);
      if (commit) w.cellSize = preview.cellSize;
    } else {
      gui.Text("Grid controls need the running solver (D3D11, D3D12 or Vulkan).");
    }
    sliderInt("water_iterations", "pressure iterations", w.pressureIterations, 1.0f, 200.0f, 1.0f);
    slider("water_sor_omega", "SOR omega (1 = Gauss-Seidel)", w.sorOmega, 1.0f, 1.99f, 0.001f);
    slider("water_alpha_compression", "alpha compression (0 = pure upwind)", w.alphaCompression, 0.0f, 1.0f, 0.01f);
    slider("water_air_rise", "air rise speed (m/s, 0 = air stays trapped)", w.airRiseSpeed, 0.0f, 1.0f, 0.01f);
    slider("water_max_substep_dt", "max substep dt ceiling (s)", w.maxSubstepDt, 1.0f / 400.0f, 1.0f / 30.0f, 0.0005f);
    {
      auto check = [&gui](const char* name, const char* label, bool& value) {
        return gui.Checkbox(t850::CheckboxDesc{ name, label, false, true }, value);
      };
      check("water_adaptive_substeps", "adaptive substeps (size each step from the measured flow)",
            w.adaptiveSubsteps);
      if (w.adaptiveSubsteps) {
        slider("water_cfl_number", "CFL number (stability target)", w.cflNumber, 0.1f, 1.0f, 0.01f);
        slider("water_min_cfl_speed", "CFL velocity floor (m/s)", w.minCflSpeed, 0.05f, 5.0f, 0.05f);
        sliderInt("water_max_substeps", "max substeps per frame", w.maxSubstepsPerFrame, 1.0f, 12.0f, 1.0f);
        char line[192];
        std::snprintf(line, sizeof(line), "measured |u|+|v|+|w| = %.2f m/s, last frame %u substep(s)%s",
                      m_fluidReady ? m_fluid.MeasuredVelocitySum() : 0.0f,
                      m_fluidReady ? m_fluid.LastFrameSubsteps() : 0u,
                      m_fluidReady && m_fluid.LastFrameBudgetLimited() ? " (budget-limited)" : "");
        gui.Text(line);
      }
    }
    sliderInt("water_volume_check_interval", "volume check interval (substeps)", w.volumeCheckInterval, 1, 120, 1);
    slider("water_dt", "fixed step (s, only when fixed)", w.deltaTime, 1.0f / 240.0f, 1.0f / 15.0f, 0.0001f);
    slider("water_max_dt", "max delta (s)", w.maxDeltaTime, 1.0f / 240.0f, 1.0f / 10.0f, 0.0001f);
    slider("water_time_scale", "time scale (1 = real time)", w.timeScale, 0.05f, 3.0f, 0.01f);
    gui.Checkbox(t850::CheckboxDesc{ "water_fixed_dt", "fixed time step", false, true },
                 w.fixedTimeStep);
    slider("water_viscosity", "viscosity (m^2/s)", w.viscosity, 0.0f, 0.01f, 0.000001f);
    slider("water_gravity", "gravity", w.gravity, 0.0f, 30.0f, 0.01f);
    // W-30 made the wind act on the balls as well as the water, so the panel speaks the way a
    // person thinks about wind: one speed and one heading. The raw components stay available in a
    // collapsed sub-section because that is what JSON, the gates and SetWind use; editing either
    // view writes windX/windZ, and the other view is derived from them, so they cannot disagree.
    {
      // One speed and one heading, shared with the quick bar through the same helpers, so
      // the two views cannot disagree about what the wind is.
      float speed = CurrentWindSpeed();
      float heading = CurrentWindHeadingDeg();
      bool changed = slider("water_wind_speed", "air speed (m/s)  [moves water + balls]", speed,
                            0.0f, 20.0f, 0.1f);
      changed = slider("water_wind_dir", "wind direction (deg; 0 = +X, 90 = +Z)", heading,
                       0.0f, 360.0f, 1.0f) || changed;
      if (changed) ApplyWind(speed, heading);

      char line[160];
      std::snprintf(line, sizeof(line), "wind %+.1f m/s toward %.0f deg (%s)  ->  X %+.2f  Z %+.2f",
                    CurrentWindSpeed(), CurrentWindHeadingDeg(),
                    WindCompassLabel(CurrentWindHeadingDeg()), w.windX, w.windZ);
      gui.Text(line);
      if (gui.BeginSection("Wind components (exact)", false)) {
        slider("water_wind_x", "wind X (m/s)", w.windX, -20.0f, 20.0f, 0.1f);
        slider("water_wind_z", "wind Z (m/s)", w.windZ, -20.0f, 20.0f, 0.1f);
        gui.Text("wind Y is unused: surface stress and the air drag on the balls are horizontal");
      }
      if (w.sphereAirDragCoefficient <= 0.0f) {
        gui.Text("(air drag on the balls is off: Dropped sphere -> air drag)");
      }
    }
    slider("water_damping", "damping", w.damping, 0.0f, 4.0f, 0.01f);
    slider("water_surface_level", "surface level", w.surfaceLevel, 0.05f, 0.99f, 0.001f);
    gui.Separator();
    if (gui.Button("Reseed solver"))
      ResetSimulation();
    if (gui.Button("Rebuild grid"))
      RequestFluidRebuild();
  }

  if (gui.BeginSection("Debug view")) {
    t850::FluidDebugView& v = m_fluidDebugView;
    auto check = [&gui](const char* name, const char* label, bool& value) {
      return gui.Checkbox(t850::CheckboxDesc{ name, label, false, true }, value);
    };
    check("water_dbg_mesh", "water mesh wireframe (white)", v.meshWireframe);
    check("water_dbg_grid", "solver surface, 1 vertex per column (yellow)", v.surfaceGrid);
    check("water_dbg_liquid", "liquid voxels at the surface, alpha >= 0.5 (blue)", v.liquidVoxels);
    check("water_dbg_partial", "partially filled cells, height = alpha (teal)", v.partialCells);
    check("water_dbg_solid", "solid voxels: steps grey, body orange", v.solidVoxels);
    check("water_dbg_velocity", "velocity on a vertical slice (magenta)", v.velocitySlice);
    check("water_dbg_velocity_volume",
          "velocity in the whole water volume (cyan < 5 cm/s, yellow < 25 cm/s, red faster)", v.velocityVolume);
    if (v.velocitySlice || v.velocityVolume)
      slider("water_dbg_velocity_scale", "velocity line length (m per m/s)", v.velocityScale, 0.01f, 2.0f, 0.01f);
    if (v.velocitySlice) {
      const float maxRow = m_fluidReady ? static_cast<float>(m_fluid.Settings().depth) - 1.0f : 191.0f;
      sliderInt("water_dbg_slice", "slice Z row (-1 follows the ball)", v.velocitySliceZ, -1.0f, maxRow, 1.0f);
    }
    if (v.velocityVolume) {
      sliderInt("water_dbg_volume_step", "one arrow every N cells (0 = auto)", v.volumeSampling, 0.0f, 8.0f, 1.0f);
      slider("water_dbg_min_speed", "hide cells slower than (m/s)", v.minSpeed, 0.0f, 0.2f, 0.001f);
    }
    check("water_dbg_bounds", "solver grid bounds (green)", v.domainBounds);
    check("water_dbg_xray", "x-ray (ignore scene depth)", v.xray);
    check("water_dbg_hide", "hide shaded water", m_hideWater);
    gui.Separator();
    // W-30 follow-up: the wind is the only force with no geometry, so give it one.
    check("water_dbg_wind", "show wind (arrow direction = wind, length = speed)", m_showWind);
    if (m_showWind)
      slider("water_dbg_wind_scale", "wind arrow length (m per m/s)", m_windArrowScale,
             0.05f, 1.0f, 0.01f);
    if (m_fluidReady) {
      const t850::FluidSettings& fs = m_fluid.Settings();
      const t850::FluidDebugStats& st = m_fluidDebug.Stats();
      char line[192];
      std::snprintf(line, sizeof(line), "grid %u x %u x %u = %u voxels, cell %.3f m",
                    fs.width, fs.height, fs.depth, fs.width * fs.height * fs.depth, fs.cellSize);
      gui.Text(line);
      if (v.Any()) {
        std::snprintf(line, sizeof(line), "mesh lines %u | liquid %u/%u | partial %u/%u | solid %u/%u | body %u/%u (drawn/total)",
                      st.meshLines, st.liquidDrawn, st.liquidVoxels, st.partialDrawn, st.partialCells,
                      st.solidDrawn, st.solidVoxels, st.bodyDrawn, st.bodyVoxels);
        gui.Text(line);
        if (st.bulkCells > 0) {
          // Water away from the surface should stay at alpha 1; lower means it is being diluted.
          std::snprintf(line, sizeof(line), "bulk water alpha: mean %.3f, min %.3f, %u of %u cells below 0.98",
                        st.bulkMeanAlpha, st.bulkMinAlpha, st.bulkBelow98, st.bulkCells);
          gui.Text(line);
        }
        if (v.velocitySlice) {
          std::snprintf(line, sizeof(line), "velocity lines %u on slice z=%d", st.velocityLines, st.velocitySliceZ);
          gui.Text(line);
        }
        if (v.velocityVolume) {
          std::snprintf(line, sizeof(line), "volume: %u arrows (every %u cells) of %u moving / %u liquid cells",
                        st.volumeArrows, st.volumeStep, st.volumeMoving, st.volumeLiquidCells);
          gui.Text(line);
          std::snprintf(line, sizeof(line), "fastest liquid cell %.3f m/s at (%d, %d, %d), alpha %.2f",
                        st.volumeMaxSpeed, st.volumeMaxCell[0], st.volumeMaxCell[1], st.volumeMaxCell[2],
                        st.volumeMaxAlpha);
          gui.Text(line);
        }
        gui.Text("Layers are read back from the GPU every frame; expect a lower frame rate.");
      }
    }
  }

  if (gui.BeginSection("Optics")) {
    slider("water_absorb_r", "absorption R", w.absorbR, 0.0f, 2.0f, 0.001f);
    slider("water_absorb_g", "absorption G", w.absorbG, 0.0f, 2.0f, 0.001f);
    slider("water_absorb_b", "absorption B", w.absorbB, 0.0f, 2.0f, 0.001f);
    slider("water_thickness_scale", "body depth scale", w.thicknessScale, 0.5f, 20.0f, 0.01f);
    slider("water_shallow_r", "shallow R", w.shallowR, 0.0f, 1.0f, 0.001f);
    slider("water_shallow_g", "shallow G", w.shallowG, 0.0f, 1.0f, 0.001f);
    slider("water_shallow_b", "shallow B", w.shallowB, 0.0f, 1.0f, 0.001f);
    slider("water_deep_r", "deep R", w.deepR, 0.0f, 1.0f, 0.001f);
    slider("water_deep_g", "deep G", w.deepG, 0.0f, 1.0f, 0.001f);
    slider("water_deep_b", "deep B", w.deepB, 0.0f, 1.0f, 0.001f);
    slider("water_refract", "refraction strength", w.refractionStrength, 0.0f, 0.15f, 0.0005f);
    slider("water_border_fade", "border fade width (uv)", w.refractionBorderFade, 0.005f, 0.5f, 0.001f);
    slider("water_caustic_gain", "caustic gain", w.causticGain, 0.0f, 4.0f, 0.01f);
    slider("water_caustic_power", "caustic power", w.causticPower, 0.5f, 12.0f, 0.01f);
    slider("water_caustic_slope", "caustic slope scale", w.causticSlopeScale, 0.1f, 10.0f, 0.01f);
    slider("water_caustic_base", "floor base light", w.causticFloorBase, 0.0f, 2.0f, 0.01f);
    slider("water_fresnel_boost", "fresnel boost", w.fresnelBoost, 0.0f, 6.0f, 0.01f);
    slider("water_fresnel_bias", "fresnel bias", w.fresnelBias, 0.0f, 1.0f, 0.001f);
    slider("water_scatter_wrap", "scatter wrap", w.scatterWrap, 0.0f, 0.5f, 0.001f);
    slider("water_scatter_normal", "scatter normal", w.scatterNormal, 0.0f, 0.5f, 0.001f);
    slider("water_scatter_depth", "scatter depth", w.scatterDepth, 0.0f, 3.0f, 0.01f);
    slider("water_line_y", "water line Y (m)", w.waterLineY, -1.0f, 0.5f, 0.001f);
    slider("water_to_floor", "water to floor (m)", w.waterToFloor, 0.1f, 4.0f, 0.01f);
  }

  if (gui.BeginSection("Surface detail")) {
    slider("water_wave_scale", "analytic wave scale", w.analyticWaveScale, 0.0f, 4.0f, 0.01f);
    slider("water_wave_speed", "analytic wave speed", w.analyticWaveSpeed, 0.0f, 4.0f, 0.01f);
    slider("water_vertex_wave", "vertex wave scale", w.vertexWaveScale, 0.0f, 4.0f, 0.01f);
    slider("water_normal_gain", "normal map gain", w.normalMapGain, 0.0f, 3.0f, 0.01f);
    slider("water_normal_tile_x", "normal tile X", w.normalTileX, 1.0f, 60.0f, 0.05f);
    slider("water_normal_tile_z", "normal tile Z", w.normalTileZ, 1.0f, 60.0f, 0.05f);
    slider("water_normal_drift_x", "normal drift X", w.normalDriftX, -0.2f, 0.2f, 0.0005f);
    slider("water_normal_drift_z", "normal drift Z", w.normalDriftZ, -0.2f, 0.2f, 0.0005f);
    slider("water_normal_tile2_x", "normal tile2 X", w.normalTile2X, 1.0f, 60.0f, 0.05f);
    slider("water_normal_tile2_z", "normal tile2 Z", w.normalTile2Z, 1.0f, 60.0f, 0.05f);
    slider("water_normal_drift2_x", "normal drift2 X", w.normalDrift2X, -0.2f, 0.2f, 0.0005f);
    slider("water_normal_drift2_z", "normal drift2 Z", w.normalDrift2Z, -0.2f, 0.2f, 0.0005f);
  }

  if (gui.BeginSection("Reflection")) {
    slider("water_ibl_scale", "IBL reflection scale", w.iblReflectionScale, 0.0f, 4.0f, 0.01f);
    slider("water_direct_scale", "direct light scale", w.directLightScale, 0.0f, 8.0f, 0.01f);
    slider("water_glint_power", "sun glint power", w.sunGlintPower, 1.0f, 4000.0f, 1.0f);
    slider("water_glint_scale", "sun glint scale", w.sunGlintScale, 0.0f, 40.0f, 0.1f);
    slider("water_ssr_weight", "SSR weight", w.ssrWeight, 0.0f, 1.0f, 0.01f);
    slider("water_ssr_distortion", "SSR distortion", w.ssrDistortion, 0.0f, 0.05f, 0.0001f);
    slider("water_ssr_blur_base", "SSR blur base (px)", w.ssrBlurBase, 0.0f, 12.0f, 0.1f);
    slider("water_ssr_blur_range", "SSR blur range (px)", w.ssrBlurRange, 0.0f, 40.0f, 0.1f);
    slider("water_ssr_max_dist", "SSR max distance", w.ssrMaxDistance, 1.0f, 120.0f, 0.5f);
    slider("water_ssr_step_start", "SSR step start (m)", w.ssrStepStart, 0.005f, 0.5f, 0.001f);
    slider("water_ssr_step_growth", "SSR step growth", w.ssrStepGrowth, 1.0f, 2.0f, 0.01f);
    slider("water_ssr_step_max", "SSR step max (m)", w.ssrStepMax, 0.05f, 5.0f, 0.01f);
    sliderInt("water_ssr_steps", "SSR steps", w.ssrSteps, 1.0f, 256.0f, 1.0f);
  }

  if (gui.BeginSection("Ripple octaves")) {
    static const char* const kOctaveNames[6] = { "octave 1 (coarse)", "octave 2", "octave 3",
                                                 "octave 4", "octave 5", "octave 6 (fine)" };
    static const char* const kAmpIds[6] = { "water_ripple_amp0", "water_ripple_amp1", "water_ripple_amp2",
                                            "water_ripple_amp3", "water_ripple_amp4", "water_ripple_amp5" };
    static const char* const kLenIds[6] = { "water_ripple_len0", "water_ripple_len1", "water_ripple_len2",
                                            "water_ripple_len3", "water_ripple_len4", "water_ripple_len5" };
    static const char* const kSpeedIds[6] = { "water_ripple_speed0", "water_ripple_speed1", "water_ripple_speed2",
                                              "water_ripple_speed3", "water_ripple_speed4", "water_ripple_speed5" };
    static const char* const kFadeIds[6] = { "water_ripple_fade0", "water_ripple_fade1", "water_ripple_fade2",
                                             "water_ripple_fade3", "water_ripple_fade4", "water_ripple_fade5" };
    for (int i = 0; i < 6; ++i) {
      if (gui.BeginSection(kOctaveNames[i], i < 3)) {
        slider(kAmpIds[i], "amplitude (m)", w.rippleAmp[i], 0.0f, 0.05f, 0.0001f);
        slider(kLenIds[i], "wavelength (m)", w.rippleLen[i], 0.02f, 4.0f, 0.001f);
        slider(kSpeedIds[i], "speed", w.rippleSpeed[i], 0.0f, 8.0f, 0.01f);
        slider(kFadeIds[i], "distance fade (m)", w.rippleFade[i], 1.0f, 200.0f, 0.5f);
      }
    }
  }

  if (gui.BeginSection("Foam")) {
    slider("water_foam_crest", "crest foam", w.foamCrest, 0.0f, 2.0f, 0.01f);
    slider("water_foam_border", "border foam", w.foamBorder, 0.0f, 4.0f, 0.01f);
    slider("water_foam_noise", "foam noise", w.foamNoise, 0.0f, 4.0f, 0.01f);
    slider("water_foam_strength", "foam strength", w.foamStrength, 0.0f, 1.0f, 0.01f);
    slider("water_foam_r", "foam R", w.foamR, 0.0f, 1.0f, 0.001f);
    slider("water_foam_g", "foam G", w.foamG, 0.0f, 1.0f, 0.001f);
    slider("water_foam_b", "foam B", w.foamB, 0.0f, 1.0f, 0.001f);
    slider("water_foam_f0x", "noise freq 0 X", w.foamFreq0X, 0.5f, 80.0f, 0.1f);
    slider("water_foam_f0y", "noise freq 0 Y", w.foamFreq0Y, 0.5f, 80.0f, 0.1f);
    slider("water_foam_f1x", "noise freq 1 X", w.foamFreq1X, 0.5f, 120.0f, 0.1f);
    slider("water_foam_f1y", "noise freq 1 Y", w.foamFreq1Y, 0.5f, 120.0f, 0.1f);
    slider("water_foam_f2x", "noise freq 2 X", w.foamFreq2X, 0.5f, 200.0f, 0.1f);
    slider("water_foam_f2y", "noise freq 2 Y", w.foamFreq2Y, 0.5f, 200.0f, 0.1f);
    slider("water_foam_fade", "noise distance fade", w.foamFade, 1.0f, 120.0f, 0.5f);
  }

  if (gui.BeginSection("Dropped sphere")) {
    gui.Checkbox(t850::CheckboxDesc{ "water_sphere_on", "enabled", true, true },
                 w.sphereEnabled);
    slider("water_sphere_radius", "radius (m)", w.sphereRadius, 0.02f, 0.60f, 0.005f);
    // Density is the physical parameter: equilibrium submerged fraction equals it,
    // so it alone decides whether the body floats and how deep it sits.
    slider("water_sphere_density", "density (x water)", w.sphereDensityRatio, 0.05f, 3.0f, 0.01f);

    // Mass is DERIVED from radius and density, and shown always. If the override is
    // enabled the mass slider drives the density instead, so editing either one
    // updates the other instead of the two fighting each frame.
    char massText[128];
    std::snprintf(massText, sizeof(massText), "mass %.2f kg  (density %.0f kg/m3)",
                  w.SphereMassKg(), w.sphereDensityRatio * w.sphereWaterDensity);
    gui.Text(massText);
    gui.Checkbox(t850::CheckboxDesc{ "water_sphere_mass_override", "edit by mass", false, true },
                 w.sphereMassOverride);
    if (w.sphereMassOverride) {
      float massEdit = w.SphereMassKg();
      if (slider("water_sphere_mass", "mass (kg)", massEdit, 0.01f, 500.0f, 0.01f))
        w.sphereDensityRatio = w.SphereDensityFromMass(massEdit);
    }
    slider("water_sphere_cd", "drag coefficient", w.sphereDragCoefficient, 0.05f, 1.5f, 0.01f);
    if (slider("water_sphere_air_cd", "air drag (wind on balls, 0 = off)", w.sphereAirDragCoefficient,
               0.0f, 2.0f, 0.01f)) {
      // "0 = off" has to mean the balls already in the pool too, not only the next spawn.
      for (uint32_t index = 0; index < m_fluid.BodyCount(); ++index)
        if (t850::FluidSphere* body = m_fluid.Body(index)) body->airDragCoefficient = w.sphereAirDragCoefficient;
    }
    slider("water_sphere_restitution", "bounce (0 = dead stop)", w.sphereRestitution, 0.0f, 0.9f, 0.01f);
    slider("water_sphere_heave_damping", "heave damping ratio", w.sphereHeaveDamping, 0.0f, 1.0f, 0.01f);

    slider("water_sphere_height", "drop height (m)", w.sphereDropHeight, 0.05f, 3.0f, 0.01f);
    slider("water_sphere_x", "drop X", w.sphereDropX, -4.0f, 4.0f, 0.05f);
    slider("water_sphere_z", "drop Z", w.sphereDropZ, -8.5f, -5.0f, 0.05f);
    slider("water_sphere_vy", "initial VY", w.sphereInitialVY, -5.0f, 5.0f, 0.05f);
    slider("water_sphere_vx", "initial VX", w.sphereInitialVX, -5.0f, 5.0f, 0.05f);
    slider("water_sphere_vz", "initial VZ", w.sphereInitialVZ, -5.0f, 5.0f, 0.05f);
    slider("water_sphere_delay", "release delay (s)", w.sphereReleaseDelay, 0.0f, 20.0f, 0.1f);
    if (gui.Button("Drop now")) {
      t850::FluidSphere& sphere = m_fluid.DroppedSphere();
      sphere.radius = w.sphereRadius;
      sphere.densityRatio = w.sphereDensityRatio;
      sphere.dragCoefficient = w.sphereDragCoefficient;
      sphere.airDragCoefficient = w.sphereAirDragCoefficient;
      sphere.restitution = w.sphereRestitution;
      sphere.heaveDamping = w.sphereHeaveDamping;
      sphere.x = w.sphereDropX;
      sphere.z = w.sphereDropZ;
      sphere.y = w.sphereDropHeight;
      sphere.vx = w.sphereInitialVX;
      sphere.vy = w.sphereInitialVY;
      sphere.vz = w.sphereInitialVZ;
      sphere.submerged = 0.0f;
      sphere.enabled = true;
    }
    // Reset the pool AND re-arm the body, so a new drop height can be tested from a
    // comparable initial state. Clearing the solver's momentum is the part that
    // matters: without it the next drop lands in water the previous one set moving.
    if (gui.Button("Reset simulation")) {
      ResetSimulation();
    }

    // W-22: spawn extra bodies, any number. Disabled (with the reason shown) when the
    // solver is not running - GL and WebGPU have no volumetric compute.
    gui.Text("spawned balls");
    char spawnText[64];
    std::snprintf(spawnText, sizeof(spawnText), "balls: %u", m_fluid.BodyCount() - 1u);
    gui.Text(spawnText);
    if (!m_fluidReady)
      gui.Text("spawning needs the fluid solver (unavailable on this API)");
    if (gui.Button("Spawn ball") && m_fluidReady) {
      SpawnBall();
    }
    if (gui.Button("Spawn 10 balls") && m_fluidReady) {
      for (int spawn = 0; spawn < 10; ++spawn) SpawnBall();
    }
    if (gui.Button("Clear spawned balls")) {
      ClearSpawnedBalls();
    }
    gui.Text("Ctrl frees the mouse: Ctrl + left-drag a ball to move it; the wheel moves it");
    gui.Text("nearer/farther; release the button to throw it");
    slider("water_spawn_radius_min", "spawn radius min (m)", w.spawnRadiusMin, 0.05f, 0.6f, 0.005f);
    slider("water_spawn_radius_max", "spawn radius max (m)", w.spawnRadiusMax, 0.05f, 0.6f, 0.005f);
    slider("water_spawn_density_min", "spawn density min (x water)", w.spawnDensityMin, 0.05f, 3.0f, 0.01f);
    slider("water_spawn_density_max", "spawn density max (x water)", w.spawnDensityMax, 0.05f, 3.0f, 0.01f);
    slider("water_spawn_height_min", "spawn height min (m)", w.spawnHeightMin, 0.1f, 3.0f, 0.01f);
    slider("water_spawn_height_max", "spawn height max (m)", w.spawnHeightMax, 0.1f, 3.0f, 0.01f);
    sliderInt("water_spawn_seed", "spawn seed (0 = random)", w.spawnSeed, 0, 100000, 1);
  }

  if (gui.BeginSection("Presentation")) {
    slider("water_disp_scale", "displacement scale", w.displacementScale, 1.0f, 60.0f, 0.1f);
    slider("water_normal_strength", "normal strength", w.normalStrength, 0.0f, 4.0f, 0.01f);
    slider("water_forcing", "forcing amplitude", w.forcingAmplitude, 0.0f, 20.0f, 0.1f);
    gui.Checkbox(t850::CheckboxDesc{ "water_fake_ripples", "procedural ripples", true, true },
                 w.fakeRipplesEnabled);
    gui.Checkbox(t850::CheckboxDesc{ "water_normal_map_on", "normal map", true, true },
                 w.normalMapEnabled);
    gui.Checkbox(t850::CheckboxDesc{ "water_ssr_on", "screen-space reflections", true, true },
                 w.ssrEnabled);
  }

  gui.Separator();
  gui.Text("Values apply live. Grid size changes rebuild the solver.");
  if (gui.Button("Reset water settings")) {
    w = t850::WaterTunables{};
    RequestFluidRebuild();
  }

  gui.EndPanel();
}
