-- Run with: lua tests/gui_shield_ground_rings_test.lua
-- luacheck: globals UnitDefs Spring gl GL widget widgetHandler assert dofile error print tostring debug setmetatable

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
GL = {}
gl = {
	GetVBO = function() return glObject end,
	GetVAO = function() return glObject end,
	GetUniformLocation = function() return 0 end,
	LuaShader = setmetatable({ GetEngineUniformBufferDefs = function() return '' end }, { __call = function() return glObject end }),
}
Spring = {
	GetTimer = function() return 0 end,
	GetMyTeamID = function() return 0 end,
	GetTeamUnitsByDefs = function() return {} end,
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

print('All shield ground rings tests passed.')
