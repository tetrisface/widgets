-- Run with: lua tests/auto_unit_settings_test.lua
-- The area watches of Auto Unit Settings: Alt+E reclaim, Alt+R repair, Alt+W reclaim enemy units.
-- luacheck: globals widget widgetHandler WG CMD CMDTYPE KEYSYMS Game Spring VFS UnitDefs UnitDefNames
-- luacheck: globals assert dofile error pcall print setmetatable unpack

unpack = unpack or table.unpack

local MY_TEAM = 0
local REZBOT, CONBOT, TURRET, CHEAP, COSTLY, WALL, FIGHTER = 1, 2, 3, 4, 5, 6, 7

CMD = {
	STOP = 0, REMOVE = 2, MOVE = 10, FIGHT = 16, REPAIR = 40, FIRE_STATE = 45, MOVE_STATE = 50, RECLAIM = 90, STOCKPILE = 100,
	REPEAT = 115, OPT_SHIFT = 32
}
KEYSYMS = {E = 101, R = 114, W = 119}
VFS = {Include = function() end}

local function def(id, name, overrides)
	local result = {
		id = id, name = name, translatedHumanName = name, canMove = true, canReclaim = false, canRepair = false, canResurrect = false,
		canFly = false, isFactory = false, reclaimable = true, buildTime = 1000, buildDistance = 0, customParams = {}, buildOptions = {}
	}
	for key, value in pairs(overrides or {}) do result[key] = value end
	return result
end

UnitDefs = {
	[REZBOT] = def(REZBOT, 'armrectr', {canReclaim = true, canRepair = true, canResurrect = true}),
	[CONBOT] = def(CONBOT, 'armck', {translatedHumanName = 'Construction Bot', canReclaim = true, canRepair = true, buildOptions = {CHEAP}}),
	[TURRET] = def(TURRET, 'armnanotc', {translatedHumanName = 'Construction Turret', canMove = false, canReclaim = true, canRepair = true, buildDistance = 400}),
	[CHEAP] = def(CHEAP, 'corak', {buildTime = 1000}),
	[COSTLY] = def(COSTLY, 'corgol', {buildTime = 20000}),
	[WALL] = def(WALL, 'cordrag', {reclaimable = false}),
	[FIGHTER] = def(FIGHTER, 'corveng', {canFly = true})
}
UnitDefNames = setmetatable({}, {__index = function() return {id = -1} end})

local world

local function push(unitID, id, params, options)
	world.tag = world.tag + 1
	table.insert(world.units[unitID].queue, {id = id, params = params, options = options or {}, tag = world.tag})
end

local function order(unitID, id, params, options)
	local unit = world.units[unitID]
	if id == CMD.REPEAT then
		unit.isRepeating = params[1] == 1
	elseif id == CMD.REMOVE then
		for _, tag in ipairs(params) do
			for i = #unit.queue, 1, -1 do
				if unit.queue[i].tag == tag then table.remove(unit.queue, i) end
			end
		end
	elseif id ~= CMD.FIRE_STATE and id ~= CMD.MOVE_STATE then
		if type(options) ~= 'table' or options[1] ~= 'shift' then unit.queue = {} end
		if id ~= CMD.STOP then push(unitID, id, params) end
	end
end

