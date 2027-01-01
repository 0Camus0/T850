#pragma once

// Position Based Fluids (Macklin & Muller, ACM TOG 32(4), 2013) as a GPU solver.
//
// This is the Lagrangian counterpart of FluidSimulation (the Eulerian VOF solver used by
// Backyard scene 7). Backyard8 uses it so water can actually fall into the pool: a
// column of particles above the rim has nothing holding it up, so it collapses, splashes
// and settles. The VOF solver cannot represent that state (its domain tops out at the
// water plane's freeboard, well under the coping, and a full column there is a closed box).
//
// Everything runs in compute shaders; the host only orchestrates dispatches. The spatial
// hash is a neighbour-acceleration structure rebuilt from predicted positions each
// substep, not an Eulerian fluid grid.
//
// Pipeline per substep (paper Algorithm 1):
//   1. CS_PbfIntegrate       v += g dt; x* = x + v dt
//   2. CS_PbfClearGrid       zero the fixed-capacity neighbour grid
//   3. CS_PbfBuildGrid       scatter x* into cells (atomicAdd counts)
//   4. CS_PbfDensity         rho_i, C_i, lambda_i   (eqs 1, 2, 8, 11)
//   5. CS_PbfSolve   x N     Jacobi position projection (eqs 13, 14) + collision
//   6. CS_PbfUpdateVelocity  v = (x* - x)/dt, XSPH viscosity (eq 17), commit x = x*
//   7. CS_PbfSurface         particle cloud -> the width x depth RGBA16F heightfield the
//                            existing water mesh renderer consumes, unchanged
//
// Sorted alternative for steps 2-6 (chosen by capability, not platform): once
// CS_PbfIntegrate has run, CS_PbfSortClear/Count/Sums/Blocks/Cells/Scatter
// counting-sort x* (and the velocities) by grid cell into sorted arrays with
// a CellStart[] prefix table, CS_PbfSortedDensity / CS_PbfSortedSolve run the
// same maths over sorted cell ranges, CS_PbfUnsort copies the final sorted
// positions/lambdas back by original id and CS_PbfSortedVelocity does the
// XSPH update on the sorted arrays. CS_PbfSortedAnisotropy / SortedWhitewater /
// SortedDiffuse reuse those sorted positions, ids and CellStart for the
// per-frame anisotropy and whitewater neighbour scans, so the sorted path
// skips the fixed-capacity grid clear/build in ComputeAnisotropy and
// ComputeWhitewater too. The fixed-capacity grid above stays as the fallback
// when a device cannot run the sorted kernels (missing pipeline or a binding
// limit below the kernels' counts); if a sorted dispatch fails before the
// unsort, that substep falls back to the grid path from the untouched
// Predicted buffer, and the next anisotropy/whitewater call rebuilds the grid.

#include <core/Core.h>
#include <video/BaseDriver.h>

#include <array>
#include <cstdint>
#include <memory>
#include <vector>

namespace t850 {

  struct PbfSettings {
    // Pool domain; LoadPoolLayout overwrites these from Models/Backyard/backyard_layout.json.
    float basinMinX = -4.5f;
    float basinMinY = -1.6f;
    float basinMinZ = -9.0f;
    float basinMaxX = 4.5f;
    float basinMaxY = 0.38f;
    float basinMaxZ = -4.5f;
    float waterPlaneY = -0.04f;
    float copingTopY = 0.04f;
    // Top of the solid pool rim (wall + coping stone) the water can splash over. Below this the
    // walls are solid; above it the container is open. LoadPoolLayout derives it from the
    // layout's water line and coping height (0.08 m on Backyard_Pool.glb).
    float wallTopY = 0.08f;

