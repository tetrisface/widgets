-- Run with: lua tests/gui_shield_ground_rings_test.lua
-- luacheck: globals UnitDefs Spring gl GL CMD widget widgetHandler assert dofile error print tostring debug setmetatable

local widgetPath = 'Widgets/gui_shield_ground_rings.lua'

local function assertEqual(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

local ARMGATE, CORGATET3, T5SANCTUARY, CORCOMLVL2 = 1, 2, 3, 4

local function shieldDef(id, name, radius, isImmobile, isBuilding)
	return { id = id, name = name, isImmobile = isImmobile, isBuilding = isBuilding, customParams = { shield_radius = radius } }
end

UnitDefs = {
	[ARMGATE] = shieldDef(ARMGATE, 'armgate', '550', true, true),
	-- no yardmap, so the engine reports isBuilding = false
	[CORGATET3] = shieldDef(CORGATET3, 'corgatet3', '825', true, false),
	[T5SANCTUARY] = shieldDef(T5SANCTUARY, 't5sanctuary', '2325', true, false),
	[CORCOMLVL2] = shieldDef(CORCOMLVL2, 'corcomlvl2', '100', false, false),
}

-- every GL object method succeeds and returns a truthy value
local glObject = setmetatable({}, { __index = function() return function() return true end end })

-- Buffers enforce the engine's capacity checks: LuaVBOImpl::TransformAndWrite
-- rejects uploads past the defined element count, LuaVAOImpl::DrawCheck rejects
-- instance counts past the attached instance buffer.
local function fakeVBO()
	local vbo = {}
	function vbo:Define(capacity, layout)
		self.capacity = capacity
		self.floatsPerElement = 0
		for _, attribute in ipairs(layout) do
			self.floatsPerElement = self.floatsPerElement + attribute.size
		end
	end
	function vbo:Upload(data, _, elementOffset)
		if (elementOffset or 0) + #data / self.floatsPerElement > self.capacity then
			error('upload past VBO capacity ' .. self.capacity)
		end
	end
	function vbo.Delete() end
	return vbo
end

local drawnInstances
local function fakeVAO()
	local vao = {}
	function vao.AttachVertexBuffer() end
	function vao:AttachInstanceBuffer(vbo) self.instanceVBO = vbo end
	function vao:DrawArrays(_, _, _, instanceCount)
		if instanceCount > self.instanceVBO.capacity then
			error('draw past instance buffer capacity ' .. self.instanceVBO.capacity)
		end
		drawnInstances = instanceCount
	end
	function vao.Delete() end
	return vao
end

GL = {}
CMD = { INSERT = 1 }
-- state calls like gl.Texture and gl.StencilFunc are no-ops
gl = setmetatable({
	GetVBO = fakeVBO,
	GetVAO = fakeVAO,
	GetUniformLocation = function() return 0 end,
	LuaShader = setmetatable({ GetEngineUniformBufferDefs = function() return '' end }, { __call = function() return glObject end }),
}, { __index = function() return function() end end })

local teamShieldIds = {}
local unitCommands = {}
Spring = {
	GetTimer = function() return 0 end,
	DiffTimers = function() return 1e6 end,
	GetMyTeamID = function() return 0 end,
	GetTeamList = function() return { 0 } end,
	GetTeamUnitsByDefs = function() return teamShieldIds end,
	GetUnitCommands = function(unitID) return unitCommands[unitID] end,
	GetActiveCommand = function() return nil, -ARMGATE end,
	GetUnitDefID = function() return ARMGATE end,
	GetUnitPosition = function() return 0, 0, 0 end,
	GetUnitShieldState = function() return true, 1000 end,
	GetUnitHealth = function() return 1, 1, 0, 0, 1 end,
	GetMouseState = function() return 0, 0 end,
	TraceScreenRay = function() return 'ground', { 0, 0, 0 } end,
	Pos2BuildPos = function(_, x, y, z) return x, y, z end,
}
widget = {}
widgetHandler = {}
dofile(widgetPath)
assertEqual(widget:Initialize(), true, 'initializes')

local function registeredRadii()
	for i = 1, math.huge do
		local name, value = debug.getupvalue(widget.Initialize, i)
		if not name then
			error('defIdRadius upvalue not found')
		end
		if name == 'defIdRadius' then
			return value
		end
	end
end

print('Running shield ground rings tests...')

local radii = registeredRadii()
assertEqual(radii[ARMGATE], 550, 'yardmap shield building')
assertEqual(radii[CORGATET3], 825, 'yardmap-less T3 shield')
assertEqual(radii[T5SANCTUARY], 2325, 'tweak clone of a yardmap-less shield')
assertEqual(radii[CORCOMLVL2], nil, 'mobile shield unit')

-- well past the initial instance buffer, as in a late-game PvE lobby
local shieldCount = 2500
local ids = {}
for i = 1, shieldCount do
	ids[i] = i
end
teamShieldIds = ids
widget:DrawWorld()
assertEqual(drawnInstances, shieldCount + 1, 'draws every shield ring plus the cursor ring')

local BUILDER, INSERTING_BUILDER = 9001, 9002
teamShieldIds = {}
unitCommands[BUILDER] = {
	{ id = -ARMGATE, params = { 0, 0, 0 } },
	{ id = -ARMGATE, params = { 600, 0, 0 } },
}
unitCommands[INSERTING_BUILDER] = { { id = -ARMGATE, params = { 1200, 0, 0 } } }
widget:UnitCommand(BUILDER, nil, 0, -ARMGATE, { 600, 0, 0, 0 })
widget:UnitCommand(INSERTING_BUILDER, nil, 0, CMD.INSERT, { 0, -ARMGATE, 0, 1200, 0, 0, 0 })
widget:DrawWorld()
widget:DrawWorld()
assertEqual(drawnInstances, 3 + 1, 'draws deselected builders\' queued shields once plus the cursor ring')

print('All shield ground rings tests passed.')