Spring = {
	ENEMY_UNITS = -4,
	Echo = function() end,
	GetGameFrame = function() return world.frame end,
	GetMyTeamID = function() return MY_TEAM end,
	GetSelectedUnits = function() return world.selected end,
	GetSpectatingState = function() return false end,
	GetTeamUnitsByDefs = function(team, defIDs)
		local wanted, found = {}, {}
		for _, defID in ipairs(type(defIDs) == 'table' and defIDs or {defIDs}) do wanted[defID] = true end
		for unitID, unit in pairs(world.units) do
			if unit.team == team and wanted[unit.defID] then found[#found + 1] = unitID end
		end
		table.sort(found)
		return found
	end,
	GetUnitCommands = function(unitID, count)
		local queue = {}
		for i = 1, math.min(count, #world.units[unitID].queue) do queue[i] = world.units[unitID].queue[i] end
		return queue
	end,
	GetUnitDefID = function(unitID) return world.units[unitID].defID end,
	GetUnitHealth = function(unitID) return 1000 * (world.units[unitID].health or 1), 1000, 0, 0, 1 end,
	GetUnitNeutral = function(unitID) return world.units[unitID].isNeutral or false end,
	GetUnitPosition = function(unitID) return world.units[unitID].x, 0, 1000 end,
	GetUnitRadius = function() return 20 end,
	GetUnitVelocity = function() return 0, 0, 0, 0 end,
	GetUnitsInCylinder = function(x, _, radius, allegiance)
		assert(allegiance == Spring.ENEMY_UNITS)
		local found = {}
		for unitID, unit in pairs(world.units) do
			if unit.team ~= MY_TEAM and math.abs(unit.x - x) <= radius then found[#found + 1] = unitID end
		end
		return found
	end,
	GiveOrderToUnit = order,
	GiveOrderArrayToUnit = function(unitID, orders)
		for _, item in ipairs(orders) do order(unitID, item[1], item[2], item[3]) end
	end,
	IsReplay = function() return false end,
	ValidUnitID = function(unitID) return world.units[unitID] ~= nil end
}

local AREA = {1000, 0, 1000, 500}

local function addUnit(unitID, defID, queue, overrides)
	world.units[unitID] = {defID = defID, team = MY_TEAM, x = 1000, queue = {}}
	for key, value in pairs(overrides or {}) do world.units[unitID][key] = value end
	for _, command in ipairs(queue or {}) do push(unitID, command[1], command[2], command[3]) end
end

local function addEnemy(unitID, defID, overrides)
	addUnit(unitID, defID, {}, {team = 1})
	for key, value in pairs(overrides or {}) do world.units[unitID][key] = value end
end

local function start()
	world = {units = {}, tag = 0, frame = 0, selected = {}}
	WG = {}
	widget = {}
	widgetHandler = {RemoveWidget = function() end}
	dofile('Widgets/auto_unit_settings.lua')
	widget:Initialize()
end

local function run(frames)
	for _ = 1, frames or 60 do
		world.frame = world.frame + 1
		widget:GameFrame(world.frame)
	end
end

local function press(key, selected)
	world.selected = selected
	return widget:KeyPress(key, {alt = true, ctrl = false, shift = false}, false)
end

local NAMES = {[CMD.MOVE] = 'move', [CMD.FIGHT] = 'fight', [CMD.REPAIR] = 'repair', [CMD.RECLAIM] = 'reclaim'}

local function describe(unitID)
	local words = {}
	for _, command in ipairs(world.units[unitID].queue) do
		local count = #command.params
		words[#words + 1] = NAMES[command.id] .. (count == 4 and ' area' or (count == 1 or count == 5) and ' ' .. command.params[1] or '')
	end
	return table.concat(words, ', ')
end

local function assertEqual(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message or 'assertEqual', tostring(expected), tostring(actual)), 2)
	end
end

local tests = {}

--------------------------------------------------------------------------------
-- Alt+R
--------------------------------------------------------------------------------

function tests.altRSendsEveryIdleUnitOfTheTypeToRepairTheArea()
	start()
	addUnit(10, CONBOT, {{CMD.REPAIR, AREA}})
	addUnit(11, CONBOT)
	addUnit(12, CONBOT, {{CMD.RECLAIM, {77}}})
	addUnit(13, REZBOT)
	assertEqual(press(KEYSYMS.R, {10}), true, 'the key is used up')
	run()
	assertEqual(describe(10), 'repair area')
	assertEqual(describe(11), 'repair area')
	assertEqual(world.units[11].isRepeating, true, 'and keeps at it')
	assertEqual(describe(12), 'reclaim 77', 'busy')
	assertEqual(describe(13), '', 'another type')
end

function tests.altRAlsoSendsUnitsThatAreMadeLater()
	start()
	addUnit(10, CONBOT, {{CMD.REPAIR, AREA}})
	press(KEYSYMS.R, {10})
	addUnit(11, CONBOT, {{CMD.MOVE, {5, 0, 5}}, {CMD.MOVE, {6, 0, 6}}}) -- on its way to the rally point of the factory
	widget:UnitFinished(11, CONBOT, MY_TEAM)
	run()
	assertEqual(describe(11), 'repair area')
end

function tests.altRWithNothingSelectedEndsIt()
	start()
	addUnit(10, CONBOT, {{CMD.REPAIR, AREA}})
	press(KEYSYMS.R, {10})
	press(KEYSYMS.R, {})
	addUnit(11, CONBOT)
	run()
	assertEqual(describe(11), '')
end

function tests.altRWithoutAnAreaRepairChangesNothing()
	start()
	addUnit(10, CONBOT, {{CMD.REPAIR, {55}}})
	assertEqual(press(KEYSYMS.R, {10}) == true, false)
	addUnit(11, CONBOT)
	run()
	assertEqual(describe(11), '')
end

function tests.altRWithANewAreaMovesTheWholeType()
	start()
	addUnit(10, CONBOT, {{CMD.REPAIR, AREA}})
	addUnit(11, CONBOT)
	press(KEYSYMS.R, {10})
	run()
	world.units[10].queue = {}
	push(10, CMD.REPAIR, {3000, 0, 1000, 500})
	press(KEYSYMS.R, {10})
	run()
	assertEqual(world.units[11].queue[1].params[1], 3000)
	assertEqual(#world.units[11].queue, 1)
end

--------------------------------------------------------------------------------
-- Alt+W
--------------------------------------------------------------------------------

function tests.altWReclaimsEnemiesQuickestFirst()
	start()
	addUnit(10, CONBOT, {{CMD.REPAIR, {55, 1000, 0, 1000, 500}, {internal = true}}, {CMD.REPAIR, AREA}})
	addUnit(11, CONBOT)
	addEnemy(50, COSTLY)
	addEnemy(51, CHEAP)
	addEnemy(52, COSTLY, {health = 0.01}) -- a fifth of the work of the cheap one
	assertEqual(press(KEYSYMS.W, {10}), true)
	run()
	assertEqual(describe(10), 'reclaim 52, reclaim 51, reclaim 50', 'in place of the repair')
	assertEqual(describe(11), 'reclaim 52, reclaim 51, reclaim 50')
	assertEqual(world.units[11].queue[1].params[5], 500, 'the engine gives up a unit that leaves the area')
end

function tests.altWTakesOnlyWhatCanBeReclaimed()
	start()
	addUnit(10, CONBOT, {{CMD.REPAIR, AREA}})
	addEnemy(50, WALL)
	addEnemy(51, FIGHTER)
	addEnemy(52, CHEAP, {x = 3000})
	addEnemy(53, CHEAP, {isNeutral = true})
	press(KEYSYMS.W, {10})
	run()
	assertEqual(describe(10), '')
	addEnemy(54, CHEAP)
	run()
	assertEqual(describe(10), 'reclaim 54', 'an enemy that comes later')
end

function tests.altWOnATurretStaysInReach()
	start()
	addUnit(10, TURRET, {{CMD.REPAIR, {1000, 0, 1000, 2000}}})
	addUnit(11, TURRET, {{CMD.FIGHT, {1050, 0, 1050}}})
	addEnemy(50, CHEAP, {x = 1900})
	addEnemy(51, COSTLY, {x = 1300})
	press(KEYSYMS.W, {10})
	run()
	assertEqual(describe(11), 'reclaim 51', 'the standing order of an idle turret makes way')
	world.units[51] = nil
	world.units[11].queue = {}
	push(11, CMD.FIGHT, {1050, 0, 1050})
	run()
	assertEqual(describe(11), 'fight')
end

--------------------------------------------------------------------------------
-- The three keys together
--------------------------------------------------------------------------------

function tests.theLastKeyWins()
	start()
	addUnit(10, REZBOT, {{CMD.REPAIR, AREA}})
	addUnit(11, REZBOT)
	addEnemy(50, CHEAP)
	press(KEYSYMS.R, {10})
	run()
	press(KEYSYMS.W, {10})
	run()
	assertEqual(describe(11), 'reclaim 50', 'Alt+W after Alt+R')
	world.units[10].queue, world.units[11].queue = {}, {}
	push(10, CMD.RECLAIM, AREA)
	press(KEYSYMS.E, {10})
	run()
	assertEqual(describe(11), 'reclaim area', 'Alt+E after Alt+W')
end

function tests.altELeavesTypesWithAnotherWatchAlone()
	start()
	addUnit(10, REZBOT, {{CMD.RECLAIM, AREA}})
	press(KEYSYMS.E, {10})
	world.units[10].queue = {}
	push(10, CMD.REPAIR, AREA)
	press(KEYSYMS.R, {10})
	addUnit(11, REZBOT)
	widget:UnitFinished(11, REZBOT, MY_TEAM)
	run()
	assertEqual(describe(11), 'repair area')
end

function tests.altEAsksTheCommanderWreckGuard()
	start()
	local answer = {}
	WG['commander_wreck_guard'] = {areaOrders = function() return answer end}
	addUnit(10, REZBOT, {{CMD.RECLAIM, AREA}})
	press(KEYSYMS.E, {10})
	addUnit(11, REZBOT)
	run()
	assertEqual(describe(11), '', 'only a commander wreck in the area')
	answer = {{CMD.RECLAIM, {33000}, {'shift'}}}
	run()
	assertEqual(describe(11), 'reclaim 33000')
	answer = nil
	addUnit(12, REZBOT)
	run()
	assertEqual(describe(12), 'reclaim area', 'no commander wreck in the area')
end

local names, failed = {}, 0
for name in pairs(tests) do names[#names + 1] = name end
table.sort(names)
for _, name in ipairs(names) do
	local ok, err = pcall(tests[name])
	if ok then
		print('ok   ' .. name)
	else
		failed = failed + 1
		print('FAIL ' .. name .. ': ' .. tostring(err))
	end
end
if failed > 0 then
	error(failed .. ' test(s) failed')
end
print('all tests passed')
