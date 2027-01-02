

uniform highp mat4 WVP;
uniform highp mat4 World;
uniform highp mat4 WorldView;
uniform highp mat4 WVPInverse;
uniform highp mat4 WVPLight;
uniform highp mat4 Projection;
uniform highp vec4 LightPositions[128];
uniform highp vec4 LightColors[128];
uniform highp vec4 LightRadius[32];
uniform highp vec4 CameraPosition;
uniform highp vec4 CameraInfo;
uniform highp vec4 LightCameraPosition;
uniform highp vec4 LightCameraInfo;
uniform highp vec4   brightness;
uniform highp vec4   toogles;

#define ENABLE_PCF 1

const highp float DEPTH_CLEAR_EPSILON = 0.0001;

bool IsSceneDepthValid(highp float depth) {
	return depth > DEPTH_CLEAR_EPSILON;
}


highp float roundTo(highp float num,highp float decimals){
	highp float shift = pow(10.0,decimals);
	return round(num*shift) / shift;
}

highp float LinearToSRGBChannel(highp float value)
{
	value = clamp(value, 0.0, 1.0);
	return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1.0 / 2.4) - 0.055;
}

highp vec3 LinearToSRGB(highp vec3 color)
{
	return vec3(LinearToSRGBChannel(color.r), LinearToSRGBChannel(color.g), LinearToSRGBChannel(color.b));
}

highp vec4 ReconstructPosition(highp vec2 clipPos, highp float depth) {
	highp vec4 position = WVPInverse * vec4(clipPos, depth, 1.0);
	position.xyz /= position.w;
	position.w = 1.0;
	return position;
}

highp float LinearizeDepth(highp float depth) {
	highp float znear = CameraInfo.x;
	highp float zfar = CameraInfo.y;
	return (znear * zfar) / (znear + depth * (zfar - znear));
}

highp vec3 DecodeOctahedralNormal(highp vec2 encoded)
{
	highp vec2 f = encoded * 2.0 - vec2(1.0);
	highp vec3 normal = vec3(f.x, f.y, 1.0 - abs(f.x) - abs(f.y));
	highp float t = max(-normal.z, 0.0);
	normal.x += normal.x >= 0.0 ? -t : t;
	normal.y += normal.y >= 0.0 ? -t : t;
	return normalize(normal);
}

#ifdef ES_30
	precision mediump float;
	in highp vec2 vecUVCoords;
	in highp vec4 Pos;
	in highp vec4 PosCorner;
	in highp vec2 ClipPos;
#else
	varying highp vec2 vecUVCoords;
	varying highp vec4 Pos;
	varying highp vec4 PosCorner;
	varying highp vec2 ClipPos;
#endif

#ifdef ES_30
	layout(location = 0) out highp vec4 colorOut;
#endif

#if defined(DEFERRED_PASS) || defined(DEFERRED_LDR_PASS) || defined(DEFERRED_LIGHT_VOLUME_PASS)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
uniform mediump sampler2D tex2;
uniform mediump sampler2D tex3;
uniform mediump sampler2D tex4;
#if defined(ENABLE_SHADOWS) || defined(ENABLE_SSAO)
uniform mediump sampler2D tex5;
#endif
uniform mediump sampler2D tex6;
uniform mediump sampler2D tex7;
uniform mediump sampler2D tex8;
#if defined(DEFERRED_LIGHT_VOLUME_PASS)
uniform mediump sampler2D texTileHeaders;
uniform mediump sampler2D texTileLightIndices;
#endif
uniform mediump samplerCube texEnv;
uniform mediump samplerCube texIBLDiffuse;
uniform mediump samplerCube texIBLSpecular;
uniform mediump sampler2D texIBLBRDF;
uniform mediump samplerCube texIBLCharlie;
uniform mediump sampler2D texIBLCharlieLUT;
uniform mediump sampler2D texIBLSheenELUT;

highp vec2 SampleBRDFLUT(highp vec2 uv)
{
#ifdef ES_30
	return textureLod(texIBLBRDF, uv, 0.0).rg;
#else
	return texture2DLod(texIBLBRDF, uv, 0.0).rg;
#endif
}

highp float SampleSheenELUT(highp vec2 uv)
{
#ifdef ES_30
	return textureLod(texIBLSheenELUT, uv, 0.0).r;
#else
	return texture2DLod(texIBLSheenELUT, uv, 0.0).r;
#endif
}

highp float SampleCharlieLUT(highp vec2 uv)
{
#ifdef ES_30
	return textureLod(texIBLCharlieLUT, uv, 0.0).b;
#else
	return texture2DLod(texIBLCharlieLUT, uv, 0.0).b;
#endif
}

highp vec3 SampleCubeLod(mediump samplerCube tex, highp vec3 dir, highp float lod)
{
#ifdef ES_30
	return textureLod(tex, dir, lod).xyz;
#else
	return textureCubeLod(tex, dir, lod).xyz;
#endif
}

highp vec4 SampleTexture2DLod(mediump sampler2D tex, highp vec2 uv, highp float lod)
{
#ifdef ES_30
	return textureLod(tex, uv, lod);
#else
	return texture2DLod(tex, uv, lod);
#endif
}

const highp float PBR_PI = 3.14159265359;

highp float NormalDistribution(highp float NdotH, highp float roughness)
{
	highp float alpha = max(roughness * roughness, 0.001);
	highp float alphaSq = alpha * alpha;
	highp float f = (NdotH * NdotH) * (alphaSq - 1.0) + 1.0;
	return alphaSq / max(PBR_PI * f * f, 0.000001);
}

highp vec3 FresnelCalc(highp float VdotH, highp vec3 specColor)
{
	//Using Schlick
	return (specColor + (1.0f - specColor) * pow(1.0f - VdotH, 5.0f));
}

highp vec3 fresnelSchlickRoughness(highp float cosTheta, highp vec3 F0, highp float roughness)
{
    return F0 + (max(vec3(1.0 - roughness), F0) - F0) * pow(1.0 - cosTheta, 5.0);
}   

highp vec3 IBLGGXFresnel(highp float NdotV, highp float roughness, highp vec3 F0, highp vec2 brdfSample)
{
	highp vec3 kSpecular = fresnelSchlickRoughness(NdotV, F0, roughness);
	highp vec3 singleScatter = kSpecular * brdfSample.x + brdfSample.y;
	highp float energyMiss = clamp(1.0 - brdfSample.x - brdfSample.y, 0.0, 1.0);
	highp vec3 averageFresnel = F0 + (vec3(1.0) - F0) / 21.0;
	highp vec3 multiScatter = energyMiss * singleScatter * averageFresnel / max(vec3(1.0) - averageFresnel * energyMiss, vec3(0.001));
	return max(singleScatter + multiScatter, vec3(0.0));
}


highp float VisibilityGGX(highp float NdotL, highp float NdotV, highp float roughness)
{
	highp float alpha = max(roughness * roughness, 0.001);
	highp float alphaSq = alpha * alpha;
	highp float ggxV = NdotL * sqrt(NdotV * NdotV * (1.0 - alphaSq) + alphaSq);
	highp float ggxL = NdotV * sqrt(NdotL * NdotL * (1.0 - alphaSq) + alphaSq);
	highp float ggx = ggxV + ggxL;
	return ggx > 0.0 ? 0.5 / ggx : 0.0;
}

highp float RangeAttenuation(highp float range, highp float distanceToLight)
{
	highp float distanceSq = max(distanceToLight * distanceToLight, 0.0001);
	if (range <= 0.0)
		return 1.0 / distanceSq;
	highp float normalizedDistance = distanceToLight / max(range, 0.0001);
	highp float falloff = clamp(1.0 - normalizedDistance * normalizedDistance * normalizedDistance * normalizedDistance, 0.0, 1.0);
	return falloff / distanceSq;
}

highp vec3 CalculateSpecular(mediump vec3 specularColor, highp vec3 normal, highp vec3 view, highp vec3 halfvector, highp vec3 light, highp float roughness)
{
	highp float NdotH = max(dot(normal, halfvector), 0.0f);
	highp float VdotH = clamp(dot(view, halfvector), 0.0f, 1.0f);
	highp float NdotL = clamp(dot(normal, light), 0.0f, 1.0f);
	highp float NdotV = clamp(dot(normal, view), 0.0f, 1.0f);
	return FresnelCalc(VdotH, specularColor) * NormalDistribution(NdotH, roughness) * VisibilityGGX(NdotL, NdotV, roughness) * NdotL;
}

highp vec3 CalculateDiffuse(highp vec3 albedoColor, highp vec3 normal, highp vec3 light)
{
	return albedoColor * clamp(dot(normal, light), 0.0, 1.0) / PBR_PI;
}

highp vec3 CalculateClearcoat(highp vec3 normal, highp vec3 view, highp vec3 halfvector, highp vec3 light, highp float clearcoatRoughness)
{
	highp float NdotH = max(dot(normal, halfvector), 0.0);
	highp float NdotL = clamp(dot(normal, light), 0.0, 1.0);
	highp float NdotV = clamp(dot(normal, view), 0.0, 1.0);
	highp float brdf = NormalDistribution(NdotH, clearcoatRoughness) * VisibilityGGX(NdotL, NdotV, clearcoatRoughness) * NdotL;
	return vec3(brdf);
}

highp float Max3(highp vec3 value)
{
	return max(value.x, max(value.y, value.z));
}

highp float LambdaSheenNumericHelper(highp float x, highp float alphaG)
{
	highp float oneMinusAlphaSq = (1.0 - alphaG) * (1.0 - alphaG);
	highp float a = mix(21.5473, 25.3245, oneMinusAlphaSq);
	highp float b = mix(3.82987, 3.32435, oneMinusAlphaSq);
	highp float c = mix(0.19823, 0.16801, oneMinusAlphaSq);
	highp float d = mix(-1.97760, -1.27393, oneMinusAlphaSq);
	highp float e = mix(-4.32054, -4.85967, oneMinusAlphaSq);
	return a / (1.0 + b * pow(x, c)) + d * x + e;
}

highp float LambdaSheen(highp float cosTheta, highp float alphaG)
{
	if (abs(cosTheta) < 0.5) {
		return exp(LambdaSheenNumericHelper(cosTheta, alphaG));
	}
	return exp(2.0 * LambdaSheenNumericHelper(0.5, alphaG) - LambdaSheenNumericHelper(1.0 - cosTheta, alphaG));
}

