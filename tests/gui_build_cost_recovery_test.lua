-- Run with: lua tests/gui_build_cost_recovery_test.lua
-- luacheck: globals UnitDefs WeaponDefNames WG Game Spring gl widget include assert dofile error print tostring debug

local widgetPath = 'Widgets/gui_build_cost_recovery.lua'

local function assertEqual(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

local ARMMAKR, T1METALGENERATOR, T5SANCTUARY, ARMMOHO = 1, 2, 3, 4
local conversionRate = 0.015
local traceResult, tooltip = {}, ''
local selected, minimapUnit = {}, nil
local drawn, drawnAt = {}, {}
local ctrl = false
local viewX, viewY = 1920, 1080

UnitDefs = {
	{ id = ARMMAKR, name = 'armmakr', humanName = '', translatedHumanName = 'Energy Converter' },
	{
		id = T1METALGENERATOR, name = 't1metalgenerator', humanName = '', translatedHumanName = 'Basic Metal Generator', customParams = {},
		health = 1890, metalCost = 170, energyCost = 1900, makesMetal = 0, metalMake = 4, extractsMetal = 0,
		energyMake = 0, energyUpkeep = 0, tidalGenerator = 0, windGenerator = 0,
		weapons = {}, isBuilding = true, selfDExplosion = 'boom', deathExplosion = 'boom',
	},
	-- the shield counts as a weapon and there is no yardmap, so it is armed and not a building
	{
		id = T5SANCTUARY, name = 't5sanctuary', humanName = '', translatedHumanName = 'Sanctuary of All Sanctuary', customParams = {},
		health = 202500, metalCost = 400000, energyCost = 7075000, makesMetal = 0, metalMake = 1000, extractsMetal = 0,
		energyMake = 30000, energyUpkeep = 0, tidalGenerator = 0, windGenerator = 0,
		weapons = { { weaponDef = 1 } }, isBuilding = false, selfDExplosion = 'boom', deathExplosion = 'boom',
	},
	{
		id = ARMMOHO, name = 'armmoho', humanName = '', translatedHumanName = 'Advanced Metal Extractor', customParams = {},
		health = 2500, metalCost = 620, energyCost = 7700, makesMetal = 0, metalMake = 0, extractsMetal = 0.004,
		energyMake = 0, energyUpkeep = 20, tidalGenerator = 0, windGenerator = 0,
		weapons = {}, isBuilding = true, selfDExplosion = 'boom', deathExplosion = 'boom',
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
	TraceScreenRay = function(_, _, _, useMinimap)
		if useMinimap and minimapUnit then
			return 'unit', minimapUnit
		end
		return traceResult[1], traceResult[2]
	end,
	GetSelectedUnits = function() return selected end,
	GetUnitDefID = function(unitID) return ({ [500] = T1METALGENERATOR, [600] = T5SANCTUARY, [700] = ARMMOHO })[unitID] end,
	GetCurrentTooltip = function() return tooltip end,
	DiffTimers = function() return 1 end,
	GetMyTeamID = function() return 0 end,
	GetTeamRulesParam = function() return conversionRate end,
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

-- away from any unit the engine tooltip describes the first selected unit, with the tweaked description
tooltip = ' - Produces 4 Metal (Best Used for Non Metal Map)\nHealth 100/100'
selected = { 500, 600 }
assertEqual(hoveredUnitDefID(), T1METALGENERATOR, 'selection resolves a tweaked-description unit')
selected = {}

minimapUnit = 500
assertEqual(hoveredUnitDefID(), T1METALGENERATOR, 'minimap hover resolves a tweaked-description unit')
minimapUnit = nil

-- a resource producer that is armed and not a building still gets its cost recovery calculated
traceResult = { 'unit', 600 }
assertEqual(hoveredUnitDefID(), T5SANCTUARY, 'hover resolves the sanctuary')
drawn = {}
widget:DrawScreen()
local panel = table.concat(drawn, ' | ')
assertEqual(panel:find('Powerplant properties', 1, true) ~= nil, true, 'energy producer shows powerplant properties')
assertEqual(panel:find('Estimated time of recovering 100% of cost:', 1, true) ~= nil, true, 'armed producer shows cost recovery')
assertEqual(panel:find('Unknown', 1, true), nil, 'recovery time is calculated')

local function shownAfter(label)
	drawn = {}
	widget:DrawScreen()
	for i = 1, #drawn do
		if drawn[i]:find(label, 1, true) then
			return (drawn[i + 1]:gsub('\255...', ''))
		end
	end
end

traceResult = { 'unit', 500 }
assertEqual(hoveredUnitDefID(), T1METALGENERATOR, 'hover resolves the metal generator')
assertEqual(shownAfter('Average: '), '50 sec (0 min 50 sec)', 'metal generator shows cost recovery')

-- 0.4 metal extracted, 20 energy upkeep worth exactly 0.4 metal at the current conversion rate
traceResult = { 'unit', 700 }
tooltip = 'Health 2500/2500\nMetal: +0.4/-0.0 Energy: +0.0/-20.0'
conversionRate = 0.02
assertEqual(hoveredUnitDefID(), ARMMOHO, 'hover resolves the extractor')
assertEqual(shownAfter('Current: '), 'Unknown', 'an extractor that nets zero metal has no recovery time')
conversionRate = 0.015
traceResult = { 'unit', 600 }
hoveredUnitDefID()

local formatDuration = upvalue(widget.DrawScreen, 'formatDuration')
assertEqual(formatDuration(59.6), '60 sec (1 min 0 sec)', 'rounds up across a minute boundary')
assertEqual(formatDuration(119.4), '119 sec (1 min 59 sec)', 'rounds down')
assertEqual(formatDuration(349.05), '349 sec (5 min 49 sec)', 'sanctuary-sized duration')
assertEqual(formatDuration(8e10), 'Unknown', 'an output of nearly zero does not overflow')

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
