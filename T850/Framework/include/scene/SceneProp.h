/*********************************************************
* Copyright (C) 2017 Daniel Enriquez (camus_mm@hotmail.com)
* All Rights Reserved
*
* You may use, distribute and modify this code under the
* following terms:
* ** Do not claim that you wrote this software
* ** A mention would be appreciated but not needed
* ** I do not and will not provide support, this software is "as is"
* ** Enjoy, learn and share.
*********************************************************/

#ifndef T800_SCENEPROPS_H
#define T800_SCENEPROPS_H

#include <Config.h>
#include <video/BaseDriver.h>
#include <utils/xMaths.h>
#include <utils/Camera.h>
#include <scene/ShadowSystem.h>
#include <scene/WaterTunables.h>
#include <vector>

enum LightType {
	LIGHT_DIRECTIONAL = 0,
	LIGHT_POINT = 1,
};

struct Light{
	std::string Id;
	std::string Name;
	XVECTOR3 Position;
	XVECTOR3 Direction = XVECTOR3(0.0f, -1.0f, 0.0f);  // normalized, for directional lights
	XVECTOR3 Color;
	LightType Type;
	int		 Enabled;
	float    radius;
	float    Intensity;
};

struct GaussFilter{
	float sigma;
	float radius;
	int kernelSize;
	std::vector<XVECTOR3> vGaussKernel;
	void Update();
};

#define SSAO_NOISE_SIZE 4

struct SSAOFilter {
	SSAOFilter() : KernelSize(10), Radius(1.0f), NoiseSize((float)SSAO_NOISE_SIZE), NoiseTex(nullptr){}
	int   KernelSize;
	float Radius;
	float NoiseSize;
	unsigned char  Noise[SSAO_NOISE_SIZE * SSAO_NOISE_SIZE * 4];
	t850::Texture* NoiseTex;
	std::vector<XVECTOR3> vSSAOKernel;
	void InitTexture();
	void Destroy();
	void Update();
};
struct SceneProps{
SceneProps() : ActiveCamera(0), ActiveLights(1), ActiveLightCamera(0), ActiveGaussKernel(0), ToogleShadow(1), ToogleSSAO(1), DebugMode(0), Exposure(0.0f), BloomFactor(0.35f), BloomThreshold(2.0f), ToneMapWhiteLevel(4.0f), LuminanceTau(1.1f), FrameDeltaSec(1.0f / 60.0f){}

	void	AddLight(XVECTOR3 Pos, XVECTOR3 Color, float radius, float intensity, LightType type, bool enabled);
	void	AddDirectionalLight(XVECTOR3 Dir, XVECTOR3 Color, float intensity, bool enabled);
	void	RemoveLight(unsigned int index);
	void	SetLightPos(unsigned int index, XVECTOR3);

	void	AddCamera(Camera*);
	void	SetPrimaryCamera(Camera*);
	Camera* GetPrimaryCamera() const;
	void	RemoveCamera(unsigned int index);

	void	AddLightCamera(Camera*);
	void	RemoveLightCamera(unsigned int index);

	void	AddGaussKernel(GaussFilter*);

	std::vector<Light>	   Lights;
	std::vector<Camera*> pCameras;
	Camera* pCullingCamera = nullptr;
	bool FrustumCullingEnabled = true;
  bool MouseCaptureAllowed = true;
	bool FrustumCullingToggleAllowed = true;
	bool ShowCullingDebug = false;

	std::vector<Camera*> pLightCameras;
	t850::ShadowRuntimeState Shadows;

	std::vector<GaussFilter*> pGaussKernels;
	SSAOFilter				  SSAOKernel;

	XVECTOR3			AmbientColor;

	int ActiveCamera;
	int	ActiveLights;
	int ActiveLightCamera;
	int ActiveGaussKernel;

	int ToogleShadow;
	int ToogleSSAO;
	int ToogleDOF = 1;
	int ToogleParallax = 1;
	int ToogleParallaxShadow = 1;
	int ToogleGodRays = 1;
	int DebugMode;
	int CascadeDebugRegionsEnabled = 0;
	XVECTOR3 CascadeDebugColors[6] = {
		XVECTOR3(1.0f, 0.2f, 0.2f, 1.0f), XVECTOR3(0.2f, 1.0f, 0.2f, 1.0f),
		XVECTOR3(0.2f, 0.4f, 1.0f, 1.0f), XVECTOR3(1.0f, 1.0f, 0.2f, 1.0f),
		XVECTOR3(1.0f, 0.4f, 1.0f, 1.0f), XVECTOR3(0.2f, 1.0f, 1.0f, 1.0f)
	};

	float ShadowBias = 0.000005f;
	float ShadowMin = 0.25f;
	float CascadeDebugOpacity = 0.12f;
	float EnvFactor = 1.0f;
	float IBLFactor = 1.0f;
	float IBLMipCount = 4.0f;
	float IBLDiffuseMipLevel = 4.0f;
	float IBLBRDFLUTEnabled = 0.0f;
	float GodRaysFactor = 1.0f;
	float MaterialEmissiveIntensity = 1.0f;
	float MaterialTransmissionMultiplier = 1.0f;
	float MaterialRefractionStrength = 0.03f;
	float LightmapIntensity = 1.0f;

	float ShadowMapResolution = 1024.0f;
  float GoodRaysResolution = 0.0f;
	float PCFScale = 1.7f;
	float PCFSamples = 1.0f;

	float ParallaxLowSamples = 0.0f;
	float ParallaxHighSamples = 0.0f;
	float ParallaxHeight = 0.0f;
	float ParallaxShadowMinLayers = 8.0f;
	float ParallaxShadowMaxLayers = 32.0f;
	float ParallaxShadowSoftness = 0.5f;
	float ParallaxShadowStrength = 1.0f;
	bool DOFNormalizedFocus = false;
	float DOFFocusRange = 0.5f;
	float DOFFocusFalloff = 8.0f;
	float DOFAutoFocusRadius = 0.05f;