    // Particle fluid parameters.
    float particleRadius = 0.13f;    // lattice SPACING (the collision margin is 0.5 * this)
    float smoothingRadius = 0.26f;   // h = 2 x spacing (the PBF paper does not need SPH's 30-40 neighbours)
    // Dimensionless rest density: the kernels are mass-normalised so a full lattice
    // measures exactly 1 (see restDensityScale).
    float restDensity = 1.0f;
    // Multiplier on the normalised rest density: 1.0 is the neutral lattice, >1 contracts
    // the fluid, <1 lets it expand. Scene 8's JSON loader requires it to be finite and in
    // (0, 2]; solver.restDensityScale and every device-level override share that check.
    float restDensityScale = 1.0f;
    float stiffnessEps = 0.05f;      // CFM relaxation on the normalised denominator (eq 11)
    float artPressureK = 0.0f;       // eq 13; 0 with the unilateral constraint (see Backyard8Scene.cpp)
    float artPressureN = 4.0f;
    float viscosityC = 0.15f;        // eq 17, normalised-XSPH equivalent (see Backyard8Scene.cpp)
    float gravity = 9.81f;
    // Surface wind: direction is (windX, windZ), speed in m/s. Applied as a tangential
    // drag on particles in the top layer of the free surface, so it shows on the water
    // without pushing the bulk around.
    float windX = 1.0f;
    float windZ = 0.0f;
    // Multiplier on the physical air-drag term in CS_PbfIntegrate. 1 is real air drag and
    // leaves the pool essentially still; raise it for visible ripples.
    float windStrength = 1.0f;
    // Multiplier on the no-slip boundary viscosity in CS_PbfUpdateVelocity. 1 uses the
    // fluid's XSPH coefficient against a stationary wall; higher values damp the wall
    // layer faster.
    float wallFriction = 8.0f;
    float maxVelocity = 12.0f;

    uint32_t solverIterations = 3;
    uint32_t substeps = 2;
    float deltaTime = 1.0f / 60.0f;

    // Initial condition: a sphere of water dropped into the pool.
    // The sphere's CENTRE is `sphereHeight` metres above the resting water plane, i.e. the
    // bottom of the sphere is (sphereHeight - sphereRadius) above it. With the shipped
    // values the sphere hangs ~1 m above the pool rim and ~1 m above that again.
    float sphereRadius = 2.4f;
    float sphereHeight = 3.48f;
    bool dropSphere = true;
    // Resting water seeded under the drop: its surface in metres relative to the water plane
    // (0 = full to the plane). At or below the basin floor the pool starts empty.
    float prefillLevel = -10.0f;
    // Particles that fall below this Y are removed (they missed the pool and hit the deck).
    // 0 disables culling.
    float cullBelowY = 0.0f;
    // Particles that drift outside this XZ margin around the pool footprint are culled
    // (they splashed onto the deck). 0 disables.
    float cullMargin = 0.35f;

    uint32_t surfaceWidth = 100;
    uint32_t surfaceDepth = 50;
    uint32_t maxParticles = 40000;
  };

  // Anisotropic particle shapes for the screen-space renderer (Yu and Turk 2013). Computed by
  // the solver because it owns the neighbour grid; the renderer only reads the result.
  struct PbfAnisotropySettings {
    float smoothing = 0.5f;          // 0..1, centre moves toward the weighted neighbour mean
    float maxRatio = 4.0f;           // longest / shortest axis limit
    float radiusScale = 1.0f;        // interior particle radius, in spacings
    float sparseScale = 0.5f;        // isolated particle radius, in spacings
    float fullNeighbours = 14.0f;    // neighbour count for the full anisotropic shape
    float sparseNeighbours = 5.0f;   // neighbour count at or below which a particle is spray
    float maxStretch = 1.6f;         // longest axis cap, relative to the interior radius
  };

