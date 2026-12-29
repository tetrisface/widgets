-- luacheck: globals gl GL Spring UnitDefs FeatureDefs Engine setmetatable error pcall tostring
-- Draws the recorded world in place of the live one.
--
-- The engine gives a widget no way to hide the units of other teams, so the stage takes them out of
-- the picture instead. It wipes them from the shadow map, and twice per frame it copies the screen
-- and later puts the copy back:
--
--   shadows of live units, drawShadows      (DrawShadowUnitsLua): the shadow map is wiped; the
--   trees, rocks, wrecks                    recorded units and features go into it
--   ground                 beforeDecals     (DrawPreDecals): selection marks under units stay away;
--                                           the bare ground is kept for the plates
--   decals, sky, lava,     copyWorld        (DrawWorldPreUnit): the dark plates the game draws under
--   ground plates                           live buildings and wrecks are painted over with the
--                                           bare ground
--   planned buildings,     copyWorldLate    (DrawUnitsPostDeferred): the picture with all that the
--   grass                                   game's widgets drew on the ground
--   live units, trees, rocks, wrecks, missiles, debris
--                          restoreWorld     (the first DrawAlphaUnitsLua): all of them are gone
--                          drawUnits        again, and the planned buildings of the live game; the
--                                           recorded units, trees, rocks and wrecks are drawn, on
--                                           ground plates of their own
--   water
--                          copyScene        (DrawWorldPreParticles)
--   live shots, unit icons, health bars, names
--                          restoreScene     (DrawScreenEffects): those are gone again,
--                          drawEffects      the recorded shots, orders, icons and bars are drawn
--
-- Units look as in the live game: a model at its true size, and from far away the game's own icon,
-- chosen and sized by the engine's rule. A widget cannot have the engine draw a unit that is
-- somewhere else now, or dead, so the models have a shader of their own.
--
-- A recorded unit is one instance of its model: pose A, pose B and the frames of both. The vertex
-- shader puts it on the line between them for the playhead, so a playing rewind uploads only the
-- units whose segment changed.

local Stage = {}
Stage.__index = Stage

local min, max, floor, huge = math.min, math.max, math.floor, math.huge

local GL_DEPTH_COMPONENT32 = 0x81A7
local DEPTH_COPY = { [2] = true, [4] = true, [7] = true } -- which of the screen copies hold depth
local SHAPE_BIT = 64 -- the stencil bit the game sets where it draws the shape of a planned building
-- The view hands over shots up to View.FLASH_FRAMES after their impact and orders up to
-- View.ORDER_FRAMES after they were given: nothing here may last longer than that.
local SHOT_FADE = 12 -- frames the line of a shot stays after its impact
local FLASH_FRAMES = 20 -- frames of the flash of an impact
local ORDER_FADE = 75 -- frames the line of an order stays: a group order is one line per unit, so they are faint and short

-- A shot or an order: one line from a place to a place, with the frames of its start and end.
local LINE_STEP = 16
local LINE_LAYOUT = {
	{ id = 1, name = 'from', size = 4 },
	{ id = 2, name = 'to', size = 4 },
	{ id = 3, name = 'shape', size = 4 },
	{ id = 4, name = 'colour', size = 4 },
}
local RIBBON_PARTS = 8 -- straight parts of a line, so it can follow the arc of a shell
local SHOT_WIDTH = { shell = 3, bomb = 3.5, bolt = 2, missile = 2.5, starburst = 3, beam = 3 } -- pixels
-- Colours of the order kinds the widget records, close to the game's own command colours.
local ORDER_COLOUR = {
	{ 0.5, 1, 0.5 }, -- move
	{ 0.5, 0.5, 1 }, -- fight
	{ 1, 0.25, 0.25 }, -- attack
	{ 0.35, 0.35, 1 }, -- patrol
	{ 1, 1, 1 }, -- build
	{ 0.35, 0.85, 1 }, -- guard, repair
	{ 1, 0.35, 1 }, -- reclaim, resurrect, capture
	{ 0.8, 0.8, 0.4 }, -- load, unload
}

local STEP = 36 -- values per instance
local INSTANCE_DATA = 11
local LAYOUT = {
	{ id = 6, name = 'poseA', size = 4 },
	{ id = 7, name = 'poseB', size = 4 },
	{ id = 8, name = 'frames', size = 4 },
	{ id = 9, name = 'params', size = 4 },
	{ id = 10, name = 'iconRect', size = 4 },
	{ id = INSTANCE_DATA, name = 'instData', type = GL.UNSIGNED_INT, size = 4 }, -- filled by the engine
	{ id = 12, name = 'plateRect', size = 4 },
	{ id = 13, name = 'plate', size = 4 },
	{ id = 14, name = 'more', size = 4 },
}

-- A ground plate of the live game: where it lies and how large it is.
local PATCH_STEP = 8
local PATCH_LAYOUT = {
	{ id = 1, name = 'at', size = 4 },
	{ id = 2, name = 'size', size = 4 },
}

-- What a batch can hold, and the engine's calls for it. A plan is a building in a builder's queue:
-- the view tells it like a unit that stands still, under an ID from PLAN_BASE on, which no unit has.
-- A tree is a feature the game draws with a shader of its own: it moves in the wind and has holes.
local PLAN_BASE = 32768
local UNIT = { name = 'unit', submit = 'AddUnitDefsToSubmission', fill = 'InstanceDataFromUnitDefIDs', textures = 'UnitShapeTextures' }
local PLAN = { name = 'plan', submit = 'AddUnitDefsToSubmission', fill = 'InstanceDataFromUnitDefIDs', textures = 'UnitShapeTextures' }
local FEATURE = { name = 'feature', feature = true, submit = 'AddFeatureDefsToSubmission', fill = 'InstanceDataFromFeatureDefIDs', textures = 'FeatureShapeTextures' }
local TREE = { name = 'tree', feature = true, submit = 'AddFeatureDefsToSubmission', fill = 'InstanceDataFromFeatureDefIDs', textures = 'FeatureShapeTextures' }

local RESTORE_VS = [[
#version 150 compatibility
out vec2 uv;
void main() {
	uv = gl_MultiTexCoord0.xy;
	gl_Position = vec4(gl_Vertex.xy, 0.0, 1.0);
}
]]

local RESTORE_FS = [[
#version 150 compatibility
uniform sampler2D colorTex;
uniform sampler2D depthTex;
in vec2 uv;
void main() {
	gl_FragColor = vec4(texture(colorTex, uv).rgb, 1.0);
	gl_FragDepth = texture(depthTex, uv).r;
}
]]

-- The game sharpens its picture after the world is drawn (gfx_cas.lua, its default path: robust
-- contrast adaptive sharpening with the grain shaping). The restore of the scene takes that away, so
-- the stage does the same to the picture it put back.
local SHARPEN_FS = [[
#version 150 compatibility
uniform sampler2D screenTex;
uniform ivec4 viewRect; // the last texel of the copy in z and w
uniform float strength; // 5 / (8 - 3 * sharpness)
void main() {
	ivec2 p = ivec2(gl_FragCoord.xy) - viewRect.xy;
	ivec2 lo = max(p - 1, ivec2(0));
	ivec2 hi = min(p + 1, viewRect.zw);
	vec3 b = texelFetch(screenTex, ivec2(p.x, lo.y), 0).rgb;
	vec3 d = texelFetch(screenTex, ivec2(lo.x, p.y), 0).rgb;
	vec3 e = texelFetch(screenTex, p, 0).rgb;
	vec3 f = texelFetch(screenTex, ivec2(hi.x, p.y), 0).rgb;
	vec3 h = texelFetch(screenTex, ivec2(p.x, hi.y), 0).rgb;

	vec3 mn4 = min(min(b, d), min(f, h));
	vec3 mx4 = max(max(b, d), max(f, h));
	vec3 hitMin = min(mn4, e) / (4.0 * mx4);
	vec3 hitMax = (1.0 - max(mx4, e)) / (4.0 * mn4 - 4.0);
	hitMin = mix(hitMin, vec3(1.0e4), equal(mx4, vec3(0.0)));
	hitMax = mix(hitMax, vec3(-1.0e4), equal(mn4, vec3(1.0)));
	vec3 lobeRGB = max(-hitMin, hitMax);
	float lobe = max(-0.1875, min(max(max(lobeRGB.r, lobeRGB.g), lobeRGB.b), 0.0));

	const vec3 lw = vec3(0.5, 1.0, 0.5);
	float bL = dot(b, lw), dL = dot(d, lw), eL = dot(e, lw), fL = dot(f, lw), hL = dot(h, lw);
	float mnL = min(min(bL, dL), min(min(fL, hL), eL));
	float mxL = max(max(bL, dL), max(max(fL, hL), eL));
	float grain = 1.0 - smoothstep(0.03137, 0.12549, mxL - mnL);
	float ampL = clamp(min(mnL, 2.0 - mxL) / max(mxL, 1.0e-5), 0.0, 1.0);
	lobe = max(lobe, mix(lobe, -0.2 * sqrt(ampL), grain));

	lobe *= strength;
	gl_FragColor = vec4((lobe * ((b + d) + (f + h)) + e) * (1.0 / (4.0 * lobe + 1.0)), 1.0);
}
]]

-- When a unit has an icon, and when it is nothing but its icon (CUnitDrawerData::
-- UpdateUnitIconStateScreen and CUnitDrawerGLSL::DrawUnitIconScreen in the engine).
local ICON_RULE = [[
uniform vec4 iconRule; // camera distance to the ground, distance where icons are full, where they vanish, half an icon in pixels

// The engine's model buffer leaves nine places for the values of an instance, so some hold two:
// the size of the icon with the size of the bars, and the height the type claims with the height of
// its model.
float iconOf(float both) {
	return floor(both) / 1024.0;
}

float barOf(float both) {
	return fract(both) * 8.0;
}

float heightOf(float both) {
	return floor(both);
}

float topOf(float both) {
	return fract(both) * 2048.0;
}

bool hasIcon(float size) {
	return size > 0.0 && iconRule.x / size >= iconRule.z;
}

bool isOnlyIcon(vec4 centre, float size, float radius, float built) {
	float radiusPixels = radius * cameraProj[0][0] / centre.w * viewGeometry.x * 0.5;
	return built > 0.995 && hasIcon(size) && iconRule.x / size > iconRule.y && radiusPixels < iconRule.w * size * 0.9;
}
]]

-- The three directions of an object that leans: its heading, turned the short way from straight up
-- to its up direction, as the engine does it (CSolidObject::UpdateDirVectors).
local LEAN = [[
// x and z of an up direction, from the one number that holds both.
vec2 leanOf(float both) {
	return vec2(floor(both / 4096.0), mod(both, 4096.0)) / 4095.0 * 2.0 - 1.0;
}

mat3 leaned(mat3 facing, vec2 over) { // x and z of the up direction
	float off = dot(over, over);
	if (off < 0.000001) {
		return facing;
	}
	vec3 up = vec3(over.x, sqrt(max(1.0 - off, 0.0)), over.y);
	vec3 front = facing[2] - dot(facing[2], up) * (up + vec3(0.0, 1.0, 0.0)) / (1.0 + up.y);
	return mat3(cross(up, front), up, front);
}
]]

local UNIT_VS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shader_storage_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 10000
//__DEFINES__

