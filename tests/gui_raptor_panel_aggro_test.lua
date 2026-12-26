-- Run with: lua tests/gui_raptor_panel_aggro_test.lua
-- luacheck: globals BAR UnitDefs UnitDefNames VFS WG Spring gl Json KEYSYMS widget widgetHandler assert dofile error print string table type setmetatable

local WIDGET_PATH = 'widgets-extra/gui_raptor_panel_aggro/gui_raptor_panel_aggro.lua'
local PANEL_WIDTH, PANEL_HEIGHT = 300, 210
local ME, RAPTORS = 4, 5
local FUSION, BABY_GOLIATH = 1, 2
local VIEW_X, VIEW_Y = 3839, 2160

local function assertEqual(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

-- the game's English strings
local STRINGS = {
	['ui.raptors.queenHealth'] = {one = 'Queen Health: %{health}%%', other = 'Queen Healths: %{health}%%'},
	['ui.raptors.queenStaggerActive'] = {one = 'Queen is Staggered!', other = 'Queens are Staggered!'},
	['ui.raptors.queenStaggerPercentage'] = {one = 'Queen Stagger: %{value}%%', other = 'Queens Stagger: %{value}%%'},
	['ui.raptors.queensKilled'] = 'Queens Killed: %{nKilled}/%{nTotal}',
	['ui.raptors.queenIsAngry1'] = {one = 'The Queen is here!', other = 'The Queens are here!'},
	['ui.raptors.resistanceUnits'] = {
		one = 'The Queen is becoming resistant to:',
		other = 'The Queens are becoming resistant to:'
	},
	['ui.raptors.difficulty.epic'] = 'Epic',
	['ui.raptors.mode'] = 'Mode: %{mode}'
}

local function translate(_, key, values)
	local text = STRINGS[key] or key
	if type(text) == 'table' then
		text = values.count == 1 and text.one or text.other
	end
	return (text:gsub('%%{(%w+)}', function(name) return tostring(values[name]) end):gsub('%%%%', '%%'))
end

string.formatTime = function(seconds) return tostring(seconds) end
string.formatSI = tostring
table.copy = function(source)
	local copy = {}
	for key, value in pairs(source) do copy[key] = value end
	return copy
end

local function noop() end

BAR = {
	I18N = setmetatable({}, {__call = translate}),
	Utilities = {Gametype = {IsRaptors = function() return true end, IsScavengers = function() return false end}}
}
UnitDefs = {
	[FUSION] = {name = 'armfus', energyMake = 1000, modCategories = {}, customParams = {}, translatedHumanName = 'Fusion Reactor'},
	[BABY_GOLIATH] = {
		name = 'babyleggob', canMove = true, modCategories = {}, customParams = {i18nfromunit = 'leggob'},
		translatedHumanName = 'Goblin'
	}
}
UnitDefNames = {}
VFS = {Include = function() return {useWaveMsg = false} end}
Json = {decode = function(info) return info end}
KEYSYMS = {B = 98, LCTRL = 306}
widgetHandler = {RegisterGlobal = noop, DeregisterGlobal = noop}

local drawn, origin, scale
local font = {
	Begin = noop, End = noop, SetTextColor = function(self, r, g, b) self.color = r .. ',' .. g .. ',' .. b end,
	GetTextWidth = function(_, text) return 0.5 * #text end,
	Print = function(self, text, x, y) drawn[#drawn + 1] = {text = text, x = x, y = y, color = self.color} end
}
WG = {fonts = {getFont = function() return font end}}
gl = setmetatable({
	GetViewSizes = function() return VIEW_X, VIEW_Y end,
	CreateList = function(draw) return draw end,
	CallList = function(draw) draw() end,
	Translate = function(x, y) origin = {x = x, y = y} end,
	Scale = function(x) scale = x end
}, {__index = function() return noop end})

local rulesParams, mouse, queenCount
Spring = setmetatable({
	GetConfigString = function(_, default) return default end,
	GetModOptions = function()
		return {raptor_queen_count = queenCount, raptor_difficulty = 'epic', scav_difficulty = 'epic'}
	end,
	GetViewGeometry = function() return VIEW_X, VIEW_Y end,
	GetGameRulesParam = function(name) return rulesParams[name] end,
	GetGameSeconds = function() return 3000 end,
	GetTimer = function() return 100 end,
	DiffTimers = function(a, b) return a - b end,
	GetMouseState = function() return mouse.x, mouse.y end,
	GetMyTeamID = function() return ME end,
	GetTeamList = function() return {1, 2, 3, ME, RAPTORS, 6} end,
	GetTeamLuaAI = function(teamID) return teamID == RAPTORS and 'RaptorsAI' or nil end,
	GetPlayerList = function(teamID) return teamID <= ME and {teamID} or {} end,
	GetPlayerInfo = function(playerID) return ({'Anna', 'Bo', 'Cy', 'me'})[playerID] end,
	GetAIInfo = function() return nil, nil end,
	GetAllUnits = function() return {} end
}, {__index = function() return noop end})

-- What the widget handler does with a widget: load, saved settings, Initialize, then one more resize on the first frame.
local function start(options)
	queenCount = options.queens or 3
	rulesParams = {
		raptorGracePeriod = 0, raptorQueenAnger = 100, raptorQueenHealth = 62, raptorQueensKilled = 1,
		raptorQueenStaggerActive = false, raptorQueenStaggerPercentage = 37
	}
	for name, value in pairs(options.rulesParams or {}) do rulesParams[name] = value end
	widget = {}
	dofile(WIDGET_PATH)
	if options.config then widget:SetConfigData(options.config) end
	widget:Initialize()
	widget:ViewResize(VIEW_X, VIEW_Y)
	for teamID, fusions in ipairs({4, 3, 2, 1}) do
		for _ = 1, fusions do widget:UnitCreated(1, FUSION, teamID) end
	end
	widget:GameFrame(17)
end

local function draw()
	drawn = {}
	widget:DrawScreen()
end

-- the panel's text rows from the top, with what is printed on one row joined by a space
local function rows()
	draw()
	local lines = {}
	for _, print in ipairs(drawn) do
		local row = 1 + (170 - print.y) / 19
		lines[row] = (lines[row] and lines[row] .. ' ' or '') .. print.text:gsub('%s+$', '')
	end
	return lines
end

local function zoom(up, clicks)
	draw()
	mouse = {x = origin.x + 5, y = origin.y + 5}
	widget:KeyPress(KEYSYMS.LCTRL, {ctrl = true}, false)
	for _ = 1, clicks do
		assertEqual(widget:MouseWheel(up, 1), true, 'the wheel is over the panel')
	end
	draw()
end

local function assertOnScreen(message)
	draw()
	assert(origin.x >= 0 and origin.x + PANEL_WIDTH * scale <= VIEW_X, message .. ': horizontally')
	assert(origin.y >= 0 and origin.y + PANEL_HEIGHT * scale <= VIEW_Y, message .. ': vertically')
end

local function test(name, run)
	run()
	print('ok - ' .. name)
end

test('it takes the place of the game\'s own panel', function()
	start({})
	assertEqual(widget:GetInfo().replaces, 'Raptor Stats Panel', 'the name in the game\'s gui_raptorStatsPanel.lua')
end)

test('resizing to the same screen leaves size and position alone', function()
	start({})
	draw()
	local x, y, before = origin.x, origin.y, scale
	assert(math.abs(scale - (0.75 + VIEW_X * VIEW_Y / 1e7)) < 1e-9, 'the first game starts at the screen\'s own scale')
	widget:ViewResize(VIEW_X, VIEW_Y)
	draw()
	assertEqual(scale, before, 'scale')
	assertEqual(origin.x .. ',' .. origin.y, x .. ',' .. y, 'position')
end)

test('the zoom carries over to the next game', function()
	start({})
	draw()
	local unzoomed = scale
	zoom(false, 10)
	local zoomed = scale
	assert(zoomed < unzoomed, 'the wheel zooms out')
	start({config = widget:GetConfigData()})
	draw()
	assertEqual(scale, zoomed, 'scale in the next game')
end)

test('no saved zoom can leave the panel off screen or too small to grab', function()
	start({})
	zoom(true, 500)
	start({config = widget:GetConfigData()})
	assertOnScreen('largest')
	zoom(false, 500)
	start({config = widget:GetConfigData()})
	assertOnScreen('smallest')
	assert(PANEL_WIDTH * scale > 100, 'still wide enough to grab')
end)

test('the boss stage shows the stagger building up, and fits the player in with several queens', function()
	start({queens = 3})
	local lines = rows()
	assertEqual(lines[1], 'Queen Healths: 62%', 'health')
	assertEqual(lines[2], 'Queens Stagger: 63%', 'stagger counts up from 0')
	assertEqual(lines[3], 'Queens Killed: 1/3', 'killed')
	assertEqual(lines[4], 'Player Eco Attractions:', 'eco header')
	assertEqual(lines[5]:match('^%a+'), 'Anna', 'most eco')
	assertEqual(lines[6]:match('^%a+'), 'Bo', 'second most')
	assertEqual(lines[7]:match('^%a+'), 'me', 'the player, though last')
	assertEqual(lines[8], nil, 'nothing below the last free row')
end)

test('a single queen leaves room for one more player', function()
	start({queens = 1})
	local lines = rows()
	assertEqual(lines[2], 'Queen Stagger: 63%', 'stagger')
	assertEqual(lines[3], 'Player Eco Attractions:', 'eco header')
	assertEqual(lines[6]:match('^%a+'), 'Cy', 'third most')
	assertEqual(lines[7]:match('^%a+'), 'me', 'the player')
end)

test('a staggered queen is called out in yellow with what is left of it', function()
	start({rulesParams = {raptorQueenStaggerActive = true, raptorQueenStaggerPercentage = 59}})
	assertEqual(rows()[2], 'Queens are Staggered! 41%', 'stagger row')
	for _, print in ipairs(drawn) do
		local isStagger = print.text:find('Staggered') or print.text == '41%'
		assertEqual(print.color == '1,1,0', isStagger and true or false, print.text .. ' is yellow')
	end
end)

test('the boss stage draws before the game has set any stagger', function()
	start({})
	rulesParams.raptorQueenStaggerActive, rulesParams.raptorQueenStaggerPercentage = nil, nil
	widget:GameFrame(47)
	assertEqual(rows()[2], nil, 'stagger row')
end)

test('the game\'s queen and resistance messages reach the screen', function()
	local function message(event)
		start({})
		Spring.GetTimer = function() return 200 end
		widget:RaptorEvent(event)
		draw()
		draw()
		local texts = {}
		for _, print in ipairs(drawn) do texts[print.text] = true end
		Spring.GetTimer = function() return 100 end
		return texts
	end
	assert(message({type = 'queen'})['The Queens are here!'], 'queen message')
	assert(message({type = 'queenResistance', number = BABY_GOLIATH})['Goblin'], 'a unit that borrows its name from another')
end)

test('boss damage is relative to the max health of the bosses in the game', function()
	local function assertDamage(expected, message)
		local found = {}
		for _, line in pairs(rows()) do found[line] = true end
		assert(found['me ' .. expected], message)
	end
	local function bossInfo(statuses)
		return {resistances = {}, playerDamages = {[ME] = 18e6}, statuses = statuses}
	end
	start({rulesParams = {pveBossInfo = bossInfo({['7'] = {health = 3e6, maxHealth = 9e6}})}})
	assertDamage('2.0X', 'two bosses\' worth')

	-- endless mode clears the bosses between waves and keeps the damage
	rulesParams.pveBossInfo = bossInfo({})
	widget:GameFrame(47)
	assertDamage('2.0X', 'between waves')
end)