  // Whitewater for the screen-space renderer (Ihmsen et al. 2012): per-particle foam and
  // entrained air carried by the fluid, a pool of secondary spray/foam/bubble particles, the
  // caustic focus field of the simulated surface, and a drying wetness map of the deck.
  struct PbfWhitewaterSettings {
    bool enabled = true;
    // Potentials are clamped to [min, max] and mapped to 0..1. Calibrated on particle dumps of
    // the water start: a calm pool stays below trapped air 0.9 and energy 0.05, the sloshing
    // wave (frame 150) below 2.8 and 1.0, the impact (frame 45) reaches 13 and 23 (p99).
    float trappedAirMin = 3.0f;
    float trappedAirMax = 15.0f;
    float crestMin = 0.3f;
    float crestMax = 2.0f;
    float energyMin = 0.5f;
    float energyMax = 10.0f;
    float surfaceNeighbours = 24.0f;   // at or above: a submerged particle
    // Whitewater carried by the fluid.
    float foamGain = 3.0f;             // per second at full potential
    float foamLifetime = 1.5f;         // e-folding seconds (fresh water: foam collapses fast)
    float aerationGain = 2.5f;
    float aerationLifetime = 1.2f;
    // Secondary particles.
    uint32_t maxDiffuse = 65536;
    float sprayRate = 12.0f;           // per second per fluid particle at full trapped air
    float crestRate = 8.0f;            // per second per fluid particle at full crest potential
    float diffuseLifetime = 2.0f;      // seconds (randomised 0.5..1.5x)
    float bubbleBuoyancy = 3.0f;       // times gravity
    float bubbleDrag = 0.5f;           // fraction of the velocity difference removed per update
    float sprayDrag = 0.4f;            // per second
    // Wet deck.
    float dryingTime = 45.0f;          // e-folding seconds
    float wetTexel = 0.06f;            // metres
    uint32_t wetResolution = 320;      // texels per side, centred on the basin
    // Caustic focusing gain on the simulated surface curvature, (n - 1) / n for water.
    float causticGain = 0.25f;
  };

  // Geometry the renderer needs to read the whitewater fields.
  struct PbfWhitewaterLayout {
    float wetOriginX = 0.0f;
    float wetOriginZ = 0.0f;
    float wetTexel = 0.06f;
    uint32_t wetWidth = 0;
    uint32_t wetHeight = 0;
    uint32_t surfaceWidth = 0;
    uint32_t surfaceDepth = 0;
    uint32_t diffuseCapacity = 0;
  };

  class PbfFluid {
  public:
    PbfFluid();
    ~PbfFluid();

    PbfFluid(const PbfFluid&) = delete;
    PbfFluid& operator=(const PbfFluid&) = delete;

    bool TryInitialize(BaseDriver* driver, const PbfSettings& settings, const char* layoutPath);
    void Shutdown(BaseDriver* driver);

    // Re-seeds the water sphere (reset / GUI re-drop).
    bool ResetToRest(BaseDriver* driver);
    // Publishes the live particle buffers into ParticleBufferRegistry under these names so
    // the generic particle renderer can draw them. Call after seeding and after any reset.
    void PublishParticleBuffers(const std::string& positionName, const std::string& velocityName,
                                const std::string& anisotropyName = std::string());
    // Writes the anisotropic particle shapes (three float4 per particle, see
    // CS_PbfAnisotropy.hlsl / CS_PbfSortedAnisotropy.hlsl). Call once per rendered frame,
    // after the last Step; the buffer keeps its address while the particle buffers do. The
    // fixed-capacity grid is rebuilt from the current positions only on the grid path; the
    // sorted path reads the sorted arrays left by the last substep.
    bool ComputeAnisotropy(BaseDriver* driver);
    void SetAnisotropy(const PbfAnisotropySettings& settings) { m_anisotropySettings = settings; }
    const PbfAnisotropySettings& Anisotropy() const { return m_anisotropySettings; }
    // Names under which the whitewater buffers are published (with the particle buffers):
    // per-particle whitewater, the secondary particle pool, the caustic field, the wetness map.
    void SetWhitewaterBufferNames(const std::string& whitewater, const std::string& diffuse,
                                  const std::string& caustics, const std::string& wetness);
    // Updates foam/aeration, emits and moves secondary particles, dries and wets the deck and
    // rebuilds the caustic field. Call once per rendered frame after ComputeAnisotropy (the
    // grid path reuses the grid it built from the committed positions; the sorted path reads
    // the sorted arrays left by the last substep), with the simulated time of the frame.
    bool ComputeWhitewater(BaseDriver* driver, float frameSeconds);
    void SetWhitewater(const PbfWhitewaterSettings& settings);
    const PbfWhitewaterSettings& Whitewater() const { return m_whitewaterSettings; }
    PbfWhitewaterLayout WhitewaterLayout() const;
    // Number of particles removed by the deck/handle culling, cumulative.
    uint32_t CulledParticles() const { return m_culledTotal; }
    bool Step(BaseDriver* driver);
    // Runs `seconds` of simulation with speeds capped at `maxSpeed` and no wind, then restores the
    // settings and the clock: a seeded resting pool compacts before it is shown.
    bool Settle(BaseDriver* driver, float seconds, float maxSpeed);
    // The water start keeps the relaxed sphere pending while the pool settles; call this
    // after Settle() to append it (positions + zero velocities) and rebuild the buffers.
    bool HasPendingSphere() const { return !m_pendingSphere.empty(); }
    bool AppendPendingSphere(BaseDriver* driver);