layout (location = 0) in vec3 pos;
layout (location = 1) in vec3 normal;
layout (location = 2) in vec3 T;
layout (location = 3) in vec3 B;
layout (location = 4) in vec4 uv;
layout (location = 5) in uvec2 bonesInfo;
#define pieceIndex (bonesInfo.x & 0x000000FFu)

layout (location = 6) in vec4 poseA; // x, y, z, heading in radians
layout (location = 7) in vec4 poseB;
layout (location = 8) in vec4 frames; // frame of pose A, frame of pose B, size of the icon (0: none) with the size of the bars, radius of the unit; of a feature: 0, 0, 0, its size
layout (location = 9) in vec4 params; // team, health, build progress, height of the unit with the height of its model
layout (location = 11) in uvec4 instData;
layout (location = 13) in vec4 plate; // w: a tenth of the ID of the unit or the feature
layout (location = 14) in vec4 more; // y: the pose, as the number of its first piece, 0: the pose of the model file, below 0: the first frame of a walk; z: elmos walked before pose A; x and w: how it leans at pose A and at pose B

uniform float playhead;
uniform float wind; // 1: the model moves in the wind, as a tree
#ifdef FEATURE
	uniform vec2 fade; // from the camera: where the game starts to make a feature smaller, and where it is gone
#endif
#ifdef GAME_LOOK
	uniform int bitOptions; // of the game's shader: bit 3 shade per vertex, bit 4 lights that flash
#endif

//__ENGINEUNIFORMBUFFERDEFS__
//__ICONRULE__
//__LEAN__

#if USEQUATERNIONS == 0
	layout(std140, binding = 0) buffer MatrixBuffer {
		mat4 mat[];
	};
#else
	//__QUATERNIONDEFS__
#endif

// The poses of units at work: 3 rows of a matrix per piece.
layout(std430, binding = 7) readonly buffer PoseBuffer {
	vec4 poseRows[];
};

// The wind in a tree, as the game moves it (DoWindVertexMove in modelmaterials_gl4/templates/cus_gl4.vert.glsl).
vec3 hash31(float p) {
	vec3 p3 = fract(vec3(p) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yzx + 19.19);
	return fract((p3.xxy + p3.yzz) * p3.zyx);
}

vec2 gust(float period) {
	return sin(vec2(0.0, 1.56) + period * 5.0) * 10.0;
}

void sway(inout vec3 p, float id) {
	float simFrame = timeInfo.x + timeInfo.w;
	float slow = simFrame * 0.001333;
	vec2 blows = mix(gust(floor(slow)), gust(floor(slow) + 1.0), smoothstep(0.0, 1.0, fract(slow)));
	vec3 own = clamp(fract(16.0 * hash31(id)), 0.4, 1.0);
	float simTime = 0.02 * simFrame;
	vec4 waves = vec4(simTime * own.x + p.x, simTime * own.z / 3.0 + own.x, simTime + p.z, 0.0);
	vec4 tri = abs(fract(waves + 0.5) * 2.0 - 1.0);
	waves = tri * tri * (3.0 - 2.0 * tri);
	float limit = clamp((p.x * p.z * p.y) / 3000.0, 0.0, 0.2);
	float bend = waves.y * clamp(p.y / 30.0, 0.05, 0.2);
	p += waves.z * limit * clamp(abs(blows.x) + abs(blows.y), 1.2, 1.7);
	p.xz += waves.x * limit + bend * blows;
}

#ifdef GAME_LOOK
	// What the game's own fragment shader for units reads (modelmaterials_gl4/templates/cus_gl4.frag.glsl).
	out Data {
		vec4 pieceVertexPosOrig; // w: height in the model as a share of the unit's height
		vec4 worldVertexPos; // w: time of a cloak, 0 for none
		vec3 worldTangent_VS;
		vec3 worldNormal_VS;
		vec4 uvCoords; // z: ID of the unit or the feature, w: marks of a jammed or self-destructing unit
		flat vec4 teamCol; // a: how much it is selected
		vec4 shadowVertexPos; // w: build progress, -1 when built
		vec4 aoterm_fogFactor_selfIllumMod_healthFraction;
	};
#else
	out vec2 vUv;
	out vec3 vNormal;
	out vec3 vTeam;
	out vec2 vBuild; // height of the vertex as a share of the unit's height, build progress
	out vec3 vFromLight; // the place in the shadow map
#endif

void main() {
	float t = clamp((playhead - frames.x) / max(frames.y - frames.x, 0.0001), 0.0, 1.0);
	vec3 place = mix(poseA.xyz, poseB.xyz, t);
	float turn = mod(poseB.w - poseA.w + 3.14159265, 6.2831853) - 3.14159265;
	// A tank on a slope, a plane in a turn, a wreck on a hillside: it leans as the game had it.
	mat3 facing = leaned(rotation3dY(poseA.w + turn * t), mix(leanOf(more.x), leanOf(more.w), t));

	if (isOnlyIcon(cameraViewProj * vec4(place, 1.0), iconOf(frames.z), frames.w, params.z)) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		return;
	}
	float id = floor(plate.w * 10.0 + 0.5);
	vec3 piecePos = pos;
	#ifdef FEATURE
		// A far feature gets smaller until it is gone (the feature fade of the game's shader). One that
		// is smaller casts no shadow in the game (CFeatureDrawerData::UpdateObjectDrawFlags, and the
		// unit shader gadget takes fading features out of its shadow pass).
		float away = distance(cameraViewInv[3].xyz, place);
		#ifdef SHADOW
			float left = away < fade.x ? 1.0 : 0.0;
		#else
			float left = away > fade.y ? 0.0 : clamp(1.0 - (away * away - fade.x * fade.x) / max(fade.y * fade.y - fade.x * fade.x, 1.0), 0.0, 1.0);
		#endif
		if (left <= 0.0) {
			gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
			return;
		}
		piecePos *= frames.w * left;
	#endif
	vec3 still = piecePos; // before the wind
	if (wind > 0.5) {
		sway(piecePos, id);
	}

	uint baseIndex = instData.x;
	#if USEQUATERNIONS == 0
		mat4 pieceMatrix = mat[baseIndex + pieceIndex];
		vec3 local = (pieceMatrix * vec4(piecePos, 1.0)).xyz;
		vec3 localNormal = mat3(pieceMatrix) * normal;
		vec3 localTangent = mat3(pieceMatrix) * T;
	#else
		Transform pieceTransform = GetStaticPieceModelTransform(baseIndex, pieceIndex);
		vec3 local = ApplyTransform(pieceTransform, vec4(piecePos, 1.0)).xyz;
		vec3 localNormal = ApplyTransform(pieceTransform, vec4(normal, 0.0)).xyz;
		vec3 localTangent = ApplyTransform(pieceTransform, vec4(T, 0.0)).xyz;
	#endif
	int team = int(params.x + 0.5);
	int pose = int(abs(more.y) + 0.5);
	bool walks = more.y < -0.5;
	float stretch = distance(poseA.xz, poseB.xz);
	// A unit that stands has the pose of its model file, also when its type has a walk.
	if (walks && (playhead > frames.y || stretch <= 0.1 * max(frames.y - frames.x, 1.0))) {
		pose = 0;
	}
	if (pose > 0) {
		int row = (pose - 1 + int(pieceIndex)) * 3;
		mat3x4 rows = mat3x4(poseRows[row], poseRows[row + 1], poseRows[row + 2]);
		if (walks) {
			// A walk: the piece before its first frame holds the frames of a cycle, the pieces of the
			// model and the elmos a cycle carries the unit. The unit is as far into a cycle as its way
			// says, so its feet do not slide, and each unit is at a step of its own.
			vec4 cycle = poseRows[(pose - 2) * 3];
			int count = int(cycle.x + 0.5);
			float phase = fract((more.z + t * stretch) / cycle.z + id * 0.618) * cycle.x;
			int width = int(cycle.y + 0.5) * 3;
			int a = row + min(int(phase), count - 1) * width;
			int b = row + (min(int(phase), count - 1) + 1) % count * width;
			rows = mat3x4(mix(poseRows[a], poseRows[b], fract(phase)), mix(poseRows[a + 1], poseRows[b + 1], fract(phase)), mix(poseRows[a + 2], poseRows[b + 2], fract(phase)));
		}
		local = vec4(piecePos, 1.0) * rows;
		localNormal = vec4(normal, 0.0) * rows;
		localTangent = vec4(T, 0.0) * rows;
	}

	vec4 world = vec4(facing * local + place, 1.0);
	#if defined(GAME_LOOK)
		// As the game's vertex shader for units fills it (cus_gl4.vert.glsl), for a unit that is not
		// cloaked, jammed or selected.
		pieceVertexPosOrig = vec4(still, local.y / max(topOf(params.w), 1.0));
		worldVertexPos = vec4(world.xyz, 0.0);
		worldTangent_VS = facing * localTangent;
		worldNormal_VS = facing * localNormal;
		uvCoords = vec4(uv.xy, id, 0.0);
		// A feature of no team has no colour of its own.
		teamCol = vec4(params.x < -0.5 ? vec3(0.0) : teamColor[team].rgb, 0.0);
		shadowVertexPos = vec4((shadowView * world).xyz + vec3(0.5, 0.5, 0.0), params.z > 0.995 ? -1.0 : params.z);
		aoterm_fogFactor_selfIllumMod_healthFraction = vec4(
			(bitOptions & 8) != 0 ? clamp(fract(uv.x * 16384.0), 0.1, 1.0) : 1.0,
			clamp((fogParams.y - length((cameraView * world).xyz)) * fogParams.w, 0.0, 1.0),
			(bitOptions & 16) != 0 ? max(-0.2, sin(timeInfo.z * 2.0 + plate.w)) + 0.2 : 1.0,
			// A unit under construction is not damaged: its health goes with its progress.
			params.z > 0.995 ? params.y : clamp(params.y / max(params.z, 0.004), 0.0, 1.0));
		gl_Position = cameraViewProj * world;
	#elif defined(SHADOW)
		vUv = uv.xy;
		// As the game's unit shader writes a shadow (modelmaterials_gl4/templates/cus_gl4.vert.glsl).
		vec4 fromLight = shadowView * world;
		float bias = clamp(5e-5 * tan(acos(clamp(normal.z, 0.0, 1.0))), 0.0, 25e-5);
		fromLight.xy += vec2(0.5);
		fromLight.z += bias;
		gl_Position = shadowProj * fromLight;
	#else
		vUv = uv.xy;
		vNormal = facing * localNormal;
		vTeam = params.x < -0.5 ? vec3(0.0) : teamColor[team].rgb;
		vBuild = vec2(local.y / max(topOf(params.w), 8.0), params.z);
		vFromLight = (shadowView * world).xyz + vec3(0.5, 0.5, 0.0);
		gl_Position = cameraViewProj * world;
	#endif
}
]]

-- The shadow map takes the depth only. Leaves and nets have holes, as in the picture. In the shadow
-- pass the engine binds the second texture of a model to unit 0 (CModelDrawerHelperS3O::BindShadowTex).
local SHADOW_FS = [[
#version 420
uniform sampler2D tex2;
in vec2 vUv;
void main() {
	if (texture(tex2, vUv).a < 0.5) discard;
}
]]