highp float VisibilitySheen(highp float NdotL, highp float NdotV, highp float sheenRoughness)
{
	sheenRoughness = max(sheenRoughness, 0.000001);
	highp float alphaG = sheenRoughness * sheenRoughness;
	highp float denom = max((1.0 + LambdaSheen(NdotV, alphaG) + LambdaSheen(NdotL, alphaG)) * (4.0 * NdotV * NdotL), 0.000001);
	return clamp(1.0 / denom, 0.0, 1.0);
}

highp float DistributionCharlie(highp float sheenRoughness, highp float NdotH)
{
	sheenRoughness = max(sheenRoughness, 0.000001);
	highp float alphaG = sheenRoughness * sheenRoughness;
	highp float invR = 1.0 / alphaG;
	highp float cos2h = NdotH * NdotH;
	highp float sin2h = max(1.0 - cos2h, 0.0);
	return (2.0 + invR) * pow(sin2h, invR * 0.5) / (2.0 * 3.1415926);
}

highp vec3 BRDFSpecularSheen(highp vec3 sheenColor, highp float sheenRoughness, highp float NdotL, highp float NdotV, highp float NdotH)
{
	return sheenColor * DistributionCharlie(sheenRoughness, NdotH) * VisibilitySheen(NdotL, NdotV, sheenRoughness);
}

highp float AlbedoSheenScalingLUT(highp float NdotV, highp float sheenRoughness)
{
	return SampleSheenELUT(vec2(clamp(NdotV, 0.0, 1.0), clamp(sheenRoughness, 0.0, 1.0)));
}

highp vec3 CalculateSheenRadiance(highp vec3 sheenColor, highp float sheenRoughness, highp vec3 lightColor, highp float intensity, highp float NdotL, highp float NdotV, highp float NdotH)
{
	return lightColor * intensity * NdotL * BRDFSpecularSheen(sheenColor, sheenRoughness, NdotL, NdotV, NdotH);
}

highp vec3 GetIBLRadianceCharlie(highp vec3 normal, highp vec3 viewDir, highp float sheenRoughness, highp vec3 sheenColor, highp float iblMaxMip)
{
	highp float NdotV = max(dot(normal, viewDir), 0.0);
	highp float lod = sheenRoughness * iblMaxMip;
	highp vec3 reflectedVec = reflect(-viewDir, normal);
	reflectedVec.x = -reflectedVec.x;
	reflectedVec.z = -reflectedVec.z;
	highp float brdf = SampleCharlieLUT(vec2(clamp(NdotV, 0.0, 1.0), clamp(sheenRoughness, 0.0, 1.0)));
	highp vec3 sheenLight = SampleCubeLod(texIBLCharlie, reflectedVec, lod);
	return sheenLight * sheenColor * brdf;
}

#if defined(DEFERRED_LIGHT_VOLUME_PASS)
void main(){
	highp vec4 Final = vec4(0.0, 0.0, 0.0, 1.0);
	highp vec2 bufferSize = vec2(textureSize(tex0, 0));
	highp vec2 coords = gl_FragCoord.xy / max(bufferSize, vec2(1.0));
	highp vec2 clipPos = coords * 2.0 - vec2(1.0);

	highp vec4 Albedo = SampleTexture2DLod(tex0, coords, 0.0);
	highp vec4 PBRData = SampleTexture2DLod(tex2, coords, 0.0);
	highp float depth = SampleTexture2DLod(tex4, coords, 0.0).r;
	if (!IsSceneDepthValid(depth)) {
		discard;
	}

	int MatId = int(PBRData.a * 255.0 + 0.5);
	if (MatId <= 0) {
		discard;
	}

	highp vec4 geoData = SampleTexture2DLod(tex3, coords, 0.0);
	highp float packedMaterial = geoData.a;
	bool unlitMaterial = packedMaterial >= 0.5;
	if (unlitMaterial) {
		discard;
	}

	highp vec4 SpecularOcclusionData = SampleTexture2DLod(tex7, coords, 0.0);
	highp float specularFactor = max(Albedo.a, 0.0);
	Albedo.xyz = pow(Albedo.xyz, vec3(2.2));

	highp float metallic = PBRData.r;
	highp vec3 dielectricF0 = max(SpecularOcclusionData.rgb, vec3(0.0));
	highp vec3 F0 = mix(dielectricF0 * specularFactor, Albedo.xyz, metallic);

	highp vec4 position = ReconstructPosition(clipPos, depth);
	highp vec3 EyeDir = normalize(CameraPosition.xyz - position.xyz);

	highp vec4 normalmap = SampleTexture2DLod(tex1, coords, 0.0);
	highp vec3 normal = normalize(normalmap.xyz * 2.0 - 1.0);
	highp float rough = normalmap.a;
	highp vec4 SheenData = SampleTexture2DLod(tex6, coords, 0.0);
	highp vec3 sheenColor = clamp(SheenData.rgb, 0.0, 1.0);
	highp float sheenRoughness = clamp(SheenData.a, 0.0, 1.0);
	highp float sheenStrength = Max3(sheenColor);
	bool hasSheenLUT = brightness.w > 0.5;

	highp float clearcoatRoughness = clamp(packedMaterial * 2.0, 0.04, 1.0);
	highp float clearcoatFactor = clamp(PBRData.b, 0.0, 1.0);

	int tileSize = max(int(LightCameraInfo.x + 0.5), 1);
	int tileCountX = max(int(LightCameraInfo.y + 0.5), 1);
	int tileCountY = max(int(LightCameraInfo.z + 0.5), 1);
	int maxTileLights = max(int(LightCameraInfo.w + 0.5), 1);
	int tileX = int(gl_FragCoord.x) / tileSize;
	int tileY = int(gl_FragCoord.y) / tileSize;
	tileX = max(0, min(tileX, tileCountX - 1));
	tileY = max(0, min(tileY, tileCountY - 1));
	int tileIndex = tileY * tileCountX + tileX;
	highp vec2 headerSize = vec2(textureSize(texTileHeaders, 0));
	highp vec4 tileHeader = SampleTexture2DLod(texTileHeaders, (vec2(float(tileX), float(tileY)) + vec2(0.5)) / headerSize, 0.0);
	int tileLightCount = min(int(tileHeader.y + 0.5), maxTileLights);
	highp vec2 indexSize = vec2(textureSize(texTileLightIndices, 0));
	highp vec3 directLight = vec3(0.0);

	for (int tileLight = 0; tileLight < tileLightCount; ++tileLight) {
		highp float encodedIndex = SampleTexture2DLod(texTileLightIndices, (vec2(float(tileLight), float(tileIndex)) + vec2(0.5)) / indexSize, 0.0).x;
		int lightIndex = int(encodedIndex + 0.5);
		int radiusVec = lightIndex / 4;
		int radiusComp = lightIndex - radiusVec * 4;
		highp float Rad = radiusComp == 0 ? LightRadius[radiusVec].x : (radiusComp == 1 ? LightRadius[radiusVec].y : (radiusComp == 2 ? LightRadius[radiusVec].z : LightRadius[radiusVec].w));
		highp float dist = distance(LightPositions[lightIndex].xyz, position.xyz);
		highp float attenuation = RangeAttenuation(Rad * 2.0, dist);
		if (attenuation <= 0.0)
			continue;

		highp vec3 LightDir = normalize(LightPositions[lightIndex].xyz - position.xyz);
		highp vec3 Half = normalize(EyeDir + LightDir);
		highp float intensity = LightColors[lightIndex].w;
		highp vec3 lightRadiance = LightColors[lightIndex].xyz * intensity * attenuation;
		highp vec3 Diffuse = CalculateDiffuse(Albedo.xyz, normal, LightDir) * lightRadiance;
		highp vec3 SpecularRes = CalculateSpecular(F0, normal, EyeDir, Half, LightDir, rough) * lightRadiance;

		highp float VdotH = clamp(dot(EyeDir, Half), 0.0, 1.0);
		highp vec3 F = FresnelCalc(VdotH, F0);
		highp vec3 Kd = (vec3(1.0) - F) * (1.0 - metallic);

		highp float NdotL = max(dot(normal, LightDir), 0.0);
		highp float NdotVLight = max(dot(normal, EyeDir), 0.0);
		highp float NdotH = max(dot(normal, Half), 0.0);
		highp float albedoSheenScaling = 1.0;
		highp vec3 sheenLight = vec3(0.0);
		if (hasSheenLUT && sheenStrength > 0.0) {
			albedoSheenScaling = min(1.0 - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness),
			                         1.0 - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness));
			sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, LightColors[lightIndex].xyz, intensity, NdotL, NdotVLight, NdotH) * attenuation;
		}

		highp vec3 layerLight = sheenLight + (SpecularRes.xyz + Kd * Diffuse) * albedoSheenScaling;
		if (clearcoatFactor > 0.001) {
			highp float clearcoatF = FresnelCalc(clamp(dot(normal, EyeDir), 0.0, 1.0), vec3(0.04)).x;
			highp float clearcoatWeight = clamp(clearcoatFactor * clearcoatF, 0.0, 1.0);
			highp vec3 clearcoatLight = CalculateClearcoat(normal, EyeDir, Half, LightDir, clearcoatRoughness) * lightRadiance;
			layerLight = mix(layerLight, clearcoatLight, clearcoatWeight);
		}
		directLight += layerLight;
	}

	// Point lights only; the shadow map belongs to the sun.
	Final.xyz = directLight;

#ifdef ES_30
	colorOut = Final;
#else
	gl_FragColor = Final;