    bool IsReady() const { return m_ready; }
    uint32_t ParticleCount() const { return m_particleCount; }
    const PbfSettings& Settings() const { return m_settings; }
    float SimulationTime() const { return m_time; }

    // The driver-owned RGBA16F target the surface pass writes (FluidSimulation contract).
    void SetSurfaceOutput(Texture* texture) { m_surfaceOutput = texture; }
    Texture* SurfaceTarget() const { return m_surfaceOutput; }

    struct Diagnostics {
      float meanSpeed = 0.0f;
      float maxSpeed = 0.0f;
      uint32_t aboveRim = 0;
      uint32_t nonFinite = 0;
      float maxY = 0.0f;
      float meanY = 0.0f;
      uint32_t dead = 0;      // retired particles parked out of the simulation
      float meanDensity = 0.0f;   // Lambda.y, 1.0 == rest
      float maxDensity = 0.0f;
      float maxSpeedX = 0.0f, maxSpeedY = 0.0f, maxSpeedZ = 0.0f;
    };
    bool ReadDiagnostics(BaseDriver* driver, Diagnostics& out);
    bool ReadParticles(BaseDriver* driver, std::vector<float>& outXyz);
    // Full field readback for validation: positions (xyzw, w = alive), velocities (xyzw) and
    // lambda (x = lambda, y = density, z = |sum gradW|^2, w = neighbour count), all
    // particleCount * 4 floats. Any of the outputs may be null to skip that buffer.
    bool ReadParticleFields(BaseDriver* driver, std::vector<float>* positions,
                            std::vector<float>* velocities, std::vector<float>* lambda);
    bool ReadColumnHeights(BaseDriver* driver, std::vector<float>& outElevation);

    // Live tuning, mirroring the setters the Backyard GUI already drives.
    void SetSolverIterations(uint32_t n) { m_settings.solverIterations = (std::max)(n, 1u); }
    void SetSubsteps(uint32_t n) { m_settings.substeps = (std::max)(n, 1u); }
    void SetViscosity(float c) { m_settings.viscosityC = c; }
    void SetStiffness(float eps) { m_settings.stiffnessEps = (std::max)(eps, 0.0f); }
    void SetArtificialPressure(float k, float n) {
      m_settings.artPressureK = k;
      m_settings.artPressureN = n;
    }
    void SetGravity(float g) { m_settings.gravity = g; }
    void SetDeltaTime(float dt) { m_settings.deltaTime = (std::max)(dt, 1e-4f); }
    void SetWind(float x, float z) { m_settings.windX = x; m_settings.windZ = z; }
    void SetWindStrength(float s) { m_settings.windStrength = s; }
    void SetWallFriction(float f) { m_settings.wallFriction = (std::max)(f, 0.0f); }
    void SetMaxVelocity(float v) { m_settings.maxVelocity = (std::max)(v, 0.0f); }
    void SetSphere(float radius, float height) {
      m_settings.sphereRadius = (std::max)(radius, 0.1f);
      m_settings.sphereHeight = height;
    }