local UNIT_FS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 20000
//__DEFINES__

uniform sampler2D tex1;
uniform sampler2D tex2;
uniform sampler2DShadow shadowTex;
uniform float shadowed; // 1 when the game draws shadows

//__ENGINEUNIFORMBUFFERDEFS__

in vec2 vUv;
in vec3 vNormal;
in vec3 vTeam;
in vec2 vBuild;
in vec3 vFromLight;

out vec4 fragColor;

void main() {
	vec4 colour = texture(tex1, vUv);
	vec4 extra = texture(tex2, vUv);
	if (extra.a < 0.5) discard;
	#ifdef FEATURE
		vec3 base = colour.rgb;
	#else
		vec3 base = mix(colour.rgb, vTeam, colour.a);
	#endif
	float light = max(dot(normalize(vNormal), sunDir.xyz), 0.0);
	if (shadowed > 0.5) {
		// As the game's unit shader reads a shadow (GetShadowPCFRandom in cus_gl4.frag.glsl).
		float texel = 0.5 / textureSize(shadowTex, 0).x;
		float bias = clamp(texel * tan(acos(min(light, 1.0))), 0.0, 5.0 * texel);
		light *= mix(1.0, texture(shadowTex, vec3(vFromLight.xy, vFromLight.z - bias)), shadowDensity.y);
	}
	vec3 lit = base * (sunAmbientModel.rgb + sunDiffuseModel.rgb * light) + base * extra.r;
	if (vBuild.y < 0.999) {
		// Under construction: the part that is built is solid, the rest is every second pixel in the
		// colour of its team.
		if (vBuild.x > vBuild.y) {
			if (mod(floor(gl_FragCoord.x) + floor(gl_FragCoord.y), 2.0) < 0.5) discard;
			lit = vTeam * 0.85;
		} else {
			lit = mix(lit, vTeam, 0.3);
		}
	}
	fragColor = vec4(lit, 1.0);
}
]]

-- A planned building as the game draws it (gfx_DrawUnitShape_GL4.lua, called by Show Builder Queue):
-- its colours without light, a quarter there.
local PLAN_FS = [[
#version 420
uniform sampler2D tex1;
uniform sampler2D tex2;
in vec2 vUv;
in vec3 vTeam;
out vec4 fragColor;
void main() {
	vec4 colour = texture(tex1, vUv);
	vec4 extra = texture(tex2, vUv);
	colour += colour * extra.r;
	fragColor = vec4(mix(colour.rgb, vTeam, colour.a * extra.a), 0.24);
}
]]

-- A bar over a unit that is damaged or under construction. It uses the instances of the unit models.
local BAR_VS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 30000

layout (location = 0) in vec2 corner; // -1 to 1
layout (location = 6) in vec4 poseA;
layout (location = 7) in vec4 poseB;
layout (location = 8) in vec4 frames; // frame of pose A, frame of pose B, size of the icon (0: none), radius of the unit
layout (location = 9) in vec4 params; // team, health, build progress, height of the unit

uniform float playhead;

//__ENGINEUNIFORMBUFFERDEFS__
//__ICONRULE__

out vec2 vCorner;
out vec4 vFill; // colour of the filled part
out float vValue;

void main() {
	bool building = params.z < 0.995;
	if ((!building && params.y > 0.995) || hasIcon(iconOf(frames.z))) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		return;
	}
	float t = clamp((playhead - frames.x) / max(frames.y - frames.x, 0.0001), 0.0, 1.0);
	vec3 place = mix(poseA.xyz, poseB.xyz, t);
	vec4 centre = cameraViewProj * vec4(place + vec3(0.0, max(heightOf(params.w), 8.0) * 1.25 + 6.0, 0.0), 1.0);
	// 44 by 5 pixels at any distance
	centre.xy += corner * vec2(22.0, 2.5) / viewGeometry.xy * 2.0 * centre.w;
	gl_Position = centre;
	vCorner = corner;
	vValue = building ? params.z : params.y;
	vFill = building ? vec4(0.85, 0.85, 0.9, 1.0) : vec4(mix(vec3(1.0, 0.15, 0.1), vec3(0.2, 0.95, 0.25), params.y), 1.0);
}
]]

local BAR_FS = [[
#version 420
in vec2 vCorner;
in vec4 vFill;
in float vValue;
out vec4 fragColor;
void main() {
	if (abs(vCorner.y) > 0.6 || abs(vCorner.x) > 0.955) {
		fragColor = vec4(0.0, 0.0, 0.0, 0.85);
	} else if (vCorner.x * 0.5 + 0.5 <= vValue) {
		fragColor = vFill;
	} else {
		fragColor = vec4(0.08, 0.08, 0.08, 0.7);
	}
}
]]

-- The bars as the game draws them (gui_healthbars_gl4.lua): this vertex shader tells the game's own
-- geometry shader where a bar is, what it shows and how much of it is there.
local GAME_BAR_VS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 31000

layout (location = 6) in vec4 poseA;
layout (location = 7) in vec4 poseB;
layout (location = 8) in vec4 frames;
layout (location = 9) in vec4 params; // team, health, build progress, height of the unit

uniform float playhead;
uniform vec3 bar; // 0: health, 1: construction; the player's bar size; 1 when the size goes by the type of unit
uniform float cameraDistanceMultGlyph; // the numbers go away this much nearer than the bars

//__ENGINEUNIFORMBUFFERDEFS__
//__DEFINES__
//__ICONRULE__

// What the game's geometry shader for bars reads (LuaUI/Shaders/HealthbarsGL4.geom.glsl).
out DataVS {
	uint v_numvertices; // 0: no bar
	vec4 v_mincolor;
	vec4 v_maxcolor;
	vec4 v_centerpos;
	vec4 v_parameters; // value, how much the bar is there, how much its number is, the place of its sign in the texture
	vec2 v_sizemodifiers;
	uvec4 v_bartype_index_ssboloc; // the kind of bar as bits, its row over the unit, where the game reads its value
};

float shown(float away) {
	return 1.0 - clamp((clamp(away, BARFADESTART, BARFADEEND) - BARFADESTART) / (BARFADEEND - BARFADESTART), 0.0, 1.0);
}

void main() {
	float t = clamp((playhead - frames.x) / max(frames.y - frames.x, 0.0001), 0.0, 1.0);
	vec3 place = mix(poseA.xyz, poseB.xyz, t);
	float size = (bar.z > 0.5 ? barOf(frames.z) : 1.0) * bar.y; // the game has a size for the bars of each type
	bool building = params.z < 0.995;
	gl_Position = cameraViewProj * vec4(place, 1.0);
	bool outside = any(lessThan(gl_Position.xyz, -gl_Position.www * CLIPTOLERANCE)) || any(greaterThan(gl_Position.xyz, gl_Position.www * CLIPTOLERANCE));
	v_numvertices = outside ? 0u : 4u;
	v_centerpos = vec4(place + vec3(0.0, HEIGHTOFFSET + heightOf(params.w) + 24.0 * size, 0.0), 1.0);
	v_sizemodifiers = vec2(size, 0.0);
	float away = distance(cameraViewInv[3].xyz, place);
	if (bar.x < 0.5) {
		// Health, from red to green. Not for a unit whose health goes with its construction.
		v_parameters = vec4(params.y, shown(away), shown(away * cameraDistanceMultGlyph), 0.0625);
		v_mincolor = vec4(1.0, 0.0, 0.0, 1.0);
		v_maxcolor = vec4(0.0, 1.0, 0.0, 1.0);
		v_bartype_index_ssboloc = uvec4(132u, 0u, 32u, 0u);
		if (building && abs(params.z - params.y) < 0.03) v_numvertices = 0u;
	} else {
		// Construction, in white, under the health bar.
		v_parameters = vec4(params.z, shown(away), shown(away * cameraDistanceMultGlyph), 0.9375);
		v_mincolor = vec4(1.0);
		v_maxcolor = vec4(1.0);
		v_bartype_index_ssboloc = uvec4(7u, 1u, 0u, 0u);
		if (!building) v_numvertices = 0u;
	}
}
]]

-- The icon of a unit, from the engine's own icon texture.
local ICON_VS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 35000

layout (location = 0) in vec2 corner; // -1 to 1
layout (location = 6) in vec4 poseA;
layout (location = 7) in vec4 poseB;
layout (location = 8) in vec4 frames;
layout (location = 9) in vec4 params;
layout (location = 10) in vec4 iconRect; // left, top, right, bottom in the icon texture

uniform float playhead;

//__ENGINEUNIFORMBUFFERDEFS__
//__ICONRULE__

out vec2 vUv;
out vec3 vTeam;

void main() {
	if (!hasIcon(iconOf(frames.z))) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		return;
	}
	float t = clamp((playhead - frames.x) / max(frames.y - frames.x, 0.0001), 0.0, 1.0);
	vec4 centre = cameraViewProj * vec4(mix(poseA.xyz, poseB.xyz, t) + vec3(0.0, heightOf(params.w) * 0.5, 0.0), 1.0);
	centre.xy += corner * iconRule.w * iconOf(frames.z) / viewGeometry.xy * 2.0 * centre.w;
	gl_Position = centre;
	vUv = mix(iconRect.xw, iconRect.zy, corner * 0.5 + 0.5);
	vTeam = teamColor[int(params.x + 0.5) % 256].rgb;
}
]]

local ICON_FS = [[
#version 420
uniform sampler2D icons;
in vec2 vUv;
in vec3 vTeam;
out vec4 fragColor;
void main() {
	vec4 icon = texture(icons, vUv);
	if (icon.a <= 0.05) discard;
	fragColor = vec4(icon.rgb * vTeam, icon.a);
}
]]

-- The dark plate the game draws on the ground under a building (gui_ground_ao_plates_gl4.lua and
-- DrawPrimitiveAtUnit): the same quad, the same place in the same texture, the same glow.
local PLATE_VS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 36000

layout (location = 0) in vec2 corner; // -1 to 1
layout (location = 6) in vec4 poseA;
layout (location = 7) in vec4 poseB;
layout (location = 8) in vec4 frames;
layout (location = 9) in vec4 params;
layout (location = 12) in vec4 plateRect; // in the plate texture: u and v at the corner -1 -1, u and v at the corner 1 1
layout (location = 13) in vec4 plate; // width, length in elmos (0: no plate), alpha, phase of the glow
layout (location = 14) in vec4 more; // x: how the unit or the feature leans

uniform float playhead;
uniform vec2 fade; // of features, from the camera: where they get smaller and where they are gone; 0 0 for units

//__ENGINEUNIFORMBUFFERDEFS__
//__ICONRULE__
//__LEAN__

out vec2 vUv;
out vec2 vLook; // alpha, glow