#endif
}
#else
void main(){
	highp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;

	highp vec4 Final  =  vec4(0.0,0.0,0.0,1.0);
	highp float Shadow = 1.0;
	highp float ambientOcclusion = 1.0;

	highp vec4 ToLineal = vec4(2.2f, 2.2f, 2.2f, 2.2f);
	highp vec4 TosRGB = vec4(1.0f/2.2f, 1.0f/2.2f, 1.0f/2.2f, 1.0f/2.2f);

	#ifdef ES_30
		highp vec4 Albedo  =  SampleTexture2DLod(tex0, coords, 0.0);
		highp vec4 PBRData = SampleTexture2DLod(tex2, coords, 0.0);
		highp vec4 SpecularOcclusionData = SampleTexture2DLod(tex7, coords, 0.0);
		highp float specularFactor = max(Albedo.a, 0.0);

		Albedo.xyz = pow(Albedo.xyz, ToLineal.xyz);

		highp float metallic = PBRData.r;
		highp vec3 dielectricF0 = max(SpecularOcclusionData.rgb, vec3(0.0));
		highp float occlusion = clamp(SpecularOcclusionData.a, 0.0, 1.0);
		highp vec3 F0 = mix(dielectricF0 * specularFactor, Albedo.xyz, metallic);

		highp float depth = SampleTexture2DLod(tex4, coords, 0.0).r;
		highp vec3 emissive = SampleTexture2DLod(tex8, coords, 0.0).rgb;
	#else
		highp vec4 Albedo  =  texture2D(tex0,coords);
		highp vec4 PBRData = texture2D(tex2, coords);
		highp vec4 SpecularOcclusionData = texture2D(tex7, coords);
		highp float specularFactor = max(Albedo.a, 0.0);

		Albedo.xyz = pow(Albedo.xyz, ToLineal.xyz);

		highp float metallic = PBRData.r;
		highp vec3 dielectricF0 = max(SpecularOcclusionData.rgb, vec3(0.0));
		highp float occlusion = clamp(SpecularOcclusionData.a, 0.0, 1.0);
		highp vec3 F0 = mix(dielectricF0 * specularFactor, Albedo.xyz, metallic);

		highp float depth = texture2D(tex4, coords).r;
		highp vec3 emissive = texture2D(tex8, coords).rgb;
	#endif

		
	highp vec4 position = ReconstructPosition(ClipPos, depth);

	highp vec3 EyeDir = normalize(CameraPosition.xyz - position.xyz);

	int MatId = int(PBRData.a * 255.0 + 0.5);
	
	if(MatId == 0){
		// Sky: use PosCorner (view ray direction from VS) for cubemap sampling.
		highp vec3 skyDir = normalize(PosCorner.xyz);
		skyDir.x = -skyDir.x;
		skyDir.z = -skyDir.z;
		#ifdef ES_30
			mediump vec3 RefCol = texture( texEnv, skyDir ).xyz;
		#else
			mediump vec3 RefCol = textureCube( texEnv, skyDir ).xyz;
		#endif
			
		Final.xyz = RefCol.xyz * toogles.x;
	}else if(MatId > 0){

#if defined(ENABLE_SHADOWS) || defined(ENABLE_SSAO)
		#ifdef ES_30
		highp vec2 shadowAndAO = SampleTexture2DLod(tex5, coords, 0.0).rg;
		#else
		highp vec2 shadowAndAO = texture2D(tex5, coords).rg;
		#endif
		Shadow = shadowAndAO.r;
		ambientOcclusion = shadowAndAO.g;
#endif
		// The shadow map is the sun's: it gates directional lights only.
		highp float sunVisibility = Shadow * PBRData.g;

		#ifdef ES_30
			highp vec4 normalmap = SampleTexture2DLod(tex1, coords, 0.0);
			highp vec4 SheenData = SampleTexture2DLod(tex6, coords, 0.0);
		#else
			highp vec4 normalmap = texture2D(tex1,coords);
			highp vec4 SheenData = texture2D(tex6, coords);
		#endif	
		
		highp vec3 normal = normalmap.xyz*2.0 - 1.0;
		normal = normalize(normal);
		highp vec3 sheenColor = clamp(SheenData.rgb, 0.0, 1.0);
		highp float sheenRoughness = clamp(SheenData.a, 0.0, 1.0);
		highp float sheenStrength = Max3(sheenColor);
		bool hasSheenLUT = brightness.w > 0.5;
		
		#ifdef ES_30
			highp vec4 geoData = SampleTexture2DLod(tex3, coords, 0.0);
		#else
			highp vec4 geoData = texture2D(tex3, coords);
		#endif
		highp vec3 geoNormal = DecodeOctahedralNormal(geoData.xy);
		highp float lightmap = clamp(geoData.b, 0.0, 1.0);
		highp float packedMaterial = geoData.a;
		bool unlitMaterial = packedMaterial >= 0.5;
		highp float clearcoatRoughness = unlitMaterial ? (packedMaterial - 0.5) * 2.0 : packedMaterial * 2.0;
		clearcoatRoughness = clamp(clearcoatRoughness, 0.04, 1.0);
		highp float clearcoatFactor = clamp(PBRData.b, 0.0, 1.0);
		
		highp vec3 ReflectedVec = reflect(-EyeDir, normal.xyz);	
		ReflectedVec.y = ReflectedVec.y;
		ReflectedVec.x = -ReflectedVec.x;
		ReflectedVec.z = -ReflectedVec.z;

		highp float ratio = 1.0/1.52;
		highp vec3 R = refract(-EyeDir,normal.xyz,ratio);
		
		#ifdef ES_30
			 /*texture( texEnv, ReflectedVec ).xyz*/
		#else
			mediump vec3 RefleCol = textureCube( texEnv, ReflectedVec ).xyz;
		#endif		
		
		#ifdef ES_30
			mediump vec3 RefraCol = vec3(1.0,1.0,1.0) /*texture( texEnv, R ).xyz*/;
		#else
			mediump vec3 RefraCol = vec3(1.0,1.0,1.0) /*textureCube( texEnv, R ).xyz*/;
		#endif	

		highp float rough = normalmap.a;

		// Accumulate direct and indirect lighting separately
		highp vec3 directLight = vec3(0.0, 0.0, 0.0);

		highp int NumLights =  int(CameraInfo.w);
			for(highp int i=0;i<NumLights;i++){
				highp float lightType = LightPositions[i].w;
				highp float intensity = LightColors[i].w;

				if(lightType < 0.5) {
					// Directional light
					highp vec3 LightDir = normalize(-LightPositions[i].xyz);
					highp vec3 Half = normalize(EyeDir + LightDir);
					highp vec3 lightRadiance = LightColors[i].xyz * intensity;
					highp vec3 Diffuse = CalculateDiffuse(Albedo.xyz, normal, LightDir) * lightRadiance;
					highp vec3 SpecularRes = CalculateSpecular(F0, normal, EyeDir, Half, LightDir, rough) * lightRadiance;

					highp float VdotH = clamp(dot(EyeDir, Half), 0.0, 1.0);
					highp vec3 F = FresnelCalc(VdotH, F0);
					highp vec3 Kd = (vec3(1.0f, 1.0f, 1.0f) - F) * (1.0f - metallic);

					highp float NdotL = max(dot(normal, LightDir), 0.0);
					highp float NdotVLight = max(dot(normal, EyeDir), 0.0);
					highp float NdotH = max(dot(normal, Half), 0.0);
					highp float albedoSheenScaling = 1.0;
					highp vec3 sheenLight = vec3(0.0);
					if (hasSheenLUT && sheenStrength > 0.0) {
						albedoSheenScaling = min(1.0 - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness),
						                         1.0 - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness));
						sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, LightColors[i].xyz, intensity, NdotL, NdotVLight, NdotH);
					}
					highp vec3 layerLight = sheenLight + (SpecularRes.xyz + Kd * Diffuse) * albedoSheenScaling;
					if (clearcoatFactor > 0.001) {
						highp float clearcoatF = FresnelCalc(clamp(dot(normal, EyeDir), 0.0, 1.0), vec3(0.04)).x;
						highp float clearcoatWeight = clamp(clearcoatFactor * clearcoatF, 0.0, 1.0);
						highp vec3 clearcoatLight = CalculateClearcoat(normal, EyeDir, Half, LightDir, clearcoatRoughness) * lightRadiance;
						layerLight = mix(layerLight, clearcoatLight, clearcoatWeight);
					}
					directLight += layerLight * sunVisibility;
				} else {
					// Point light
					highp float Rad = LightRadius[i >> 2][i & 3];
					highp float dist = distance(LightPositions[i].xyz, position.xyz);
					highp float attenuation = RangeAttenuation(Rad * 2.0, dist);

					if(attenuation > 0.0)
					{
						highp vec3 LightDir = normalize(LightPositions[i].xyz - position.xyz);
						highp vec3 Half = normalize(EyeDir + LightDir);
						highp vec3 lightRadiance = LightColors[i].xyz * intensity * attenuation;
						highp vec3 Diffuse = CalculateDiffuse(Albedo.xyz, normal, LightDir) * lightRadiance;
						highp vec3 SpecularRes = CalculateSpecular(F0, normal, EyeDir, Half, LightDir, rough) * lightRadiance;

						highp float VdotH = clamp(dot(EyeDir, Half), 0.0, 1.0);
						highp vec3 F = FresnelCalc(VdotH, F0);
						highp vec3 Kd = (vec3(1.0f, 1.0f, 1.0f) - F) * (1.0f - metallic);

						highp float NdotL = max(dot(normal, LightDir), 0.0);
						highp float NdotVLight = max(dot(normal, EyeDir), 0.0);
						highp float NdotH = max(dot(normal, Half), 0.0);
						highp float albedoSheenScaling = 1.0;
						highp vec3 sheenLight = vec3(0.0);
						if (hasSheenLUT && sheenStrength > 0.0) {
							albedoSheenScaling = min(1.0 - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness),
							                         1.0 - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness));
							sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, LightColors[i].xyz, intensity, NdotL, NdotVLight, NdotH) * attenuation;
						}
						highp vec3 layerLight = sheenLight + (SpecularRes.xyz + Kd * Diffuse) * albedoSheenScaling;
						if (clearcoatFactor > 0.001) {
							highp float clearcoatF = FresnelCalc(clamp(dot(normal, EyeDir), 0.0, 1.0), vec3(0.04)).x;
							highp float clearcoatWeight = clamp(clearcoatFactor * clearcoatF, 0.0, 1.0);
							highp vec3 clearcoatLight = CalculateClearcoat(normal, EyeDir, Half, LightDir, clearcoatRoughness) * lightRadiance;
							layerLight = mix(layerLight, clearcoatLight, clearcoatWeight);
						}
						directLight += layerLight;
					}
				}
			}

		// Apply shadow only to direct lighting
		Final.xyz += directLight;

		// Indirect lighting (IBL + ambient) — NOT affected by shadow
			highp float iblMaxMip = max(toogles.w, 0.0);
			bool hasBrdfLUT = brightness.w > 0.5;
			highp float NdotV = max(dot(normal, EyeDir), 0.0);
			highp vec3 kSpecular = clamp( fresnelSchlickRoughness(NdotV, F0, rough) , 0.0 , 1.0 );
			highp vec3 kDiffuseEnv = (vec3(1.0) - kSpecular) * (1.0 - metallic);

			// Specular IBL: env reflection
			highp vec3 RefleCol2 = SampleCubeLod(texIBLSpecular, ReflectedVec, rough * iblMaxMip);
			highp float envAtten = (1.0 - rough) * (1.0 - rough);
			highp vec2 brdfSample = hasBrdfLUT ? SampleBRDFLUT(vec2(NdotV, rough)) : vec2(0.0);
			highp vec3 specularIBL = hasBrdfLUT ? IBLGGXFresnel(NdotV, rough, F0, brdfSample) : kSpecular * envAtten;
			highp vec3 indirectLight = RefleCol2 * specularIBL * toogles.z;

			// Diffuse IBL: approximate irradiance from env cubemap at high mip
			highp vec3 irradianceDir = normal;
			irradianceDir.x = -irradianceDir.x;
			irradianceDir.z = -irradianceDir.z;
			highp float diffuseMip = clamp(brightness.z, 0.0, iblMaxMip);
			highp vec3 irradiance = SampleCubeLod(texIBLDiffuse, irradianceDir, diffuseMip);
			indirectLight += irradiance * Albedo.xyz * kDiffuseEnv * toogles.z;
			indirectLight += Albedo.xyz * kDiffuseEnv * lightmap;

			// PBR: avoid adding a constant ambient floor term; rely on IBL + AO.
			if (hasSheenLUT && sheenStrength > 0.0) {
				highp float albedoSheenScaling = 1.0 - sheenStrength * AlbedoSheenScalingLUT(NdotV, sheenRoughness);
				highp vec3 sheenIBL = GetIBLRadianceCharlie(normal, EyeDir, sheenRoughness, sheenColor, iblMaxMip) * toogles.z;
				indirectLight = sheenIBL + indirectLight * albedoSheenScaling;
			}
			Final.xyz += indirectLight * occlusion * ambientOcclusion;
			if (clearcoatFactor > 0.001) {
				highp vec3 clearcoatSpec = SampleCubeLod(texIBLSpecular, ReflectedVec, clearcoatRoughness * iblMaxMip);
				highp float clearcoatAtten = hasBrdfLUT ? 1.0 : (1.0 - clearcoatRoughness) * (1.0 - clearcoatRoughness);
				highp vec3 clearcoatF = FresnelCalc(clamp(dot(normal, EyeDir), 0.0, 1.0), vec3(0.04));
				highp float clearcoatWeight = clamp(clearcoatFactor * max(clearcoatF.x, max(clearcoatF.y, clearcoatF.z)), 0.0, 1.0);
				Final.xyz = mix(Final.xyz, clearcoatSpec * clearcoatAtten * toogles.z, clearcoatWeight);
			}
			Final.xyz += emissive;
			if (unlitMaterial) {
				Final.xyz = Albedo.xyz + emissive;
			}

			//Final.xyz = vec3(rough, rough, rough);
	}
	
	#ifdef ES_30
		colorOut = Final;
	#else
		gl_FragColor = Final;
	#endif
	
}
#endif
#elif defined(CASCADE_DEBUG_PASS)
uniform mediump sampler2D tex0;
uniform highp mat4 ShadowViewProjection[6];
uniform highp vec4 ShadowSplitDepths[2];
uniform highp vec4 ShadowAtlasScaleBias[6];
uniform highp vec4 ShadowParams0;
uniform highp vec4 ShadowParams1;