  private:
    bool CreatePipelines(BaseDriver* driver);
    // Sorted-path scratch: created lazily on the first sorted substep, sized
    // to the live particle count (bins = cells + 2 sentinel bins).
    bool EnsureSortedBuffers(BaseDriver* driver);
    // Runs one substep through the sorted kernels. Returns false with
    // fallbackToGrid set when EnsureSortedBuffers or a dispatch failed
    // before CS_PbfUnsort (Predicted is still untouched, so the caller
    // can run the grid path for this substep; only a scratch-allocation
    // failure also disables the sorted path, until the next
    // CreatePipelines, while a dispatch failure retries it next substep);
    // once the unsort has run, a failure is reported by returning true only
    // if velocity also finished, otherwise false with Predicted already final.
    bool StepSorted(BaseDriver* driver, const std::vector<uint32_t>& constants,
                    bool& fallbackToGrid);
    bool CreateFieldBuffers(BaseDriver* driver);
    bool CreateWhitewaterBuffers(BaseDriver* driver);
    bool RebuildGridFromPositions(BaseDriver* driver);
    // True when StepSorted left the sorted positions/ids/CellStart matching the committed
    // particle count for this frame's anisotropy/whitewater passes.
    bool HasSortedPostState() const;
    void PublishWhitewaterBuffers();
    // Creates the six particle buffers. An empty (or wrong-sized) velocity vector seeds
    // zero velocities; otherwise the pool's settled velocities are preserved.
    bool CreateParticleBuffers(BaseDriver* driver, const std::vector<float>& positions,
                               const std::vector<float>& velocities);
    bool SeedParticles(BaseDriver* driver);
    std::vector<uint32_t> BuildConstants(uint32_t iteration) const;
    bool LoadPoolLayout(const char* path);
    std::unique_ptr<ComputePipeline> CreatePipeline(BaseDriver* driver, const char* source);
    // Owner/registration guard: every owned ComputePipeline/ComputeBuffer
    // slot is registered once at its creation site. Shutdown resets all
    // tracked slots (idempotent); the destructor releases any tracked slot
    // still alive without running its destructor, so a forgotten member
    // cannot dereference a driver that quit-time teardown already deleted.
    void TrackPipeline(std::unique_ptr<ComputePipeline>* slot);
    void TrackBuffer(std::unique_ptr<ComputeBuffer>* slot);
    void ResetTrackedResources();
    std::vector<std::unique_ptr<ComputePipeline>*> m_trackedPipelines;
    std::vector<std::unique_ptr<ComputeBuffer>*> m_trackedBuffers;

    PbfSettings m_settings;
    BaseDriver* m_driver = nullptr;
    bool m_ready = false;
    float m_time = 0.0f;
    uint32_t m_particleCount = 0;
    uint32_t m_culledTotal = 0;
    std::string m_publishedPositionName;
    std::string m_publishedVelocityName;
    std::string m_publishedAnisotropyName;
    PbfAnisotropySettings m_anisotropySettings;
    std::string m_publishedWhitewaterName;
    std::string m_publishedDiffuseName;
    std::string m_publishedCausticName;
    std::string m_publishedWetnessName;
    PbfWhitewaterSettings m_whitewaterSettings;
    uint32_t m_whitewaterFrame = 0;
    bool m_gridFromPositions = false;   // ComputeAnisotropy rebuilt the grid this frame

    // rho_lattice * spacing^3: the kernel mass normalisation passed to the shaders.
    float m_restScale = 1.0f;
    float m_restDenomReference = 1.0f;
    float m_minNeighbours = 8.0f;
    uint32_t m_gridX = 1, m_gridY = 1, m_gridZ = 1;
    float m_gridOriginX = 0.0f, m_gridOriginY = 0.0f, m_gridOriginZ = 0.0f;

    // Pool step intrusions, 8 floats per box: min xyz then max xyz.
    std::vector<float> m_solidBoxes;
    // Relaxed sphere held back until the resting pool has settled (water start).
    std::vector<float> m_pendingSphere;

    // Sized to the live particle count, so they are rebuilt whenever the seed changes.
    std::unique_ptr<ComputeBuffer> m_positions;
    std::unique_ptr<ComputeBuffer> m_predicted;
    // Jacobi ping-pong partner for m_predicted: the solve reads one and writes the other.
    std::unique_ptr<ComputeBuffer> m_predictedNext;
    std::unique_ptr<ComputeBuffer> m_velocities;
    // XSPH ping-pong partner: the update reads one and writes the other.
    std::unique_ptr<ComputeBuffer> m_velocitiesNext;
    std::unique_ptr<ComputeBuffer> m_lambda;
    // Renderer-facing particle shapes, three float4 per particle (CS_PbfAnisotropy.hlsl).
    std::unique_ptr<ComputeBuffer> m_anisotropy;
    // Whitewater: per particle (foam, aeration, agitation, trapped air), the secondary pool
    // (two float4 per slot) and its ring cursor, the caustic focus field (one float per surface
    // column) and the wetness map (one uint per texel).
    std::unique_ptr<ComputeBuffer> m_whitewater;
    std::unique_ptr<ComputeBuffer> m_diffuse;
    std::unique_ptr<ComputeBuffer> m_diffuseCounter;
    std::unique_ptr<ComputeBuffer> m_causticField;
    std::unique_ptr<ComputeBuffer> m_wetness;
    uint32_t m_diffuseCapacity = 0;
    uint32_t m_wetWidth = 0, m_wetHeight = 0;
    float m_wetOriginX = 0.0f, m_wetOriginZ = 0.0f, m_wetTexel = 0.06f;

