-- Run with: lua tests/commander_wreck_guard_test.lua
-- luacheck: globals widget widgetHandler WG CMD Game Engine Spring UnitDefs FeatureDefs UnitDefNames
-- luacheck: globals assert dofile error pcall print setmetatable unpack

local unpack = unpack or table.unpack

local MAX_UNITS = 32000
local MY_TEAM = 0

-- The engine's addition to the math library; the options here are single bits.
math.bit_and = math.bit_and or function(bits, bit)
	return math.floor(bits / bit) % 2 == 1 and bit or 0
end

CMD = {
	STOP = 0, INSERT = 1, REMOVE = 2, MOVE = 10, PATROL = 15, FIGHT = 16, REPAIR = 40, RECLAIM = 90,
	OPT_META = 4, OPT_INTERNAL = 8, OPT_SHIFT = 32, OPT_CTRL = 64, OPT_ALT = 128
}
Game = {maxUnits = MAX_UNITS, mapSizeX = 8192, mapSizeZ = 8192}
Engine = {FeatureSupport = {}}

local TURRET, REZBOT, STRONG, COMMANDER, EVOLVED, SCAV_COMMANDER, TANK = 1, 2, 3, 4, 5, 6, 7

local function def(id, name, overrides)
	local result = {
		id = id, name = name, canMove = true, canReclaim = false, canAssist = false, isFactory = false, isBuilder = false,
		buildDistance = 0, reclaimSpeed = 0, customParams = {}
	}
	for key, value in pairs(overrides or {}) do result[key] = value end
	return result
end

local function builder(id, name, canMove, reach, speed)
	return def(id, name, {canMove = canMove, canReclaim = true, canAssist = true, isBuilder = true, buildDistance = reach, reclaimSpeed = speed})
end

UnitDefs = {
	[TURRET] = builder(TURRET, 'armnanotc', false, 400, 200),
	[REZBOT] = builder(REZBOT, 'armrectr', true, 100, 200),
	[STRONG] = builder(STRONG, 'armnanotct3', false, 400, 17000),
	[COMMANDER] = def(COMMANDER, 'armcom', {customParams = {iscommander = '1'}}),
	[EVOLVED] = def(EVOLVED, 'armcomlvl5', {customParams = {iscommander = '1'}}),
	[SCAV_COMMANDER] = def(SCAV_COMMANDER, 'armcom_scav', {customParams = {isscavcommander = '1'}}),
	[TANK] = def(TANK, 'armstump')
}
UnitDefNames = {}
for _, unitDef in pairs(UnitDefs) do UnitDefNames[unitDef.name] = unitDef end
FeatureDefs = {[1] = {reclaimable = true, autoreclaim = true}, [2] = {reclaimable = false, autoreclaim = false}}

--------------------------------------------------------------------------------
-- A fake engine that carries out orders on real queues, at once
--------------------------------------------------------------------------------

local world

local function options(bits)
	local function has(bit) return math.floor(bits / bit) % 2 == 1 end
	return {
		coded = bits, meta = has(CMD.OPT_META), internal = has(CMD.OPT_INTERNAL), shift = has(CMD.OPT_SHIFT),
		ctrl = has(CMD.OPT_CTRL), alt = has(CMD.OPT_ALT)
	}
end

local function bitsOf(opts)
	if type(opts) == 'number' then return opts end
	local bits = 0
	for _, name in ipairs(opts or {}) do bits = bits + CMD['OPT_' .. name:upper()] end
	return bits
end

local function push(queue, position, id, params, bits)
	world.tag = world.tag + 1
	table.insert(queue, position, {id = id, params = params, options = options(bits), tag = world.tag})
end

