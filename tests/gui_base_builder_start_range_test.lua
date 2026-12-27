-- Run with: lua tests/gui_base_builder_start_range_test.lua
-- luacheck: globals Spring UnitDefs UnitDefNames gl widget widgetHandler error dofile print

local ARMCOM, CORCOM, DUMMYCOM, ARMRESPAWN, CORRESPAWN = 1, 2, 3, 4, 5

local function assertEqual(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

UnitDefs = {
	[ARMCOM] = { name = 'armcom', customParams = { spawnpad_unit = 'armrespawn' } },
	[CORCOM] = { name = 'corcom', customParams = { spawnpad_unit = 'correspawn' } },
	[DUMMYCOM] = { name = 'dummycom', customParams = {} },
	[ARMRESPAWN] = { name = 'armrespawn', customParams = {}, buildDistance = 1250 },
	[CORRESPAWN] = { name = 'correspawn', customParams = {}, buildDistance = 1600 },
}
UnitDefNames = {}
for _, def in pairs(UnitDefs) do
	UnitDefNames[def.name] = def
end

local game, circles, removed, texture

gl = {
	Color = function() end,
	DepthTest = function() end,
	LineWidth = function() end,
	Texture = function(value) texture = value end,
	DrawGroundCircle = function(x, _, z, radius)
		assertEqual(texture, false, 'a texture left on by another widget tints the rings')
		circles[#circles + 1] = string.format('%d,%d r%d', x, z, radius)
	end,
}

local function load(setup)
	game = { option = 'enabled', startUnit = ARMCOM, start = { 3000, 100, 4000, true } }
	for key, value in pairs(setup or {}) do
		game[key] = value
	end
	Spring = {
		GetGameFrame = function() return 0 end,
		GetModOptions = function() return { commanderbuildersenabled = game.option } end,
		GetMyTeamID = function() return 0 end,
		GetSpectatingState = function() return game.spectating or false end,
		GetTeamRulesParam = function() return game.startUnit end,
		GetTeamStartPosition = function() return table.unpack(game.start) end,
	}
	removed = false
	widget = {}
	widgetHandler = { RemoveWidget = function() removed = true end }
	dofile('Widgets/gui_base_builder_start_range.lua')
	widget:Initialize()
end

local function drawn()
	circles = {}
	-- The game's Start Boxes widget draws first and leaves the map's depth texture on
	texture = '$map_gbuffer_zvaltex'
	widget:DrawWorldPreUnit()
	return table.concat(circles, ' | ')
end

load()
assertEqual(removed, false, 'stays while the start position is chosen')
assertEqual(drawn(), '3000,4000 r1050 | 3000,4000 r1450', 'sure and possible reach around the start position')

game.start = { 3500, 100, 4000, true }
game.startUnit = CORCOM
assertEqual(drawn(), '3500,4000 r1400 | 3500,4000 r1800', 'follows a new start position and faction')

load({ startUnit = DUMMYCOM })
assertEqual(drawn(), '3000,4000 r1050 | 3000,4000 r1450', 'random faction')

load({ start = { 0, 0, 0, false } })
assertEqual(drawn(), '', 'nothing before a start position is chosen')

load({ option = 'disabled' })
assertEqual(removed, true, 'removed in games without the Base Builder')

load({ spectating = true })
assertEqual(removed, true, 'removed for spectators')

load()
widget:GameStart()
assertEqual(removed, true, 'removed when the game starts')

print('gui_base_builder_start_range: all tests passed')