highp float GetCascadeDebugSplit(int boundary) {
	if (boundary < 4) return ShadowSplitDepths[0][boundary];
	return ShadowSplitDepths[1][boundary - 4];
}

int GetCascadeDebugIndex(highp float viewDepth) {
	int viewCount = clamp(int(ShadowParams0.x), 1, 6);
	int result = 0;
	for (int boundary = 0; boundary < 5; ++boundary) {
		if (boundary < viewCount - 1 && viewDepth > GetCascadeDebugSplit(boundary))
			++result;
	}
	return min(result, viewCount - 1);
}

void main() {
	highp vec4 result = vec4(0.0);
	if (toogles.x >= 0.5) {
		highp vec2 coords = vecUVCoords;
		coords.y = 1.0 - coords.y;
		#ifdef ES_30
			highp float depth = texture(tex0, coords).r;
		#else
			highp float depth = texture2D(tex0, coords).r;
		#endif
		if (IsSceneDepthValid(depth)) {
			highp vec4 position = ReconstructPosition(ClipPos, depth);
			highp vec4 playerClip = WVPLight * position;
			if (playerClip.w > 0.0) {
				playerClip.xyz /= playerClip.w;
				if (abs(playerClip.x) <= 1.0 && abs(playerClip.y) <= 1.0 &&
					playerClip.z >= 0.0 && playerClip.z <= 1.0) {
					highp float viewDepth = (World * position).z;
					int cascade = GetCascadeDebugIndex(viewDepth);
					result = vec4(LightColors[cascade].xyz, clamp(toogles.y, 0.0, 1.0));
				}
			}
		}
	}
	#ifdef ES_30
		colorOut = result;
	#else
		gl_FragColor = result;
	#endif
}
#elif defined(SHADOW_COMP_PASS)
uniform highp sampler2D tex0;
#ifdef ENABLE_SHADOWS
#if defined OMNIDIRECTIONAL_SH
uniform mediump samplerCube tex1;
#else
uniform mediump sampler2D tex1;
#endif
uniform highp mat4 ShadowViewProjection[6];
uniform highp vec4 ShadowSplitDepths[2];
uniform highp vec4 ShadowAtlasScaleBias[6];
uniform highp vec4 ShadowParams0;  // x=viewCount, y=atlasWidth, z=atlasHeight, w=technique
uniform highp vec4 ShadowParams1;  // x=farDistance, y=blendFraction, z=shadowBias, w=shadowMin
#endif
#ifdef ENABLE_SSAO
uniform mediump sampler2D tex2; // Normals (geometric)
uniform mediump sampler2D tex3; // Noise
#endif

#ifdef ENABLE_SHADOWS
highp float GetShadowSplit(int boundary) {
	if (boundary < 4) return ShadowSplitDepths[0][boundary];
	return ShadowSplitDepths[1][boundary - 4];
}

int GetCascadeIndex(highp float viewDepth) {
	int viewCount = clamp(int(ShadowParams0.x), 1, 6);
	int result = 0;
	for (int boundary = 0; boundary < 5; ++boundary) {
		if (boundary < viewCount - 1 && viewDepth > GetShadowSplit(boundary))
			++result;
	}
	return min(result, viewCount - 1);
}

highp vec4 CalculateShadow(highp vec4 position, highp float viewDepth){
highp vec4 FShadow = vec4(1.0,1.0,1.0,1.0);

	#if defined OMNIDIRECTIONAL_SH
		const highp vec3 sampleOffsetDirections[20] = vec3[]
		(
		   vec3( 1,  1,  1), vec3( 1, -1,  1), vec3(-1, -1,  1), vec3(-1,  1,  1), 
		   vec3( 1,  1, -1), vec3( 1, -1, -1), vec3(-1, -1, -1), vec3(-1,  1, -1),
		   vec3( 1,  1,  0), vec3( 1, -1,  0), vec3(-1, -1,  0), vec3(-1,  1,  0),
		   vec3( 1,  0,  1), vec3(-1,  0,  1), vec3( 1,  0, -1), vec3(-1,  0, -1),
		   vec3( 0,  1,  1), vec3( 0, -1,  1), vec3( 0, -1, -1), vec3( 0,  1, -1)
		); 
		highp float diskRadius = 0.15; 
		highp vec4 new_positionV = WorldView* vec4(position.xyz, 1.0);
		highp vec3 fragToLight =  new_positionV.xyz - vec4(WorldView * vec4(LightCameraPosition.xyz,1.0)).xyz;
		highp float depthPos = length(fragToLight); 
		fragToLight =  position.xyz - LightCameraPosition.xyz;
		fragToLight.y = -fragToLight.y;
		highp float depthSM = 0.0;
		highp float shadowVal = 0.0;
		int samples = 20;
		for (highp int i = 0; i < samples; i += 1){
			highp vec3 nfragToLight =  fragToLight +  sampleOffsetDirections[i] * diskRadius; 
			depthSM = texture(tex1, nfragToLight ).r;
			depthSM = (1.0 - depthSM) * LightCameraInfo.y;
			if( depthPos - 0.055  > depthSM)
				shadowVal += 1.0;
		}
		shadowVal /= float(samples);
		shadowVal = 1.0 - shadowVal * (1.0 - toogles.x);
		FShadow = shadowVal*vec4(1.0,1.0,1.0,1.0);//texture(tex1, fragToLight ).rrrr;
	#else
	highp vec4 playerClip = WVPLight * position;
	if (playerClip.w <= 0.0)
		return FShadow;
	playerClip.xyz /= playerClip.w;
	if (abs(playerClip.x) > 1.0 || abs(playerClip.y) > 1.0 ||
		playerClip.z < 0.0 || playerClip.z > 1.0)
		return FShadow;

	int cascade = GetCascadeIndex(viewDepth);
	highp vec4 LightPos = ShadowViewProjection[cascade]*position;
	LightPos.xyz /= LightPos.w;
	highp vec2 SHTC = LightPos.xy*0.5 + 0.5;
	
	if(SHTC.x < 1.0 && SHTC.y < 1.0 && SHTC.x  > 0.0 && SHTC.y > 0.0 && LightPos.w > 0.0 && LightPos.z > 0.0 && LightPos.z < 1.0 ){
		highp vec2 atlasScale = ShadowAtlasScaleBias[cascade].xy;
		highp vec2 atlasBias = ShadowAtlasScaleBias[cascade].zw;
		atlasBias.y = 1.0 - atlasBias.y - atlasScale.y;
		highp vec2 atlasUV = SHTC * atlasScale + atlasBias;
		highp vec2 atlasTexel = vec2(1.0 / ShadowParams0.y, 1.0 / ShadowParams0.z);
		highp vec2 tileMin = atlasBias + 0.5 * atlasTexel;
		highp vec2 tileMax = atlasBias + atlasScale - 0.5 * atlasTexel;
		#if ENABLE_PCF
			highp float sum = 0.0;
			highp float x, y;
			highp float Total = 0.0;
			highp float Origin = brightness.x;			
			for (y = -Origin; y <= Origin; y += 1.0){
				for (x = -Origin; x <= Origin; x += 1.0){
					highp float Val_1;
					highp vec2 sampleUV = atlasUV + brightness.z * atlasTexel * vec2(x, y);
					if (sampleUV.x < tileMin.x || sampleUV.x > tileMax.x ||
					    sampleUV.y < tileMin.y || sampleUV.y > tileMax.y) {
						Val_1 = 0.0;
					} else {
						#ifdef ES_30
							highp float depthSM = texture(tex1, sampleUV).r;
						#else
							highp float depthSM = texture2D(tex1, sampleUV).r;
						#endif
						depthSM -= ShadowParams1.z;
						Val_1 = (LightPos.z < depthSM) ? 0.0 : 1.0;
					}
					Val_1 = Val_1 * (1.0 - ShadowParams1.w) + ShadowParams1.w;
					sum += Val_1;
					Total++;
				}
			}

			highp float shadowCoeff = sum / Total;
			FShadow = shadowCoeff*vec4(1.0,1.0,1.0,1.0);
			
		#else
			highp float depthSM;
			#ifdef ES_30
				highp float depthSM_1 = texture(tex1, atlasUV).r;
				depthSM = depthSM_1;
			#else
				highp float depthSM_1 = texture2D(tex1, atlasUV).r;
				depthSM = depthSM_1;
			#endif
			highp float depthPos = LightPos.z;
			if (depthPos < depthSM)
				FShadow = ShadowParams1.w*vec4(1.0,1.0,1.0,1.0);
		#endif
		
	}else{
		FShadow = ShadowParams1.w*vec4(1.0,1.0,1.0,1.0);
	}
	#endif
	return FShadow;
}
#endif