local function order(unitID, id, params, opts)
	local queue, bits = world.units[unitID].queue, bitsOf(opts)
	world.orders = world.orders + 1
	if id == CMD.INSERT then
		local position = params[1]
		if position < 0 then position = position + #queue + 1 end
		push(queue, math.min(position, #queue) + 1, params[2], {unpack(params, 4)}, params[3])
	elseif id == CMD.REMOVE then
		for _, tag in ipairs(params) do
			for i = #queue, 1, -1 do
				if queue[i].tag == tag then table.remove(queue, i) end
			end
		end
	else
		if not options(bits).shift then
			for i = #queue, 1, -1 do queue[i] = nil end
		end
		if id ~= CMD.STOP then push(queue, #queue + 1, id, params, bits) end
	end
end

local function inCylinder(list, x, z, radius, accepts)
	local found = {}
	for id, item in pairs(list) do
		if (item.x - x) ^ 2 + (item.z - z) ^ 2 <= radius ^ 2 and (not accepts or accepts(item)) then found[#found + 1] = id end
	end
	table.sort(found)
	return found
end

Spring = {
	Echo = function(text) world.echoes[#world.echoes + 1] = text end,
	GetAllFeatures = function() return inCylinder(world.features, 0, 0, 1e6) end,
	GetFeatureDefID = function(id) return world.features[id] and world.features[id].defID end,
	GetFeatureHealth = function(id) return 100, 100, world.features[id].resurrectProgress or 0 end,
	GetFeaturePosition = function(id)
		local feature = world.features[id]
		if feature then return feature.x, 0, feature.z end
	end,
	GetFeatureRadius = function() return 20 end,
	GetFeatureResources = function(id)
		local feature = world.features[id]
		if feature then return feature.metal * feature.left, feature.metal, 0, 0, feature.left, feature.metal * 6 end
	end,
	GetFeatureResurrect = function(id) return world.features[id] and world.features[id].into or '' end,
	GetFeaturesInCylinder = function(x, z, radius) return inCylinder(world.features, x, z, radius) end,
	GetGameFrame = function() return world.frame end,
	GetGameSpeed = function() return 1, 1, false end,
	GetMyTeamID = function() return MY_TEAM end,
	GetSelectedUnits = function() return world.selected end,
	GetSpectatingState = function() return false end,
	GetTeamResources = function() return world.metal, 1000 end,
	GetTeamUnitsByDefs = function(team, defIDs)
		local wanted = {}
		for _, defID in ipairs(defIDs) do wanted[defID] = true end
		return inCylinder(world.units, 0, 0, 1e6, function(unit) return unit.team == team and wanted[unit.defID] end)
	end,
	GetUnitCommandCount = function(id) return #world.units[id].queue end,
	GetUnitCurrentCommand = function(id, index)
		local command = world.units[id].queue[index or 1]
		if command then return command.id, command.options.coded, command.tag, unpack(command.params) end
	end,
	GetUnitDefID = function(id) return world.units[id] and world.units[id].defID end,
	GetUnitIsBeingBuilt = function(id) return world.units[id].beingBuilt or false end,
	GetUnitPosition = function(id) return world.units[id].x, 0, world.units[id].z end,
	GetUnitRadius = function() return 20 end,
	GetUnitsInCylinder = function(x, z, radius, team)
		return inCylinder(world.units, x, z, radius, function(unit) return team == nil or unit.team == team end)
	end,
	GiveOrderToUnit = order,
	GiveOrderArrayToUnit = function(unitID, orders)
		for _, item in ipairs(orders) do order(unitID, item[1], item[2], item[3]) end
	end,
	IsReplay = function() return false end,
	ValidFeatureID = function(id) return world.features[id] ~= nil end,
	ValidUnitID = function(id) return world.units[id] ~= nil end
}

local function addUnit(id, defID, x, queue, overrides)
	local unit = {defID = defID, x = x, z = 1000, team = MY_TEAM, queue = {}}
	for key, value in pairs(overrides or {}) do unit[key] = value end
	world.units[id] = unit
	for _, command in ipairs(queue or {}) do
		push(unit.queue, #unit.queue + 1, command[1], command[2], bitsOf(command[3]))
	end
end

local function addFeature(id, into, x, overrides)
	local feature = {defID = 1, into = into, x = x, z = 1000, left = 1, metal = 1250}
	for key, value in pairs(overrides or {}) do feature[key] = value end
	world.features[id] = feature
end

local function run(frames)
	for _ = 1, frames or 30 do
		world.frame = world.frame + 1
		widget:GameFrame(world.frame)
	end
end

local function removeFeature(id)
	widget:FeatureDestroyed(id)
	world.features[id] = nil
end

-- Starts the widget in the world that `setUp` builds.
local function start(setUp)
	world = {units = {}, features = {}, tag = 0, frame = 0, metal = 100, selected = {}, echoes = {}, orders = 0}
	WG = {}
	widget = {}
	widgetHandler = {RemoveWidget = function() world.removed = true end}
	setUp()
	dofile('Widgets/cmd_commander_wreck_guard.lua')
	widget:Initialize()
end

--------------------------------------------------------------------------------
-- What a queue looks like
--------------------------------------------------------------------------------

local NAMES = {[CMD.MOVE] = 'move', [CMD.FIGHT] = 'fight', [CMD.PATROL] = 'patrol', [CMD.REPAIR] = 'repair', [CMD.RECLAIM] = 'reclaim'}

local function describe(unitID)
	local words = {}
	for _, command in ipairs(world.units[unitID].queue) do
		local word = command.id < 0 and 'build' or NAMES[command.id]
		if command.id == CMD.RECLAIM and #command.params ~= 4 then
			word = word .. ' ' .. (command.params[1] - MAX_UNITS)
		elseif command.id == CMD.RECLAIM then
			word = word .. ' area'
		elseif command.id == CMD.REPAIR then
			word = word .. ' ' .. command.params[1]
		elseif command.id == CMD.FIGHT and command.options.alt then
			word = word .. ' safe'
		end
		words[#words + 1] = word
	end
	return table.concat(words, ', ')
end

local function assertEqual(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message or 'assertEqual', tostring(expected), tostring(actual)), 2)
	end
end

local function wreck(id) return MAX_UNITS + id end
local STANDING_FIGHT = {CMD.FIGHT, {1050, 0, 1050}, {'meta'}}
local function pick(id) return {CMD.RECLAIM, {wreck(id), 1000, 0, 1000, 400}, {'meta', 'internal'}} end
local AREA = {1000, 0, 1000, 500}

local tests = {}

--------------------------------------------------------------------------------
-- The player's own clicks
--------------------------------------------------------------------------------

function tests.aClickOnACommanderWreckIsRefused()
	start(function()
		addFeature(1, 'armcom', 1000)
		addFeature(2, 'armcomlvl5', 1100)
		addFeature(3, 'armcom_scav', 1200)
		addFeature(4, 'armstump', 1300)
	end)
	run(1)
	local function refused(id) return widget:CommandNotify(CMD.RECLAIM, {wreck(id)}, {}) == true end
	assertEqual(refused(1), true, 'commander')
	assertEqual(refused(2), true, 'evolved commander')
	assertEqual(refused(3), true, 'scav commander')
	assertEqual(refused(4), false, 'tank')
end

function tests.aClickWithSpaceIsLetThrough()
	start(function() addFeature(1, 'armcom', 1000) end)
	run(1)
	assertEqual(widget:CommandNotify(CMD.RECLAIM, {wreck(1)}, {meta = true}) == true, false)
end

function tests.anAreaOrderLeavesOutTheCommander()
	start(function()
		addFeature(1, 'armcom', 1010)
		addFeature(2, 'armstump', 1200)
		addFeature(3, 'armstump', 1100)
		addFeature(4, '', 1050, {defID = 2})
		addUnit(10, REZBOT, 1000, {{CMD.MOVE, {5, 0, 5}}})
		world.selected = {10}
	end)
	run(1)
	assertEqual(widget:CommandNotify(CMD.RECLAIM, AREA, {}), true, 'taken over')
	assertEqual(describe(10), 'reclaim 3, reclaim 2', 'nearest first')
end

function tests.aQueuedAreaOrderKeepsTheQueue()
	start(function()
		addFeature(1, 'armcom', 1010)
		addFeature(2, 'armstump', 1200)
		addUnit(10, REZBOT, 1000, {{CMD.MOVE, {5, 0, 5}}})
		world.selected = {10}
	end)
	run(1)
	widget:CommandNotify(CMD.RECLAIM, AREA, {shift = true})
	assertEqual(describe(10), 'move, reclaim 2')
end

function tests.otherAreaOrdersAreLeftAlone()
	start(function()
		addFeature(1, 'armcom', 4000)
		addFeature(2, 'armstump', 1200)
		addUnit(10, REZBOT, 1000)
		world.selected = {10}
	end)
	run(1)
	assertEqual(widget:CommandNotify(CMD.RECLAIM, AREA, {}) == true, false, 'no commander in the circle')
	assertEqual(widget:CommandNotify(CMD.RECLAIM, {4000, 0, 1000, 500}, {meta = true}) == true, false, 'Space is the game\'s enemies-only area')
end

--------------------------------------------------------------------------------
-- Nano turrets
--------------------------------------------------------------------------------

function tests.aTurretInReachSkipsTheCommander()
	start(function()
		addFeature(1, 'armcom', 1300)
		addUnit(10, TURRET, 1000, {pick(1), STANDING_FIGHT})
		addUnit(11, TURRET, 3000, {STANDING_FIGHT})
	end)
	run()
	assertEqual(describe(10), 'fight safe')
	assertEqual(describe(11), 'fight', 'out of reach')
end

function tests.aPlayersOrderOnATurretStaysInFront()
	start(function()
		addFeature(1, 'armcom', 1300)
		addUnit(20, TANK, 1100, {}, {beingBuilt = true})
		addUnit(10, TURRET, 1000, {{CMD.REPAIR, {20}}, STANDING_FIGHT})
	end)
	run()
	assertEqual(describe(10), 'repair 20, fight safe')
end

function tests.anIdleTurretGetsTheSafeFight()
	start(function()
		addFeature(1, 'armcom', 1300)
		addUnit(10, TURRET, 1000, {STANDING_FIGHT})
	end)
	run()
	order(10, CMD.FIGHT, {1050, 0, 1050}, {'meta'}) -- the game's own answer to an idle turret
	widget:UnitIdle(10, TURRET, MY_TEAM)
	assertEqual(describe(10), 'fight safe')
end

function tests.aGuardedTurretStillHelpsToBuild()
	start(function()
		addFeature(1, 'armcom', 1300)
		addUnit(10, TURRET, 1000, {STANDING_FIGHT})
		addUnit(20, TANK, 1200, {}, {beingBuilt = true})
		addUnit(21, TANK, 1100, {}, {beingBuilt = true})
		addUnit(22, TANK, 1050)
		addUnit(23, TANK, 1900, {}, {beingBuilt = true})
	end)
	run()
	assertEqual(describe(10), 'repair 21, fight safe', 'the nearest one in reach')
end

function tests.aGuardedTurretLeavesAFrameThatIsBeingReclaimed()
	start(function()
		addFeature(1, 'armcom', 1300)
		addUnit(10, TURRET, 1000, {STANDING_FIGHT})
		addUnit(20, TANK, 1200, {}, {beingBuilt = true})
		addUnit(11, REZBOT, 1200, {{CMD.RECLAIM, {20}}})
	end)
	run()
	assertEqual(describe(10), 'fight safe')
end

function tests.aGuardedTurretStillReclaimsOtherWrecks()
	local function setUp()
		addFeature(1, 'armcom', 1100)
		addFeature(2, 'armstump', 1200)
		addUnit(10, TURRET, 1000, {STANDING_FIGHT})
	end
	start(setUp)
	run()
	assertEqual(describe(10), 'reclaim 2, fight safe')
	start(function()
		setUp()
		world.metal = 1000
	end)
	run()
	assertEqual(describe(10), 'fight safe', 'metal storage is full')
end

function tests.turretsGoBackToNormalWithoutTheWreck()
	start(function()
		addFeature(1, 'armcom', 1300)
		addUnit(10, TURRET, 1000, {STANDING_FIGHT})
	end)
	run()
	removeFeature(1)
	run()
	assertEqual(describe(10), 'fight')
end

function tests.turretsGoBackToNormalWithoutTheWidget()
	start(function()
		addFeature(1, 'armcom', 1300)
		addUnit(10, TURRET, 1000, {STANDING_FIGHT})
	end)
	run()
	widget:Shutdown()
	assertEqual(describe(10), 'fight')
end

--------------------------------------------------------------------------------
-- What the engine and other widgets order
--------------------------------------------------------------------------------

function tests.anAreaInTheQueueIsSpelledOut()
	start(function()
		addFeature(1, 'armcom', 1010)
		addFeature(2, 'armstump', 1200)
		addUnit(10, REZBOT, 1000, {pick(1), {CMD.RECLAIM, AREA}, {CMD.MOVE, {5, 0, 5}}})
	end)
	run()
	assertEqual(describe(10), 'reclaim 2, move')
	assertEqual(world.units[10].queue[1].options.internal, true, 'a unit on repeat does not queue it again')
end

function tests.anAreaWithOnlyACommanderIsDropped()
	start(function()
		addFeature(1, 'armcom', 1010)
		addUnit(10, REZBOT, 1000, {pick(1), {CMD.RECLAIM, AREA}})
	end)
	run()
	assertEqual(describe(10), '')
end

function tests.anOrderOnTheWreckIsTakenOutOfAnyPlaceInTheQueue()
	local queue = {{CMD.RECLAIM, {wreck(2)}}, {CMD.RECLAIM, {wreck(3)}}, {CMD.RECLAIM, {wreck(4)}}, {CMD.RECLAIM, {wreck(1)}}, {CMD.RECLAIM, {wreck(5)}}}
	start(function()
		addFeature(1, 'armcom', 3000)
		for id = 2, 5 do addFeature(id, 'armstump', 1000 + id) end
		addUnit(10, REZBOT, 1000, queue)
	end)
	widget:UnitCommand(10, REZBOT, MY_TEAM, CMD.RECLAIM, {wreck(1)}, {shift = true})
	run(2)
	assertEqual(describe(10), 'reclaim 2, reclaim 3, reclaim 4, reclaim 5')
end

function tests.aBuilderOnPatrolWalksPastTheWreck()
	start(function()
		addFeature(1, 'armcom', 1100)
		addUnit(10, REZBOT, 1000, {pick(1), {CMD.FIGHT, {1000, 0, 1000, 3000, 0, 1000}, {'internal'}}, {CMD.PATROL, {3000, 0, 1000}}})
	end)
	run()
	assertEqual(describe(10), 'move, fight, patrol')
	assertEqual(world.units[10].queue[1].params[1], 3000, 'to where the fight goes')
end

function tests.aBuilderAtTheEndOfItsFightGivesItUp()
	start(function()
		addFeature(1, 'armcom', 1100)
		addUnit(10, REZBOT, 1000, {pick(1), {CMD.FIGHT, {1000, 0, 1000, 1010, 0, 1000}, {'internal'}}, {CMD.PATROL, {3000, 0, 1000}}})
	end)
	run()
	assertEqual(describe(10), 'patrol')
end

function tests.aBuildingOnTopOfTheWreckIsCancelled()
	start(function()
		addFeature(1, 'armcom', 1050)
		addUnit(10, REZBOT, 1000, {{CMD.RECLAIM, {wreck(1)}, {'internal'}}, {-5, {1050, 0, 1000, 0}}, {CMD.MOVE, {5, 0, 5}}})
	end)
	run()
	assertEqual(describe(10), 'move')
end

function tests.nothingIsOrderedWithoutACommanderWreck()
	start(function()
		addFeature(2, 'armstump', 1200)
		addUnit(10, TURRET, 1000, {pick(2), STANDING_FIGHT})
		addUnit(11, REZBOT, 1000, {{CMD.RECLAIM, AREA}})
	end)
	run()
	assertEqual(world.orders, 0)
end

function tests.aCommanderThatDiesLaterIsGuardedToo()
	start(function() addUnit(10, TURRET, 1000, {STANDING_FIGHT}) end)
	run()
	addFeature(1, 'corcom', 1300, {into = 'armcom'})
	widget:FeatureCreated(1)
	run(2)
	assertEqual(describe(10), 'fight safe')
end

--------------------------------------------------------------------------------
-- Space + click: reclaim most of it
--------------------------------------------------------------------------------

local function startPermitted(setUp, selected)
	start(function()
		addFeature(1, 'armcom', 1050)
		setUp()
		world.selected = selected
	end)
	widget:CommandNotify(CMD.RECLAIM, {wreck(1)}, {meta = true})
end

function tests.aPermittedReclaimGoesOn()
	startPermitted(function() addUnit(10, REZBOT, 1000, {{CMD.RECLAIM, {wreck(1)}}}) end, {10})
	run()
	assertEqual(describe(10), 'reclaim 1')
end

function tests.aPermittedReclaimIsOnlyForTheOrderedUnits()
	startPermitted(function()
		addUnit(10, REZBOT, 1000, {{CMD.RECLAIM, {wreck(1)}}})
		addUnit(11, REZBOT, 1000, {{CMD.RECLAIM, {wreck(1)}}})
		addUnit(12, TURRET, 1000, {pick(1), STANDING_FIGHT})
	end, {10, 12})
	run()
	assertEqual(describe(10), 'reclaim 1')
	assertEqual(describe(11), '', 'not ordered by the player')
	assertEqual(describe(12), 'fight safe', 'a pick of the engine')
end

function tests.aPermittedReclaimEndsWithSomeLeft()
	startPermitted(function()
		addUnit(10, REZBOT, 1000, {{CMD.RECLAIM, {wreck(1)}}})
		addUnit(11, REZBOT, 2500, {{CMD.RECLAIM, {wreck(1)}}})
	end, {10, 11})
	world.features[1].left = 0.1
	run()
	assertEqual(describe(10), '')
	assertEqual(describe(11), '', 'still on its way')
	assertEqual(widget:CommandNotify(CMD.RECLAIM, {wreck(1)}, {}), true, 'guarded again')
end

function tests.strongBuildersAreSentAwayFirst()
	startPermitted(function()
		addUnit(10, REZBOT, 1000, {{CMD.RECLAIM, {wreck(1)}}})
		addUnit(11, STRONG, 1000, {{CMD.RECLAIM, {wreck(1)}}, STANDING_FIGHT})
	end, {10, 11})
	run()
	assertEqual(describe(10), 'reclaim 1')
	assertEqual(describe(11), 'fight safe')
end

--------------------------------------------------------------------------------
-- For other widgets
--------------------------------------------------------------------------------

function tests.otherWidgetsCanAsk()
	start(function()
		addFeature(1, 'armcom', 1010)
		addFeature(2, 'armstump', 1200)
		addUnit(10, REZBOT, 1000)
	end)
	run(1)
	local guard = WG['commander_wreck_guard']
	assertEqual(guard.isProtectedFeature(1), true)
	assertEqual(guard.isProtectedFeature(2), false)
	assertEqual(guard.areaOrders(10, {4000, 0, 4000, 100}), nil, 'no commander in the area')
	assertEqual(#guard.areaOrders(10, AREA), 1)
	removeFeature(2)
	assertEqual(#guard.areaOrders(10, AREA), 0, 'nothing but the commander')
end

function tests.wrecksThatTheScavGuardKeepsAreNotHandedOut()
	start(function()
		addFeature(1, 'armcom', 1010)
		addFeature(2, 'armstump', 1200)
		addUnit(10, REZBOT, 1000)
	end)
	WG['scav_constructor_guard'] = {isProtectedFeature = function(id) return id == 2 end}
	run(1)
	assertEqual(#WG['commander_wreck_guard'].areaOrders(10, AREA), 0)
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