void main() {
	float t = clamp((playhead - frames.x) / max(frames.y - frames.x, 0.0001), 0.0, 1.0);
	vec3 place = mix(poseA.xyz, poseB.xyz, t);
	// The plate of a feature gets smaller with it (gui_ground_ao_plates_features_gl4.lua).
	float away = distance(cameraViewInv[3].xyz, place);
	float left = fade.y <= 0.0 ? 1.0 : (away > fade.y ? 0.0 : clamp(1.0 - (away * away - fade.x * fade.x) / max(fade.y * fade.y - fade.x * fade.x, 1.0), 0.0, 1.0));
	// The game draws the plate of a unit it draws as a model.
	if (plate.x <= 0.0 || left <= 0.0 || isOnlyIcon(cameraViewProj * vec4(place, 1.0), iconOf(frames.z), frames.w, params.z)) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		return;
	}
	float turn = mod(poseB.w - poseA.w + 3.14159265, 6.2831853) - 3.14159265;
	// The plate of a feature lies as the feature does, on the slope.
	mat3 facing = leaned(rotation3dY(poseA.w + turn * t), fade.y > 0.0 ? leanOf(more.x) : vec2(0.0));
	vec3 spread = facing * vec3(corner.x * plate.x * 0.5, 0.0, corner.y * plate.y * 0.5) * left;
	gl_Position = cameraViewProj * vec4(place + spread, 1.0);
	// The game pulls a plate toward the camera, so the ground under it does not hide it (ZPULL).
	gl_Position.z -= 512.0 / gl_Position.w;
	vUv = mix(plateRect.xy, plateRect.zw, corner * 0.5 + 0.5);
	vLook = vec2(plate.z, max(-0.2, sin((timeInfo.x + timeInfo.w) * 2.0 / 30.0 + plate.w)) + 0.2);
}
]]

local PLATE_FS = [[
#version 420
uniform sampler2D plates;
uniform vec2 fade;
in vec2 vUv;
in vec2 vLook;
out vec4 fragColor;
void main() {
	vec4 colour = texture(plates, vUv);
	// A plate under a building glows with the building's lights, one under a feature does not.
	fragColor = fade.y > 0.0 ? vec4(colour.rgb, pow(colour.a, 0.85) * vLook.x) : vec4(colour.rgb * (1.0 + vLook.y), colour.a * vLook.x);
}
]]

-- Paints the bare ground over a plate of the live game: the quad of the plate, with the picture of
-- the ground from before the game drew on it.
local PATCH_VS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 37000

layout (location = 0) in vec2 corner; // -1 to 1
layout (location = 1) in vec4 at; // x, y, z, heading in radians
layout (location = 2) in vec4 size; // width, length in elmos; x and z of the up direction

//__ENGINEUNIFORMBUFFERDEFS__
//__LEAN__

void main() {
	vec3 spread = leaned(rotation3dY(at.w), size.zw) * vec3(corner.x * size.x * 0.5, 0.0, corner.y * size.y * 0.5);
	gl_Position = cameraViewProj * vec4(at.xyz + spread, 1.0);
	gl_Position.z -= 512.0 / gl_Position.w; // as the plate
}
]]

local PATCH_FS = [[
#version 420
uniform sampler2D ground;
uniform vec4 view; // left, bottom, width, height of the view on the screen
out vec4 fragColor;
void main() {
	fragColor = vec4(texture(ground, (gl_FragCoord.xy - view.xy) / view.zw).rgb, 1.0);
}
]]

local RIBBON_VS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 40000

layout (location = 0) in vec2 corner; // x: along the line, 0 at its start; y: side, -1 or 1
layout (location = 1) in vec4 from; // x, y, z, frame of the start
layout (location = 2) in vec4 to; // x, y, z, frame of the end
layout (location = 3) in vec4 shape; // height of the arc, radius of the blast, width in pixels, 1: the whole line at once
layout (location = 4) in vec4 colour;

uniform float playhead;
uniform float fade; // frames the line stays after its end

//__ENGINEUNIFORMBUFFERDEFS__

out vec4 vColour;

vec3 along(float s) {
	return mix(from.xyz, to.xyz, s) + vec3(0.0, 4.0 * shape.x * s * (1.0 - s), 0.0);
}

void main() {
	float after = playhead - to.w;
	if (playhead < from.w || after > fade) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		vColour = vec4(0.0);
		return;
	}
	// The line goes from the start to where the shot is now.
	float head = clamp((playhead - from.w) / max(to.w - from.w, 0.0001), 0.0, 1.0);
	float s = head * corner.x;
	vec4 here = cameraViewProj * vec4(along(s), 1.0);
	vec4 ahead = cameraViewProj * vec4(along(s + 0.02), 1.0);
	vec2 direction = (ahead.xy / ahead.w - here.xy / here.w) * viewGeometry.xy;
	direction = normalize(direction + vec2(0.00001, 0.0));
	here.xy += vec2(-direction.y, direction.x) * corner.y * shape.z / viewGeometry.xy * here.w;
	gl_Position = here;
	// A shot is bright at its head and faint toward its owner: enough to see who fired it.
	float glow = shape.w > 0.5 ? 1.0 : mix(0.07, 1.0, corner.x * corner.x * corner.x);
	float left = after > 0.0 ? 1.0 - after / fade : 1.0;
	vColour = vec4(colour.rgb, colour.a * glow * left);
}
]]

local RIBBON_FS = [[
#version 420
in vec4 vColour;
out vec4 fragColor;
void main() {
	fragColor = vColour;
}
]]

local FLASH_VS = [[
#version 420
#extension GL_ARB_uniform_buffer_object : require
#extension GL_ARB_shading_language_420pack: require
#line 50000

layout (location = 0) in vec2 corner; // -1 to 1
layout (location = 1) in vec4 from;
layout (location = 2) in vec4 to; // x, y, z, frame of the impact
layout (location = 3) in vec4 shape; // height of the arc, radius of the blast, width, kind
layout (location = 4) in vec4 colour;

uniform float playhead;
uniform float flash; // frames the flash lasts

//__ENGINEUNIFORMBUFFERDEFS__

out vec2 vCorner;
out vec4 vColour;

void main() {
	float after = playhead - to.w;
	if (after < 0.0 || after > flash) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		vColour = vec4(0.0);
		return;
	}
	float life = after / flash;
	vec4 centre = cameraView * vec4(to.xyz + vec3(0.0, 4.0, 0.0), 1.0);
	centre.xy += corner * shape.y * (0.45 + 0.55 * sqrt(life));
	gl_Position = cameraProj * centre;
	vCorner = corner;
	vColour = vec4(mix(vec3(1.0, 0.95, 0.8), colour.rgb, 0.3 + 0.7 * life), 1.0 - life);
}
]]

local FLASH_FS = [[
#version 420
in vec2 vCorner;
in vec4 vColour;
out vec4 fragColor;
void main() {
	float d = length(vCorner);
	if (d > 1.0) discard;
	float core = (1.0 - d) * (1.0 - d);
	float ring = smoothstep(0.72, 0.9, d) * (1.0 - smoothstep(0.9, 1.0, d));
	fragColor = vec4(vColour.rgb, vColour.a * (core * 1.4 + ring * 0.7));
}
]]

--------------------------------------------------------------------------------
-- A batch: the instances that share one texture pair, in one buffer and one draw call
--------------------------------------------------------------------------------

local function mark(batch, slot)
	if batch.marks[slot] then
		return
	end
	batch.marks[slot] = true
	batch.numDirty = batch.numDirty + 1
	batch.dirty[batch.numDirty] = slot
	batch.low, batch.high = min(batch.low, slot), max(batch.high, slot)
end

local function unmarkAll(batch)
	for i = 1, batch.numDirty do
		batch.marks[batch.dirty[i]] = nil
		batch.dirty[i] = nil
	end
	batch.numDirty, batch.low, batch.high = 0, huge, 0
end

-- New buffers of the batch's capacity. Every instance goes up again with the next flush.
local function attach(self, batch)
	local vbo = gl.GetVBO(GL.ARRAY_BUFFER, true)
	vbo:Define(batch.capacity, LAYOUT)
	local vao = gl.GetVAO()
	vao:AttachVertexBuffer(self.modelVertices)
	vao:AttachIndexBuffer(self.modelIndices)
	vao:AttachInstanceBuffer(vbo)
	local quads = gl.GetVAO()
	quads:AttachVertexBuffer(self.quad)
	quads:AttachInstanceBuffer(vbo)
	batch.vbo, batch.vao, batch.quads, batch.submitted = vbo, vao, quads, 0
	for slot = 1, batch.count do
		mark(batch, slot)
	end
end

local function newBatch(self, kind, textureDef)
	local batch = { kind = kind, capacity = 64, count = 0, submitted = 0, textureDef = textureDef, data = {}, ids = {}, defs = {}, dirty = {}, marks = {}, numDirty = 0, low = huge, high = 0 }
	attach(self, batch)
	return batch
end