#ifdef ENABLE_SSAO
highp vec3 GetNormal(highp vec2 coords){
	#ifdef ES_30
		highp vec4 normalmap = texture(tex2,coords);
	#else
		highp vec4 normalmap = texture2D(tex2,coords);
	#endif	
		
	return DecodeOctahedralNormal(normalmap.xy);
}

highp float GetOcclusion(highp float depth,highp vec2 uv, highp vec4 position, highp vec3 normal){
	highp float Radius = LightPositions[0].y;
	
	highp vec2 Scale = vec2(LightPositions[0].z/brightness.w,LightPositions[0].w/brightness.w);
	
	#ifdef ES_30
		highp vec3 pVec = texture(tex3,Scale*uv).xyz*2.0 - 1.0;
	#else
		highp vec3 pVec = texture2D(tex3,Scale*uv).xyz*2.0 - 1.0;
	#endif

	highp vec3 tangent = normalize(pVec - normal * dot(pVec, normal));
    highp vec3 bitangent = cross(normal, tangent);
	highp mat3 tbn = mat3(tangent, bitangent, normal);
	
	highp float occlusion = 0.0;
	highp int KernelSize = int(LightPositions[0].x);
	for (int i = 0; i < KernelSize; ++i) {
	   highp vec3 Spheresample = tbn * LightPositions[i+1].xyz;
	   Spheresample = Spheresample * Radius + position.xyz;
	   highp vec4 SpheresampleV = WorldView * vec4(Spheresample, 1.0);
	      		
	   highp vec4 offset = Projection * vec4(Spheresample, 1.0);
	   offset.xy /= offset.w;
	   highp vec2 sampleClip = offset.xy;
	   offset.xy = offset.xy * 0.5 + 0.5;
	   if (offset.x < 0.0 || offset.x > 1.0 || offset.y < 0.0 || offset.y > 1.0)
	      continue;
	   
	   #ifdef ES_30
			highp float sampleDepth = texture(tex0,offset.xy).r;
	   #else
			highp float sampleDepth = texture2D(tex0,offset.xy).r;
	   #endif
	   if (!IsSceneDepthValid(sampleDepth))
	      continue;
	    
		highp vec4 new_position = ReconstructPosition(sampleClip, sampleDepth);
			
	  highp vec4 new_positionV = WorldView * vec4(new_position.xyz, 1.0);

			
      highp float rangeCheck = abs(SpheresampleV.z - new_positionV.z) < Radius ? 1.0 : 0.0;
	  occlusion += ((new_positionV.z < SpheresampleV.z ) ? 1.0 : 0.0) * rangeCheck;
	}
	
	occlusion = 1.0 - (occlusion / LightPositions[0].x);
	return occlusion;
}
#endif

void main(){
	// R = sun shadow (direct light only), G = SSAO (indirect light only).
	highp vec4 Fcolor = vec4(1.0,1.0,1.0,1.0);
	
	
	highp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;
	
	#ifdef ES_30
		highp float depth = texture(tex0,coords).r;
	#else
		highp float depth = texture2D(tex0,coords).r;
	#endif
	if (!IsSceneDepthValid(depth)) {
	#ifdef ES_30
		colorOut = Fcolor;
	#else
		gl_FragColor = Fcolor;
	#endif
		return;
	}
	
	highp vec4 position = ReconstructPosition(ClipPos, depth);

	#ifdef ENABLE_SHADOWS
		highp float viewDepth = (World * position).z;
		Fcolor.r = CalculateShadow(position, viewDepth).r;
	#endif

	#ifdef ENABLE_SSAO
		highp vec3 normal = GetNormal(coords);
		Fcolor.g = GetOcclusion(depth, coords.xy, position, normal);
	#endif

	
	#ifdef ES_30
		colorOut = Fcolor;
	#else
		gl_FragColor = Fcolor;
	#endif

}
#elif defined(VERTICAL_BLUR_PASS)
uniform mediump sampler2D tex0;
void main(){
	lowp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;
	
	mediump vec4 Sum = vec4(0.0,0.0,0.0,1.0);
	highp vec2 U = LightPositions[0].y / vec2(textureSize(tex0, 0));
	highp int KernelSize = int(LightPositions[0].x);
	highp float Origin = -(float(KernelSize)-1.0)/2.0;
	mediump vec2 Texcoords;
	for(mediump int i=0;i<KernelSize;i++){
		mediump float V = Origin + float(i);
		Texcoords.xy = vec2(coords.x ,coords.y + V*U.y);
		#ifdef ES_30
			Sum.xyz += LightPositions[i+1].x * textureLod( tex0, Texcoords.xy, 0.0 ).xyz;
		#else
			Sum.xyz += LightPositions[i+1].x * textureLod( tex0, Texcoords.xy, 0.0 ).xyz;
		#endif
	}

	#ifdef ES_30
		colorOut = Sum;
	#else
		gl_FragColor = Sum;
	#endif
}
#elif defined(HORIZONTAL_BLUR_PASS)
uniform mediump sampler2D tex0;
void main(){
	lowp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;
	
	mediump vec4 Sum = vec4(0.0,0.0,0.0,1.0);
	highp vec2 U = LightPositions[0].y / vec2(textureSize(tex0, 0));
	highp int KernelSize = int(LightPositions[0].x);
	highp float Origin = -(float(KernelSize)-1.0)/2.0;
	mediump vec2 Texcoords;
	for(mediump int i=0;i<KernelSize;i++){
		mediump float H = Origin + float(i);
		Texcoords.xy = vec2(coords.x + H*U.x ,coords.y );
		#ifdef ES_30
			Sum.xyz += LightPositions[i+1].x * textureLod( tex0, Texcoords.xy, 0.0 ).xyz;
		#else
			Sum.xyz += LightPositions[i+1].x * textureLod( tex0, Texcoords.xy, 0.0 ).xyz;
		#endif
	}
	
	#ifdef ES_30
		colorOut = Sum;
	#else
		gl_FragColor = Sum;
	#endif
}
#elif defined(ONE_PASS_BLUR)
uniform mediump sampler2D tex0;
void main(){
	lowp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;
	
	mediump vec4 Sum = vec4(0.0,0.0,0.0,1.0);
	highp vec2 U = LightPositions[0].y / vec2(textureSize(tex0, 0));
	highp int KernelSize = int(LightPositions[0].x);
	highp float Origin = -(float(KernelSize)-3.0)/2.0;
	mediump float H = Origin;
	mediump float V = Origin;
	mediump vec2 Texcoords;	
	for(mediump int i=1;i<(KernelSize-1);i++){		
		Texcoords.x = coords.x + H*U.x;
		V = float(Origin);
		for(mediump int j=1;j<(KernelSize-1);j++){
			Texcoords.y = coords.y + V*U.y;
			mediump float weight = roundTo(LightPositions[i+1].x*LightPositions[j+1].x,6.0);
			#ifdef ES_30
				Sum.xyz += weight * textureLod( tex0, Texcoords.xy, 0.0 ).xyz;
			#else
				Sum.xyz += weight * textureLod( tex0, Texcoords.xy, 0.0 ).xyz;
			#endif
			V++;
		}
		H++;
	}
	
	#ifdef ES_30
		colorOut = Sum;
	#else
		gl_FragColor = Sum;
	#endif
}
#elif defined(BRIGHT_PASS)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
void main(){
	highp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;

	highp vec3 color = texture(tex0, coords).rgb;
	highp float avgLuminance = exp(texture(tex1, vec2(0.5, 0.5)).r);

	avgLuminance = max(avgLuminance, 0.001f);
	highp float keyValue = 1.03f - (2.0f / (2.0f + log(avgLuminance + 1.0f) / log(10.0f)));
	highp float linearExposure = keyValue / avgLuminance;
	highp float exposureComp = LightPositions[0].y;
	highp float threshold = LightPositions[0].x;
	color = exp2(log2(max(linearExposure, 0.0001f)) + exposureComp - threshold) * color;

	highp float pixelLuminance = max(dot(color, vec3(0.299f, 0.587f, 0.114f)), 0.0001f);
	highp float whiteLevel = max(LightPositions[0].z, 0.001f);
	highp float toneMappedLuminance = pixelLuminance * (1.0f + pixelLuminance / (whiteLevel * whiteLevel)) / (1.0f + pixelLuminance);
	highp vec3 toneMapped = toneMappedLuminance * (color / pixelLuminance);

	#ifdef ES_30
		colorOut = vec4(toneMapped, 1.0f);
	#else
		gl_FragColor = vec4(toneMapped, 1.0f);
	#endif
}
#elif defined(ADAPT_LUMINANCE_PASS)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
highp float FullAverageLogLuminance() {
	highp float sumLogLum = 0.0;
	for (int y = 0; y < 8; ++y) {
		for (int x = 0; x < 8; ++x) {
			highp vec2 uv = (vec2(float(x), float(y)) + vec2(0.5)) * 0.125;
			highp vec3 color = textureLod(tex1, uv, 0.0).rgb;
			highp float luminance = max(dot(color, vec3(0.299, 0.587, 0.114)), 0.0001);
			sumLogLum += log(luminance);
		}
	}
	return sumLogLum / 64.0;
}
highp float RobustAverageLogLuminance() {
	const highp float minLogLum = -4.60517019; // log(0.01)
	const highp float maxLogLum =  2.77258872; // log(16.0)
	highp float sumLogLum = 0.0;
	highp float minSample =  1.0e20;
	highp float maxSample = -1.0e20;

	for (int y = 0; y < 8; ++y) {
		for (int x = 0; x < 8; ++x) {
			highp vec2 uv = (vec2(float(x), float(y)) + vec2(0.5)) * 0.125;
			highp vec3 color = textureLod(tex1, uv, 0.0).rgb;
			highp float luminance = max(dot(color, vec3(0.299, 0.587, 0.114)), 0.0001);
			highp float logLum = clamp(log(luminance), minLogLum, maxLogLum);
			sumLogLum += logLum;
			minSample = min(minSample, logLum);
			maxSample = max(maxSample, logLum);
		}
	}

	return (sumLogLum - minSample - maxSample) / 62.0;
}
void main(){
	highp int mode = int(LightPositions[1].z + 0.5);
	highp float currentLogLum = 0.0;
	if (mode == 0) {
		currentLogLum = FullAverageLogLuminance();
	} else {
		currentLogLum = RobustAverageLogLuminance();
	}
	highp float currentLum = max(exp(currentLogLum), 0.0001);
	if (mode != 0) {
		currentLum = clamp(currentLum, 0.05, 16.0);
	}
	highp float previousLum = max(exp(textureLod(tex0, vec2(0.5, 0.5), 0.0).r), 0.0001);
	highp float tau = max(LightPositions[1].x, 0.0);
	highp float dt = max(LightPositions[1].y, 0.0);
	highp float blend = clamp(1.0 - exp(-dt * tau), 0.0, 1.0);
	highp float adaptedLum = mix(previousLum, currentLum, blend);

	#ifdef ES_30
		colorOut = vec4(log(max(adaptedLum, 0.0001)), 1.0, 1.0, 1.0);
	#else
		gl_FragColor = vec4(log(max(adaptedLum, 0.0001)), 1.0, 1.0, 1.0);
	#endif
}
#elif defined(HDR_COMP_PASS)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
uniform mediump sampler2D tex2;
void main(){
 	highp vec2 uv = vecUVCoords;
 	uv.y = 1.0 - uv.y;
	highp vec3 hdrColor = texture(tex0, uv).rgb;
	highp float avgLuminance = exp(texture(tex2, vec2(0.5, 0.5)).r);

	avgLuminance = max(avgLuminance, 0.001f);
	highp float keyValue = 1.03f - (2.0f / (2.0 + log(avgLuminance + 1.0) / log(10.0)));
	highp float linearExposure = keyValue / avgLuminance;
	highp float exposureComp = LightPositions[0].y;
	highp vec3 color = exp2(log2(max(linearExposure, 0.0001f)) + exposureComp) * hdrColor;

	highp float pixelLuminance = max(dot(color, vec3(0.299f, 0.587f, 0.114f)), 0.0001f);
	highp float whiteLevel = max(LightPositions[0].z, 0.001f);
	highp float toneMappedLuminance = pixelLuminance * (1.0f + pixelLuminance / (whiteLevel * whiteLevel)) / (1.0f + pixelLuminance);
	highp vec3 toneMapped = toneMappedLuminance * (color / pixelLuminance);

	#ifdef ES_30
		colorOut = vec4(toneMapped + LightPositions[0].x * texture(tex1, uv).rgb, 1.0);
	#else
		gl_FragColor = vec4(toneMapped + LightPositions[0].x * texture2D(tex1, uv).rgb, 1.0);
	#endif
}



