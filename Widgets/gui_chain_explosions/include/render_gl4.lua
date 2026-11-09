-- luacheck: globals setmetatable
-- GL4 instanced ground marks: one unit circle, one instance buffer, one shader.
-- Instance kinds select the mark in the fragment shader; pulses and the
-- ripple are driven by a time uniform so the buffer is only re-uploaded when
-- the mark set changes. Modelled on Widgets/gui_shield_ground_rings.lua.

local Render = {}

Render.KIND = { solid = 0, hollow = 1, reach = 2, verdict = 3, overview = 4 }

Render.COLOUR = {
	red = { 220 / 255, 50 / 255, 47 / 255, 1 },
	orange = { 203 / 255, 75 / 255, 22 / 255, 1 },
	yellow = { 181 / 255, 137 / 255, 0, 1 },
	teal = { 42 / 255, 161 / 255, 152 / 255, 1 },
	white = { 1, 1, 1, 1 },
}

local N_VERTICES = 64
local INITIAL_CAPACITY = 2048
local FLOATS_PER_INSTANCE = 12
local INSTANCE_LAYOUT = {
	{ id = 1, name = 'posscale', size = 4 }, -- centre (x, y, z) and radius (w)
	{ id = 2, name = 'color', size = 4 },
	{ id = 3, name = 'params', size = 4 }, -- kind, pulse (Hz), phase, unused
}

local VS_SRC = [[
#version 420
#line 10000

layout(location = 0) in vec4 position;
layout(location = 1) in vec4 posscale;
layout(location = 2) in vec4 color;
layout(location = 3) in vec4 params;

uniform sampler2D heightmapTex;
uniform float timeSeconds;

out DataVS {
	vec4 vertexColor;
	vec2 vUnitPos;
	vec4 vParams;
	float vTime;
};

//__ENGINEUNIFORMBUFFERDEFS__

float heightAtWorldPos(vec2 w) {
	vec2 uvhm = heightmapUVatWorldPos(w);
	return textureLod(heightmapTex, uvhm, 0.0).x;
}

void main() {
	vUnitPos = position.xy;
	vParams = params;
	vTime = timeSeconds;
	vec2 circlePos = position.xy * posscale.w + posscale.xz;
	vec4 worldPos = vec4(circlePos.x, heightAtWorldPos(circlePos) + 2.0, circlePos.y, 1.0);
	gl_Position = cameraViewProj * worldPos;
	float alpha = color.a;
	if (params.y > 0.0) {
		alpha *= 0.55 + 0.45 * sin(timeSeconds * params.y * 6.2832 + params.z);
	}
	vertexColor = vec4(color.rgb, alpha);
}
]]

local FS_SRC = [[
#version 420

in DataVS {
	vec4 vertexColor;
	vec2 vUnitPos;
	vec4 vParams;
	float vTime;
};

out vec4 fragColor;

void main() {
	float dist = length(vUnitPos);
	if (dist > 1.0) {
		discard;
	}
	int kind = int(vParams.x + 0.5);
	float cross = abs(abs(vUnitPos.x) - abs(vUnitPos.y));
	if (kind == 0) {
		if (cross < 0.12) {
			fragColor = vec4(1.0, 1.0, 1.0, vertexColor.a);
			return;
		}
		fragColor = vec4(vertexColor.rgb, vertexColor.a * 0.35);
		return;
	}
	if (kind == 1) {
		if (dist > 0.82 || cross < 0.06) {
			fragColor = vertexColor;
			return;
		}
		discard;
	}
	if (kind == 2) {
		float ripple = fract(vTime / 1.2);
		if (dist > 0.985 || abs(dist - ripple) < 0.015) {
			fragColor = vertexColor;
			return;
		}
		discard;
	}
	if (kind == 3) {
		if (dist > 0.9) {
			fragColor = vertexColor;
			return;
		}
		discard;
	}
	if (dist > 0.95) {
		fragColor = vertexColor;
		return;
	}
	discard;
}
]]

-- One growing float array of instances, reused across rebuilds: once it has
-- reached its working size a rebuild allocates nothing. Slots past `count`
-- are stale and never uploaded.
local Buffer = {}
Buffer.__index = Buffer

function Render.newBuffer()
	return setmetatable({ flat = {}, count = 0 }, Buffer)
end

function Buffer:reset()
	self.count = 0
end

