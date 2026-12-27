-- Run with: lua tests/gui_eco_build_orders_test.lua
-- luacheck: globals _G type setmetatable dofile print os pcall error next include
-- Covers Eco Build Orders: which units count as economy, how the played economy follows the
-- engine's rules (build time, empty stocks, converters, sites, walking), and that the search only
-- ever returns a plan that plays out at least as well as the rule of thumb.

local ROOT = 'Widgets/gui_eco_build_orders/include/'
function include(path)
	return dofile(path)
end
local Catalog = dofile(ROOT .. 'catalog.lua')
local Economy = dofile(ROOT .. 'economy.lua')
local Planner = dofile(ROOT .. 'planner.lua')
local Panel = dofile(ROOT .. 'panel.lua')

local failures = 0

local function eq(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

local function near(actual, expected, message, tolerance)
	if type(actual) ~= 'number' or math.abs(actual - expected) > (tolerance or 1e-6) * math.max(1, math.abs(expected)) then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

local function test(name, body)
	local ok, message = pcall(body)
	print((ok and '  ok   ' or '  FAIL ') .. name)
	if not ok then
		failures = failures + 1
		print('         ' .. tostring(message))
	end
end

--------------------------------------------------------------------------------
-- Defs in the shape of the engine's UnitDefs (custom params are strings there)
--------------------------------------------------------------------------------

local COM, MEX, SOLAR, CONVERTER, LAB, CON, NANO, MOHO, TURRET, TIDAL, PAD, DEAR_MEX, SCAV_SOLAR = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13

local function def(name, fields)
	local unitDef = {
		name = name, translatedHumanName = name:upper(), metalCost = 100, energyCost = 0, buildTime = 3000,
		buildSpeed = 0, buildDistance = 0, energyMake = 0, energyUpkeep = 0, metalMake = 0, metalUpkeep = 0,
		extractsMetal = 0, windGenerator = 0, tidalGenerator = 0, energyStorage = 0, metalStorage = 0,
		isBuilder = false, isFactory = false, canMove = false, speed = 0, buildOptions = {}, customParams = {},
		minWaterDepth = -10000,
	}
	for key, value in pairs(fields) do
		unitDef[key] = value
	end
	return unitDef
end

local UNIT_DEFS = {
	[COM] = def('com', { isBuilder = true, canMove = true, speed = 40, buildSpeed = 300, buildDistance = 100, energyMake = 30, metalMake = 2,
		buildOptions = { MEX, SOLAR, CONVERTER, LAB, TURRET, TIDAL, DEAR_MEX, SCAV_SOLAR }, customParams = { spawnpad_unit = 'pad' } }),
	[MEX] = def('mex', { metalCost = 50, energyCost = 500, buildTime = 1800, extractsMetal = 0.001, energyUpkeep = 3 }),
	[SOLAR] = def('solar', { metalCost = 150, energyUpkeep = -20 }),
	[CONVERTER] = def('converter', { metalCost = 1, energyCost = 1000, customParams = { energyconv_capacity = '70', energyconv_efficiency = '0.01' } }),
	[LAB] = def('lab', { metalCost = 500, buildTime = 6000, isBuilder = true, isFactory = true, buildSpeed = 150, buildOptions = { CON },
		customParams = { quickstart_discountable = '1' } }),
	[CON] = def('con', { energyCost = 1000, isBuilder = true, canMove = true, speed = 40, buildSpeed = 100, buildDistance = 100,
		buildOptions = { MEX, SOLAR, CONVERTER, NANO, MOHO } }),
	[NANO] = def('nano', { metalCost = 200, buildTime = 4000, isBuilder = true, buildSpeed = 200, buildDistance = 400 }),
	[MOHO] = def('moho', { metalCost = 600, buildTime = 12000, extractsMetal = 0.004 }),
	[TURRET] = def('turret', { weapons = { {} } }),
	[TIDAL] = def('tidal', { tidalGenerator = 1, minWaterDepth = 10 }),
	-- What tweaked games add: the same extractor at a higher price, and a copy of the solar collector.
	[DEAR_MEX] = def('dearmex', { metalCost = 200, energyCost = 500, buildTime = 1800, extractsMetal = 0.001, energyUpkeep = 3 }),
	[SCAV_SOLAR] = def('solar_scav', { metalCost = 150, energyUpkeep = -20 }),
	-- The turret some games put next to a start unit.
	[PAD] = def('pad', { id = PAD, isBuilder = true, buildSpeed = 1000, buildDistance = 1250 }),
}

local WORLD = { wind = 10, tidal = 20, hasWater = false }

local function catalog()
	return Catalog.new(UNIT_DEFS, WORLD, { COM })
end

-- An economy with a commander in the base and resources to spare.
local function economy(fields)
	local start = {
		time = 0, metal = 5000, energy = 5000, metalStorage = 10000, energyStorage = 10000, base = { x = 0, z = 0 },
		units = { { def = COM } }, sites = {}, rules = { placeSeconds = 0, walkFactor = 1 },
	}
	for key, value in pairs(fields or {}) do
		start[key] = value
	end
	return Economy.new(catalog(), start)
end

-- Gives the orders in turn to whoever asks; then everybody waits.
local function orders(...)
	local list, at = { ... }, 0
	return function(_, _, refused)
		if refused then
			return Economy.WAIT
		end
		at = at + 1
		return list[at] or Economy.WAIT
	end
end

--------------------------------------------------------------------------------

print('catalog')

test('holds what gives metal, energy or build power, and what leads to it', function()
	local options = catalog().options
	eq(options[TURRET], nil, 'a turret is no economy')
	eq(options[TIDAL], nil, 'a tidal generator needs water')
	eq(options[LAB] ~= nil, true, 'a factory counts through the builders it makes')
	eq(options[MOHO] ~= nil, true, 'reached through the lab and its constructor')
	eq(options[SOLAR].energyIncome, 20, 'energy made as a negative upkeep')
	eq(options[MEX].site, 'metal', 'an extractor needs a metal spot')
	eq(#options[COM].builds, 4, 'the commander builds the four that count: not the dearer extractor, nor the copy of the solar collector')
	eq(options[COM].builds[2], SOLAR, 'of two that are the same the first stays')
	eq(catalog().conversion, 0.01, 'the best converter')
end)

print('economy')

test('a building takes its build time over the build power', function()
	local played = economy():run(100, orders(SOLAR))
	near(played.energyIncome, 30 + 20, 'the solar collector is done')
	local busy = economy():run(9.9, orders(SOLAR))
	near(busy.energyIncome, 30, 'not before 3000 / 300 seconds')
	near(busy.metal, 5000 + 2 * 9.9 - 150 * 0.99, 'metal is paid as the building grows')
end)

test('an empty stock slows the building to what the income pays for', function()
	local played = economy({ metal = 0 }):run(74, orders(SOLAR))
	near(played.energyIncome, 30, '150 metal at 2 a second is not paid in 74 seconds')
	played:run(76, orders())
	near(played.energyIncome, 50, 'it is in 75')
	near(played.stalled, 75, 'and the builder was held back all that time', 0.01)
end)

test('a builder walks to a site, and a better extractor takes the place of the one there', function()
	local sites = { { kind = 'metal', x = 500, z = 0, worth = 2000, level = 0 } }
	local played = economy({ sites = sites }):run(15.9, orders(MEX))
	near(played.metalIncome, 2, 'still walking and building: (500 - 100) / 40 + 1800 / 300 seconds')
	played:run(16.1, orders())
	near(played.metalIncome, 2 + 2000 * 0.001, 'the extractor gives its share of the spot')
	eq(#played:choices(played.builders[1]), 3, 'the spot is taken: no second extractor is offered')

	local con = economy({ sites = sites, units = { { def = CON }, { def = MEX, site = 1 } } })
	near(con.metalIncome, 2, 'the extractor that stands there')
	con:run(1000, orders(MOHO))
	near(con.metalIncome, 8, 'four times the spot for the tech 2 one, not five')
end)

test('converters turn the energy left over into metal, above their level only', function()
	local start = { energy = 0, energyStorage = 1000, units = { { def = COM }, { def = CONVERTER } } }
	local played = economy(start):run(25, orders())
	near(played.produced, 2 * 25, 'no metal from energy while the stock climbs to 750')
	played:run(125, orders())
	near(played.produced, 2 * 125 + 30 * 0.01 * 100, 'then all of the 30 a second')
	near(played.energy, 750, 'and the stock stays on the level')
	near(played:income(), 2.3, 'the income that lasts')
end)

test('a construction turret helps what is built in its reach without an order', function()
	local alone = economy({ units = { { def = CON } } }):run(29, orders(SOLAR))
	near(alone.energyIncome, 0, '3000 / 100 seconds for the constructor alone')
	local helped = economy({ units = { { def = CON }, { def = NANO } } })
	helped.log = {}
	helped:run(11, orders(SOLAR))
	near(helped.energyIncome, 20, '3000 / 300 seconds with the turret')
	for _, entry in ipairs(helped.log) do
		eq(entry.builder, 'con#1', 'the turret got no order')
	end
end)

test('quick start builds at once what its budget pays, and the first factory at its discount', function()
	-- A solar collector costs 150 metal + 3000 build time / 300 = 160 of the budget.
	local played = economy({ units = { { def = COM, quick = true } }, quick = { budget = 300, range = 600, discount = 500 } })
	played:run(0, orders(SOLAR, SOLAR))
	near(played.energyIncome, 50, 'the first one stands at once')
	near(played.metal, 5000, 'and cost no metal')
	near(played.jobs[1].progress, 140 / 160, 'the second one as far as the budget went')
	played:run(2, orders(LAB))
	near(played.energyIncome, 70, 'the commander built the rest: an eighth of 3000 / 300 seconds')
	near(played.metal, 5000 + 2 * 2 - 150 / 8, 'and paid an eighth of it', 1e-3)
	eq(played.counts[LAB], 1, 'the lab is paid by the discount: 500 of 500 + 6000 / 300')
	played:run(30, orders(LAB)) -- the commander waited 15 seconds for an order first
	eq(played.counts[LAB], 1, 'a second lab is built the usual way: 6000 / 300 seconds')
	played:run(40, orders())
	eq(played.counts[LAB], 2, 'and stands after them')
end)

test('a quick start budget that is not used comes back as metal', function()
	local played = economy({ metal = 1000, units = { { def = COM, quick = true } }, quick = { budget = 300, range = 600, discount = 0 } })
	played:run(1, orders())
	near(played.metal, 1000 + 300 + 2, 'the budget and a second of income')
end)

test('a job under way goes on with the builder that works on it', function()
	local played = economy({ jobs = { { def = SOLAR, x = 0, z = 0, progress = 0.5 } }, units = { { def = COM, job = 1 } } })
	played:run(5.1, orders())
	near(played.energyIncome, 50, 'half a solar collector left')
end)

test('a job under way counts for the share of it that is built', function()
	local played = economy():run(5, orders(SOLAR))
	near(played:income(), 2, 'the income as it is')
	local start = { energy = 0, energyStorage = 1000, units = { { def = COM }, { def = CONVERTER } } }
	near(economy(start):run(5, orders(SOLAR)):prospect(), 2 + (30 + 0.5 * 20) * 0.01, 'half a solar collector feeds the converter half its energy')
end)

test('a copy made in the tables of an old one plays like a fresh copy', function()
	local start = economy({ units = { { def = COM }, { def = CON }, { def = NANO } }, sites = { { kind = 'metal', x = 300, z = 0, worth = 2000, level = 0 } } })
	local fresh = start:clone():run(60, orders(MEX, SOLAR, CONVERTER, SOLAR))
	local used = start:clone():run(200, orders(LAB, MOHO, SOLAR, NANO, CON)) -- another game, further on
	local again = start:clone(used):run(60, orders(MEX, SOLAR, CONVERTER, SOLAR))
	for _, key in ipairs({ 'time', 'metal', 'energy', 'metalIncome', 'energyIncome', 'produced', 'stalled', 'metalStorage' }) do
		eq(again[key], fresh[key], key)
	end
	eq(#again.builders, #fresh.builders, 'builders')
	eq(#again.jobs, #fresh.jobs, 'jobs')
	eq(again.counts[LAB], fresh.counts[LAB], 'nothing left of the old game')
end)

test('a copy plays on without changing the original', function()
	local original = economy()
	original.log = {}
	original:run(5, orders(SOLAR))
	original:clone():run(50, orders())
	eq(original.time, 5, 'time')
	eq(#original.jobs, 1, 'the solar collector is still being built')
	eq(original.log[1].finished, nil, 'and its order is not marked done')
end)

print('planner')

local function opening()
	local sites = {}
	for i, away in ipairs({ 200, 300, 600, 900, 1200 }) do
		sites[i] = { kind = 'metal', x = away, z = 0, worth = 2000, level = 0 }
	end
	return economy({ metal = 1000, energy = 1000, metalStorage = 1000, energyStorage = 1000, sites = sites, rules = {} })
end

test('a walk never returns a plan that plays out worse than the rule of thumb', function()
	local start = opening()
	local thumb = Planner.score(Planner.play(start, {}, 240), 240)
	local plan = Planner.walk(start, {}, { horizon = 240 })
	eq(plan.score >= thumb, true, 'the first walk')
	local again = Planner.walk(start, plan.queues, { horizon = 240 })
	eq(again.score >= plan.score, true, 'a walk over its own plan')
	near(Planner.score(Planner.play(start, again.queues, 240), 240), again.score, 'the plan plays out as the walk said')
end)

test('the search gives the same plan every time', function()
	local one, two = Planner.search(opening(), { horizon = 240 }), Planner.search(opening(), { horizon = 240 })
	eq(one.score, two.score, 'score')
	eq(#one.log, #two.log, 'orders')
	eq(one.income > 2 + 5 * 2, true, 'all five spots and more by minute four')
end)

test('a kicked plan is kept only when it plays out better', function()
	local start = opening()
	local plan = Planner.search(start, { horizon = 240 })
	local best = plan
	for kick = 1, 6 do
		best = Planner.kick(start, best, { horizon = 240, kick = kick })
	end
	eq(best.score >= plan.score, true, 'never worse')
	near(Planner.score(Planner.play(start, best.queues, 240), 240), best.score, 'and it plays out as said')
end)

test('orders past the window, or past the plays a walk may take, are left to the plan', function()
	local full = Planner.walk(opening(), {}, { horizon = 240 })
	local windowed = Planner.walk(opening(), {}, { horizon = 240, window = 30 })
	eq(windowed.plays < full.plays, true, 'fewer plays')
	local short = Planner.walk(opening(), {}, { horizon = 240, plays = 20 })
	eq(short.plays < 40, true, 'the walk stops trying: ' .. short.plays)
	eq(short.economy.time, 240, 'and still plays to the horizon')
end)

-- One play of a big game runs for seconds, and one event in it can ask a thousand builders: held
-- in one frame, either freezes the game.
test('a play pauses after every event and every builder it asks, the first play of a walk too', function()
	local step, events, most = Economy.step, 0, 0
	Economy.step = function(...)
		events = events + 1
		most = math.max(most, events)
		return step(...)
	end
	local ok, message = pcall(Planner.walk, opening(), {}, { horizon = 240, plays = 5, pause = function() events = 0 end })
	Economy.step = step
	eq(ok, true, tostring(message))
	eq(most, 1, 'events between two pauses')

	local units, pauses = {}, 0
	for i = 1, 50 do
		units[i] = { def = CON }
	end
	economy({ units = units }):run(0, orders(), function() pauses = pauses + 1 end)
	eq(pauses, 50, 'pauses while 50 builders get their first order')
end)

test('the steps name what is built, and for a helper what it helps with', function()
	local start = economy({ units = { { def = COM }, { def = CON } } })
	start.log = {}
	start:run(20, orders(SOLAR, Economy.ASSIST))
	local steps = Planner.steps({ log = start.log })
	eq(steps[1].label, 'SOLAR', 'the building')
	eq(steps[2].assists, true, 'the helper')
	eq(steps[2].label, 'SOLAR', 'what it helps with')
	near(steps[1].finished, 3000 / 400, 'done with both at work')
end)

print('panel')

test('orders of one kind in a row fold into one cell', function()
	local rows = Panel.rows({
		{ time = 3, builder = 'com#1', def = SOLAR, label = 'SOLAR' },
		{ time = 13, builder = 'com#1', def = SOLAR, label = 'SOLAR' },
		{ time = 23, builder = 'com#1', def = MEX, label = 'MEX' },
		{ time = 23, builder = 'lab#1', token = 'wait' },
		{ time = 40, builder = 'lab#1', def = CON, label = 'CON' },
	}, { ['com#1'] = { def = COM, label = 'COM' }, ['lab#1'] = { def = LAB, label = 'LAB' } })
	eq(#rows, 2, 'one row per builder')
	eq(#rows[1].cells, 2, 'two solar collectors are one cell')
	eq(rows[1].cells[1].count, 2, 'with their number')
	eq(rows[1].cells[1].time, 3, 'at the time of the first')
	eq(#rows[2].cells, 1, 'a wait is no cell')
	eq(rows[2].cells[1].time, 40, 'the lab starts after its wait')
end)

test('the layout puts a cell under the mouse', function()
	local rows = Panel.rows({ { time = 3, builder = 'com#1', def = SOLAR, label = 'SOLAR' } }, { ['com#1'] = { def = COM, label = 'COM' } })
	local layout = Panel.layout({ left = 100, top = 900, viewX = 1920, scale = 1, rows = rows, options = {}, measure = function(text, size)
		return #text * size * 0.5
	end })
	local cell = layout.rows[1].cells[1]
	local target = Panel.hit(layout, (cell.rect[1] + cell.rect[3]) / 2, (cell.rect[2] + cell.rect[4]) / 2)
	eq(target.kind, 'cell', 'a cell')
	eq(target.cell.def, SOLAR, 'the solar collector')
	eq(Panel.hit(layout, 0, 0), nil, 'nothing outside the panel')
end)

print('world')

local World = dofile(ROOT .. 'world.lua')

-- A game with the listed units: { def, x, z, team = 0, progress, building = id of the unit it builds }.
-- `rules`: game rules params, for the lava and quick start.
local function fakeSpring(frame, units, resources, rules)
	local function unit(unitID)
		return units[unitID]
	end
	return {
		GetMyTeamID = function() return 0 end, GetMyAllyTeamID = function() return 0 end, GetTeamList = function() return { 0, 1 } end,
		GetGameFrame = function() return frame end,
		GetTeamStartPosition = function(teamID) return teamID == 0 and 1000 or 3000, 0, 1000 end,
		GetTeamResources = function(_, kind) return resources[kind], 1000 end,
		GetTeamInfo = function(teamID) return teamID, 0, false, false, 'arm', 0, 1 end,
		GetTeamRulesParam = function(_, key) return key == 'startUnit' and COM or nil end,
		GetTeamUnits = function()
			local ids = {}
			for unitID, one in pairs(units) do
				if (one.team or 0) == 0 then
					ids[#ids + 1] = unitID
				end
			end
			return ids
		end,
		GetUnitDefID = function(unitID) return unit(unitID).def end,
		GetUnitTeam = function(unitID) return unit(unitID).team or 0 end,
		GetUnitPosition = function(unitID) return unit(unitID).x, 0, unit(unitID).z end,
		GetUnitHealth = function(unitID) return 1, 1, 0, 0, unit(unitID).progress or 1 end,
		GetUnitIsBuilding = function(unitID) return unit(unitID).building end,
		-- A strait between the two starts, and low ground around the second spot.
		GetGroundHeight = function(x) return x >= 2000 and x < 2400 and -50 or x >= 1400 and x < 1600 and 30 or 100 end,
		GetGameRulesParam = function(key) return rules and rules[key] end,
		GetUnitsInCylinder = function(x, z, radius)
			local found = {}
			for unitID, one in pairs(units) do
				if (one.x - x) ^ 2 + (one.z - z) ^ 2 <= radius * radius then
					found[#found + 1] = unitID
				end
			end
			return found
		end,
	}
end

local SPOTS = { { x = 1200, z = 1000, worth = 2000 }, { x = 1500, z = 1000, worth = 2000 }, { x = 2900, z = 1000, worth = 2000 } }

local function catalogFor(roots)
	return Catalog.new(UNIT_DEFS, WORLD, roots)
end

test('before the start the plan begins with the start unit on its start position', function()
	local start = World.start({ spring = fakeSpring(0, {}, { metal = 1000, energy = 1000 }), unitDefs = UNIT_DEFS, metalSpots = SPOTS }, catalogFor)
	eq(#start.units, 1, 'one unit')
	eq(start.units[1].def, COM, 'the commander')
	eq(start.time, 3, 'which wakes after three seconds')
	eq(#start.sites, 2, 'the spot next to the teammate is not ours')
	eq(start.sites[1].x, 1200, 'the nearest spot first')
end)

test('a spot across the sea, or under the lava for as long as the plan looks, is left out', function()
	local function sites(frame, rules, modOptions)
		local spring = fakeSpring(frame, {}, { metal = 1000, energy = 1000 }, rules)
		spring.GetTeamList = function() return { 0 } end -- no teammate: the far spot is ours by distance
		local game = { spring = spring, unitDefs = UNIT_DEFS, metalSpots = SPOTS, modOptions = modOptions, mapSize = { x = 4096, z = 2048 }, horizon = 300 }
		return #World.start(game, catalogFor).sites
	end
	eq(sites(0, { lavaLevel = -99999 }), 2, 'no walking builder crosses the strait')
	eq(sites(900, { lavaLevel = 57, lavaTarget = 0, lavaHoldEnd = 18000 }), 1, 'the low spot is under the lava for the next 5 minutes')
	eq(sites(18900, { lavaLevel = 0, lavaTarget = 57, lavaHoldEnd = 318900 }), 2, 'the lava is down and stays down')
	eq(sites(8900, { lavaLevel = 0, lavaTarget = 57, lavaHoldEnd = 9900 }), 1, 'the lava comes back within the plan')
	eq(sites(0, nil, { map_waterislava = true, map_lavatiderhythm = 'enabled', map_lavahighlevel = 57, map_lavalowlevel = 0 }), 1,
		'before the start the mod options tell')
end)

test('before the start it reads the quick start budget, and later the discount that is left', function()
	local rules = { quickStartBudgetBase = 2400, quickStartFactoryDiscountAmount = 430, quickStartMetalDeduction = 800 }
	local spring = fakeSpring(0, {}, { metal = 3000, energy = 3000 }, rules)
	local game = { spring = spring, unitDefs = UNIT_DEFS, metalSpots = SPOTS, modOptions = { quick_start = 'factory_discount' }, quickRange = 600 }
	local start = World.start(game, catalogFor)
	eq(start.quick.budget, 2400, 'the budget')
	eq(start.quick.range, 600, 'its range')
	eq(start.quick.discount, 430, 'the discount')
	eq(start.metal, 2200, 'the stock without what the budget costs')
	eq(start.energy, 2600, 'in energy too')
	eq(start.units[1].quick, true, 'the start unit spends it')
	game.spring = fakeSpring(40, { [11] = { def = COM, x = 1000, z = 1000 } }, { metal = 3000, energy = 3000 }, rules)
	local early = World.start(game, catalogFor)
	eq(early.quick.budget, 2400, 'the budget is still there in the first two seconds of the game')
	eq(early.units[1].quick, true, 'for the start unit, which now stands')
	eq(early.metal, 2200, 'and the stock will pay for it')
	eq(early.time, 3, 'the start unit wakes at second three')
	game.spring = fakeSpring(900, { [11] = { def = COM, x = 1000, z = 1000 } }, { metal = 500, energy = 500 }, rules)
	local later = World.start(game, catalogFor)
	eq(later.quick.budget, 0, 'no budget once the game has spent it')
	eq(later.units[1].quick, nil, 'so no unit spends it')
	eq(later.quick.discount, 430, 'the discount until a factory took it')
	eq(later.metal, 500, 'and the stock as it is')
	eq(World.start({ spring = fakeSpring(0, {}, { metal = 1000, energy = 1000 }), unitDefs = UNIT_DEFS, metalSpots = SPOTS }, catalogFor).quick, nil, 'none in a game without quick start')
end)

test('the turret a game puts next to the start unit is in the plan from the start', function()
	local game = {
		spring = fakeSpring(0, {}, { metal = 1000, energy = 1000 }), unitDefs = UNIT_DEFS, unitDefNames = { pad = UNIT_DEFS[PAD] },
		metalSpots = SPOTS, modOptions = { commanderbuildersenabled = 'enabled' },
	}
	local start = World.start(game, catalogFor)
	eq(start.units[2].def, PAD, 'the turret')
	local played = Economy.new(start.catalog, start)
	played.rules.placeSeconds = 0
	played:run(3 + 2.4, orders(SOLAR))
	near(played.energyIncome, 50, 'and helps with what is built in its reach: 3000 / 1300 seconds')
	game.spring = fakeSpring(40, { [11] = { def = COM, x = 1000, z = 1000 } }, { metal = 1000, energy = 1000 })
	eq(#World.start(game, catalogFor).units, 2, 'also in the first seconds of the game, before it stands')
	game.spring = fakeSpring(900, { [11] = { def = COM, x = 1000, z = 1000 } }, { metal = 1000, energy = 1000 })
	eq(#World.start(game, catalogFor).units, 1, 'later only when it stands')
	game.spring, game.modOptions = fakeSpring(0, {}, { metal = 1000, energy = 1000 }), {}
	eq(#World.start(game, catalogFor).units, 1, 'not in a game without it')
end)

test('in a running game it reads units, jobs and who works on them', function()
	local units = {
		[11] = { def = COM, x = 1000, z = 1000, building = 14 },
		[12] = { def = MEX, x = 1200, z = 1000 },
		[13] = { def = CON, x = 1100, z = 1000 },
		[14] = { def = SOLAR, x = 1050, z = 1000, progress = 0.5 },
		[15] = { def = MEX, x = 1500, z = 1000, team = 1 },
		[16] = { def = TURRET, x = 900, z = 1000 },
		[17] = { def = NANO, x = 1000, z = 1000 },
	}
	local spring = fakeSpring(900, units, { metal = 100, energy = 200 })
	local start = World.start({ spring = spring, unitDefs = UNIT_DEFS, metalSpots = SPOTS }, catalogFor)
	eq(start.time, 30, 'game time')
	eq(#start.sites, 1, 'the spot a teammate built on is left out')
	eq(#start.units, 4, 'commander, extractor, constructor and construction turret; the gun turret is no economy')
	eq(start.jobs[1].def, SOLAR, 'the solar collector under way')
	eq(start.unitIDs['com#1'], 11, 'the commander by its key')
	local played = Economy.new(start.catalog, start)
	near(played.metalIncome, 2 + 2, 'the extractor counts with its spot')
	eq(played.builders[1].state, 'build', 'the commander goes on with the solar collector')
	eq(played.builders[2].state, 'idle', 'the constructor waits for an order')
end)

test('a setup has the key the replay script files it under', function()
	local options = { startmetal = 10000, startenergy = 10000, multiplier_resourceincome = 1.2, multiplier_buildpower = 1.5, quick_start = 'default', tweakdefs = 'abc', tweakunits3 = '' }
	eq(World.setupKey('Full Metal Plate 1.7', options), 'Full Metal Plate 1.7|10000|10000|1.2|1.5|default|tweaks', 'with tweaks')
	eq(World.setupKey('Rosetta 1.4.4', { startmetal = 1000, tweakdefs = '' }), 'Rosetta 1.4.4|1000|||||plain', 'options a game lacks stay empty')
end)

print('widget in a fake game')

local function startGame()
	local printed, mouse = {}, { x = 0, y = 0 }
	local fontMock = {
		Begin = function() end, End = function() end, SetTextColor = function() end,
		GetTextWidth = function(_, text) return #text * 0.5 end,
		Print = function(_, text, x, y) printed[#printed + 1] = { text = text, x = x, y = y } end,
	}
	local nothing = function() end
	local spring = fakeSpring(0, {}, { metal = 1000, energy = 1000 })
	spring.GetViewGeometry = function() return 2560, 1440 end
	spring.GetConfigFloat = function(_, default) return default end
	spring.GetMouseState = function() return mouse.x, mouse.y end
	spring.SetMouseCursor, spring.Echo = nothing, print
	spring.GetModOptions = function() return { startmetal = 1000, startenergy = 1000 } end
	spring.GetTimer = os.clock
	spring.DiffTimers = function(now, before) return now - before end
	-- BAR raises on every order of a user widget in games without unit control.
	setmetatable(spring, { __index = function(_, name)
		error('the widget called Spring.' .. name)
	end })
	_G.widget = {}
	_G.Spring = spring
	_G.VFS = { Include = function() return { getAverageWind = function() return 10 end } end }
	_G.gl = setmetatable({ CreateList = function(draw, ...) printed = {}; draw(...); return 1 end }, { __index = function() return nothing end })
	_G.GL = { QUADS = 7 }
	_G.Game = { windMin = 0, windMax = 20, tidal = 20, mapName = 'Test Map', mapSizeX = 4096, mapSizeZ = 4096 }
	_G.UnitDefs, _G.UnitDefNames = UNIT_DEFS, {}
	_G.BAR = { Utilities = { Gametype = { IsPvE = function() return false end } } }
	_G.WG = {
		fonts = { getFont = function() return fontMock end },
		FlowUI = { elementMargin = 5, Draw = { Element = nothing } },
		topbar = { GetFreeArea = function() return { 1000, 1400, 1800, 1440, 1 } end },
		resource_spot_finder = { metalSpotsList = SPOTS },
	}
	dofile('Widgets/gui_eco_build_orders/gui_eco_build_orders.lua')
	local game = {}
	function game.frame()
		_G.widget:Update(1)
		_G.widget:DrawScreen()
	end
	function game.click(x, y)
		mouse.x, mouse.y = x, y
		return _G.widget:MousePress(x, y, 1)
	end
	function game.texts()
		local texts = {}
		for i, item in ipairs(printed) do
			texts[i] = item.text
		end
		return table.concat(texts, '|')
	end
	_G.widget:Initialize()
	game.frame()
	return game
end

test('the button opens the plan of the start unit, found over the next frames without an order given', function()
	local game = startGame()
	eq(game.texts(), 'Eco order', 'the button alone')
	eq(game.click(1010, 1420), true, 'the click is taken')
	for _ = 1, 400 do
		game.frame()
	end
	local texts = game.texts()
	eq(texts:find('COM', 1, true) ~= nil, true, 'a row for the commander: ' .. texts)
	eq(texts:find('LAB', 1, true) ~= nil, true, 'and one for the lab the plan builds')
	eq(texts:find('metal /s at 5:03', 1, true) ~= nil, true, 'the income at the horizon')
end)

print(failures == 0 and 'all passed' or failures .. ' failed')
os.exit(failures == 0 and 0 or 1)