#elif defined(RAY_MARCH)
uniform highp sampler2D tex0;
uniform mediump sampler2D tex1;
//Get a random number
highp float rand2D(highp vec2 x) {
  return fract(sin(dot(x.xy,
    vec2(12.9898, 78.233)))*
    43758.5453123 *  (LightPositions[0].x*0.1)   );
}
//Generate noise
highp float noise2D( highp vec2 st) {
  highp vec2 i = floor(st);
  highp vec2 f = fract(st);
  highp float a = rand2D(i);
  highp float b = rand2D(i + vec2(1.0, 0.0));
  highp float c = rand2D(i + vec2(0.0, 1.0));
  highp float d = rand2D(i + vec2(1.0, 1.0));

  highp vec2 u = smoothstep(0.,1.,f);
  return mix(a, b, u.x) +
    (c - a)* u.y * (1.0 - u.x) +
    (d - b) * u.x * u.y;
}
bool
IntersectBox(highp vec3 rayO, highp vec3 rayDir, highp vec3 boxmin, highp vec3 boxmax, out highp float tnear,
  out highp float tfar)
{
  // compute intersection of ray with all six bbox planes
  highp vec3 invR = vec3(1.0,1.0,1.0) / rayDir.xyz;
  highp vec3 tbot = invR * (boxmin.xyz - rayO);
  highp vec3 ttop = invR * (boxmax.xyz - rayO);
  // re-order intersections to find smallest and largest on each axis
  highp vec3 tmin = min(ttop, tbot);
  highp vec3 tmax = max(ttop, tbot);
  // find the largest tmin and the smallest tmax
  highp vec2 t0 = max(tmin.xx, tmin.yz);
  tnear = max(t0.x, t0.y);
  t0 = min(tmax.xx, tmax.yz);
  tfar = min(t0.x, t0.y);
  // check for hit
  bool hit;
  if ((tnear > tfar))
    hit = false;
  else
    hit = true;
  return hit;
}
highp float distanceFunc(highp vec3 p)
{
  highp vec3 sc = vec3(0.5,0.5,0.5);
  highp float d = length(p - sc);
  return d;
}

highp vec4 shade(highp float d)
{
  if (d >= 0.0 && d < 0.3) return (mix(vec4(0, .5, 1, .2), vec4(0, 0, 0, 0), (d - 0.6) / 0.2));
  return vec4(0, 0, 0, 0);
}
highp vec4
Ball(highp vec3 x)
{
  highp float time = LightPositions[0].x;
  highp vec2 uv;
  uv.x = length(x.xz) / 1.42;
  uv.y = x.y;
  highp float d = distanceFunc(x);
  highp float noiseVal = noise2D(uv*40.0);
  d = d+cos(time*noiseVal)*0.1;
  d = d + sin(time * 2.0 )*0.2*noiseVal;
  highp vec4 rret = shade(d);
  return rret;
}
#define VOLUMEFUNC(x) Ball(x)
void main(){
  highp vec2 uv = vecUVCoords.xy;
  uv.y = 1.0 - uv.y;
  highp float depth = texture(tex0, uv).r;
	if (!IsSceneDepthValid(depth)) {
	#ifdef ES_30
		colorOut = vec4(0.0);
	#else
		gl_FragColor = vec4(0.0);
	#endif
		return;
	}
	highp vec4 position = ReconstructPosition(ClipPos, depth);


  const int steps = 64;
  highp vec4 ray = (position- CameraPosition);
  highp vec4 rayDir = normalize(ray);
  highp float rayLength = length(ray);

  highp float tnear;
  highp float tfar;
  highp vec3 boxMin = vec3(-2.0);
  highp vec3 boxMax = vec3(2.0);
  highp vec3 volPos = toogles.xyz;
  highp vec3 mulT = volPos ;
  boxMin += mulT;
  boxMax += mulT;
  highp float boxSize = boxMax.x - boxMin.x;
  bool hit = IntersectBox(CameraPosition.xyz,rayDir.xyz, boxMin, boxMax, tnear, tfar);
  if (!hit) discard;
  if (tfar < 0.0) discard;
  if (tnear > rayLength) discard;//UNCOMMENT
  if (tnear < 0.0) tnear = 0.0;

  highp vec4 intersectionNear =  CameraPosition + rayDir*tnear;
  highp vec4 intersectionFar =  CameraPosition + rayDir*tfar;

  //March
  highp vec4 c = vec4(0.0,0.0,0.0,0.0);
  highp vec4 step = (intersectionNear- intersectionFar) / vec4(float(steps) - 1.0);
  highp vec4 P = intersectionFar;
  for (int i = 0; i<steps; i++) {
    highp vec3 ppp = (P.xyz - boxMin) / boxSize; //0 - 1 normalized coords
    highp vec4 s = VOLUMEFUNC(ppp);
    c = s.a*s.rgba + (1.0 - s.a)*c; //TODO: Front to back
    P += step;
  }
   colorOut = c;
}

///////////
#elif defined(COC_PASS)
uniform highp sampler2D tex0;
// Depth the forward pass drew into (transparent surfaces such as the pool water are
// kept out of the GBuffer). Graphs without forward depth bind the opaque depth again.
uniform highp sampler2D tex1;
#ifdef ES_30
	//layout(location = 0) out highp vec4 colorOut;
	layout(location = 1) out highp vec4 colorOut_1;