    // Fixed by the domain; created once.
    std::unique_ptr<ComputeBuffer> m_grid;
    std::unique_ptr<ComputeBuffer> m_solidBoxBuffer;
    std::unique_ptr<ComputeBuffer> m_columnHeights;

    std::unique_ptr<ComputePipeline> m_integrate;
    std::unique_ptr<ComputePipeline> m_clearGrid;
    std::unique_ptr<ComputePipeline> m_buildGrid;
    std::unique_ptr<ComputePipeline> m_density;
    std::unique_ptr<ComputePipeline> m_solve;
    // Sorted-by-cell path (see the pipeline comment at the top). Enabled in
    // CreatePipelines only when every pipeline (including the sorted
    // anisotropy/whitewater/diffuse post passes) exists and the driver's
    // UAV / storage-buffer / dynamic-storage-buffer, storage-binding and
    // threadgroup limits cover the widest sorted kernel; those limits are
    // checked before any sorted pipeline is created.
    enum SortedKernel {
      kSortedSortClear = 0, kSortedSortCount, kSortedSortSums, kSortedSortBlocks,
      kSortedSortCells, kSortedSortScatter, kSortedSortedDensity, kSortedSortedSolve,
      kSortedUnsort, kSortedSortedVelocity, kSortedSortedAnisotropy,
      kSortedSortedWhitewater, kSortedSortedDiffuse, kSortedSortedSync,
      kSortedKernelCount
    };
    std::array<std::unique_ptr<ComputePipeline>, kSortedKernelCount> m_sortedPipelines;
    bool m_useSortedPipelines = false;
    bool m_sortedArraysValid = false;  // last substep finished on the sorted path
    // A sorted post dispatch failed at runtime; anisotropy/whitewater use the grid kernels
    // from then on until CreatePipelines runs again (re-seed/init).
    bool m_sortedPostFallback = false;
    uint32_t m_sortedFinalIndex = 0;   // m_sortedPositions index holding the final sort
    std::unique_ptr<ComputeBuffer> m_sortCounts;     // uint[bins]
    std::unique_ptr<ComputeBuffer> m_sortStart;      // uint[bins]
    std::unique_ptr<ComputeBuffer> m_sortBlockSums;  // uint[max(blocks, 256)]
    std::unique_ptr<ComputeBuffer> m_sortSlots;      // uint2[particles]
    std::array<std::unique_ptr<ComputeBuffer>, 2> m_sortedPositions;  // ping-pong
    std::unique_ptr<ComputeBuffer> m_sortedVelocities;
    std::unique_ptr<ComputeBuffer> m_sortedIds;
    std::unique_ptr<ComputeBuffer> m_sortedLambda;
    uint32_t m_sortedCapacity = 0;  // particle count the scratch above is sized for
    std::unique_ptr<ComputePipeline> m_updateVelocity;
    std::unique_ptr<ComputePipeline> m_surface;
    std::unique_ptr<ComputePipeline> m_clearHeights;
    std::unique_ptr<ComputePipeline> m_cull;
    std::unique_ptr<ComputePipeline> m_copyFields;
    std::unique_ptr<ComputePipeline> m_anisotropyPipeline;
    std::unique_ptr<ComputePipeline> m_whitewaterPipeline;
    std::unique_ptr<ComputePipeline> m_diffusePipeline;
    std::unique_ptr<ComputePipeline> m_fieldsPipeline;
    // Compaction scratch + bookkeeping for particle culling.

    Texture* m_surfaceOutput = nullptr;
  };

}  // namespace t850
