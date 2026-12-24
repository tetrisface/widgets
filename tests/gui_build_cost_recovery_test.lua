-- Run with: lua tests/gui_build_cost_recovery_test.lua
-- luacheck: globals UnitDefs WeaponDefNames WG Game Spring gl widget include assert dofile error print tostring debug

local widgetPath = 'Widgets/gui_build_cost_recovery.lua'

local function assertEqual(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

local ARMMAKR, T1METALGENERATOR, T5SANCTUARY = 1, 2, 3
local traceResult, tooltip = {}, ''
local drawn, drawnAt = {}, {}
local ctrl = false
local viewX, viewY = 1920, 1080

UnitDefs = {
	{ id = ARMMAKR, name = 'armmakr', humanName = '', translatedHumanName = 'Energy Converter' },
	{ id = T1METALGENERATOR, name = 't1metalgenerator', humanName = '', translatedHumanName = 'Basic Metal Generator' },
	-- the shield counts as a weapon and there is no yardmap, so it is armed and not a building
	{
		id = T5SANCTUARY, name = 't5sanctuary', humanName = '', translatedHumanName = 'Sanctuary of All Sanctuary', customParams = {},
		health = 202500, metalCost = 400000, energyCost = 7075000, makesMetal = 0, metalMake = 1000, extractsMetal = 0,
		energyMake = 30000, energyUpkeep = 0, tidalGenerator = 0, windGenerator = 0,
		weapons = { { weaponDef = 1 } }, isBuilding = false, selfDExplosion = 'boom', deathExplosion = 'boom',
	},
}
WeaponDefNames = { boom = { id = 1 } }
WG = {}
Game = { gameSpeed = 30, extractorRadius = 32, mapSizeX = 1024, mapSizeZ = 1024, tidal = 20, windMin = 0, windMax = 20 }
gl = {
	Color = function() end,
	Rect = function() end,
	GetTextWidth = function() return 0.1 end,
	GetViewSizes = function() return viewX, viewY end,
	Text = function(text, x, y)
		drawn[#drawn + 1] = text
		drawnAt[#drawnAt + 1] = { x = x, y = y }
	end,
}
include = function() end
Spring = {
	GetViewGeometry = function() return 1920, 1080 end,
	GetTimer = function() return 0 end,
	GetMouseState = function() return 10, 20 end,
	GetModKeyState = function() return false, ctrl, false, false end,
	GetActiveCommand = function() return nil end,
	TraceScreenRay = function() return traceResult[1], traceResult[2] end,
	GetUnitDefID = function(unitID) return ({ [500] = T1METALGENERATOR, [600] = T5SANCTUARY })[unitID] end,
	GetCurrentTooltip = function() return tooltip end,
	DiffTimers = function() return 1 end,
	GetMyTeamID = function() return 0 end,
	GetTeamRulesParam = function() return 0.015 end,
}
widget = {}
dofile(widgetPath)
widget:Initialize()

local function upvalue(fn, wanted)
	for i = 1, math.huge do
		local name, value = debug.getupvalue(fn, i)
		if not name then
			error(wanted .. ' upvalue not found')
		end
		if name == wanted then
			return value
		end
	end
end

local function hoveredUnitDefID()
	-- two calls guarantee exactly one evaluation regardless of the throttle state
	widget:Update(10)
	widget:Update(10)
	return upvalue(widget.Update, 'uDefID')
end

print('Running build cost recovery hover tests...')

-- the engine tooltip of a unit whose description a tweak replaced
traceResult = { 'unit', 500 }
tooltip = ' - Produces 4 Metal (Best Used for Non Metal Map)\nHealth 100/100'
assertEqual(hoveredUnitDefID(), T1METALGENERATOR, 'world trace resolves a tweaked-description unit')

traceResult = { 'ground', { 1, 2, 3 } }
tooltip = ' - armmakr\nHealth 100/100'
assertEqual(hoveredUnitDefID(), ARMMAKR, 'tooltip fallback resolves the internal name when the trace misses')

tooltip = 'Pos 100 200 Elevation: 10'
assertEqual(hoveredUnitDefID(), nil, 'terrain tooltip resolves nothing')

-- a resource producer that is armed and not a building still gets its cost recovery calculated
traceResult = { 'unit', 600 }
assertEqual(hoveredUnitDefID(), T5SANCTUARY, 'hover resolves the sanctuary')
drawn = {}
widget:DrawScreen()
local panel = table.concat(drawn, ' | ')
assertEqual(panel:find('Powerplant properties', 1, true) ~= nil, true, 'energy producer shows powerplant properties')
assertEqual(panel:find('Estimated time of recovering 100% of cost:', 1, true) ~= nil, true, 'armed producer shows cost recovery')
assertEqual(panel:find('Unknown', 1, true), nil, 'recovery time is calculated')

local formatDuration = upvalue(widget.DrawScreen, 'formatDuration')
assertEqual(formatDuration(59.6), '60 sec (1 min 0 sec)', 'rounds up across a minute boundary')
assertEqual(formatDuration(119.4), '119 sec (1 min 59 sec)', 'rounds down')
assertEqual(formatDuration(349.05), '349 sec (5 min 49 sec)', 'sanctuary-sized duration')

-- ctrl + left drag moves the panel, and the position survives a reload
local function titlePosition()
	drawnAt = {}
	widget:DrawScreen()
	return drawnAt[1].x, drawnAt[1].y
end

local titleX, titleY = titlePosition()
assertEqual(widget:MousePress(titleX, titleY, 1), false, 'a click without ctrl passes through')

ctrl = true
assertEqual(widget:MousePress(titleX - 500, titleY, 1), false, 'a ctrl click beside the panel passes through')
assertEqual(widget:MousePress(titleX, titleY, 3), false, 'a ctrl right click passes through')

traceResult = { 'ground', { 1, 2, 3 } }
tooltip = 'Pos 100 200 Elevation: 10'
assertEqual(hoveredUnitDefID(), T5SANCTUARY, 'ctrl keeps the panel when the mouse leaves the unit')

assertEqual(widget:MousePress(titleX, titleY, 1), true, 'a ctrl click on the panel starts the drag')
widget:MouseMove(titleX - 300, titleY - 200, -300, -200, 1)
local movedX, movedY = titlePosition()
assertEqual(math.floor(movedX - titleX + 0.5), -300, 'the panel follows the mouse sideways')
assertEqual(math.floor(movedY - titleY + 0.5), -200, 'the panel follows the mouse vertically')

ctrl = false
assertEqual(hoveredUnitDefID(), nil, 'the panel hides again without ctrl')
widget:DrawScreen()
ctrl = true
assertEqual(widget:MousePress(movedX, movedY, 1), false, 'a hidden panel takes no clicks')

local saved = widget:GetConfigData()
dofile(widgetPath)
widget:SetConfigData(saved)
viewX, viewY = 960, 540
widget:Initialize()
ctrl = false
traceResult = { 'unit', 600 }
hoveredUnitDefID()
local loadedX, loadedY = titlePosition()
assertEqual(math.floor(loadedX * 2 + 0.5), math.floor(movedX + 0.5), 'the saved x scales with the view size')
assertEqual(math.floor(loadedY * 2 + 0.5), math.floor(movedY + 0.5), 'the saved y scales with the view size')

print('All build cost recovery tests passed.')