#endif
// Nearest surface the camera sees. Reverse-Z, so the nearer depth is the larger.
highp float SampleCoCDepth(highp vec2 uv) {
#ifdef ES_30
	return max(textureLod(tex0, uv, 0.0).r, textureLod(tex1, uv, 0.0).r);
#else
	return max(texture2D(tex0, uv).r, texture2D(tex1, uv).r);
#endif
}
void main() {
    lowp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;
	highp float aperture = LightPositions[0].x;
	highp float focalLength = LightPositions[0].y;
	highp float z = SampleCoCDepth(coords);
	if (!IsSceneDepthValid(z)) {
	#ifdef ES_30
		colorOut = vec4(0.0);
		colorOut_1 = vec4(0.0);
	#else
		gl_FragData[0] = vec4(0.0);
		gl_FragData[1] = vec4(0.0);
	#endif
		return;
	}
	highp float depthFocus;
  #ifdef AUTO_FOCUS
	depthFocus = SampleCoCDepth(vec2(0.5, 0.5));// Auto Focus center
	if (LightPositions[1].z > 0.5 && !IsSceneDepthValid(depthFocus) && LightPositions[1].w > 0.0) {
		highp float bestDepth = 0.0;
		for (int focusY = -2; focusY <= 2; ++focusY) {
			for (int focusX = -2; focusX <= 2; ++focusX) {
				highp vec2 focusUV = clamp(vec2(0.5) +
					vec2(float(focusX), float(focusY)) * (LightPositions[1].w * 0.5), 0.0, 1.0);
				highp float candidate = SampleCoCDepth(focusUV);
				if (IsSceneDepthValid(candidate))
					bestDepth = max(bestDepth, candidate);
			}
		}
		depthFocus = bestDepth;
	}
  #else
    depthFocus = LightPositions[0].z;
  #endif
	if (!IsSceneDepthValid(depthFocus) && LightPositions[1].z <= 0.5)
		depthFocus = z;
	if (!IsSceneDepthValid(depthFocus)) {
	#ifdef ES_30
		colorOut = vec4(0.0);
		colorOut_1 = vec4(0.0);
	#else
		gl_FragData[0] = vec4(0.0);
		gl_FragData[1] = vec4(0.0);
	#endif
		return;
	}
	bool near = (z > depthFocus);
	highp float objectdistance = LinearizeDepth(z);
    highp float FocusPlane = LinearizeDepth(depthFocus);
	highp float CoC;
	if (LightPositions[1].z > 0.5) {
		highp float focusRange = max(LightPositions[1].x, 0.0);
		highp float focusFalloff = max(LightPositions[1].y, 0.0001);
		CoC = clamp((abs(objectdistance - FocusPlane) - focusRange) / focusFalloff, 0.0, 1.0) * LightPositions[0].w;
	} else {
		highp float denominator = objectdistance * (FocusPlane - focalLength);
		if (abs(denominator) <= 0.00001) {
	#ifdef ES_30
			colorOut = vec4(0.0);
			colorOut_1 = vec4(0.0);
	#else
			gl_FragData[0] = vec4(0.0);
			gl_FragData[1] = vec4(0.0);
	#endif
			return;
		}
		CoC = abs(aperture * (focalLength * (objectdistance - FocusPlane)) / denominator);
	}
	if (near) {
	#ifdef ES_30
		colorOut.r = clamp(CoC, 0.0, LightPositions[0].w);
		colorOut_1.r = 0.0;
	#else 
		gl_FragData[0].r = clamp(CoC, 0.0, LightPositions[0].w);
	    gl_FragData[1].r = 0.0;
	#endif
	}
	else {
	#ifdef ES_30
		colorOut_1.r = clamp(CoC, 0.0, LightPositions[0].w);
		colorOut.r = 0.0;
	#else 
		gl_FragData[1].r = clamp(CoC, 0.0, LightPositions[0].w);
		gl_FragData[0].r = 0.0;
	#endif
	}

}

#elif defined(COMBINE_COC_PASS)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
void main() {
  lowp vec2 coords = vecUVCoords;
  coords.y = 1.0 - coords.y;
  #ifdef ES_30
  highp float CoC0 = texture(tex0, coords).r;
  highp float CoC1 = texture(tex1, coords).r;
  #else
  highp float CoC0 = texture2D(tex0, coords).r;
  highp float CoC1 = texture2D(tex1, coords).r;
  #endif
	  highp float CoC = LightPositions[1].z > 0.5
		? max(CoC0, CoC1)
		: 2.0*max(CoC0, CoC1) - CoC0;

#ifdef ES_30
	colorOut.r = CoC;
#else
	gl_FragColor.r = CoC;
#endif
}

#elif defined(DOF_PASS)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
void main(){
  lowp vec2 coords = vecUVCoords;
  coords.y = 1.0 - coords.y;
  #ifdef ES_30
  highp float dofblur = texture(tex1, coords).r;
  highp vec4 color =  texture(tex0, coords);
  #else
  highp float dofblur = texture2D(tex1, coords).r;
  highp vec4 color =  texture2D(tex0, coords);
  #endif
	if (dofblur <= DEPTH_CLEAR_EPSILON) {
	#ifdef ES_30
	colorOut = color;
	#else
	gl_FragColor = color;
	#endif
	return;
	}
	highp vec4 sum = vec4(0.0);

  highp vec2 Offset = vec2( 1.0/LightPositions[0].z,1.0/LightPositions[0].w);
  highp float Tot = 0.0;
  highp float Samples_squared = LightPositions[0].y;
  for (highp float i = -Samples_squared; i <= Samples_squared; i++) {
    for (highp float j = -Samples_squared; j <= Samples_squared; j++) {
      lowp vec2  tcoord = coords + vec2(i,j) *Offset* dofblur;
	  #ifdef ES_30
		sum += texture(tex0, tcoord);
	  #else
		sum += texture2D(tex0, tcoord);
	  #endif
	  Tot++;
    }
  }
	  color = LightPositions[1].z > 0.5
		? sum / max(Tot, 1.0)
		: (color + sum) / max(Tot, 1.0);
  color.a = 1.0;

#ifdef ES_30
	colorOut = color;
#else
	gl_FragColor = color;
#endif
}
#elif defined(DOF_PASS_2)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
void main(){
lowp vec2 coords = vecUVCoords;
coords.y = 1.0 - coords.y;
#ifdef ES_30
highp float dofblur = texture(tex1, coords).r;
highp vec4 color =  texture(tex0, coords);
#else
highp float dofblur = texture2D(tex1, coords).r;
highp vec4 color =  texture2D(tex0, coords);
#endif
if (dofblur <= DEPTH_CLEAR_EPSILON) {
#ifdef ES_30
	colorOut = color;
#else
	gl_FragColor = color;
#endif
	return;
}

highp vec4 sum = vec4(0.0);
highp float Tot = 0.0;
highp float Samples_squared = LightPositions[0].x;
highp vec2 Offset = vec2( 1.0/LightPositions[0].z,1.0/LightPositions[0].w);
for (highp float i = -Samples_squared; i <= Samples_squared; i++) {
  for (highp float j = -Samples_squared; j <= Samples_squared; j++) {
    lowp vec2  tcoord = coords + vec2(i,j) *Offset* dofblur;
	#ifdef ES_30
		sum += texture(tex0, tcoord);
	#else
		sum += texture2D(tex0, tcoord);
	#endif
	Tot++;
  }
}
color = LightPositions[1].z > 0.5
	? sum / max(Tot, 1.0)
	: (color + sum) / max(Tot, 1.0);
color.a = 1.0;
#ifdef ES_30
	colorOut = color;
#else
	gl_FragColor = color;
#endif
}
//////////////
#elif defined(BACKBUFFER_PASS)
uniform mediump sampler2D tex0;
void main() {
  lowp vec2 coords = vecUVCoords;
  coords.y = 1.0 - coords.y;
  highp vec4 color = texture(tex0, coords.xy);
#ifdef ES_30
	colorOut = vec4(LinearToSRGB(color.rgb), color.a);
#else
	gl_FragColor = vec4(LinearToSRGB(color.rgb), color.a);
#endif
}

#elif defined(GOD_RAY_CALCULATION_PASS)
#define raysSamples 64
uniform mediump sampler2D tex0;
void main() {
  lowp vec2 uv = vecUVCoords.xy;
  uv.y = 1.0 - uv.y;
  const highp vec2 defaultPos = vec2(0.8, 0.4);
  const highp vec2 raysCenter = vec2(0.435, 0.59);
  const highp float raySize = 0.2;
  highp float scale = (1.0 - defaultPos.y) * raySize;
  const highp float accum = 1.0 / float(raysSamples);
  scale = mix(1.0, 1.0 - accum, scale);
  highp vec3 col = texture(tex0, uv).rgb;
  for (int i = 0; i < raysSamples; ++i) {
    uv = (uv - raysCenter) * scale + raysCenter;
    col += texture(tex0, uv).rgb;
  }
  highp vec3 rays =  col * vec3(accum,accum,accum);
  rays = pow(rays,  vec3(0.4545,0.4545,0.4545));
  rays = smoothstep(defaultPos.x, 1.0, rays);
	rays *= toogles.x;

  #ifdef ES_30
	colorOut = vec4(rays , 1.0);
#else
	gl_FragColor = vec4(rays , 1.0);
#endif

}

#elif defined(GOD_RAY_BLEND_PASS)
#define raysIntensity 0.25
#define raysSaturation 0.5
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
void main(){
  lowp vec2 uv = vecUVCoords.xy;
  uv.y = 1.0 - uv.y;
  highp vec3 col = texture(tex0, uv).rgb;
  highp vec3 rays = texture(tex1, uv).rgb;
  if (rays.x < 0.1 && rays.y < 0.1 && rays.z < 0.1){
	#ifdef ES_30
		colorOut = vec4(col , 1.0);
	#else
		gl_FragColor = vec4(col , 1.0);
	#endif
  }
  else {
	  highp vec3 colorWeights = vec3(0.299, 0.587, 0.114);
	  highp float tt = dot(rays, colorWeights);
	  rays = mix(vec3(tt,tt,tt), rays, raysSaturation);
	  rays = pow(rays, vec3(2.2,2.2,2.2));

	  col += rays * vec3(raysIntensity, raysIntensity, raysIntensity);
	  //col -= mix(vec3(0.0,0.0,0.0), vec3(1.0,1.0,1.0) - rays, raysIntensity);

	#ifdef ES_30
		colorOut = vec4(col , 1.0);
	#else
		gl_FragColor = vec4(col , 1.0);
	#endif
	}
}