function Buffer:add(x, y, z, radius, colour, kind, pulse, phase)
	local flat = self.flat
	local o = self.count * FLOATS_PER_INSTANCE
	flat[o + 1] = x
	flat[o + 2] = y
	flat[o + 3] = z
	flat[o + 4] = radius
	flat[o + 5] = colour[1]
	flat[o + 6] = colour[2]
	flat[o + 7] = colour[3]
	flat[o + 8] = colour[4] or 1
	flat[o + 9] = kind
	flat[o + 10] = pulse or 0
	flat[o + 11] = phase or 0
	flat[o + 12] = 0
	self.count = self.count + 1
end

local Renderer = {}
Renderer.__index = Renderer

function Render.new(gl, GL, echo)
	return setmetatable({
		gl = gl,
		GL = GL,
		echo = echo,
		capacity = INITIAL_CAPACITY,
		count = 0,
	}, Renderer)
end

-- VBO definitions are immutable (LuaVBOImpl::Define), so growing means a new
-- instance buffer and a new VAO.
local function buildInstanceBuffer(self, capacity)
	local gl, GL = self.gl, self.GL
	if self.vao then
		self.vao:Delete()
	end
	if self.instanceVBO then
		self.instanceVBO:Delete()
	end
	self.instanceVBO = gl.GetVBO(GL.ARRAY_BUFFER, true)
	self.instanceVBO:Define(capacity, INSTANCE_LAYOUT)
	self.vao = gl.GetVAO()
	self.vao:AttachVertexBuffer(self.circleVBO, 0)
	self.vao:AttachInstanceBuffer(self.instanceVBO)
	self.capacity = capacity
end

function Renderer:init()
	local gl, GL = self.gl, self.GL
	self.circleVBO = gl.GetVBO(GL.ARRAY_BUFFER, true)
	local circle = {}
	for i = 0, N_VERTICES - 1 do
		local angle = i * 2 * math.pi / (N_VERTICES - 1)
		circle[#circle + 1] = math.cos(angle)
		circle[#circle + 1] = math.sin(angle)
		circle[#circle + 1] = 0
		circle[#circle + 1] = 1
	end
	self.circleVBO:Define(N_VERTICES, { { id = 0, name = 'position', size = 4 } })
	self.circleVBO:Upload(circle)
	buildInstanceBuffer(self, INITIAL_CAPACITY)

	local engineDefs = gl.LuaShader.GetEngineUniformBufferDefs()
	local vertex = VS_SRC:gsub('//__ENGINEUNIFORMBUFFERDEFS__', function() return engineDefs end)
	self.shader = gl.LuaShader({
		vertex = vertex,
		fragment = FS_SRC,
		uniformInt = { heightmapTex = 0 },
		uniformFloat = { timeSeconds = 0 },
	}, 'ChainExplosionsShader')
	if not self.shader:Initialize() then
		self.echo('Chain explosions: shader failed to initialise')
		return false
	end
	self.timeUniform = gl.GetUniformLocation(self.shader.shaderObj, 'timeSeconds')
	return true
end

function Renderer:upload(flat, count)
	self.count = count or 0
	if self.count == 0 or not self.instanceVBO then
		return
	end
	if self.count > self.capacity then
		local capacity = self.capacity
		while capacity < self.count do
			capacity = capacity * 2
		end
		buildInstanceBuffer(self, capacity)
	end
	self.instanceVBO:Upload(flat, -1, 0, 1, self.count * FLOATS_PER_INSTANCE)
end

function Renderer:draw(timeSeconds)
	if self.count == 0 or not self.shader or not self.vao then
		return
	end
	local gl, GL = self.gl, self.GL
	gl.Texture(0, '$heightmap')
	gl.DepthTest(false)
	gl.Culling(false)
	self.shader:Activate()
	gl.UniformFloat(self.timeUniform, timeSeconds)
	self.vao:DrawArrays(GL.TRIANGLE_FAN, N_VERTICES, 0, self.count)
	self.shader:Deactivate()
	gl.DepthTest(true)
	gl.Texture(0, false)
end

function Renderer:shutdown()
	if self.vao then
		self.vao:Delete()
		self.vao = nil
	end
	if self.instanceVBO then
		self.instanceVBO:Delete()
		self.instanceVBO = nil
	end
	if self.circleVBO then
		self.circleVBO:Delete()
		self.circleVBO = nil
	end
	if self.shader then
		self.shader:Finalize()
		self.shader = nil
	end
	self.count = 0
end

return Render