	float LightVolumeSteps = 0.0f;
	float LightRadiusScale = 1.0f;
	float LightIntensityScale = 1.0f;
  int GodRaysVolumeEnabled = 0;
  XVECTOR3 GodRaysVolumeCenter = XVECTOR3(0.0f, 50.0f, 0.0f, 1.0f);
  XVECTOR3 GodRaysVolumeHalfExtents = XVECTOR3(65.0f, 65.0f, 65.0f, 0.0f);
	// HDR
	float	Exposure = 0.0f;
	float	BloomFactor = 0.35f;
	float	BloomThreshold = 2.0f;
	float ToneMapWhiteLevel = 4.0f;
	float LuminanceTau = 1.1f;
	int LuminanceMode = 0; // 0: temporal HDR, 1: robust temporal
	bool DebugLuminanceEnabled = false;
	float DebugAdaptedLuminance = 1.0f;
	bool DebugAdaptedLuminanceValid = false;
	unsigned int DebugDeferredLightsSceneTotal = 0;
	unsigned int DebugDeferredLightsActiveLimit = 0;
	unsigned int DebugDeferredLightsConsidered = 0;
	unsigned int DebugDeferredLightsPacked = 0;
	unsigned int DebugDeferredLightsFrustumCulled = 0;
	unsigned int DebugDeferredLightsDisabled = 0;
	unsigned int DebugDeferredLightsZeroIntensity = 0;
	unsigned int DebugDeferredLightsMaxCapped = 0;
	unsigned int DebugDeferredLightsDirectional = 0;
	unsigned int DebugDeferredLightsPointVolumes = 0;
	float DebugDeferredLightVolumeScreenPercent = 0.0f;
	unsigned int DebugDeferredLightTileSize = 0;
	unsigned int DebugDeferredLightTilesX = 0;
	unsigned int DebugDeferredLightTilesY = 0;
	unsigned int DebugDeferredLightTileCount = 0;
	unsigned int DebugDeferredLightActiveTiles = 0;
	unsigned int DebugDeferredLightTileLightRefs = 0;
	unsigned int DebugDeferredLightMaxLightsInTile = 0;
	unsigned int DebugDeferredLightSaturatedTiles = 0;
	float DebugDeferredLightAverageLightsPerTile = 0.0f;
	bool DeferredLightVolumesEnabled = false;
	bool PointLightsEnabled = true;
	float FrameDeltaSec = 1.0f / 60.0f;
	int ParticleEmitterEnabled = 0;
	XVECTOR3 ParticleEmitterPosition = XVECTOR3(0.0f, 0.0f, 0.0f, 1.0f);
	XVECTOR3 ParticleEmitterPosition1 = XVECTOR3(0.0f, 0.0f, 0.0f, 1.0f);
	XVECTOR3 ParticleEmitterPosition2 = XVECTOR3(0.0f, 0.0f, 0.0f, 1.0f);
	float ParticleTimeSeconds = 0.0f;
	// Scene clock in seconds, advanced by the owning scene each frame. Feeds
	// time-dependent shading (e.g. the pool water's ripple detail).
	float TimeSeconds = 0.0f;
	// Live-editable water parameters, driven by the dev GUI panel.
	t850::WaterTunables Water;
	int ParticleCount = 0;
	// Fluid particle splat (scene 8): count, splat radius in metres and shading terms.
	// Read by the fluid_particles compute constants builder in ComputeKernelRegistry.
	int FluidParticleCount = 0;
	float FluidParticleRadius = 0.13f;
	float FluidParticleDepthBias = 0.05f;
	float FluidParticleOpacity = 0.22f;
	XVECTOR3 FluidParticleColor = XVECTOR3(0.35f, 0.62f, 0.82f, 0.0f);
	float ParticleLifetime = 0.0f;
	float ParticleRiseHeight = 0.0f;
	float ParticleSpread = 0.0f;
	float ParticleSize = 0.0f;
	XVECTOR3 ParticleColor0 = XVECTOR3(0.0f, 0.0f, 0.0f, 0.0f);
	XVECTOR3 ParticleColor1 = XVECTOR3(0.0f, 0.0f, 0.0f, 0.0f);
	XVECTOR3 ParticleColor2 = XVECTOR3(0.0f, 0.0f, 0.0f, 0.0f);
	XVECTOR3 ParticleShape = XVECTOR3(0.0f, 0.0f, 0.0f, 0.0f);
	XVECTOR3 ParticleWobble = XVECTOR3(0.0f, 0.0f, 0.0f, 0.0f);
	XVECTOR3 ParticleFade = XVECTOR3(0.0f, 0.0f, 0.0f, 0.0f);
	float ParticleFadeOutStart = 0.0f;
	float ParticleIntensity = 0.0f;

  //DOF
  float Aperture = 0.0f;
  float FocalLength = 0.0f;
  float FocusDepth = 0.0f;
  float MaxCoc = 0.0f;
  float DOF_Near_Samples_squared = 0.0f;
  float DOF_Far_Samples_squared = 0.0f;
  bool AutoFocus = false;
};

void ApplyViewportToSceneCameras(SceneProps& props, int width, int height);

class ScopedPrimaryCameraOverride {
public:
	ScopedPrimaryCameraOverride(SceneProps& props);
	~ScopedPrimaryCameraOverride();

private:
	SceneProps& m_props;
	Camera* m_previousCamera = nullptr;
	bool m_hadPrimaryCamera = false;
};

#endif