#elif defined(LIGHT_RAY_MARCHING)
#define G_SCATTERING -0.2
#define PI 3.14159265359
highp float ComputeScattering(highp float lightDotView)
{
  highp float result = 1.0f - G_SCATTERING * G_SCATTERING;
  result /= (4.0f * PI * pow(1.0 + G_SCATTERING * G_SCATTERING - (2.0f * G_SCATTERING) *      lightDotView, 1.5));
  return result;
}
bool IntersectGodRaysBox(highp vec3 origin, highp vec3 direction, highp vec3 boxMin, highp vec3 boxMax, out highp float tNear, out highp float tFar)
{
  highp vec3 safeDirection = direction;
  safeDirection.x = abs(safeDirection.x) < 0.000001 ? (safeDirection.x < 0.0 ? -0.000001 : 0.000001) : safeDirection.x;
  safeDirection.y = abs(safeDirection.y) < 0.000001 ? (safeDirection.y < 0.0 ? -0.000001 : 0.000001) : safeDirection.y;
  safeDirection.z = abs(safeDirection.z) < 0.000001 ? (safeDirection.z < 0.0 ? -0.000001 : 0.000001) : safeDirection.z;
  highp vec3 t0 = (boxMin - origin) / safeDirection;
  highp vec3 t1 = (boxMax - origin) / safeDirection;
  highp vec3 tMin = min(t0, t1);
  highp vec3 tMax = max(t0, t1);
  tNear = max(max(tMin.x, tMin.y), tMin.z);
  tFar = min(min(tMax.x, tMax.y), tMax.z);
  return tFar >= max(tNear, 0.0);
}
uniform highp sampler2D tex0;
uniform mediump sampler2DShadow  tex1;
void main(){
  #ifndef ENABLE_GOD_RAYS
    #ifdef ES_30
      colorOut = vec4(0.0, 0.0, 0.0, 1.0);
    #else
      gl_FragColor = vec4(0.0, 0.0, 0.0, 1.0);
    #endif
    return;
  #endif
  const highp float ditherPattern[16] = float[]( 0.0f, 0.5f, 0.125f, 0.625f,0.75f, 0.22f, 0.875f, 0.375f,0.1875f, 0.6875f, 0.0625f, 0.5625, 0.9375f, 0.4375f, 0.8125f, 0.3125);
  highp vec2 uv = vecUVCoords.xy;
  uv.y = 1.0 - uv.y;
  highp float depth = texture(tex0, uv).r;
 if (!IsSceneDepthValid(depth)) {
	#ifdef ES_30
		colorOut = vec4(0.0, 0.0, 0.0, 1.0);
	#else
		gl_FragColor = vec4(0.0, 0.0, 0.0, 1.0);
	#endif
	return;
 }
 highp vec4 position = ReconstructPosition(ClipPos, depth);
 int steps = max(int(LightPositions[0].y), 2);
 highp vec4 ray = vec4(position - CameraPosition);
 highp vec4 rayDir = normalize(ray);
 highp float rayLength = length(ray);

 highp vec4 intersectionNear = CameraPosition;
 highp vec4 intersectionFar = position;
 if (LightPositions[1].w > 0.5) {
   highp vec3 volumeCenter = LightPositions[1].xyz;
   highp vec3 volumeHalfExtents = max(abs(LightPositions[2].xyz), vec3(0.001));
   highp float tNear;
   highp float tFar;
   if (!IntersectGodRaysBox(CameraPosition.xyz, rayDir.xyz, volumeCenter - volumeHalfExtents, volumeCenter + volumeHalfExtents, tNear, tFar)) {
     #ifdef ES_30
       colorOut = vec4(0.0, 0.0, 0.0, 1.0);
     #else
       gl_FragColor = vec4(0.0, 0.0, 0.0, 1.0);
     #endif
     return;
   }
   tNear = clamp(tNear, 0.0, rayLength);
   tFar = clamp(tFar, 0.0, rayLength);
   if (tFar <= tNear) {
     #ifdef ES_30
       colorOut = vec4(0.0, 0.0, 0.0, 1.0);
     #else
       gl_FragColor = vec4(0.0, 0.0, 0.0, 1.0);
     #endif
     return;
   }
   intersectionNear = CameraPosition + rayDir * tNear;
   intersectionFar = CameraPosition + rayDir * tFar;
 }

//March
 highp vec4 step = (intersectionNear - intersectionFar) / float(steps - 1);
 highp vec4 P = intersectionFar;
 //int xD = int(mod(position.x, 4.0));
 //int yD = int(mod(position.y, 4.0));
 //P += step * ditherPattern[xD + yD * 4];
 highp vec4 accumFog = vec4(0.0,0.0,0.0,0.0);

highp vec4 LightPos;
highp vec2 SHTC;
highp vec3 sunDir;
highp vec3 scattering;
const highp vec3 lightColor = vec3(0.9803, 0.8392, 0.6470);
highp vec3 sunLightDir = normalize(LightColors[0].xyz);
highp float shadowBias = max(toogles.w, 0.0);
for (int i = 0; i<steps; i++) {
	LightPos = WVPLight* P;
	LightPos.xyz /= LightPos.w;
  SHTC = LightPos.xy*0.5 + 0.5;

	if (SHTC.x < 1.0 && SHTC.y < 1.0 && SHTC.x  > 0.0 && SHTC.y > 0.0 && LightPos.z > 0.0 && LightPos.z < 1.0) {
		highp vec3 Coords_Final = vec3(SHTC.xy, LightPos.z + shadowBias);
		highp float Val_1 = texture(tex1, Coords_Final);
		if (Val_1 > 0.0) {
			sunDir = sunLightDir;
			scattering = lightColor * ComputeScattering(dot(rayDir.rgb, sunDir));
			accumFog.rgb += scattering ;
		}
  }
  P += step;
}
accumFog /= vec4(steps,steps,steps,steps);
accumFog = pow(accumFog,  vec4(0.4545,0.4545,0.4545,0.4545));
accumFog *= vec4(toogles.x, toogles.x, toogles.x, 1.0);

  #ifdef ES_30
	colorOut = vec4(accumFog.rgb, 1.0);
#else
	gl_FragColor = vec4(accumFog.rgb , 1.0);
#endif
}
#elif defined(LIGHT_ADD)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
void main() {
  lowp vec2 uv = vecUVCoords.xy;
  uv.y = 1.0 - uv.y;





  const highp float raysIntensity = 1.6;
  highp vec4 col = texture(tex1, uv.xy);
  highp vec4 vol = texture(tex0, uv.xy);
  vol.rgb = pow(vol.rgb, vec3(2.2, 2.2, 2.2));
  col += vol * vec4(raysIntensity, raysIntensity, raysIntensity, raysIntensity);
  //col -= lerp(vec4(0.0,0.0,0.0,0.0), vec4(1.0,1.0,1.0,1.0) - vol, raysIntensity);

    #ifdef ES_30
	colorOut = vec4(col.rgb , 1.0);
#else
	gl_FragColor = vec4(col.rgb , 1.0);
#endif
}





////////////////

#elif defined(FADE)
void main(){
	#ifdef ES_30
		colorOut = vec4( 0.0,0.0,0.0, brightness.x);
	#else
		gl_FragColor = vec4( 1.0,1.0,1.0, brightness.x);
	#endif
}
#elif defined(LENS_FLARE_SUN)
void main(){
	highp vec2 centered = vecUVCoords.xy * 2.0 - 1.0;
	highp float dist = length(centered);
	highp float core = 1.0 - smoothstep(0.0, 0.28, dist);
	highp float halo = 1.0 - smoothstep(0.0, 1.0, dist);
	highp float mask = clamp(core + halo * 0.35, 0.0, 1.0);
	highp vec3 color = vec3(1.0, 0.78, 0.42) * halo + vec3(1.0, 0.98, 0.86) * core;
	#ifdef ES_30
		colorOut = vec4(color * mask, clamp(brightness.x, 0.0, 1.0));
	#else
		gl_FragColor = vec4(color * mask, clamp(brightness.x, 0.0, 1.0));
	#endif
}
#elif defined(LENS_FLARE_GHOST)
uniform mediump sampler2D tex0;
void main(){
	lowp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;
	#ifdef ES_30
		highp vec4 tex = texture(tex0, coords);
	#else
		highp vec4 tex = texture2D(tex0, coords);
	#endif
	highp float alpha = clamp(tex.a, 0.0, 1.0);
	if (alpha <= 0.003) {
		discard;
	}
	#ifdef ES_30
		colorOut = vec4(clamp(tex.rgb, 0.0, 1.0) * alpha, clamp(brightness.x, 0.0, 1.0));
	#else
		gl_FragColor = vec4(clamp(tex.rgb, 0.0, 1.0) * alpha, clamp(brightness.x, 0.0, 1.0));
	#endif
}
#elif defined(PARTICLE_COMPOSITE)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
void main() {
  lowp vec2 uv = vecUVCoords.xy;
  uv.y = 1.0 - uv.y;

  highp vec4 scene = texture(tex1, uv.xy);
  highp vec4 particles = texture(tex0, uv.xy);
  highp float a = clamp(particles.a, 0.0, 1.0);
  highp vec3 rgb = particles.rgb * a + scene.rgb * (1.0 - a);
    #ifdef ES_30
	colorOut = vec4(rgb, max(scene.a, a));
#else
	gl_FragColor = vec4(rgb, max(scene.a, a));
#endif
}
#elif defined(FSQUAD_1_TEX)
uniform mediump sampler2D tex0;
void main(){
	lowp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;
	#ifdef ES_30
		colorOut = texture(tex0,coords);
	#else
		gl_FragColor = texture2D(tex0,coords);
	#endif
}
#elif defined(DEPTH_PRE_PASS)
void main(){
	#ifdef ES_30
		colorOut = vec4(0.0, 0.0, 0.0, 1.0);
	#else
		gl_FragColor = vec4(0.0, 0.0, 0.0, 1.0);
	#endif
}
#elif defined(FSQUAD_2_TEX)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
void main(){
	lowp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;

	#ifdef ES_30
		colorOut = texture(tex0,coords) + texture(tex1,coords);
	#else
		gl_FragColor = texture2D(tex0,coords) + texture2D(tex1,coords);
	#endif
}
#elif defined(FSQUAD_3_TEX)
uniform mediump sampler2D tex0;
uniform mediump sampler2D tex1;
uniform mediump sampler2D tex2;
void main(){
	lowp vec2 coords = vecUVCoords;
	coords.y = 1.0 - coords.y;

	#ifdef ES_30
		colorOut = vec4(texture(tex0, coords).rrr,1.0);
	#else
		gl_FragColor = vec4(texture2D(tex0,coords).rrr, 1.0);
	#endif
}
#else
void main(){
	#ifdef ES_30
		colorOut = vec4(1.0,0.0,1.0,1.0);
	#else
		gl_FragColor = vec4(1.0,0.0,1.0,1.0);
	#endif
}
#endif
