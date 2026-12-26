-- Run with: lua tests/gui_build_resource_success_test.lua
-- luacheck: globals Spring UnitDefs GL gl widget widgetHandler

-- The engine throws when a vertex is NaN or infinite, and BAR then removes the widget for the match.
-- Quick start raises buildings without a builder while the commander is still paralyzed (no income).

local COMMANDER_DEF, SOLAR_DEF = 1, 2
local COMMANDER, SOLAR = 10, 20

UnitDefs = {
	[COMMANDER_DEF] = {
		humanName = 'Commander', isBuilder = true, canAssist = true, buildSpeed = 300,
		metalMake = 2, energyMake = 30, customParams = { iscommander = '1' },
	},
	[SOLAR_DEF] = { humanName = 'Solar', isBuilding = true, buildTime = 2600, metalCost = 155, energyCost = 0, customParams = {} },
}

local match, boxes, texts

local function finite(number)
	return number == number and math.abs(number) ~= math.huge
end

GL = { QUADS = 7 }
gl = {
	Color = function() end,
	Text = function(text) texts[#texts + 1] = text end,
	Shape = function(_, vertices)
		for _, vertex in ipairs(vertices) do
			assert(finite(vertex.v[1]) and finite(vertex.v[2]), 'number expected, got NaN or Inf')
		end
		boxes[#boxes + 1] = vertices[3].v[1] - vertices[1].v[1]
	end,
}

Spring = {
	Echo = function() end,
	IsReplay = function() return false end,
	GetSpectatingState = function() return false end,
	GetConfigInt = function(_, default) return default end,
	GetMyTeamID = function() return 0 end,
	GetMyAllyTeamID = function() return 0 end,
	GetTeamList = function() return { 0 } end,
	GetAllyTeamList = function() return { 0 } end,
	AreTeamsAllied = function() return true end,
	GetTeamUnits = function() return { COMMANDER, SOLAR } end,
	GetUnitTeam = function() return 0 end,
	GetUnitDefID = function(unitID) return unitID == COMMANDER and COMMANDER_DEF or SOLAR_DEF end,
	GetUnitHealth = function(unitID) return 100, 100, 0, 0, unitID == COMMANDER and 1 or 0.4 end,
	GetUnitIsBuilding = function(unitID) return unitID == COMMANDER and match.building or nil end,
	GetUnitResources = function(unitID)
		if unitID == COMMANDER then
			return match.metalMake, 0, match.energyMake, 0
		end
		return 0, 0, 0, 0
	end,
	GetTeamResources = function() return 500, 1000, 0, 0, 0, 0, 0, 0 end,
	GetUnitStates = function() return {} end,
	GetMouseState = function() return 500, 500 end,
	GetSelectedUnits = function() return match.selected end,
	GetCurrentTooltip = function() return match.tooltip end,
	GetGameSpeed = function() return 1, 1, false end,
	TraceScreenRay = function() return 'unit', match.hovered end,
}

local function draw(state)
	match, boxes, texts = state, {}, {}
	widget = {}
	widgetHandler = { knownWidgets = {} }
	dofile('Widgets/gui_build_resource_success.lua')
	widget:Initialize()
	widget:DrawScreen()
	return table.concat(texts, '|')
end

local paralyzed = { metalMake = 0, energyMake = 0, selected = {}, tooltip = '', hovered = SOLAR }
assert(draw(paralyzed):find('NEVER', 1, true), 'a building without a builder never finishes')
assert(#boxes == 7, 'expected the frame and three boxes per resource, got ' .. #boxes)
assert(boxes[4] == 0 and boxes[7] == 0, 'without income the stored amount must not change')

local drained = { metalMake = -2, energyMake = -30, selected = {}, tooltip = '', hovered = SOLAR }
draw(drained)
assert(boxes[4] == 50 and boxes[7] == 50, 'a drain without an end empties the store')

print('gui_build_resource_success_test: ok')