-- The batch for the textures of a def's model; nil for a def without a model.
-- @param variant string|nil for defs that share their textures but not their look
local function batchFor(self, kind, def, defID, variant)
	local textures = def and def.model and def.model.textures
	if not (textures and textures.tex1) then
		return nil
	end
	local key = kind.name .. '|' .. textures.tex1:lower() .. '|' .. tostring(textures.tex2):lower() .. '|' .. (variant or '')
	local batch = self.batches[key]
	if not batch then
		batch = newBatch(self, kind, defID)
		self.batches[key] = batch
		self.batchList[#self.batchList + 1] = batch
	end
	return batch
end

-- x and z of an up direction, -1 to 1 each, in one number a float holds exactly.
local function twoInOne(x, z)
	return floor((x * 0.5 + 0.5) * 4095 + 0.5) * 4096 + floor((z * 0.5 + 0.5) * 4095 + 0.5)
end

-- A new instance at the end of the batch.
local function add(self, batch, id, def)
	local slot = batch.count + 1
	batch.count, batch.ids[slot], batch.defs[slot] = slot, id, def
	self.where[id], self.slot[id] = batch, slot
	return slot
end

-- The defs of slots `from` to `to` as a list without anything after it: the engine takes the
-- length of the table.
local function defSlice(self, batch, from, to)
	local slice = self.slice
	local n = to - from + 1
	for i = 1, n do
		slice[i] = batch.defs[from + i - 1]
	end
	for i = n + 1, self.sliceLength do
		slice[i] = nil
	end
	self.sliceLength = n
	return slice
end

-- Larger buffers for a batch that has outgrown them.
local function fit(self, batch)
	if batch.count <= batch.capacity then
		return
	end
	while batch.capacity < batch.count do
		batch.capacity = batch.capacity * 2
	end
	batch.vao:Delete()
	batch.quads:Delete()
	batch.vbo:Delete()
	attach(self, batch)
end

-- Tells the engine which model each new instance draws. The engine takes no more models than the
-- buffer has room for instances.
local function submit(self, batch)
	fit(self, batch)
	if batch.submitted < batch.count then
		batch.vao[batch.kind.submit](batch.vao, defSlice(self, batch, batch.submitted + 1, batch.count))
		batch.submitted = batch.count
	end
end

-- Removes the instance in `slot`; the last instance takes its place, here and in the engine's list.
local function take(self, batch, slot)
	local last = batch.count
	if slot <= batch.submitted then
		submit(self, batch)
		batch.vao:RemoveFromSubmission(slot - 1)
		batch.submitted = batch.submitted - 1
	end
	if slot < last then
		local data = batch.data
		local to, from = (slot - 1) * STEP, (last - 1) * STEP
		for i = 1, STEP do
			data[to + i] = data[from + i]
		end
		local moved = batch.ids[last]
		batch.ids[slot], batch.defs[slot] = moved, batch.defs[last]
		self.slot[moved] = slot
		mark(batch, slot)
	end
	batch.ids[last], batch.defs[last] = nil, nil
	batch.count = last - 1
end

-- Brings the buffers of the graphics card up to date.
local function flush(self, batch)
	submit(self, batch)
	if batch.numDirty == 0 then
		return
	end
	local low, high = batch.low, min(batch.high, batch.count)
	if low <= high then
		local vbo, data, fill = batch.vbo, batch.data, batch.vbo[batch.kind.fill]
		-- An upload of whole instances clears the part the engine filled in, so that goes in again.
		if batch.numDirty > 1 and high - low < 4 * batch.numDirty then
			vbo:Upload(data, nil, low - 1, (low - 1) * STEP + 1, high * STEP)
			fill(vbo, defSlice(self, batch, low, high), INSTANCE_DATA, nil, low - 1)
		else
			for i = 1, batch.numDirty do
				local slot = batch.dirty[i]
				if slot <= batch.count then
					vbo:Upload(data, nil, slot - 1, (slot - 1) * STEP + 1, slot * STEP)
					fill(vbo, batch.defs[slot], INSTANCE_DATA, nil, slot - 1)
				end
			end
		end
	end
	unmarkAll(batch)
end

-- Takes every instance of a kind off the stage. Tables are emptied, not replaced: a seek then
-- makes no garbage.
local function wipe(self, kind)
	for i = 1, #self.batchList do
		local batch = self.batchList[i]
		if batch.kind == kind then
			batch.vao:ClearSubmission()
			for slot = 1, batch.count do
				local id = batch.ids[slot]
				self.where[id], self.slot[id] = nil, nil
				batch.ids[slot], batch.defs[slot] = nil, nil
			end
			batch.count, batch.submitted = 0, 0
			unmarkAll(batch)
		end
	end
end

--------------------------------------------------------------------------------
-- Lines: the shots, or the orders, in one buffer that is made again as a whole
--------------------------------------------------------------------------------

local function attachLines(self, lines)
	local vbo = gl.GetVBO(GL.ARRAY_BUFFER, true)
	vbo:Define(lines.capacity, LINE_LAYOUT)
	local ribbon, flash = gl.GetVAO(), gl.GetVAO()
	ribbon:AttachVertexBuffer(self.ribbon)
	ribbon:AttachInstanceBuffer(vbo)
	flash:AttachVertexBuffer(self.quad)
	flash:AttachInstanceBuffer(vbo)
	lines.vbo, lines.ribbon, lines.flash = vbo, ribbon, flash
end

local function newLines(self)
	local lines = { capacity = 256, count = 0, data = {}, stale = false }
	attachLines(self, lines)
	return lines
end

local function flushLines(self, lines)
	if not lines.stale then
		return
	end
	lines.stale = false
	if lines.count == 0 then
		return
	end
	if lines.count > lines.capacity then
		while lines.capacity < lines.count do
			lines.capacity = lines.capacity * 2
		end
		lines.ribbon:Delete()
		lines.flash:Delete()
		lines.vbo:Delete()
		attachLines(self, lines)
	end
	lines.vbo:Upload(lines.data, nil, 0, 1, lines.count * LINE_STEP)
end

local function deleteLines(lines)
	lines.ribbon:Delete()
	lines.flash:Delete()
	lines.vbo:Delete()
end

--------------------------------------------------------------------------------
-- Patches: the ground plates of the live game, in one buffer that is made again as a whole
--------------------------------------------------------------------------------

local function attachPatches(self, patches)
	local vbo = gl.GetVBO(GL.ARRAY_BUFFER, true)
	vbo:Define(patches.capacity, PATCH_LAYOUT)
	local quads = gl.GetVAO()
	quads:AttachVertexBuffer(self.quad)
	quads:AttachInstanceBuffer(vbo)
	patches.vbo, patches.quads = vbo, quads
end

local function flushPatches(self, patches)
	if not patches.stale then
		return
	end
	patches.stale = false
	if patches.count == 0 then
		return
	end
	if patches.count > patches.capacity then
		while patches.capacity < patches.count do
			patches.capacity = patches.capacity * 2
		end
		patches.quads:Delete()
		patches.vbo:Delete()
		attachPatches(self, patches)
	end
	patches.vbo:Upload(patches.data, nil, 0, 1, patches.count * PATCH_STEP)
end

-- A buffer of two values per vertex.
local function corners(values)
	local vbo = gl.GetVBO(GL.ARRAY_BUFFER, false)
	vbo:Define(#values / 2, { { id = 0, name = 'corner', size = 2 } })
	vbo:Upload(values)
	return vbo
end

--------------------------------------------------------------------------------
-- The poses, in a buffer the unit shader reads. They are only ever added to.
--------------------------------------------------------------------------------

local POSE_SLOT = 7 -- of the storage buffers; BAR's shaders use it for debug output only

local function makePoseBuffer(self, capacity)
	if self.poseBuffer then
		self.poseBuffer:Delete()
	end
	self.poseBuffer = gl.GetVBO(GL.SHADER_STORAGE_BUFFER, false)
	self.poseBuffer:Define(capacity, { { id = 0, name = 'rows', size = 3 } }) -- three vec4 per piece
	self.poseCapacity, self.posesSent = capacity, 0
end

local function flushPoses(self)
	local count = self.poses.count
	if count > self.poseCapacity then
		makePoseBuffer(self, max(count, 2 * self.poseCapacity))
	end
	if count > self.posesSent then
		self.poseBuffer:Upload(self.poses.rows, nil, self.posesSent, self.posesSent * 12 + 1, count * 12)
		self.posesSent = count
	end
	self.poseBuffer:BindBufferRange(POSE_SLOT)
end

--------------------------------------------------------------------------------
-- The stage
--------------------------------------------------------------------------------

--- Half the width of an icon of size 1, in pixels. BAR scales the engine's icons with the view
--- (applyUnitIconScale in luaui/Include/options/upkeep.lua) and the engine does not tell the result.
--- @param slider number the player's icon scale
function Stage.iconPixels(slider, viewX, viewY)
	local byResolution = 1.5 - 0.5 * (min(max(viewY, 720), 2160) - 1080) / 1080
	local byAspect = (viewX + viewY) * 0.5 / max(viewX, viewY) * 32 / 25
	return max(viewX, viewY) * 0.005 * slider * byResolution * byAspect / 2
end

--- The size of a unit's icon, as the engine works it out.
--- @param icon table Spring.GetIconData result
function Stage.iconSize(icon, radius)
	local grows = icon.radiusAdjust and icon.name ~= 'default'
	return icon.size * (grows and radius / 30 or 1) * 0.75 + 0.25
end

local NO_RECT = { x0 = 0, y0 = 0, x1 = 0, y1 = 0 }
local NO_FADE = { 0, 0 }
local MODEL_KINDS = { UNIT, FEATURE, TREE }

-- What the stage needs of a unit def; false for a def without a model.
local function defInfo(self, defID)
	local info = self.defInfo[defID]
	if info == nil then
		local def = UnitDefs[defID]
		local material = self.gameLook[UNIT] and def and def.model and self.look.material(defID) or nil
		local batch = batchFor(self, UNIT, def, defID, material and material.key)
		if batch then
			batch.material = batch.material or material
			local radius = def.radius or 20
			local icon = Spring.GetIconData(def.iconType, true)
			local inTexture = icon and icon.atlasTexCoords.atlasIndex == 0
			info = {
				batch = batch, height = def.height or 20, radius = radius, flies = def.canFly,
				-- Two values in one number each (see the vertex shaders): the size of the icon with the
				-- size the game gives the bars of this type; the height the type claims with the
				-- height of its model, which the look of a unit under construction goes by.
				bars = (self.bars and self.bars.scale(defID) or 1) / 8,
				heights = floor((def.height or 20) + 0.5) + min(max(def.model.maxy or def.height or 20, 0), 2047) / 2048,
				plate = self.plate and self.plate(defID) or nil,
				icon = inTexture and floor(Stage.iconSize(icon, radius) * 1024 + 0.5) or 0,
				rect = inTexture and icon.atlasTexCoords or NO_RECT,
			}
			info.iconAndBars = info.icon + info.bars
		else
			info = false
		end
		self.defInfo[defID] = info
	end
	return info
end

local function compile(name, vertex, fragment, uniformInt, uniformFloat, variant, geometry)
	local LuaShader = gl.LuaShader
	local engineDefs = LuaShader.GetEngineUniformBufferDefs()
	local defines = '#define USEQUATERNIONS ' .. ((Engine.FeatureSupport and Engine.FeatureSupport.transformsInGL4) and '1' or '0') .. '\n' .. (variant or '')
	local function fill(source)
		source = source:gsub('//__DEFINES__', function() return defines end)
		source = source:gsub('//__ENGINEUNIFORMBUFFERDEFS__', function() return engineDefs end)
		source = source:gsub('//__QUATERNIONDEFS__', function() return LuaShader.GetQuaternionDefs() end)
		source = source:gsub('//__ICONRULE__', function() return ICON_RULE end)
		source = source:gsub('//__LEAN__', function() return LEAN end)
		return source
	end
	local shader = LuaShader({ vertex = fill(vertex), geometry = geometry and fill(geometry), fragment = fill(fragment), uniformInt = uniformInt, uniformFloat = uniformFloat }, name)
	if not shader:Initialize() then
		error(name .. ': the shader did not compile')
	end
	return shader
end

--- @param options table { weapon(weaponDefID) -> Ballistics profile, arc(profile, frames, distance) -> elmos,
---   poses = Poses object,
---   plate(unitDefID) -> { width, length, alpha, u, v, u, v } of the def's ground plate or nil: the
---   size in elmos and its place in `plateTexture` at the corners -1 -1 and 1 1 of the plate,
---   featurePlate(featureDefID) and featurePlateTexture: the same for trees, rocks and wrecks,
---   bars = { geometry, fragment = the game's own shaders for the bars over units, defines = their
---   settings, texture, scale(unitDefID) -> the size of the bars of that type } or nil for plain bars,
---   look = { fragment = { unit, feature, tree = the game's own fragment shader, with its settings
---   for that kind }, lookup = texture, noise = texture,
---   material(unitDefID) -> { key = a name for defs with this look, options = the shader's option
---   bits, displacement = number, and the textures for the units 2 to 5: the normal map and the
---   colours, the surface and the normal map of the wreck },
---   featureMaterial(featureDefID) -> the same for a feature, with tree = true for a tree }
---   or nil for the stage's plain shading }
--- @return table the stage; raises an error when the graphics card or the engine lacks what it needs
function Stage.new(options)
	local self = setmetatable({
		weapon = options.weapon, arc = options.arc, poses = options.poses,
		plate = options.plate, plateTexture = options.plateTexture, look = options.look,
		featurePlate = options.featurePlate, featurePlateTexture = options.featurePlateTexture, bars = options.bars,
		batches = {}, batchList = {}, defInfo = {}, featureInfo = {}, planBatch = {},
		where = {}, slot = {}, -- per unit ID, and per feature ID as -1 - ID: its batch and its place in it
		slice = {}, sliceLength = 0,
		iconRule = { 0, 0, 0, 0 },
		base = nil, -- frames go to the shader counted from here: a float holds them exactly then
	}, Stage)

	self.modelVertices = gl.GetVBO(GL.ARRAY_BUFFER, false)
	self.modelIndices = gl.GetVBO(GL.ELEMENT_ARRAY_BUFFER, false)
	self.modelVertices:ModelsVBO()
	self.modelIndices:ModelsVBO()

	self.quad = corners({ -1, -1, 1, -1, -1, 1, 1, 1 })
	local strip = {}
	for part = 0, RIBBON_PARTS do
		strip[#strip + 1], strip[#strip + 2], strip[#strip + 3], strip[#strip + 4] = part / RIBBON_PARTS, -1, part / RIBBON_PARTS, 1
	end
	self.ribbon = corners(strip)
	self.ribbonVertices = #strip / 2

	-- The shader per kind of model: the stage's plain one first.
	local rule = { 0, 0, 0, 0 }
	self.shaders = {
		[UNIT] = compile('Game Rewind units', UNIT_VS, UNIT_FS, { tex1 = 0, tex2 = 1, shadowTex = 2 }, { playhead = 0, shadowed = 0, wind = 0, iconRule = rule }),
		[FEATURE] = compile('Game Rewind features', UNIT_VS, UNIT_FS, { tex1 = 0, tex2 = 1, shadowTex = 2 }, { playhead = 0, shadowed = 0, wind = 0, fade = { 0, 0 }, iconRule = rule }, '#define FEATURE 1\n'),
	}
	self.shaders[TREE] = self.shaders[FEATURE]
	-- The game's own fragment shader, when it came along and fits the stage's vertex shader: the
	-- models then have the light, the surface, the damage and the build look of the live game.
	self.gameLook = {}
	local samplers = { texture1 = 0, texture2 = 1, normalTex = 2, shadowTex = 6, reflectTex = 7, brdfLUT = 9, bitOptions = 1027 }
	local function as(extra)
		local all = {}
		for name, value in pairs(samplers) do
			all[name] = value
		end
		for name, value in pairs(extra) do
			all[name] = value
		end
		return all
	end
	local settings = {
		[UNIT] = { 'unit', '#define GAME_LOOK 1\n', as({ texture1w = 3, texture2w = 4, normalTexw = 5, noisetex3dcube = 10 }), { playhead = 0, wind = 0, iconRule = rule, brightnessFactor = 1.5, baseVertexDisplacement = 0 } },
		[FEATURE] = { 'feature', '#define GAME_LOOK 1\n#define FEATURE 1\n', as({ losMapTex = 8 }), { playhead = 0, wind = 0, fade = { 0, 0 }, iconRule = rule, brightnessFactor = 1.3 } },
		[TREE] = { 'tree', '#define GAME_LOOK 1\n#define FEATURE 1\n', as({ losMapTex = 8 }), { playhead = 0, wind = 0, fade = { 0, 0 }, iconRule = rule, brightnessFactor = 1.3 } },
	}
	for kind, setting in pairs(self.look and settings or {}) do
		local name = setting[1]
		local made, shader = pcall(compile, 'Game Rewind ' .. name .. 's as the game', UNIT_VS, self.look.fragment[name], setting[3], setting[4], setting[2])
		if made then
			self.shaders[kind], self.gameLook[kind] = shader, true
		else
			Spring.Echo('Game Rewind: the plain look for every ' .. name .. ': ' .. tostring(shader))
		end
	end
	self.shadowShader = compile('Game Rewind shadows', UNIT_VS, SHADOW_FS, { tex2 = 0 }, { playhead = 0, wind = 0, iconRule = rule }, '#define SHADOW 1\n')
	self.featureShader = compile('Game Rewind feature shadows', UNIT_VS, SHADOW_FS, { tex2 = 0 }, { playhead = 0, wind = 0, fade = { 0, 0 }, iconRule = rule }, '#define SHADOW 1\n#define FEATURE 1\n')
	self.planShader = compile('Game Rewind plans', UNIT_VS, PLAN_FS, { tex1 = 0, tex2 = 1 }, { playhead = 0, iconRule = rule })
	self.barShader = compile('Game Rewind bars', BAR_VS, BAR_FS, nil, { playhead = 0, iconRule = { 0, 0, 0, 0 } })
	if self.bars then
		local made, shader = pcall(compile, 'Game Rewind bars as the game', GAME_BAR_VS, self.bars.fragment, { healthbartexture = 0 },
			{ playhead = 0, bar = { 0, 1, 1 }, cameraDistanceMultGlyph = 3.5, skipGlyphsNumbers = 0 }, self.bars.defines, self.bars.geometry)
		if made then
			self.gameBarShader = shader
		else
			Spring.Echo('Game Rewind: the plain look for every bar: ' .. tostring(shader))
		end
	end
	self.iconShader = compile('Game Rewind icons', ICON_VS, ICON_FS, { icons = 0 }, { playhead = 0, iconRule = { 0, 0, 0, 0 } })
	self.ribbonShader = compile('Game Rewind lines', RIBBON_VS, RIBBON_FS, nil, { playhead = 0, fade = SHOT_FADE })
	self.flashShader = compile('Game Rewind flashes', FLASH_VS, FLASH_FS, nil, { playhead = 0, flash = FLASH_FRAMES })
	self.plateShader = compile('Game Rewind plates', PLATE_VS, PLATE_FS, { plates = 0 }, { playhead = 0, fade = { 0, 0 }, iconRule = { 0, 0, 0, 0 } })
	self.patchShader = compile('Game Rewind ground', PATCH_VS, PATCH_FS, { ground = 0 }, { view = { 0, 0, 1, 1 } })
	self.shotLines, self.orderLines = newLines(self), newLines(self)
	-- The ground plates of the live game: per unit ID its place in `data`.
	self.patches = { capacity = 256, count = 0, data = {}, ids = {}, slot = {}, stale = false }
	attachPatches(self, self.patches)
	makePoseBuffer(self, 4096)
	self.restoreShader = gl.CreateShader({ vertex = RESTORE_VS, fragment = RESTORE_FS, uniformInt = { colorTex = 0, depthTex = 1 } })
	if not self.restoreShader then
		error('Game Rewind restore: ' .. tostring(gl.GetShaderLog()))
	end
	self.sharpenShader = gl.CreateShader({ vertex = RESTORE_VS, fragment = SHARPEN_FS, uniformInt = { screenTex = 0 } })
	if not self.sharpenShader then
		error('Game Rewind sharpen: ' .. tostring(gl.GetShaderLog()))
	end

	-- The port of the view: plain functions, called without the stage.
	self.clear = function()
		wipe(self, UNIT)
		wipe(self, PLAN)
		self.base = nil
		self.shotLines.count, self.orderLines.count = 0, 0
	end

	self.unit = function(id, def, team, health, build, ax, ay, az, ah, af, bx, by, bz, bh, bf, idle, alx, alz, blx, blz, walked)
		local info = defInfo(self, def)
		local plan = id >= PLAN_BASE
		local target = info and info.batch
		if plan and info then
			target = self.planBatch[def] or batchFor(self, PLAN, UnitDefs[def], def)
			self.planBatch[def] = target
		end
		local batch = self.where[id]
		if batch and (target ~= batch or batch.defs[self.slot[id]] ~= def) then
			take(self, batch, self.slot[id])
			self.where[id], self.slot[id], batch = nil, nil, nil
		end
		if not info then
			return
		end
		local slot = self.slot[id]
		if not batch then
			batch = target
			slot = add(self, batch, id, def)
		end
		self.base = self.base or af
		local base, data, at = self.base, batch.data, (slot - 1) * STEP
		data[at + 1], data[at + 2], data[at + 3], data[at + 4] = ax, ay, az, ah
		data[at + 5], data[at + 6], data[at + 7], data[at + 8] = bx, by, bz, bh
		data[at + 9], data[at + 10], data[at + 11], data[at + 12] = af - base, bf - base, plan and info.bars or info.iconAndBars, info.radius
		local altitude = info.flies and by - max(0, Spring.GetGroundHeight(bx, bz)) or nil
		data[at + 13], data[at + 14], data[at + 15], data[at + 16] = team, health, build, info.heights
		data[at + 33], data[at + 35], data[at + 36] = twoInOne(alx or 0, alz or 0), walked or 0, twoInOne(blx or 0, blz or 0)
		local pose, walks = 0, 0
		if not plan then
			pose, walks = self.poses:pick(def, build, altitude, idle)
		end
		data[at + 34] = walks == 1 and -pose or pose
		local rect = info.rect
		data[at + 17], data[at + 18], data[at + 19], data[at + 20] = rect.x0, rect.y0, rect.x1, rect.y1
		data[at + 21], data[at + 22], data[at + 23], data[at + 24] = 0, 0, 0, 0
		local plate = info.plate
		if plate then
			data[at + 25], data[at + 26], data[at + 27], data[at + 28] = plate[4], plate[5], plate[6], plate[7]
			-- The glow of a plate goes by the ID of its unit, as in the game.
			data[at + 29], data[at + 30], data[at + 31], data[at + 32] = plate[1], plate[2], plate[3], id * 0.1
		else
			data[at + 25], data[at + 26], data[at + 27], data[at + 28] = 0, 0, 0, 0
			data[at + 29], data[at + 30], data[at + 31], data[at + 32] = 0, 0, 0, id * 0.1
		end
		mark(batch, slot)
	end

	self.unitGone = function(id)
		local batch = self.where[id]
		if batch then
			take(self, batch, self.slot[id])
			self.where[id], self.slot[id] = nil, nil
		end
	end

	self.shots = function(list, count)
		local lines = self.shotLines
		local data, at = lines.data, 0
		self.base = self.base or list[1]
		local base = self.base
		for i = 1, count, 10 do
			local profile = self.weapon(list[i + 2])
			if profile then
				local impact, flight = list[i] - base, list[i + 1]
				local fromX, fromY, fromZ, toX, toY, toZ = list[i + 4], list[i + 5], list[i + 6], list[i + 7], list[i + 8], list[i + 9]
				local dx, dz = toX - fromX, toZ - fromZ
				data[at + 1], data[at + 2], data[at + 3], data[at + 4] = fromX, fromY, fromZ, impact - flight
				data[at + 5], data[at + 6], data[at + 7], data[at + 8] = toX, toY, toZ, impact
				data[at + 9] = flight > 0 and self.arc(profile, flight, (dx * dx + dz * dz) ^ 0.5) or 0
				data[at + 10], data[at + 11], data[at + 12] = max(18, profile.radius * 1.25), SHOT_WIDTH[profile.kind] or 2, profile.kind == 'beam' and 1 or 0
				data[at + 13], data[at + 14], data[at + 15], data[at + 16] = profile.r, profile.g, profile.b, 1
				at = at + LINE_STEP
			end
		end
		lines.count, lines.stale = at / LINE_STEP, true
	end

	self.orders = function(list, count)
		local lines = self.orderLines
		local data, at = lines.data, 0
		self.base = self.base or list[1]
		local base = self.base
		for i = 1, count, 8 do
			local kind = list[i + 1]
			local queued = kind >= 256
			local colour = ORDER_COLOUR[kind % 256] or ORDER_COLOUR[5]
			data[at + 1], data[at + 2], data[at + 3], data[at + 4] = list[i + 2], list[i + 3] + 4, list[i + 4], list[i] - base
			data[at + 5], data[at + 6], data[at + 7], data[at + 8] = list[i + 5], list[i + 6] + 4, list[i + 7], list[i] - base
			data[at + 9], data[at + 10], data[at + 11], data[at + 12] = 0, 0, queued and 1 or 1.5, 1
			data[at + 13], data[at + 14], data[at + 15], data[at + 16] = colour[1], colour[2], colour[3], queued and 0.18 or 0.32
			at = at + LINE_STEP
		end
		lines.count, lines.stale = at / LINE_STEP, true
	end

	self:resize()
	return self
end

-- What the stage needs of a feature def; false for a def without a model.
local function featureInfo(self, defID)
	local info = self.featureInfo[defID]
	if info == nil then
		local def = FeatureDefs[defID]
		local material = self.look and def and def.model and self.look.featureMaterial(defID) or nil
		local kind = material and material.tree and TREE or FEATURE
		local batch = batchFor(self, kind, def, defID, material and material.key)
		if batch then
			batch.material = batch.material or (self.gameLook[kind] and material or nil)
			batch.sways = kind == TREE
			info = { batch = batch, height = def.height or 20, plate = self.featurePlate and self.featurePlate(defID) or nil }
		else
			info = false
		end
		self.featureInfo[defID] = info
	end
	return info
end

--- A tree, a rock or a wreck, as it was at the rewound moment.
--- @param heading number in radians
--- @param size number 1 for the size of the model file
--- @param upX number|nil its up direction: a wreck lies as the slope under it does
function Stage:feature(id, def, x, y, z, heading, size, team, upX, _, upZ)
	local info = featureInfo(self, def)
	local key = -1 - id
	if not info or self.where[key] then
		return
	end
	local batch = info.batch
	local slot = add(self, batch, key, def)
	local data, at = batch.data, (slot - 1) * STEP
	data[at + 1], data[at + 2], data[at + 3], data[at + 4] = x, y, z, heading
	data[at + 5], data[at + 6], data[at + 7], data[at + 8] = x, y, z, heading
	data[at + 9], data[at + 10], data[at + 11], data[at + 12] = 0, 0, 0, size
	data[at + 13], data[at + 14], data[at + 15], data[at + 16] = team or -1, 1, 1, floor(info.height + 0.5) -- whole and built
	for i = 17, 24 do
		data[at + i] = 0
	end
	local plate = info.plate
	if plate then
		data[at + 25], data[at + 26], data[at + 27], data[at + 28] = plate[4], plate[5], plate[6], plate[7]
		data[at + 29], data[at + 30], data[at + 31] = plate[1], plate[2], plate[3]
	else
		data[at + 25], data[at + 26], data[at + 27], data[at + 28] = 0, 0, 0, 0
		data[at + 29], data[at + 30], data[at + 31] = 0, 0, 0
	end
	-- The size and the wind of a tree go by its ID, as in the game.
	data[at + 32] = id * 0.1
	local lies = twoInOne(upX or 0, upZ or 0)
	data[at + 33], data[at + 34], data[at + 35], data[at + 36] = lies, 0, 0, lies
	mark(batch, slot)
end

function Stage:featureGone(id)
	self.unitGone(-1 - id)
end

--- The end of a rewind: the features go, and the memory they took.
function Stage:clearFeatures()
	wipe(self, FEATURE)
	wipe(self, TREE)
	for i = 1, #self.batchList do
		local batch = self.batchList[i]
		if batch.kind.feature then
			batch.data = {}
		end
	end
end

--- A building or a wreck of the live game with a ground plate. The game's drawing of that plate is
--- taken out of the picture; what is recorded there gets a plate of the stage.
--- @param id any a name for the plate
--- @param heading number in radians
--- @param upX number|nil x and z of its up direction: the plate of a wreck lies on the slope with it
function Stage:livePlate(id, x, y, z, heading, width, length, upX, upZ)
	local patches = self.patches
	local slot = patches.slot[id]
	if not slot then
		slot = patches.count + 1
		patches.count, patches.slot[id], patches.ids[slot] = slot, slot, id
	end
	local data, at = patches.data, (slot - 1) * PATCH_STEP
	data[at + 1], data[at + 2], data[at + 3], data[at + 4] = x, y, z, heading
	data[at + 5], data[at + 6], data[at + 7], data[at + 8] = width, length, upX or 0, upZ or 0
	patches.stale = true
end

function Stage:livePlateGone(id)
	local patches = self.patches
	local slot, last = patches.slot[id], patches.count
	if not slot then
		return
	end
	if slot < last then
		local data, to, from = patches.data, (slot - 1) * PATCH_STEP, (last - 1) * PATCH_STEP
		for i = 1, PATCH_STEP do
			data[to + i] = data[from + i]
		end
		patches.ids[slot] = patches.ids[last]
		patches.slot[patches.ids[slot]] = slot
	end
	patches.ids[last], patches.slot[id] = nil, nil
	patches.count, patches.stale = last - 1, true
end

function Stage:clearLivePlates()
	local patches = self.patches
	for slot = 1, patches.count do
		patches.slot[patches.ids[slot]], patches.ids[slot] = nil, nil
	end
	patches.count = 0
end

--- Call when the view changed its size.
function Stage:resize()
	self:deleteCopies()
	self.viewX, self.viewY, self.viewLeft, self.viewBottom = Spring.GetViewGeometry()
end

function Stage:deleteCopies()
	if self.copies then
		for i = 1, #self.copies do
			gl.DeleteTexture(self.copies[i])
		end
	end
	self.copies = nil
end

-- The textures of the screen copies: colour and depth of the world, colour and depth of the scene,
-- colour of the bare ground, colour and depth of the world after the game's widgets drew on it.
local function copies(self)
	if not self.copies then
		local list = {}
		for i = 1, 7 do
			list[i] = gl.CreateTexture(self.viewX, self.viewY, {
				format = DEPTH_COPY[i] and GL_DEPTH_COMPONENT32 or nil,
				min_filter = GL.NEAREST, mag_filter = GL.NEAREST,
				wrap_s = GL.CLAMP_TO_EDGE, wrap_t = GL.CLAMP_TO_EDGE,
			})
		end
		self.copies = list
	end
	return self.copies
end

local function copy(self, colour, depth)
	gl.CopyToTexture(colour, 0, 0, self.viewLeft, self.viewBottom, self.viewX, self.viewY)
	gl.CopyToTexture(depth, 0, 0, self.viewLeft, self.viewBottom, self.viewX, self.viewY)
end

-- Puts a copy of the screen back.
-- @param shapes boolean only where the game drew the shape of a planned building: its widget for
-- those marks their pixels with a stencil bit (GHOST_STENCIL_BIT in gfx_DrawUnitShape_GL4.lua)
local function restore(self, colour, depth, shapes)
	gl.DepthTest(GL.ALWAYS)
	gl.DepthMask(true)
	gl.Blending(false)
	gl.Culling(false)
	if shapes then
		gl.StencilTest(true)
		gl.StencilMask(0)
		gl.StencilFunc(GL.EQUAL, SHAPE_BIT, SHAPE_BIT)
	end
	gl.UseShader(self.restoreShader)
	gl.Texture(0, colour)
	gl.Texture(1, depth)
	gl.TexRect(-1, -1, 1, 1, 0, 0, 1, 1)
	gl.Texture(0, false)
	gl.Texture(1, false)
	gl.UseShader(0)
	if shapes then
		gl.StencilFunc(GL.ALWAYS, 0, 255)
		gl.StencilMask(255)
		gl.StencilTest(false)
	end
	gl.DepthTest(GL.LEQUAL)
end

-- The game's selection marks are drawn under the units, where stencil bit 0 is not set yet, so that
-- marks that overlap do not add up. With the bit set on the whole screen they draw nothing.
local function setMarkerStencil(value)
	gl.StencilMask(1)
	gl.Clear(GL.STENCIL_BUFFER_BIT, value)
	gl.StencilMask(255)
end

--- In DrawPreDecals, when the ground is drawn and nothing is on it yet: keeps the marks of units
--- selected in the live game out of the picture, and keeps the bare ground for `copyWorld`.
function Stage:beforeDecals()
	setMarkerStencil(1)
	self.groundCopied = self.patches.count > 0
	if self.groundCopied then
		gl.CopyToTexture(copies(self)[5], 0, 0, self.viewLeft, self.viewBottom, self.viewX, self.viewY)
	end
end

-- Paints the bare ground over the plates the game drew under its live buildings.
local function patchGround(self)
	local patches, shader = self.patches, self.patchShader
	flushPatches(self, patches)
	gl.DepthTest(GL.LEQUAL)
	gl.DepthMask(false)
	gl.Blending(false)
	gl.Culling(false)
	gl.Texture(0, copies(self)[5])
	shader:Activate()
	shader:SetUniform('view', self.viewLeft, self.viewBottom, self.viewX, self.viewY)
	patches.quads:DrawArrays(GL.TRIANGLE_STRIP, 4, 0, patches.count)
	shader:Deactivate()
	gl.Texture(0, false)
end

-- How far the camera is from the ground in the middle of the view: the distance the engine's icon
-- rule goes by.
local function cameraDistance(self)
	local x, y, z = Spring.GetCameraPosition()
	local _, ground = Spring.TraceScreenRay(self.viewX / 2, self.viewY / 2, true, false, false, true)
	if ground then
		return ((x - ground[1]) ^ 2 + (y - ground[2]) ^ 2 + (z - ground[3]) ^ 2) ^ 0.5
	end
	local _, down = Spring.GetCameraDirection()
	return down < 0 and y / -down or 0
end

--- In DrawWorldPreUnit, after the other widgets: keeps the picture as it is before the units.
function Stage:copyWorld()
	setMarkerStencil(0)
	if self.groundCopied and self.patches.count > 0 then
		patchGround(self)
	end
	self.groundCopied = false
	local list = copies(self)
	copy(self, list[1], list[2])
	self.worldCopied = true
	-- The icon rule goes by the player's camera. The shadow pass has another one, so the rule is
	-- worked out here, once per frame.
	local rule = self.iconRule
	rule[1], rule[2], rule[3] = cameraDistance(self), Spring.GetConfigInt('UnitIconFadeStart', 3000), Spring.GetConfigInt('UnitIconFadeVanish', 1000)
	rule[4] = Stage.iconPixels(Spring.GetConfigFloat('UnitIconScaleUI', 1), self.viewX, self.viewY)
end

--- In DrawUnitsPostDeferred: the last call before the game draws its units into the picture, after
--- every widget drew on the ground (the map's grass is one of the last). Only a game that draws its
--- models a first time for their surfaces makes this call.
function Stage:copyWorldLate()
	if self.worldCopied then
		local list = copies(self)
		copy(self, list[6], list[7])
		self.lateCopied = true
	end
end

--- In DrawAlphaUnitsLua of the main pass, which comes after the game drew its units, its features and
--- the models of its shots: takes all of those out again. The planned buildings of the live game go
--- too: the first picture of the frame is from before the game drew them.
--- @return boolean true on the first call of a frame: the recorded world is to be drawn now
function Stage:restoreWorld()
	if not self.worldCopied then
		return false
	end
	-- The engine cuts what it draws here at the water line, with a clip distance that only its own
	-- shaders write. It sets the switch again after this call.
	gl.ClipDistance(3, false)
	local list = copies(self)
	if self.lateCopied then
		restore(self, list[6], list[7])
		restore(self, list[1], list[2], true)
	else
		restore(self, list[1], list[2])
	end
	self.worldCopied, self.lateCopied = false, false
	return true
end

--- In DrawWorldPreParticles of the main pass above water: keeps the picture before the live effects.
function Stage:copyScene()
	local list = copies(self)
	copy(self, list[3], list[4])
	self.sceneCopied = true
end

--- In DrawScreenEffects, after the other widgets: takes the live effects, icons and bars out again.
--- @param sharpness number|nil how much the game sharpens its picture; nil when it does not
function Stage:restoreScene(sharpness)
	if self.sceneCopied then
		local list = copies(self)
		restore(self, list[3], list[4])
		self.sceneCopied = false
		if sharpness then
			-- The copy of the scene is free now: it takes the picture as it is, for the sharpening.
			gl.CopyToTexture(list[3], 0, 0, self.viewLeft, self.viewBottom, self.viewX, self.viewY)
			gl.DepthTest(false)
			gl.DepthMask(false)
			gl.UseShader(self.sharpenShader)
			gl.UniformInt('viewRect', self.viewLeft, self.viewBottom, self.viewX - 1, self.viewY - 1)
			gl.Uniform('strength', 5 / (8 - 3 * sharpness))
			gl.Texture(0, list[3])
			gl.TexRect(-1, -1, 1, 1, 0, 0, 1, 1)
			gl.Texture(0, false)
			gl.UseShader(0)
		end
	end
	gl.DepthMask(false)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
end

local function activate(self, shader, now)
	local rule = self.iconRule
	shader:Activate()
	shader:SetUniform('playhead', now)
	shader:SetUniform('iconRule', rule[1], rule[2], rule[3], rule[4])
end

-- One flat quad per unit, for its icon, its bar or its plate; or per feature, for its plate.
local function drawQuads(self, shader, now, features, fade)
	activate(self, shader, now)
	if fade then
		shader:SetUniform('fade', fade[1], fade[2])
	end
	for i = 1, #self.batchList do
		local batch = self.batchList[i]
		if batch.count > 0 and (features and batch.kind.feature or batch.kind == UNIT and not features) then
			batch.quads:DrawArrays(GL.TRIANGLE_STRIP, 4, 0, batch.count)
		end
	end
	shader:Deactivate()
end

-- Draws the models of a kind.
-- @param shader table the shader for them; nil for the shader of the kind's own look
-- @param fade table|nil for features: the distances where the game makes them smaller and where they are gone
local function drawModels(self, kind, now, shader, fade)
	local look = not shader and self.gameLook[kind]
	shader = shader or self.shaders[kind]
	activate(self, shader, now)
	if fade then
		shader:SetUniform('fade', fade[1], fade[2])
	end
	local last = nil
	for i = 1, #self.batchList do
		local batch = self.batchList[i]
		if batch.count > 0 and batch.kind == kind then
			flush(self, batch)
			last = batch
			gl[kind.textures](batch.textureDef, true)
			local material = batch.material
			if look and material then
				-- The settings of the game's shader for this look.
				for unit = 2, 5 do
					gl.Texture(unit, material[unit - 1] or false)
				end
				shader:SetUniformInt('bitOptions', material.options)
				if kind == UNIT then
					shader:SetUniform('baseVertexDisplacement', material.displacement)
				end
			end
			if kind ~= PLAN then
				shader:SetUniform('wind', batch.sways and 1 or 0)
			end
			batch.vao:Submit()
		end
	end
	if last then
		gl[kind.textures](last.textureDef, false)
	end
	shader:Deactivate()
end

-- Where the game makes a feature smaller and where it is gone, from the camera (updateFeatureFadeDistances
-- in luarules/gadgets/cus_gl4.lua).
local function featureFade(self)
	local fade = self.fade or {}
	fade[2] = Spring.GetConfigInt('FeatureDrawDistance', 10000)
	fade[1] = Spring.GetConfigInt('FeatureFadeDistance', math.floor(fade[2] * 0.8))
	self.fade = fade
	return fade
end

--- In DrawShadowUnitsLua, where the game has drawn the shadows of the live units, and those of its
--- trees, rocks and wrecks in the same step: the shadow map is wiped, and the recorded units and
--- features go into it. The ground follows after this call.
function Stage:drawShadows(playhead)
	gl.DepthMask(true)
	gl.Clear(GL.DEPTH_BUFFER_BIT, 1)
	gl.DepthTest(true)
	gl.Culling(GL.BACK)
	flushPoses(self)
	local now = playhead - (self.base or playhead)
	local fade = featureFade(self)
	drawModels(self, UNIT, now, self.shadowShader)
	drawModels(self, FEATURE, now, self.featureShader, fade)
	drawModels(self, TREE, now, self.featureShader, fade)
	gl.Texture(0, false)
end

--- Draws the recorded world as it was at `playhead` (a frame, with a fraction): the ground plates,
--- the planned buildings, the units, and the trees, rocks and wrecks.
function Stage:drawUnits(playhead)
	local now = playhead - (self.base or playhead)
	local fade = featureFade(self)
	for i = 1, #self.batchList do
		flush(self, self.batchList[i])
	end
	gl.Culling(false)
	gl.DepthMask(false)
	gl.DepthTest(GL.LEQUAL)
	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	if self.featurePlateTexture then
		gl.Texture(0, self.featurePlateTexture)
		drawQuads(self, self.plateShader, now, true, fade)
	end
	if self.plateTexture then
		gl.Texture(0, self.plateTexture)
		drawQuads(self, self.plateShader, now, false, NO_FADE)
	end
	gl.Texture(0, false)
	-- The planned buildings come before the units and write their depth, as in the game.
	gl.Culling(GL.BACK)
	gl.DepthMask(true)
	gl.PolygonOffset(1, 1)
	flushPoses(self)
	drawModels(self, PLAN, now, self.planShader)
	gl.PolygonOffset(false)
	-- As the game draws its units and features (ExecuteDrawPass in luarules/gadgets/cus_gl4.lua). The
	-- shadow map holds the recorded world by now.
	local look = self.look
	local shadowed = Spring.HaveShadows()
	gl.Texture(2, '$shadow') -- for the plain look
	gl.Texture(6, '$shadow')
	gl.Texture(7, '$reflection')
	gl.Texture(8, '$info')
	if look then
		gl.Texture(9, look.lookup)
		gl.Texture(10, look.noise)
	end
	for _, kind in ipairs(MODEL_KINDS) do
		if not self.gameLook[kind] then
			local shader = self.shaders[kind]
			shader:Activate()
			shader:SetUniform('shadowed', shadowed and 1 or 0)
			shader:Deactivate()
		end
		drawModels(self, kind, now, nil, kind.feature and fade or nil)
	end
	for unit = 2, 10 do
		gl.Texture(unit, false)
	end
	gl.Blending(false)
	gl.Culling(false)
end

-- The bars over the units: one pass for the health and one for the construction, as the game has a
-- bar of its own for each.
local function drawBars(self, now, size, bySize)
	local shader = self.gameBarShader
	if not shader then
		drawQuads(self, self.barShader, now)
		return
	end
	gl.DepthTest(true)
	gl.DepthMask(true)
	gl.Texture(0, self.bars.texture)
	shader:Activate()
	shader:SetUniform('playhead', now)
	for pass = 0, 1 do
		shader:SetUniform('bar', pass, size, bySize and 1 or 0)
		for i = 1, #self.batchList do
			local batch = self.batchList[i]
			if batch.count > 0 and batch.kind == UNIT then
				batch.quads:DrawArrays(GL.POINTS, 1, 0, batch.count)
			end
		end
	end
	shader:Deactivate()
	gl.Texture(0, false)
	gl.DepthMask(false)
	gl.DepthTest(false)
end

--- Draws the recorded orders, shots and blasts, and the icons and bars of the units. Call after
--- restoreScene.
--- @param barSize number|nil the size the player gave the game's bars; nil when the game shows no bars
--- @param barsBySize boolean|nil whether the game makes the bars of a large unit larger
function Stage:drawEffects(playhead, barSize, barsBySize)
	local base = self.base
	if not base then
		return
	end
	local now = playhead - base
	local shots, orders = self.shotLines, self.orderLines
	flushLines(self, shots)
	flushLines(self, orders)
	gl.DepthTest(GL.LEQUAL)
	gl.DepthMask(false)
	gl.Culling(false)

	if orders.count > 0 or shots.count > 0 then
		local shader = self.ribbonShader
		shader:Activate()
		shader:SetUniform('playhead', now)
		if orders.count > 0 then
			shader:SetUniform('fade', ORDER_FADE)
			gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
			orders.ribbon:DrawArrays(GL.TRIANGLE_STRIP, self.ribbonVertices, 0, orders.count)
		end
		if shots.count > 0 then
			shader:SetUniform('fade', SHOT_FADE)
			gl.Blending(GL.SRC_ALPHA, GL.ONE)
			shots.ribbon:DrawArrays(GL.TRIANGLE_STRIP, self.ribbonVertices, 0, shots.count)
		end
		shader:Deactivate()
	end
	if shots.count > 0 then
		local shader = self.flashShader
		shader:Activate()
		shader:SetUniform('playhead', now)
		shader:SetUniform('flash', FLASH_FRAMES)
		gl.Blending(GL.SRC_ALPHA, GL.ONE)
		shots.flash:DrawArrays(GL.TRIANGLE_STRIP, 4, 0, shots.count)
		shader:Deactivate()
	end

	gl.Blending(GL.SRC_ALPHA, GL.ONE_MINUS_SRC_ALPHA)
	gl.DepthTest(false)
	gl.Texture(0, '$icons0')
	drawQuads(self, self.iconShader, now)
	gl.Texture(0, false)
	if barSize then
		drawBars(self, now, barSize, barsBySize)
	end
end

--- @return integer units on the stage
function Stage:count()
	local total = 0
	for i = 1, #self.batchList do
		local batch = self.batchList[i]
		total = total + (batch.kind == UNIT and batch.count or 0)
	end
	return total
end

function Stage:delete()
	self:deleteCopies()
	for i = 1, #self.batchList do
		self.batchList[i].vao:Delete()
		self.batchList[i].quads:Delete()
		self.batchList[i].vbo:Delete()
	end
	self.batchList, self.batches = {}, {}
	deleteLines(self.shotLines)
	deleteLines(self.orderLines)
	self.patches.quads:Delete()
	self.patches.vbo:Delete()
	self.poseBuffer:Delete()
	self.quad:Delete()
	self.ribbon:Delete()
	for _, shader in ipairs({ self.shaders[UNIT], self.shaders[FEATURE], self.planShader, self.shadowShader, self.featureShader, self.plateShader, self.patchShader, self.barShader, self.iconShader, self.ribbonShader, self.flashShader }) do
		shader:Finalize()
	end
	if self.gameBarShader then
		self.gameBarShader:Finalize()
	end
	if self.shaders[TREE] ~= self.shaders[FEATURE] then
		self.shaders[TREE]:Finalize()
	end
	if self.restoreShader then
		gl.DeleteShader(self.restoreShader)
		gl.DeleteShader(self.sharpenShader)
	end
end

return Stage
