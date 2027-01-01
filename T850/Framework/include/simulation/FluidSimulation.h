#pragma once

#include <video/BaseDriver.h>

#include <array>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace t850 {

  struct FluidSettings {
    uint32_t width = 96;
    uint32_t height = 32;
    uint32_t depth = 48;
    uint32_t pressureIterations = 8;
    float cellSize = 0.09f;
    float deltaTime = 1.0f / 30.0f;
    float viscosity = 0.02f;
    float gravity = 9.81f;
    float windX = 0.6f;
    float windY = 0.0f;
    float windZ = -0.35f;
    float damping = 0.6f;
    float surfaceLevel = 0.92f;
    // Successive over-relaxation factor for the red-black Gauss-Seidel pressure
    // sweep. 1.0 is plain Gauss-Seidel; ~1.8 is near optimal for a 7-point
    // Laplacian on a long thin domain.
    float sorOmega = 1.8f;

    // Sustained surface forcing gain. Without it the one-shot seed decays and the
    // pool becomes perfectly flat, so the simulation has nothing to show.
    float forcingAmplitude = 1.0f;

    // Basin bounds in engine space. The solver domain is exactly this box, so a
    // voxel is outside the fluid only where the pool geometry intrudes (the
    // steps) or on the outer shell. Cells outside are solid.
    float basinMinX = -4.5f;
    float basinMinY = -1.6f;
    float basinMinZ = -9.0f;
    float basinMaxX = 4.5f;
    float basinMaxY = 0.02f;
    float basinMaxZ = -4.5f;

    // Absolute world Y of the still-water surface (the plane the water mesh is
    // authored at). Overridden from the pool layout JSON by LoadPoolLayout().
    float waterPlaneY = -0.04f;
    // Metres of air kept above the water plane so a free surface can rise.
    float freeboard = 0.35f;
    // When true, LoadPoolLayout() derives width, depth and height from the pool layout
    // and cellSize (cubic cells), and the fill level so the still surface lands exactly
    // on the authored plane. Off by default so synthetic tests keep the grid they asked for.
    bool deriveGridFromLayout = false;

    // Alpha below this counts as air for the pressure solve; must equal
    // T8_LIQUID_THRESHOLD in the kernels.
    float airThreshold = 0.5f;
    // Interface sharpening strength for the flux-form alpha advection (0 = pure
    // upwind, which smears entrained air through the whole pool).
    float alphaCompression = 0.5f;
    // Speed in m/s at which entrained air rises back to the surface (W-29). The solver
    // has no bubble buoyancy, so at 0 a splash leaves air pockets in the water forever.
    float airRiseSpeed = 0.25f;
    // Ceiling on one substep. With adaptive substeps on this is only the upper bound; the actual
    // step comes from the measured flow (W-31).
    float maxSubstepDt = 1.0f / 30.0f;
    // W-31: size each substep from the measured velocity field instead of a fixed worst case.
    // The transport is stable while cflNumber * h / (|u|+|v|+|w|) >= dt, so at 0.5 the largest
    // cell-crossing per substep is half a cell. Off reproduces the fixed maxSubstepDt cadence.
    bool adaptiveSubsteps = true;
    float cflNumber = 0.5f;
    // Floor on the velocity bound used to size a substep, in m/s. Without it a perfectly calm pool
    // would ask for an enormous substep, which the ceiling above would clamp anyway but which also
    // makes the count jump around as the water settles.
    float minCflSpeed = 0.5f;
    // W-31: how many substeps one frame may simulate. Exceeding it does not stall, it slows the
    // water down, which is the honest behaviour when a frame cannot afford the work.
    uint32_t maxSubstepsPerFrame = 4;
    // Treat the rows directly above the domain as AIR instead of a solid ceiling.
    // Off by default: a closed box is what the synthetic solver tests assume, and an
    // open top changes the velocity field at the top face (water can vent). The
    // Backyard pool enables it, because its ceiling is 0.42 m of real air.
    bool openCeiling = false;
  };

  // One solid intrusion into the basin, in engine space. Derived from the pool
  // geometry's named nodes (emitted by scripts/blender/build_backyard.py into
  // backyard_layout.json), never hard-coded here.
  struct FluidSolidBox {
    float minX = 0.0f, minY = 0.0f, minZ = 0.0f;
    float maxX = 0.0f, maxY = 0.0f, maxZ = 0.0f;
  };

  // A sphere dropped into the water. Simulated as a ballistic body until it enters
  // the pool, then integrated through the fluid as a displaced-volume obstacle.
  // All values come from the scene JSON, never from literals here.
  struct FluidSphere {
    float x = 0.0f, y = 0.0f, z = 0.0f;
    float vx = 0.0f, vy = 0.0f, vz = 0.0f;
    float radius = 0.1f;
    // Density relative to water. Below 1 floats, above 1 sinks. This is the only
    // term that decides the floating depth (equilibrium submerged fraction equals
    // this value), which is why it is the primary control rather than mass.
    float densityRatio = 0.6f;
    // Drag coefficient of a smooth sphere, and the bounce at the floor and walls.
    float dragCoefficient = 0.47f;
    // W-30: air drag on the part of the sphere above the waterline, so the wind pushes a
    // floating body. Same 0.47 as the water coefficient (both media are treated as a smooth
    // sphere); 0 disables the term and restores the pre-W-30 behaviour exactly.
    float airDragCoefficient = 0.47f;
    float restitution = 0.30f;
    // Heave damping ratio standing in for the energy a bobbing body radiates as waves.
    float heaveDamping = 0.15f;
    bool enabled = false;
    // Held by the user (mouse drag): the caller sets the velocity, gravity, buoyancy and
    // drag are skipped, and other bodies are pushed away without pushing back.
    bool held = false;
    // Submerged depth below the water plane, used to damp the fall and to decide
    // when it has settled on the floor.
    float submerged = 0.0f;
    // W-06: the simulated water level under this body, from the asynchronous surface query.
    // Until the first answer arrives, buoyancy uses the authored water plane.
    bool hasSimulatedLevel = false;
    float simulatedLevel = 0.0f;
    // W-06 step 3: the alpha-weighted horizontal liquid velocity in the annulus around the
    // body, from the same query. Drag acts on (v - flow) instead of on v, so a current
    // carries the body with it instead of being an absolute brake.
    float flowX = 0.0f;
    float flowZ = 0.0f;
  };

  // GPU volumetric Navier-Stokes solver for a bounded pool volume.
  // Requires SupportsComputeTextures3D(); callers must fall back to analytic
  // waves when TryInitialize returns false.
  class FluidSimulation {
  public:
    // One body always exists: body 0 is the scripted ball, and DroppedSphere() returns
    // a reference into this vector. There is no upper limit on the body count: the
    // per-body velocities reach the kernels as a per-dispatch structured buffer.
    FluidSimulation() : m_bodies(1) {}
    ~FluidSimulation();

    bool TryInitialize(BaseDriver* driver, const FluidSettings& settings);
    void Shutdown(BaseDriver* driver);

    // Volume fraction in [0,1] per voxel: 1 = water, 0 = air. This is the real
    // free-surface field; the 2D surface texture the shader consumes is derived
    // from it.
    bool SeedVolumeFraction(BaseDriver* driver);
    // Restores total alpha to the value captured at seed time by rescaling the
    // interface cells. Measured and applied on the GPU (no readback); appliedScale is
    // only known at debug log level.
    bool CorrectVolumeFraction(BaseDriver* driver, float& appliedScale);
    // Summed alpha over the fluid domain, read back to the CPU. Used to prove
    // mass conservation.
    bool MeasureVolumeFraction(BaseDriver* driver, float& totalAlpha);
    // Raw alpha of every voxel, for diagnostics that need the actual surface shape
    // rather than a rendered frame (a still image cannot tell a dimple that tracks
    // the body apart from waves that actually propagate).
    bool ReadVolumeFraction(BaseDriver* driver, std::vector<float>& out);

    // W-03 acceptance numbers in one readback: mass, the bulk-water dilution the
    // correction currently hides, and how many cells the free surface smears over.
    // "Bulk" matches the debug view: a liquid cell with no air face-neighbour, which
    // should all be alpha = 1 away from the surface.
    struct MassAudit {
      float totalAlpha = 0.0f;        // summed alpha, in cells (CPU sum of the raw field)
      float totalAlphaGpu = 0.0f;     // same field through the GPU reduction the correction uses
      float referenceAlpha = 0.0f;    // seed-time target, minus submerged body volume
      float deficit = 0.0f;           // referenceAlpha - totalAlpha, in cells
      uint32_t bulkCells = 0;
      float bulkMeanAlpha = 0.0f;
      float bulkMinAlpha = 1.0f;
      uint32_t bulkBelow98 = 0;
      // Free-surface width: per column, the number of cells whose alpha lies strictly
      // inside (airThreshold, 1). A sharp VOF scheme gives 1..2; upwind smears 4.
      float interfaceWidthMean = 0.0f;
      float interfaceWidthMax = 0.0f;
      uint32_t interfaceColumns = 0;
      // Residual divergence of the MAC field the projection should have made divergence
      // free. Measured on the CPU from the same readback: every cell whose net outflow is
      // non-zero loses alpha to a neighbour that is already at alpha = 1, where saturate()
      // discards it. That clip is the mass "loss" measured here, so this number explains
      // the deficit instead of leaving it a mystery (60 iterations: +29.6 cells,
      // 120: +4.4, 240: +0.1 on the still pool).
      float divergenceRms = 0.0f;
      float divergenceMax = 0.0f;
      // Cells already full, i.e. with no headroom to absorb an inflow: the clip-prone set.
      uint32_t saturatedCells = 0;
    };
    bool AuditMass(BaseDriver* driver, MassAudit& out);

    // Raw velocity of every voxel, 4 floats each. Staggered layout: texel (i,j,k).x is
    // the +X face of cell (i,j,k), .y the +Y face, .z the +Z face.
    bool ReadVelocity(BaseDriver* driver, std::vector<float>& out);
    // The 2D surface texture the vertex shader displaces the water mesh with, 4 floats
    // per texel (R elevation delta, G foam, B/A slopes). Reading the volume fraction
    // cannot detect a bug in the surface kernel itself, which is why this exists.
    bool ReadSurface(BaseDriver* driver, std::vector<float>& out);
    // The wall mask the kernels bind right now: authored solids plus the moving body.
    bool ReadWallMask(BaseDriver* driver, std::vector<uint32_t>& out);

    // Loads the basin bounds and solid intrusions (pool steps) from the
    // Blender-emitted layout, so wall conditions come from the real geometry.
    // Returns false if the layout is missing; the solver then falls back to the
    // closed-box shell only.
    bool LoadPoolLayout(const char* layoutPath = "Models/Backyard/backyard_layout.json");

    // Pool footprint and the height from the floor to the top of the air above the water,
    // in metres, as read by LoadPoolLayout(). Zero when no layout was loaded.
    struct LayoutExtent {
      float sizeX = 0.0f;
      float sizeZ = 0.0f;
      float domainHeight = 0.0f;
    };
    const LayoutExtent& PoolExtent() const { return m_layoutExtent; }

    // Grid a layout implies for a requested cell size. Cells are cubes, so one size fixes
    // all three counts; the size is snapped so the pool length is a whole number of cells.
    struct DerivedGrid {
      uint32_t width = 0;
      uint32_t height = 0;
      uint32_t depth = 0;
      float cellSize = 0.0f;
    };
    static constexpr uint32_t kMaxGridCells = 512;
    static constexpr uint32_t kMaxGridRows = 128;
    static DerivedGrid DeriveGrid(const LayoutExtent& extent, float requestedCellSize);

    // Number of voxels the mask marks solid (outside the fluid domain).
    uint32_t SolidVoxelCount() const { return m_solidVoxelCount; }
    // Authored solids only (the moving body is not stamped into this copy).
    const std::vector<uint32_t>& BaseMask() const { return m_baseMask; }
    uint32_t FluidVoxelCount() const { return m_settings.width * m_settings.height * m_settings.depth - m_solidVoxelCount; }

    // Advances the solver one frame and refreshes the 2D surface target.
    bool Step(BaseDriver* driver);

    // W-06: asks the GPU for the simulated water level in an annulus around a body and,
    // when an earlier answer is ready, hands it back. The query is asynchronous (W-04 step
    // 5): the result is consumed two or three frames later, which is invisible to a body
    // whose bobbing period is far longer.
    void QueryBodyWaterLevel(BaseDriver* driver);
    void ApplyBodyLevels(const std::vector<float>& results, uint32_t count);
    // W-31: dispatch CS_FluidMaxVelocity3D and consume the previous answer. Called once per frame
    // after the last substep, so the substep decision never waits on a readback.
    void QueryMaxVelocity(BaseDriver* driver);
    bool Reset(BaseDriver* driver);

    bool IsReady() const { return m_ready; }
    const FluidSettings& Settings() const { return m_settings; }
    // Solver clock in seconds, advanced by exactly deltaTime per Step. Driving
    // time-dependent shading from it keeps renders frame-deterministic instead
    // of depending on wall-clock frame pacing.
    float SimulationTime() const { return m_time; }
    // Live-tunable iteration count; changing the grid needs a full rebuild.
    void SetPressureIterations(uint32_t iterations) { m_settings.pressureIterations = iterations; }
    void SetSurfaceLevel(float level) { m_settings.surfaceLevel = level; }
    void SetSOROmega(float omega) { m_settings.sorOmega = omega; }
    void SetDeltaTime(float seconds) { m_settings.deltaTime = seconds; }
    void SetMaxSubstepDt(float seconds) { m_settings.maxSubstepDt = seconds; }
    void SetAdaptiveSubsteps(bool enabled) { m_settings.adaptiveSubsteps = enabled; }
    void SetCflNumber(float number) { m_settings.cflNumber = number; }
    void SetMinCflSpeed(float speed) { m_settings.minCflSpeed = speed; }
    void SetMaxSubstepsPerFrame(uint32_t count) { m_settings.maxSubstepsPerFrame = (std::max)(count, 1u); }
    // W-31 report: the largest |u|+|v|+|w| the solver has measured (0 until the first readback), how
    // many substeps the last frame simulated and whether the budget cut it short.
    float MeasuredVelocitySum() const { return m_measuredVelocitySum; }
    uint32_t LastFrameSubsteps() const { return m_lastFrameSubsteps; }
    bool LastFrameBudgetLimited() const { return m_lastFrameBudgetLimited; }
    // The substep the last Step actually simulated with. When the budget bites this is frameDt
    // divided by the REQUESTED count, which is what gate 13 needs: the size the CFL bound was
    // checked against.
    float LastSubstepDt() const { return m_lastSubstepDt; }
    void SetAlphaCompression(float compression) { m_settings.alphaCompression = compression; }
    void SetAirRiseSpeed(float metresPerSecond) { m_settings.airRiseSpeed = metresPerSecond; }
    void SetVolumeCheckInterval(uint32_t interval) { m_volumeCheckInterval = (std::max)(interval, 1u); }
    void SetForcingAmplitude(float amplitude) { m_settings.forcingAmplitude = amplitude; }
    void SetViscosity(float viscosity) { m_settings.viscosity = viscosity; }
    void SetGravity(float gravity) { m_settings.gravity = gravity; }
    void SetDamping(float damping) { m_settings.damping = damping; }
    void SetWind(float x, float y, float z) { m_settings.windX = x; m_settings.windY = y; m_settings.windZ = z; }

    // Sphere dropping into the pool. Advance() integrates it and pushes the result
    // into the solver each frame, so the water responds to a real event.
    // Body 0 is the scripted ball the scene and the self-tests drive. Extra bodies are
    // appended by AddBody and removed by RemoveBodiesFrom (1) to keep the scripted one.
    FluidSphere& DroppedSphere() { return m_bodies[0]; }
    uint32_t BodyCount() const { return static_cast<uint32_t>(m_bodies.size()); }
    const std::vector<FluidSphere>& Bodies() const { return m_bodies; }
    FluidSphere* Body(uint32_t index) { return index < m_bodies.size() ? &m_bodies[index] : nullptr; }
    // Appends a body and returns its index.
    int AddBody(const FluidSphere& body);
    // Removes bodies [first, end). first is clamped so body 0 can never be removed.
    void RemoveBodiesFrom(size_t first);
    void AdvanceSphere(float dt);
    // One body's hydrostatic/drag integration plus its floor, wall and intrusion
    // collisions. Split out so AdvanceSphere can loop over the body list.
    void AdvanceOneSphere(FluidSphere& body, float dt);
    // Sphere-sphere separation and normal impulse, fixed i < j order.
    void ResolveBodyContacts();    // Writes solid-face boundary velocities (walls 0, body faces = body velocity).
    // W-30: fraction of a sphere's projected (πr²) area that sits above the waterline, for a
    // submerged depth h and radius r. 0 when fully submerged, 1 when fully exposed. It is the
    // circular-segment area over πr², and the gate uses the same function so the expected
    // leeway and the integrator cannot disagree.
    static float ExposedFrontalFraction(float submergedDepth, float radius);
    // Writes solid-face boundary velocities (walls 0, body faces = body velocity).    // Must be called before the divergence/pressure step.
    bool StepObjectVelocity(BaseDriver* driver);
    // Stamps the moving body into the wall mask so it becomes a solid boundary for
    // every kernel (divergence, pressure, gradient, alpha advection).
    bool UpdateWallMaskForBody(BaseDriver* driver);
    // Returns the solver to a flat, motionless pool and re-locks the reference mass.
    // Used by the scene's reset button so a new drop height can be tested from a
    // comparable initial state.
    bool ResetToRest(BaseDriver* driver);
    // One solver advance at the current m_settings.deltaTime. Step() drives this,
    // possibly several times per frame; only the frame's last substep needs the surface.
    bool StepInternal(BaseDriver* driver, bool writeSurface = true);

    // Render-graph target the solver copies its current surface into each Step.
    // Must match the simulation width/depth or the copy is skipped.
    void SetSurfaceOutput(Texture* texture) { m_surfaceOutput = texture; }

    // Sampled 2D surface (height, foam, slopeX, slopeZ) produced by Step().
    // P7: the surface kernel reads only the volume, so it writes the stable output
    // texture directly when one is bound: no ping-pong pair and no copy dispatch per
    // frame. The pair remains for the headless case, where nothing binds an output.
    Texture* SurfaceTarget() const {
      return m_surfaceOutput ? m_surfaceOutput : m_surfaceTexture[(m_surfaceCurrent + 1) % 2];
    }
    Texture* SurfaceTexture() const {
      return m_surfaceOutput ? m_surfaceOutput : m_surfaceTexture[m_surfaceCurrent];
    }
    int SurfaceRenderTarget() const { return m_surfaceRT[m_surfaceCurrent]; }

    struct Diagnostics {
      uint32_t samples = 0;
      float maxSpeed = 0.0f;
      float meanSpeed = 0.0f;
      uint32_t nonFinite = 0;
      float meanX = 0.0f;
    };
    bool ReadDiagnostics(BaseDriver* driver, Diagnostics& out);

    // Copies the whole velocity volume to the CPU and writes per-slice PPM
    // images plus a JSON summary (divergence residual, per-slice statistics).
    // Returns false if the readback fails.
    struct VolumeDump {
      uint32_t width = 0;
      uint32_t height = 0;
      uint32_t depth = 0;
      float maxDivergence = 0.0f;
      float meanDivergence = 0.0f;
      float interiorMeanDivergence = 0.0f;
      float interiorMaxDivergence = 0.0f;
      float maxSpeed = 0.0f;
      float meanVertical = 0.0f;
      uint32_t slices = 0;
      // Summed |velocity| over every voxel the wall mask marks solid. Non-zero
      // means water leaked into the pool geometry.
      float solidSpeedSum = 0.0f;
      uint32_t solidSamples = 0;
      // Largest normal velocity component pointing into a solid face, over fluid
      // voxels adjacent to a wall.
      float maxWallPenetration = 0.0f;
    };
    bool DumpVolume(BaseDriver* driver, const std::string& directory, VolumeDump& summary);
    // Same statistics without writing images (cheap: one buffer copy).
    bool MeasureVolume(BaseDriver* driver, VolumeDump& summary);

    // Writes a known 1.0 m/s +X field so later stages have defined input.
    // With divergent=true it writes a field with a known constant divergence,
    // which is what proves the pressure solve actually projects.
    bool Seed(BaseDriver* driver, bool divergent = false);

    // Runs a single named stage and leaves the result in the current volume.
    // Stage names match the debug log; used by the staged self-test.
    bool StepStage(BaseDriver* driver, const char* stage);

  private:
    std::unique_ptr<ComputeTexture3D> CreateVolume(BaseDriver* driver, ComputeStorageFormat format,
                                                   const char* debugName);
    std::unique_ptr<ComputePipeline> CreatePipeline(BaseDriver* driver, const char* source);
    std::vector<uint32_t> BuildConstants(uint32_t iterationPacked = 0,
                                         float paddingOverride = -1.0f) const;
    // Header for the body kernels' ObjectConstants (b1): the body count.
    std::vector<uint32_t> BuildObjectConstants() const;
    // One float4 velocity per body for the body kernels' BodyVelocity buffer (t9).
    std::vector<float> BuildBodyVelocities() const;
    // Basin floor, authored water plane and grid origin. Also live constants, for
    // the same reason: the surface kernel must not carry the pool placement as a
    // literal.
    std::vector<uint32_t> BuildGeometryConstants() const;
    // Target volume and sum slot for CS_FluidVolumeCorrect3D.
    std::vector<uint32_t> BuildCorrectionConstants(float reference, uint32_t sumSlot) const;
    bool BuildWallMask(BaseDriver* driver);
    bool MeasureVolumeFraction(BaseDriver* driver, float& totalAlpha, float& interfaceSum);
    bool EnsureSurfaceTarget(BaseDriver* driver);
    bool AnalyzeVolume(BaseDriver* driver, const std::string* directory, VolumeDump& summary);
  // Reads the mask buffer once so the CPU-side acceptance probe can classify voxels.
  bool RefreshMaskSnapshot(BaseDriver* driver);
  bool IsMaskSolid(uint32_t x, uint32_t y, uint32_t z) const {
    if (x >= m_settings.width || y >= m_settings.height || z >= m_settings.depth) return true;
    return m_maskSnapshot[static_cast<size_t>(x) + m_settings.width *
                           (static_cast<size_t>(y) + m_settings.height * z)] != 0u;
  }
  std::vector<uint32_t> m_maskSnapshot;
    bool PublishSurface(BaseDriver* driver);
    bool DispatchVolume(BaseDriver* driver, ComputePipeline& pipeline,
                        ComputeTexture3D* sampledA, ComputeTexture3D* sampledB,
                        ComputeTexture3D* target, uint32_t iterationPacked = 0,
                        bool withAlpha = false, float paddingOverride = -1.0f,
                        bool withBodies = false);

    static constexpr size_t kVelocityCount = 2;
    static constexpr size_t kPressureCount = 2;

    BaseDriver* m_driver = nullptr;
    FluidSettings m_settings;
    bool m_ready = false;

    std::unique_ptr<ComputeTexture3D> m_velocity[kVelocityCount];
    std::unique_ptr<ComputeTexture3D> m_divergence;
    std::unique_ptr<ComputeTexture3D> m_pressure[kPressureCount];
    // Free-surface volume fraction, ping-ponged. R32F, one float per cell.
    std::unique_ptr<ComputeTexture3D> m_alpha[2];
    uint32_t m_alphaCurrent = 0;

    std::unique_ptr<ComputePipeline> m_advect;
    std::unique_ptr<ComputePipeline> m_forces;
    std::unique_ptr<ComputePipeline> m_divergencePipeline;
    std::unique_ptr<ComputePipeline> m_pressurePipeline;
    // Packed pressure solve (CS_FluidPressureSetup3D/Sweep3D/Store3D): Setup classifies
    // every cell once into two half-width colour arrays with a zero border, Sweep updates
    // one colour in place per half sweep, Store writes the result back to the volume.
    bool SolvePressurePacked(BaseDriver* driver, uint32_t iterations);
    bool HasPackedPressure() const {
      return m_pressureSetupPipeline && m_pressureSweepPipeline && m_pressureStorePipeline &&
             m_packedPressure && m_packedStencil;
    }
    std::unique_ptr<ComputePipeline> m_pressureSetupPipeline;
    std::unique_ptr<ComputePipeline> m_pressureSweepPipeline;
    std::unique_ptr<ComputePipeline> m_pressureStorePipeline;
    std::unique_ptr<ComputeBuffer> m_packedPressure;
    std::unique_ptr<ComputeBuffer> m_packedStencil;
    std::unique_ptr<ComputePipeline> m_gradientPipeline;
    std::unique_ptr<ComputePipeline> m_extrapolatePipeline;
    std::unique_ptr<ComputePipeline> m_surfacePipeline;
    std::unique_ptr<ComputePipeline> m_seedPipeline;
    std::unique_ptr<ComputePipeline> m_seedDivergentPipeline;
    std::unique_ptr<ComputePipeline> m_diagnosticsPipeline;
    std::unique_ptr<ComputePipeline> m_copyPipeline;
    std::unique_ptr<ComputePipeline> m_surfaceCopyPipeline;
    std::unique_ptr<ComputePipeline> m_seedAlphaPipeline;
    std::unique_ptr<ComputePipeline> m_alphaAdvectPipeline;
    std::unique_ptr<ComputePipeline> m_airRisePipeline;
    // W-06: water level and current in an annulus around every body, one thread per body.
    std::unique_ptr<ComputePipeline> m_bodyLevelPipeline;
    std::unique_ptr<ComputeBuffer> m_bodyLevelBuffer;
    // W-04 step 3: one persistent diagnostics accumulator, cleared by the kernel itself.
    std::unique_ptr<ComputeBuffer> m_diagnosticsBuffer;
    // W-31: the velocity-bound query, asynchronous so the substep decision uses a value one to
    // three frames old instead of stalling the frame that needs it.
    std::unique_ptr<ComputePipeline> m_maxVelocityPipeline;
    std::unique_ptr<ComputeBuffer> m_maxVelocityBuffer;
    int m_maxVelocityTicket = -1;
    uint32_t m_maxVelocityWaitFrames = 0;
    // Set once the asynchronous readback has failed to deliver (headless runs never complete a
    // frame, so it cannot); the query then reads synchronously.
    bool m_maxVelocityAsyncDisabled = false;
    float m_measuredVelocitySum = 0.0f;
    uint32_t m_lastFrameSubsteps = 1;
    float m_lastSubstepDt = 0.0f;
    // Decaying peak of the measured velocity. One readback per frame cannot see a crown collapse
    // coming: the field went from ~1.8 to ~8.5 m/s inside one 1/30 s frame at t=1.32 s of the drop,
    // and the substep that frame was sized for the calm surface before it. Holding the recent peak
    // keeps the substep small through the violent part and lets it grow back in about half a second.
    float m_velocityEnvelope = 0.0f;
    bool m_lastFrameBudgetLimited = false;

    int m_bodyLevelTicket = -1;
    // Queries since the pending answer was requested; a stuck ticket freezes every body's level.
    uint32_t m_bodyLevelWaitFrames = 0;
    bool m_bodyLevelAsyncDisabled = false;
    uint32_t m_bodyLevelCapacity = 0;
    uint32_t m_bodyLevelCount = 0;
    uint32_t m_bodyLevelGeneration = 0;
    // Bumped whenever bodies are added or removed, so a late answer is never applied by index
    // to a different body.
    uint32_t m_bodyListGeneration = 0;
    std::unique_ptr<ComputePipeline> m_volumeCorrectPipeline;
    // GPU sums for the correction (two slots, 4 x uint4), so it needs no readback.
    std::unique_ptr<ComputePipeline> m_volumeReducePipeline;
    std::unique_ptr<ComputeBuffer> m_volumeSums;
    uint32_t m_volumeSumSlot = 0;
    // Static authored mask on the GPU; the live mask is restamped from it in place.
    std::unique_ptr<ComputePipeline> m_stampBodiesPipeline;
    std::unique_ptr<ComputeBuffer> m_baseMaskBuffer;
    // Couples the moving body to the velocity field (no-penetration at a moving
    // solid boundary). Without this there is no divergence from the impact, so the
    // pressure solve has nothing to react to and no wave can radiate.
    std::unique_ptr<ComputePipeline> m_objectVelocityPipeline;
    // Zeroing kernels used by the reset path: RGBA16F velocity, R32F scalar fields.
    std::unique_ptr<ComputePipeline> m_clearPipeline;
    std::unique_ptr<ComputePipeline> m_clearFloatPipeline;
    // Surface texture -> buffer, for the readback gate.
    std::unique_ptr<ComputePipeline> m_surfaceToBufferPipeline;
    std::unique_ptr<ComputeBuffer> m_surfaceReadbackBuffer;
    uint32_t m_surfaceReadbackTexels = 0;
    // Authored wall mask on the CPU, used to re-stamp the moving body each frame.
    std::vector<uint32_t> m_baseMask;
    LayoutExtent m_layoutExtent;
    uint32_t m_maskBodyCellCount = 0;
    // Cell footprint of every body from the previous substep, so an unchanged set of
    // footprints skips the re-upload entirely. Index order matches m_bodies.
    struct CellBox {
      int lo[3] = {-1, -1, -1};
      int hi[3] = {-1, -1, -1};
      bool valid = false;
    };
    std::vector<CellBox> m_maskBodyFootprints;
    uint32_t m_maskBodyStampCount = 0;
    bool m_maskBodyValid = false;
    // W-22: body 0 is the scripted ball; AddBody appends any number of extras.
    std::vector<FluidSphere> m_bodies;
    // Total alpha at seed time, the reference the volume correction restores to.
    float m_referenceVolumeFraction = 0.0f;
    // Interface-cell alpha sum, needed to compute the correction scale.
    float m_interfaceAlphaSum = 0.0f;
    // Volume correction runs periodically: it needs a GPU readback, which is a
    // hard sync, and mass drifts slowly enough that per-frame correction is not
    // needed.
    uint32_t m_framesSinceVolumeCheck = 0;
    uint32_t m_volumeCheckInterval = 15;
    // Free capacity of the interface cells from the most recent measurement,
    // used to bound the additive volume correction.
    float m_lastInterfaceHeadroom = 0.0f;
    // Interface alpha sum from the last measurement; bounds the removal side of the correction.
    float m_lastInterfaceAlpha = 0.0f;
    std::unique_ptr<ComputeBuffer> m_volumeReadbackBuffer;
    uint32_t m_volumeReadbackVoxels = 0;
    // Structured buffer of one uint per voxel: 1 = solid, 0 = fluid. Built from
    // the pool layout and bound read-only to every kernel that needs to know
    // where the walls are.
    std::unique_ptr<ComputeBuffer> m_wallMask;
    std::vector<FluidSolidBox> m_solidBoxes;
    uint32_t m_solidVoxelCount = 0;
    Texture* m_surfaceOutput = nullptr;

    int m_surfaceRT[2] = {-1, -1};
    Texture* m_surfaceTexture[2] = {nullptr, nullptr};
    uint32_t m_surfaceCurrent = 0;
    uint32_t m_current = 0;
    uint32_t m_pressureCurrent = 0;
    float m_time = 0.0f;
  };

} // namespace t850
