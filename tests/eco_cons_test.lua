-- Run with: lua tests/eco_cons_test.lua
-- luacheck: globals ECO_CONS_TEST _G assert dofile error pcall print setmetatable type

local fake = dofile('tests/eco_cons_fake_engine.lua')
local state, unitDef, initialize, resetCounters = fake.state, fake.unitDef, fake.initialize, fake.resetCounters
local runFrame, resetScenario, scenario = fake.runFrame, fake.resetScenario, fake.scenario
local assertEqual, assertNear, assertTrue, assertFalse = fake.assertEqual, fake.assertNear, fake.assertTrue, fake.assertFalse
local test = fake.test

ECO_CONS_TEST = true
local api = assert(dofile('Widgets/eco_cons/eco_cons.lua'))
ECO_CONS_TEST = nil

local INCLUDE = 'Widgets/eco_cons/include/'
local Assign = dofile(INCLUDE .. 'assign.lua')
local Defs = dofile(INCLUDE .. 'defs.lua')
local Dispatch = dofile(INCLUDE .. 'dispatch.lua')
local Economy = dofile(INCLUDE .. 'economy.lua')
local Placement = dofile(INCLUDE .. 'placement.lua')
local Queues = dofile(INCLUDE .. 'queues.lua')


test('builder roster survives swap-removal, duplicates, rescans and removal mid-pass', function()
  initialize({101, 102, 103}, {[101] = 1, [102] = 1, [103] = 1, [104] = 1})
  local roster = api.roster()
  local function visit(onVisit)
    local ids = {}
    for _, builder in roster:iterate() do
      ids[#ids + 1] = builder.id
      if onVisit then onVisit(builder) end
    end
    return table.concat(ids, ',')
  end

  widget:UnitDestroyed(102, 1, 1)
  assertEqual(roster:count(), 2, 'middle removal count')
  assertEqual(visit(), '101,103', 'the last builder is swapped into the gap')

  widget:UnitFinished(103, 1, 1)
  assertEqual(roster:count(), 2, 'duplicate finish is idempotent')

  state.teamUnits = {101, 103, 104}
  api.rescanBuilders()
  api.rescanBuilders()
  assertEqual(roster:count(), 3, 'rescan adds exactly one missing builder')
  assertTrue(roster:get(104) ~= nil, 'rescan records by unit ID')

  -- a builder whose queue can no longer be read is removed during the pass that visits it
  local visited = visit(function(builder)
    if builder.id == 101 then roster:remove(101) end
  end)
  assertEqual(visited, '101,103', 'the builder swapped into its slot waits for the next pass; none is visited twice or nil')
  assertEqual(visit(), '104,103', 'and is there next pass')
end)

test('a builder still under construction joins the roster only once it is finished', function()
  state.health = {[102] = {health = 10, maxHealth = 100, build = 0.3}}
  initialize({101, 102}, {[101] = 1, [102] = 1})
  local roster = api.roster()
  assertTrue(roster:get(101) ~= nil, 'a finished builder is in')
  assertEqual(roster:get(102), nil, 'a frame is not, at initialize')
  api.rescanBuilders()
  assertEqual(roster:get(102), nil, 'nor after a rescan')
  widget:UnitGiven(102, 1, 1, 2)
  assertEqual(roster:get(102), nil, 'nor when given to the team unfinished')
  state.health[102] = {health = 100, maxHealth = 100, build = 1}
  widget:UnitFinished(102, 1, 1)
  assertTrue(roster:get(102) ~= nil, 'it joins when finished')
  state.health = {}
end)

test('small rosters never produce a zero game-frame modulo', function()
  initialize({101}, {[101] = 1})
  api.setResponsivenessSpeed(3)
  assertEqual(api.gameFrameModulo(), 1, '3x responsiveness')
  api.setResponsivenessSpeed(4)
  assertEqual(api.gameFrameModulo(), 1, '4x responsiveness')
  api.setResponsivenessSpeed(1)
end)

test('selection and debug logging remain independently observable', function()
  initialize({101}, {[101] = 1})
  state.selectedUnits = {101}
  api.refreshSelectedUnits()
  assertTrue(api.isSelected(101), 'selection is always captured')
  assertFalse(api.isLogged(101), 'selected logging defaults off')

  api.setUnitLogActive(true)
  assertTrue(api.isLogged(101), 'debug mode logs selected builder')
  assertTrue(state.echoes[#state.echoes]:find('enabled', 1, true) ~= nil, 'enable feedback')
  api.setUnitLogActive(false)
  assertFalse(api.isLogged(101), 'debug mode turns off')
  assertTrue(state.echoes[#state.echoes]:find('disabled', 1, true) ~= nil, 'disable feedback')
end)

test('only two leading build orders make a multi-slot build queue', function()
  assertFalse(Queues.hasMultiSlotBuildQueue({{id = 0}, {id = -4}}), 'STOP is not a build order')
  assertTrue(Queues.hasMultiSlotBuildQueue({{id = -3}, {id = -4}}), 'two build orders are detected')
end)

test('optional spotlight and conversion rules parameters are nil-safe', function()
  initialize()
  WG.ObjectSpotlight = nil
  api.highlight(101, {0, 1, 0, 1})

  WG.ObjectSpotlight = {addSpotlight = function() state.spotlights = state.spotlights + 1 end}
  api.highlight(101, {0, 1, 0, 1})
  assertEqual(state.spotlights, 1, 'available spotlight is called')

  state.rulesParams = {}
  state.teamResources.metal = {970, 1000, 0, 100, 50, 0, 0, 0}
  api.sample()
  assertFalse(api.sendNudgedConversionLevel(), 'missing mmLevel skips send')
  assertEqual(state.rulesMessages, 0, 'no rules message without mmLevel')
  state.teamResources.metal = nil
end)

test('already-in-stall means the storage runs out at the current pull, not pull above stock', function()
  initialize()
  state.teamResources.metal = {800, 10000, 1000, 1200, 1000, 0, 0, 0}
  state.teamResources.energy = {100, 10000, 1000, 900, 900, 0, 0, 0}
  local flows = api.beginPass():flows()
  assertFalse(flows.metal.alreadyInStall, 'pull above stock is not a stall while income covers it')
  assertTrue(flows.energy.alreadyInStall, 'one second of runway is a stall')

  state.teamResources.metal = {5000, 10000, 12000, 15000, 12000, 0, 0, 0}
  assertFalse(api.beginPass():flows().metal.alreadyInStall, 'rising storage in a big economy is not a stall')
  state.teamResources.metal = nil
  state.teamResources.energy = nil
end)

test('resource trend is the windowed mean with a dead band', function()
  assertEqual(Economy.trendSign({50, 50, -10, 50, 50}, 10), 1, 'one dip does not reset a rising trend')
  assertEqual(Economy.trendSign({5, -5, 5, -5, 5}, 10), 0, 'noise inside the dead band is flat')
  assertEqual(Economy.trendSign({-50, -50, -50}, 10), -1, 'falling trend')
  assertEqual(Economy.trendSign({}, 10), 0, 'empty window is flat')

  initialize()
  state.teamResources.metal = {5000, 10000, 6000, 8000, 6000, 0, 0, 0}
  state.teamResources.energy = {5000, 10000, 900, 1000, 900, 0, 0, 0}
  local eco = api.sample()
  assertEqual(eco.metal.trend, 1, 'first sample after initialize lands in the window')
  assertEqual(eco.energy.trend, 1, 'rising energy')
  state.teamResources.metal = nil
  state.teamResources.energy = nil
end)

test('assisting build power may live off storage until it would last too short a time', function()
  initialize()
  state.teamResources.metal = {5000, 10000, 12000, 15000, 12000, 0, 0, 0}
  state.teamResources.energy = {5000, 10000, 900, 1000, 900, 0, 0, 0}
  local powerNeed = api.sample().need.power
  assertTrue(powerNeed >= 0.75, 'rising metal with pull above stock still wants build power')

  initialize()
  state.teamResources.energy = {500, 10000, 1000, 900, 1000, 0, 0, 0}
  powerNeed = api.sample().need.power
  assertEqual(powerNeed, 0, 'energy emptying within the urgent horizon blocks build power')

  initialize()
  state.rulesParams = {mmLevel = 0.5, mmUse = 500, mmCapacity = 500}
  state.teamResources.energy = {500, 10000, 1000, 900, 1000, 0, 0, 0}
  assertTrue(api.sample().need.power >= 0.75, 'unless converters cause the drain: they shut off on their own')

  -- the opening: both draining, metal well below full, and many seconds of storage left
  initialize()
  state.teamResources.metal = {600, 1000, 50, 10, 50, 0, 0, 0}
  state.teamResources.energy = {840, 1000, 158, 96, 158, 0, 0, 0}
  assertTrue(api.sample().need.power >= 0.75, 'the storage lasts 15 and 13 seconds: live off it')

  -- late game: the same small share of the flow, and the storage is gone in a fraction of a second
  initialize()
  state.teamResources.metal = {100, 10000, 100000, 99000, 100000, 0, 0, 0}
  state.teamResources.energy = {5000, 10000, 900, 1000, 900, 0, 0, 0}
  assertEqual(api.sample().need.power, 0, 'the storage lasts 0.1 seconds: nothing to live off')

  initialize()
  state.teamResources.metal = {50, 10000, 200, 100, 200, 0, 0, 0}
  state.teamResources.energy = {5000, 10000, 900, 1000, 900, 0, 0, 0}
  powerNeed = api.sample().need.power
  assertEqual(powerNeed, 0, 'metal stall blocks build power')
  state.teamResources.metal = nil
  state.teamResources.energy = nil
end)

test('build power need and rounds stop at break-even', function()
  UnitDefs[7] = unitDef({name = 'corfus', canMove = false, metalCost = 1000, energyCost = 10000})
  UnitDefs[11] = unitDef({name = 'armnanotc', buildSpeed = 200, canAssist = true, canMove = false, isBuilder = true})
  initialize({}, {[701] = 7})
  -- 400 build points per second on a fusion costing 1 metal and 10 energy per build point
  api.setPass({[701] = 400}, 500)
  -- {current, storage, pull, income, expense, share, sent, received}
  state.teamResources.metal = {9000, 10000, 400, 700, 400, 0, 0, 0}
  state.teamResources.energy = {8000, 10000, 4000, 20000, 4000, 0, 0, 0}
  assertNear(api.buildPowerShortfall(), 200, 1e-9, 'metal feeds 300 more, 100 of which is idle already; energy would feed 1600')
  assertEqual(api.batchSize('power', UnitDefs[11]), 1, '200 short at 200 a turret: one')
  assertTrue(api.sample().need.power >= 0.75, 'short of break-even: build power wanted')

  state.teamResources.metal = {9000, 10000, 400, 400, 400, 0, 0, 300}
  assertNear(api.buildPowerShortfall(), 200, 1e-9, 'metal allies hand over is supply too')

  state.teamResources.metal = {9000, 10000, 400, 650, 400, 0, 0, 0}
  assertNear(api.buildPowerShortfall(), 150, 1e-9, '150 short')
  assertEqual(api.batchSize('power', UnitDefs[11]), 0, 'a whole turret would overshoot: none')

  state.teamResources.metal = {9000, 10000, 400, 500, 400, 0, 0, 0}
  assertNear(api.buildPowerShortfall(), 0, 1e-9, 'the idle build power alone uses up the surplus')
  assertEqual(api.batchSize('power', UnitDefs[11]), 0, 'so no turret is placed')
  assertTrue(api.sample().need.power >= 0.75, 'while assisting lives off the 9000 in storage')

  state.teamResources.metal = {0, 10000, 400, 500, 400, 0, 0, 0}
  assertEqual(api.sample().need.power, 0, 'at break-even with nothing stored: no more build power, assisted or placed')

  api.setPass({}, 500)
  assertEqual(api.buildPowerShortfall(), nil, 'nothing under construction: cannot be told')
  assertTrue(api.sample().need.power >= 0.75, 'and so does not block')

  api.setPass({}, 0)
  state.teamResources.metal = nil
  state.teamResources.energy = nil
  UnitDefs[7], UnitDefs[11] = nil, nil
end)

test('conversion snapshot reads the game rules params and clamps the surplus floor', function()
  initialize()
  state.rulesParams = {mmLevel = 0.88, mmUse = 950, mmCapacity = 1000}
  local snapshot = api.readConversion()
  assertTrue(snapshot.available, 'mmLevel present')
  assertTrue(snapshot.saturated, '95% use is saturated')
  assertNear(snapshot.floor, 0.99, 0.000001, 'floor never reaches full storage')

  state.rulesParams = {mmLevel = 0.5, mmUse = 500, mmCapacity = 1000}
  snapshot = api.readConversion()
  assertFalse(snapshot.saturated, 'half use is not saturated')
  assertNear(snapshot.floor, 0.62, 0.000001, 'floor is level plus bias')

  state.rulesParams = {mmLevel = 0.5}
  assertTrue(api.readConversion().saturated, 'no converters counts as saturated')

  state.rulesParams = {}
  assertFalse(api.readConversion().available, 'missing mmLevel is unavailable')
end)

test('an energy shortage is judged by how long the storage covers it, not by how full it is', function()
  -- {current, storage, pull, income, expense, share, sent, received}
  local function energyAndMetalNeeds(energy, conversion)
    initialize()
    state.rulesParams = conversion
    state.teamResources.metal = {960, 1000, 94, 2, 94, 0, 0, 0}
    state.teamResources.energy = energy
    local need = api.sample().need
    return need.energy, need.mMM
  end

  -- game start: no converters, energy 95% full but spent four times faster than it comes in
  local energyNeed, metalMakerNeed = energyAndMetalNeeds({950, 1000, 260, 45, 260, 0, 0, 0}, {mmLevel = 0.75, mmUse = 0, mmCapacity = 0})
  assertEqual(energyNeed, 1, 'the storage lasts 4.4 s: energy, urgently')
  assertEqual(metalMakerNeed, 0, 'and no metal makers, though the storage is above the converters level')

  energyNeed = energyAndMetalNeeds({50, 10000, 500000, 480000, 500000, 0, 0, 0}, {mmLevel = 0.5, mmUse = 0, mmCapacity = 0})
  assertEqual(energyNeed, 1, 'late game, the same storage lasts milliseconds: urgent too')

  energyNeed = energyAndMetalNeeds({9000, 10000, 1100, 1000, 1100, 0, 0, 0}, {mmLevel = 0.5, mmUse = 0, mmCapacity = 0})
  assertEqual(energyNeed, 0.5, 'a slow drain from deep storage: wanted, calmly')

  -- the drain is the converters using the surplus: no shortage
  energyNeed, metalMakerNeed = energyAndMetalNeeds({950, 1000, 300, 200, 300, 0, 0, 0}, {mmLevel = 0.5, mmUse = 150, mmCapacity = 150})
  assertEqual(energyNeed, 0, 'converters draining the surplus is no reason for energy')
  assertTrue(metalMakerNeed > 0, 'saturated converters with energy to spare: metal makers')

  state.rulesParams = {}
  state.teamResources.metal = nil
  state.teamResources.energy = nil
end)

test('conversion level nudges are symmetric, bounded, and rounded', function()
  local throttled = {level = 0.5, capacity = 1000, saturated = false}
  assertNear(Economy.nudgedConversionLevel(throttled, 0.97, false), 0.52, 0.000001, 'full metal raises the floor')
  assertEqual(Economy.nudgedConversionLevel({level = 0.75, capacity = 1000, saturated = false}, 0.97, false), nil, 'raise stops at the cap')
  assertEqual(Economy.nudgedConversionLevel({level = 0.88, capacity = 1000, saturated = false}, 0.97, false), nil, 'manual levels above the cap are left alone')
  assertNear(Economy.nudgedConversionLevel({level = 0.2, capacity = 1000, saturated = false}, 0.5, true), 0.18, 0.000001, 'leaking energy lowers a throttling floor')
  assertEqual(Economy.nudgedConversionLevel({level = 0.12, capacity = 1000, saturated = false}, 0.5, true), nil, 'lower stops at the UI floor')
  assertEqual(Economy.nudgedConversionLevel({level = 0.5, capacity = 1000, saturated = true}, 0.5, true), nil, 'saturated converters are not the floor problem')
  assertEqual(Economy.nudgedConversionLevel({level = 0.5, capacity = 0, saturated = true}, 0.5, true), nil, 'no converters, nothing to nudge')
  assertEqual(Economy.nudgedConversionLevel({level = 0.14, capacity = 0, saturated = true}, 0.97, false), nil, 'no converters leaves a manual level alone even with full metal')
  assertEqual(Economy.nudgedConversionLevel({level = 0.5, capacity = 1000, saturated = false}, 0.97, true), nil, 'both overflowing leaves the floor alone')
  assertEqual(Economy.nudgedConversionLevel({level = 0.5, capacity = 1000, saturated = false}, 0.5, false), nil, 'balanced eco leaves the floor alone')

  initialize()
  state.rulesParams = {mmLevel = 0.57, mmUse = 0, mmCapacity = 1000}
  state.teamResources.metal = {970, 1000, 0, 100, 50, 0, 0, 0}
  state.teamResources.energy = {500, 1000, 0, 100, 50, 0, 0, 0}
  api.sample()
  assertTrue(api.sendNudgedConversionLevel(), 'full metal sends a raise')
  assertEqual(state.lastRulesMessage, string.char(137) .. '59', 'raise is rounded, not floored')

  initialize()
  state.rulesParams = {mmLevel = 0.2, mmUse = 500, mmCapacity = 1000}
  state.teamResources.metal = {500, 1000, 0, 100, 50, 0, 0, 0}
  state.teamResources.energy = {1000, 1000, 0, 500, 100, 0, 0, 0}
  api.sample()
  assertTrue(api.sendNudgedConversionLevel(), 'leaking energy sends a lower')
  assertEqual(state.lastRulesMessage, string.char(137) .. '18', 'lower steps by two percent')

  state.rulesParams.mmUse = 960
  api.sample()
  assertFalse(api.sendNudgedConversionLevel(), 'saturated converters send nothing')
  state.teamResources.metal = nil
  state.teamResources.energy = nil
end)

test('evaluator seam reports decisions, needs, and eco classification', function()
  initialize()
  local emitted = {}
  WG.eco_cons.setDecisionSink(function(kind) emitted[#emitted + 1] = kind end)
  state.rulesParams = {mmLevel = 0.57, mmUse = 0, mmCapacity = 1000}
  state.teamResources.metal = {970, 1000, 0, 100, 50, 0, 0, 0}
  state.teamResources.energy = {500, 1000, 0, 100, 50, 0, 0, 0}
  api.sample()
  api.sendNudgedConversionLevel()
  assertEqual(emitted[1], 'mm_up', 'nudge is reported with its direction')

  api.sample().need = {power = 0.1, energy = 0.2, mMM = 0.3}
  local decisionState = WG.eco_cons.getDecisionState()
  assertEqual(decisionState.energyNeed, 0.2, 'needs are exposed')
  decisionState.energyNeed = 9
  assertEqual(WG.eco_cons.getDecisionState().energyNeed, 0.2, 'state is a copy')
  assertEqual(WG.eco_cons.ecoTypeOf(1), 'power', 'builders count as build power')
  assertEqual(WG.eco_cons.ecoTypeOf(3), nil, 'non-eco defs have no type')

  WG.eco_cons.setDecisionSink(nil)
  state.teamResources.metal = nil
  state.teamResources.energy = nil
end)

test('a small need is not inflated to every builder while the dominant need has nothing to assist', function()
  UnitDefs[5] = unitDef({extractsMetal = 1, isBuilding = true, translatedHumanName = 'mex'})
  initialize()
  state.defIDs = {[40] = 4, [50] = 5}
  local candidateByDef = {[4] = 40}
  local savedGetTeamUnitsByDefs = Spring.GetTeamUnitsByDefs
  Spring.GetTeamUnitsByDefs = function(_, defIDs)
    local units = {}
    for _, defID in ipairs(defIDs) do
      units[#units + 1] = candidateByDef[defID]
    end
    return units
  end
  state.health = {[40] = {health = 50, maxHealth = 100, build = 0.5}, [50] = {health = 50, maxHealth = 100, build = 0.5}}

  local needs = api.rankNeeds({power = 0.19, energy = 0, mMM = 0.98})
  assertEqual(#needs, 1, 'the need without unfinished buildings is dropped')
  assertNear(needs[1].value, 0.19, 0.000001, 'the remaining need keeps its own share')

  candidateByDef[5] = 50
  needs = api.rankNeeds({power = 0.75, energy = 0, mMM = 0.99})
  assertEqual(needs[1].name, 'mMM', 'largest need first')
  assertNear(needs[1].value + needs[2].value, 1, 0.000001, 'oversubscribed needs split every builder')

  Spring.GetTeamUnitsByDefs = savedGetTeamUnitsByDefs
  state.health = {}
  UnitDefs[5] = nil
end)

test('a target about to be finished by its current builders is not a candidate', function()
  initialize({101}, {[101] = 1, [401] = 4, [402] = 4})
  state.teamUnitsByDefs = {401, 402}
  state.health = {[401] = {health = 90, maxHealth = 100, build = 0.9}, [402] = {health = 90, maxHealth = 100, build = 0.9}}
  state.positions = {[401] = {50, 0, 0}, [402] = {60, 0, 0}}
  api.setPass({[401] = 500, [402] = 50}, 550)

  local candidates = api.assistCandidates('power')
  assertEqual(#candidates, 1, 'the target finishing within a second is skipped')
  assertEqual(candidates[1].id, 402, 'the one that takes longer remains')

  api.setPass({}, 0)
  assertEqual(#api.assistCandidates('power'), 2, 'nobody on it: both remain')

  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
end)

test('family keys join faction and scav versions, adjacent spots touch the anchor', function()
  assertEqual(Defs.familyKey('armfus'), 'fus', 'arm prefix')
  assertEqual(Defs.familyKey('corfus_scav'), 'fus', 'cor prefix and scav suffix')
  assertEqual(Defs.familyKey('legmmkr'), 'mmkr', 'leg prefix')
  local spots = Placement.adjacentPositions(1000, 2000, 24, 16, 8, 8)
  assertEqual(spots[1][1] .. ',' .. spots[1][2], '1032,2000', 'east: anchor half + own half')
  assertEqual(spots[4][1] .. ',' .. spots[4][2], '1000,1976', 'north likewise with z extents')
end)

-- an energy need high enough to place, and no other
local STARVED_ENERGY = {power = 0, energy = 0.95, mMM = 0}

test('energy and build power rank by output per ground covered, converters by conversion rate', function()
  local wind = unitDef({windGenerator = 25, xsize = 6, zsize = 6})
  assertNear(Defs.efficiency(wind, 'energy', {tidal = 0, windMin = 5, windMax = 30}), 15 / 36, 1e-9, 'the map\'s average wind, capped by the turbine, per square')
  -- on a constant wind of 25 the T2 turbine pays back in half the epic fusion's time, yet fills the base with 120 turbines for one of it
  local windy = {tidal = 0, windMin = 25, windMax = 25}
  local wind2 = unitDef({windGenerator = 500, metalCost = 370, energyCost = 1750, xsize = 12, zsize = 12, customParams = {energymultiplier = '10'}})
  local epicFusion = unitDef({energyMake = 30000, metalCost = 90000, energyCost = 550000, xsize = 24, zsize = 24})
  assertTrue(Defs.efficiency(epicFusion, 'energy', windy) > Defs.efficiency(wind2, 'energy', windy), 'the epic fusion beats T2 wind on a windy map')
  local nano = unitDef({buildSpeed = 200, metalCost = 230, energyCost = 3200, xsize = 6, zsize = 6})
  local nano2 = unitDef({buildSpeed = 600, metalCost = 840, energyCost = 12800, xsize = 8, zsize = 8})
  assertTrue(Defs.efficiency(nano2, 'power', windy) > Defs.efficiency(nano, 'power', windy), 'the T2 turret beats the T1 one, though it costs more per build power')
  local t1 = unitDef({metalCost = 1, energyCost = 1150, customParams = {energyconv_capacity = '70', energyconv_efficiency = '0.01429'}})
  local t2 = unitDef({metalCost = 380, energyCost = 21000, customParams = {energyconv_capacity = '600', energyconv_efficiency = '0.01724'}})
  assertTrue(Defs.efficiency(t2, 'mMM', Game) > Defs.efficiency(t1, 'mMM', Game), 'the T2 converter makes more metal per energy, though it costs more')
end)

test('the most efficient family owned is extended, however much more went into another', function()
  UnitDefs[7] = unitDef({name = 'corfus', energyMake = 1000, canMove = false, cost = 4000, xsize = 6, zsize = 6})
  UnitDefs[8] = unitDef({name = 'armfus', energyMake = 1000, canMove = false, cost = 4000, xsize = 6, zsize = 6})
  UnitDefs[12] = unitDef({name = 'armwin', energyMake = 10, canMove = false, cost = 40000})
  UnitDefs[10] = unitDef({buildOptions = {8, 12}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'armck'})
  local function setUp()
    initialize({110}, {[110] = 10, [701] = 7, [702] = 7, [721] = 12, [722] = 12, [723] = 12})
    state.teamUnitsByDefs = {701, 702, 721, 722, 723}
    state.health = {}
    for _, unitID in ipairs(state.teamUnitsByDefs) do
      state.health[unitID] = {health = 100, maxHealth = 100, build = 1}
    end
    -- each cluster has one hole
    state.positions = {[110] = {0, 0, 0}, [701] = {1000, 0, 1000}, [702] = {1096, 0, 1000}, [721] = {100, 0, 0}, [722] = {164, 0, 0}, [723] = {196, 0, 0}}
    state.openSpots = {['1048,1000'] = true, ['132,0'] = true}
    state.selectedUnits = {}
    api.refreshSelectedUnits()
    state.lastOrder = nil
  end

  setUp()
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder and state.lastOrder.params[2], -8, 'two fusions beat three wind turbines worth far more')

  UnitDefs[12].energyMake = 100000
  setUp()
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder and state.lastOrder.params[2], -12, 'wind turbines that make more on their ground win')

  state.lastOrder = nil
  state.openSpots = nil
  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
  UnitDefs[7], UnitDefs[8], UnitDefs[10], UnitDefs[12] = nil, nil, nil, nil
end)

test('nothing is placed or suggested past a unit limit, and a full family gives way to the next best', function()
  UnitDefs[7] = unitDef({name = 'armfus', energyMake = 1000, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[12] = unitDef({name = 'armwin', energyMake = 10, canMove = false})
  UnitDefs[10] = unitDef({buildOptions = {7, 12}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'armck'})
  -- three fusions with two holes, two wind turbines with one; the shortfall calls for five fusions
  local function place(limit, queue)
    UnitDefs[7].customParams.maxthisunit = tostring(limit)
    initialize({110, 111}, {[110] = 10, [111] = 10, [701] = 7, [702] = 7, [703] = 7, [721] = 12, [722] = 12})
    state.teamUnitsByDefs = {701, 702, 703, 721, 722}
    for _, unitID in ipairs(state.teamUnitsByDefs) do
      state.health[unitID] = {health = 100, maxHealth = 100, build = 1}
    end
    state.positions = {[110] = {0, 0, 0}, [111] = {0, 0, 0}, [701] = {1000, 0, 1000}, [702] = {1096, 0, 1000}, [703] = {1192, 0, 1000}, [721] = {100, 0, 0}, [722] = {164, 0, 0}}
    state.openSpots = {['1048,1000'] = true, ['1144,1000'] = true, ['132,0'] = true}
    state.teamResources.metal = {100000, 100000, 0, 100, 0, 0, 0, 0}
    state.teamResources.energy = {10, 1000, 5000, 100, 100, 0, 0, 0}
    -- ordered as a group, both builders hold the same order
    state.commands = {[110] = queue, [111] = queue}
    state.selectedUnits = {}
    api.refreshSelectedUnits()
    state.orders = {}
    api.placeForNeeds(100, STARVED_ENERGY)
    local placed = {}
    for i, order in ipairs(state.orders) do placed[i] = order.params[2] end
    return table.concat(placed, ',')
  end
  local oneQueued = {{id = -7, params = {5000, 0, 5000, 0}, tag = 1}}

  assertEqual(place(32000), '-7,-7', 'no limit in the way: both holes')
  assertEqual(place(4), '-7', 'room for one more: one hole')
  assertEqual(place(5, oneQueued), '-7', 'the one queued takes a place, once for the whole group')
  assertEqual(place(4, oneQueued), '', 'the last place is queued: nothing is ordered')
  assertEqual(#api.hints():list(), 0, 'nor suggested')
  assertEqual(place(3), '-12', 'at the limit: the next best family')
  UnitDefs[7].maxThisUnit = 3
  assertEqual(place(32000), '-12', "at the engine's own limit too")

  state.orders = nil
  state.lastOrder = nil
  resetScenario()
  UnitDefs[7], UnitDefs[10], UnitDefs[12] = nil, nil, nil
end)

test('a round places as many buildings as the shortfall calls for, each on its own spot', function()
  UnitDefs[7] = unitDef({name = 'corfus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[10] = unitDef({buildOptions = {7}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'corck'})
  -- two rows of three with the row between them still empty: three holes, nothing else open
  local defIDs = {[110] = 10}
  state.teamUnitsByDefs, state.health, state.positions = {}, {}, {[110] = {0, 0, 0}}
  for _, x in ipairs({1000, 1048, 1096}) do
    for _, z in ipairs({1000, 1096}) do
      local unitID = 701 + #state.teamUnitsByDefs
      state.teamUnitsByDefs[#state.teamUnitsByDefs + 1] = unitID
      defIDs[unitID] = 7
      state.health[unitID] = {health = 100, maxHealth = 100, build = 1}
      state.positions[unitID] = {x, 0, z}
    end
  end
  initialize({110}, defIDs)
  state.openSpots = {['1000,1048'] = true, ['1048,1048'] = true, ['1096,1048'] = true}
  state.selectedUnits = {}
  api.refreshSelectedUnits()

  state.teamResources.metal = {100000, 100000, 0, 100, 0, 0, 0, 0}
  state.teamResources.energy = {10, 1000, 350, 100, 100, 0, 0, 0}
  assertEqual(api.batchSize('energy', UnitDefs[7]), 3, '250 short at 100 each: three')
  state.teamResources.energy = {10, 1000, 5000, 100, 100, 0, 0, 0}
  assertEqual(api.batchSize('energy', UnitDefs[7]), 6, 'capped')
  assertEqual(api.batchSize('power', UnitDefs[7]), 0, 'build power: none while nothing is under construction')
  state.teamResources.metal = {1000, 10000, 0, 100, 0, 0, 0, 0}
  UnitDefs[7].cost = 1400
  assertEqual(api.batchSize('energy', UnitDefs[7]), 2, 'capped by stored metal plus 20 s of income: 3000 pays for two')
  UnitDefs[7].cost = 5000
  assertEqual(api.batchSize('energy', UnitDefs[7]), 1, 'never less than one')
  UnitDefs[7].cost = 100
  state.teamResources.metal = {100000, 100000, 0, 100, 0, 0, 0, 0}

  state.orders = {}
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(#state.orders, 3, 'only three spots are open, each ordered once')
  local placed = {}
  for index, order in ipairs(state.orders) do
    assertEqual(order.params[1], index - 1, 'each queued behind the one before')
    placed[order.params[4] .. ',' .. order.params[6]] = true
  end
  for _, hole in ipairs({'1000,1048', '1048,1048', '1096,1048'}) do
    assertTrue(placed[hole] == true, 'the hole at ' .. hole .. ' is filled')
  end

  state.orders = nil
  state.lastOrder = nil
  state.teamResources.energy = nil
  state.teamResources.metal = nil
  state.openSpots = nil
  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
  UnitDefs[7], UnitDefs[10] = nil, nil
end)

test('a busy builder is borrowed only when no idle one can place, never off a frame it builds alone', function()
  UnitDefs[7] = unitDef({name = 'corfus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[10] = unitDef({buildOptions = {7}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'corck'})
  local function setUp(teamUnits)
    local defIDs = {[701] = 7, [702] = 7}
    for _, unitID in ipairs(teamUnits) do defIDs[unitID] = 10 end
    initialize(teamUnits, defIDs)
    state.teamUnitsByDefs = {701, 702}
    state.health = {[701] = {health = 100, maxHealth = 100, build = 1}, [702] = {health = 100, maxHealth = 100, build = 1}}
    state.positions = {[110] = {900, 0, 1000}, [112] = {0, 0, 0}, [113] = {950, 0, 1000}, [701] = {1000, 0, 1000}, [702] = {1096, 0, 1000}}
    state.openSpots = {['1048,1000'] = true}
    state.selectedUnits = {}
    api.refreshSelectedUnits()
    state.lastOrder = nil
    end
  local ownBuildQueue = {{id = -7, params = {3000, 0, 3000, 0}, tag = 1}}

  setUp({110})
  state.commands[110] = ownBuildQueue
  api.roster():get(110).targetId = 950
  api.setPass({[950] = 100}, 0)
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder, nil, 'it is the only one on its frame: left alone')

  api.setPass({[950] = 500}, 0)
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder and state.lastOrder.unitID, 110, 'others are on its frame too: borrowed')

  setUp({110, 112, 113})
  state.commands[110] = ownBuildQueue
  state.commands[113] = {{id = CMD.MOVE, params = {0, 0, 0}, tag = 1}}
  api.roster():get(110).targetId = 950
  api.setPass({[950] = 500}, 0)
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder and state.lastOrder.unitID, 112, 'an idle builder goes first though it is further away; a moving one never')

  state.commands[110], state.commands[113] = nil, nil
  api.setPass({}, 0)
  state.lastOrder = nil
  state.openSpots = nil
  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
  UnitDefs[7], UnitDefs[10] = nil, nil
end)

test('a queued building belongs to the outline it is part of, and its spot is left to it', function()
  UnitDefs[7] = unitDef({name = 'corfus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[10] = unitDef({buildOptions = {7}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'corck'})
  UnitDefs[13] = unitDef({name = 'corrad', canMove = false, xsize = 6, zsize = 6})
  local function setUp(standing, queuedXs, openSpots, queuedDefID)
    local defIDs = {[110] = 10, [112] = 10}
    state.teamUnitsByDefs, state.health, state.positions = {}, {}, {[110] = {900, 0, 1000}, [112] = {0, 0, 0}}
    for index, x in ipairs(standing) do
      local unitID = 700 + index
      defIDs[unitID] = 7
      state.teamUnitsByDefs[index] = unitID
      state.health[unitID] = {health = 100, maxHealth = 100, build = 1}
      state.positions[unitID] = {x, 0, 1000}
    end
    initialize({110, 112}, defIDs)
    state.commands[112] = {}
    for index, x in ipairs(queuedXs) do
      state.commands[112][index] = {id = -(queuedDefID or 7), params = {x, 0, 1000, 0}, tag = index}
    end
    state.openSpots = openSpots
    state.selectedUnits = {}
    api.refreshSelectedUnits()
    state.lastOrder = nil
    end

  -- another builder has a fusion queued two places along from a standing one
  setUp({1000}, {1096}, {['1048,1000'] = true, ['1144,1000'] = true})
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder.unitID, 110, 'the idle builder places, not the one whose queue it is')
  assertEqual(state.lastOrder.params[4], 1048, 'the hole up to the queued one, never past it')

  -- the gap between two standing fusions is queued with a radar; the other open spot is outside the outline
  local emitted = {}
  setUp({1000, 1096}, {1048}, {['1048,1000'] = true, ['1000,1048'] = true}, 13)
  WG.eco_cons.setDecisionSink(function(kind) emitted[kind] = true end)
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder, nil, 'nothing placed: the queued gap stays free, the other spot is outside the layout')
  assertTrue(emitted.avoided_queued_spot == true, 'and the log says a queued spot was avoided')

  WG.eco_cons.setDecisionSink(nil)
  state.commands[112] = nil
  state.lastOrder = nil
  state.openSpots = nil
  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
  UnitDefs[7], UnitDefs[10], UnitDefs[13] = nil, nil, nil
end)

test('the hole nearest the middle of a cluster is filled first', function()
  UnitDefs[7] = unitDef({name = 'corfus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[10] = unitDef({buildOptions = {7}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'corck'})
  -- a row with two holes: one by its middle, one by its west end
  local defIDs = {[110] = 10}
  local buildings = {}
  state.health, state.positions = {}, {[110] = {1000, 0, 900}}
  for _, x in ipairs({1000, 1096, 1144, 1192, 1288, 1336, 1384}) do
    local unitID = 700 + #buildings + 1
    buildings[#buildings + 1] = unitID
    defIDs[unitID] = 7
    state.health[unitID] = {health = 100, maxHealth = 100, build = 1}
    state.positions[unitID] = {x, 0, 1000}
  end
  initialize({110}, defIDs)
  state.teamUnitsByDefs = buildings
  state.openSpots = {['1048,1000'] = true, ['1240,1000'] = true}
  state.selectedUnits = {}
  api.refreshSelectedUnits()
  state.lastOrder = nil

  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder.params[4], 1240, 'the hole by the middle, not the one by the end')

  state.lastOrder = nil
  state.openSpots = nil
  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
  UnitDefs[7], UnitDefs[10] = nil, nil
end)

test('only holes inside a cluster are filled, never by a lone building of the type', function()
  UnitDefs[7] = unitDef({name = 'corfus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[10] = unitDef({buildOptions = {7}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'corck'})
  -- a 3x3 block with its middle missing, and one fusion on its own far out at (4000, 1000)
  local defIDs = {[110] = 10, [799] = 7}
  local buildings = {}
  state.health, state.positions = {}, {[110] = {1000, 0, 900}, [799] = {4000, 0, 1000}}
  for _, x in ipairs({1000, 1048, 1096}) do
    for _, z in ipairs({1000, 1048, 1096}) do
      if x ~= 1048 or z ~= 1048 then
        local unitID = 700 + #buildings + 1
        buildings[#buildings + 1] = unitID
        defIDs[unitID] = 7
        state.positions[unitID] = {x, 0, z}
      end
    end
  end
  buildings[#buildings + 1] = 799
  local teamUnits = {110}
  for _, unitID in ipairs(buildings) do
    teamUnits[#teamUnits + 1] = unitID
    state.health[unitID] = {health = 100, maxHealth = 100, build = 1}
  end
  local function setUp(openSpots)
    initialize(teamUnits, defIDs)
    state.teamUnitsByDefs = buildings
    state.openSpots = openSpots
    state.selectedUnits = {}
    api.refreshSelectedUnits()
    state.lastOrder = nil
    end

  setUp({['4048,1000'] = true, ['1048,1048'] = true})
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder.params[4] .. ',' .. state.lastOrder.params[6], '1048,1048', 'the hole in the block, not by the lone one')

  local emitted = {}
  setUp({['4048,1000'] = true})
  WG.eco_cons.setDecisionSink(function(kind) emitted[kind] = true end)
  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder, nil, 'the only open spot is by the lone one: nothing placed')
  assertTrue(emitted.suggest == true, 'it is suggested to the player instead')
  assertEqual(api.hints():list()[1].x .. ',' .. api.hints():list()[1].z, '4048,1000', 'by the lone one')

  emitted = {}
  setUp({})
  WG.eco_cons.setDecisionSink(function(kind) emitted[kind] = true end)
  api.placeForNeeds(100, STARVED_ENERGY)
  assertTrue(emitted.noplace_spot == true, 'with no open spot anywhere, the log says so')

  WG.eco_cons.setDecisionSink(nil)
  state.openSpots = nil
  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
  UnitDefs[7], UnitDefs[10] = nil, nil
end)

local EXPLOSIONS = {
  windboom = {damageAreaOfEffect = 90, edgeEffectiveness = 0.75, damages = {[0] = 89}},
  fusionexplosion = {damageAreaOfEffect = 240, edgeEffectiveness = 0.75, damages = {[0] = 2650}}
}

local function turbineDef(overrides)
  local def = unitDef({
    name = 'armwin', energyMake = 10, canMove = false, xsize = 6, zsize = 6, health = 196, armorType = 0,
    deathExplosion = 'windboom', collisionVolume = {scaleX = 34, scaleY = 80, scaleZ = 34}
  })
  for key, value in pairs(overrides or {}) do def[key] = value end
  return def
end

test('the chain reach is how far apart a building survives three dying neighbours, from the live defs', function()
  local reach = Defs.chainReach(turbineDef(), EXPLOSIONS)
  assertTrue(reach > 80 and reach < 96, 'wind turbines: a gap of 32 still links them, one turbine of space does not')
  assertEqual(Defs.chainReach(turbineDef({health = 1960, xsize = 12, zsize = 12}), EXPLOSIONS), 0, 'too tough to be killed by it')
  assertEqual(Defs.chainReach(turbineDef({health = 340, xsize = 10, zsize = 10}), EXPLOSIONS), 0, 'too wide for it to reach the next one')
  assertEqual(Defs.chainReach(turbineDef({deathExplosion = 'none'}), EXPLOSIONS), 0, 'no such explosion')
  assertEqual(Defs.chainReach(turbineDef(), {}), 0, 'no explosion data')
end)

test('turbines that set each other off are placed in small blocks a gap apart, never joining two', function()
  WeaponDefNames = EXPLOSIONS
  UnitDefs[7] = turbineDef()
  UnitDefs[10] = unitDef({buildOptions = {7}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'armck'})
  -- one round, on open ground unless given openSpots: {ordered, suggested}, each a list of {x, z}
  local function place(standing, queue, openSpots)
    local builders, defIDs = {110, 111, 112}, {}
    state.teamUnitsByDefs, state.health, state.positions, state.commands = {}, {}, {}, {}
    for _, unitID in ipairs(builders) do
      defIDs[unitID] = 10
      state.positions[unitID] = {0, 0, 0}
      state.commands[unitID] = queue
    end
    for i, spot in ipairs(standing) do
      state.teamUnitsByDefs[i], defIDs[700 + i] = 700 + i, 7
      state.health[700 + i] = {health = 100, maxHealth = 100, build = 1}
      state.positions[700 + i] = {spot[1], 0, spot[2]}
    end
    initialize(builders, defIDs)
    state.openSpots = openSpots or setmetatable({}, {__index = function(_, spot)
      local x, z = spot:match('(.+),(.+)')
      for _, other in ipairs(standing) do
        if math.abs(x - other[1]) < 48 and math.abs(z - other[2]) < 48 then return false end
      end
      return true
    end})
    state.teamResources.metal = {100000, 100000, 0, 100, 0, 0, 0, 0}
    state.teamResources.energy = {10, 1000, 5000, 100, 100, 0, 0, 0}
    state.selectedUnits = {}
    api.refreshSelectedUnits()
    state.orders = {}
    api.placeForNeeds(100, STARVED_ENERGY)
    local ordered, suggested = {}, {}
    for i, order in ipairs(state.orders) do ordered[i] = {order.params[4], order.params[6]} end
    for i, hint in ipairs(api.hints():list()) do suggested[i] = {hint.x, hint.z} end
    return {ordered = ordered, suggested = suggested}
  end
  local function block(x, z)
    return {x, z}, {x + 48, z}, {x, z + 48}, {x + 48, z + 48}
  end
  local function join(...)
    local all = {}
    for _, list in ipairs({...}) do
      for _, spot in ipairs(list) do all[#all + 1] = spot end
    end
    return all
  end
  local function distanceToNearest(spot, standing)
    local nearest = math.huge
    for _, other in ipairs(standing) do
      nearest = math.min(nearest, math.sqrt((spot[1] - other[1]) ^ 2 + (spot[2] - other[2]) ^ 2))
    end
    return nearest
  end

  local twoBlocks = join({block(1000, 1000)}, {block(1144, 1000)})
  local round = place(twoBlocks)
  assertEqual(#round.ordered, 0, 'the gap between two blocks is not a hole')
  assertEqual(#round.suggested, 1, 'one turbine is suggested')
  assertEqual(distanceToNearest(round.suggested[1], twoBlocks), 96, 'as the start of a new block, one turbine of space away')

  -- the edge of a square of size x size turbines
  local function ring(size)
    local edge = {}
    for i = 0, size - 1 do
      for j = 0, size - 1 do
        if i == 0 or j == 0 or i == size - 1 or j == size - 1 then edge[#edge + 1] = {1000 + 48 * i, 1000 + 48 * j} end
      end
    end
    return edge
  end
  round = place(ring(3))
  assertEqual(#round.ordered, 1, 'a hole inside one block is filled')
  assertEqual(round.ordered[1][1] .. ',' .. round.ordered[1][2], '1048,1048', 'and only that')

  -- a block of four in the middle of a wide ring, two turbines of space all around it
  round = place(join(ring(8), {block(1144, 1144)}), nil, {['1048,1144'] = true, ['1096,1144'] = true})
  assertEqual(#round.ordered, 1, 'the space is filled only as far as the ring and the block stay apart')
  assertEqual(round.ordered[1][1], 1048, 'on the side of the ring')

  round = place(join({block(1000, 1000)}, {{1144, 1048}}))
  assertEqual(round.suggested[1][1] .. ',' .. round.suggested[1][2], '1144,1000', 'a second block lines up with the first')

  -- the same order in three queues is one turbine, not three
  round = place({{1000, 1000}}, {{id = -7, params = {1048, 0, 1000, 0}, tag = 1}})
  assertEqual(distanceToNearest(round.suggested[1], {{1000, 1000}, {1048, 1000}}), 48, 'a block of two still grows')

  -- built as told, from a single turbine
  local standing = {{1000, 1000}}
  while #standing < 16 do
    round = place(standing)
    local spots = join(round.ordered, round.suggested)
    assertTrue(#spots > 0, 'there is always a next spot on open ground')
    standing = join(standing, spots)
  end
  local footprints = {}
  for i, spot in ipairs(standing) do footprints[i] = {x = spot[1], z = spot[2], halfX = 24, halfZ = 24} end
  local clusters = Placement.clusters(footprints, 92)
  assertEqual(#clusters, 4, 'sixteen turbines make four blocks')
  for _, cluster in ipairs(clusters) do
    assertEqual(#cluster.members, 4, 'of four each')
    assertEqual(math.max(cluster.maxX - cluster.minX, cluster.maxZ - cluster.minZ), 96, 'two by two')
  end

  -- no small gap stops a fusion's explosion: they are packed as before, but two groups stay two
  UnitDefs[7] = turbineDef({name = 'armfus', health = 3800, deathExplosion = 'fusionExplosion', collisionVolume = {scaleX = 91, scaleY = 57, scaleZ = 59}})
  round = place(join({block(1000, 1000)}, {{1288, 1000}}))
  assertEqual(distanceToNearest(round.suggested[1], {block(1000, 1000)}), 48, 'the largest group grows')
  assertTrue(distanceToNearest(round.suggested[1], {{1288, 1000}}) > 217, 'on the side where it does not reach the other one')

  WeaponDefNames = {}
  state.orders, state.lastOrder = nil, nil
  resetScenario()
  UnitDefs[7], UnitDefs[10] = nil, nil
end)

test('a factory that makes mobile builders is build power one step removed, and is never placed', function()
  UnitDefs[14] = unitDef({name = 'corlab', canMove = false, isFactory = true, isBuilder = true, buildSpeed = 100, buildOptions = {15}})
  UnitDefs[15] = unitDef({name = 'corck', isBuilder = true, buildSpeed = 100, canAssist = true})
  UnitDefs[16] = unitDef({name = 'corgant', canMove = false, isFactory = true, isBuilder = true, buildSpeed = 100, buildOptions = {17}})
  UnitDefs[17] = unitDef({name = 'corkrog'})
  initialize({}, {[140] = 14, [141] = 16})
  assertEqual(WG.eco_cons.ecoTypeOf(14), 'power', 'it can make a constructor')
  assertEqual(WG.eco_cons.ecoTypeOf(16), nil, 'one that makes no builders is no eco')
  assertFalse(Defs.isPlaceable(UnitDefs[14]), 'assisted when under construction, placed never')

  state.teamUnitsByDefs = {140, 141}
  state.health = {[140] = {health = 10, maxHealth = 100, build = 0.1}, [141] = {health = 10, maxHealth = 100, build = 0.1}}
  state.positions = {[140] = {500, 0, 500}, [141] = {900, 0, 500}}
  local needs = api.rankNeeds({power = 1, energy = 0, mMM = 0})
  assertEqual(#needs, 1, 'the need has something to assist')
  assertEqual(#needs[1].candidates, 1, 'only the factory that makes builders')
  assertEqual(needs[1].candidates[1].id, 140, 'and that is the frame the free builders go to')

  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
  UnitDefs[14], UnitDefs[15], UnitDefs[16], UnitDefs[17] = nil, nil, nil, nil
end)

test('a starved need with nothing to assist places the scav version next to the nearest cluster', function()
  UnitDefs[7] = unitDef({name = 'corfus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[8] = unitDef({name = 'armfus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[9] = unitDef({name = 'armfus_scav', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[10] = unitDef({buildOptions = {8, 9}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'armck'})
  initialize({110, 111, 701, 702, 704}, {[110] = 10, [111] = 10, [701] = 7, [702] = 7, [704] = 7})
  state.teamUnitsByDefs = {701, 702, 704}
  state.health = {}
  for _, unitID in ipairs(state.teamUnitsByDefs) do
    state.health[unitID] = {health = 100, maxHealth = 100, build = 1}
  end
  -- a row of three with a hole each side of the middle one; a wreck lies in the east hole
  state.positions = {[110] = {0, 0, 0}, [701] = {1000, 0, 1000}, [702] = {1096, 0, 1000}, [704] = {1192, 0, 1000}}
  state.openSpots = {['1048,1000'] = true}
  state.featureSpots = {['1144,1000'] = true}
  state.selectedUnits = {}
  api.refreshSelectedUnits()
  state.lastOrder = nil

  api.placeForNeeds(100, STARVED_ENERGY)
  local order = state.lastOrder
  assertEqual(order.unitID, 110, 'the free mobile builder gets the order; 111 died and has no position')
  assertEqual(order.cmdID, CMD.INSERT, 'inserted ahead of its queue')
  assertEqual(order.params[2], -9, 'scav version preferred over armfus')
  assertEqual(order.params[4] .. ',' .. order.params[6], '1048,1000', 'the open hole, not the one with a wreck in it')

  state.lastOrder = nil
  state.commands[110] = {{id = -9, params = {1096, 0, 1000, 0}, tag = 5}}
  api.placeForNeeds(500, STARVED_ENERGY)
  assertEqual(state.lastOrder, nil, 'nothing more while the builder still holds the build order')
  state.commands[110] = nil
  api.placeForNeeds(600, STARVED_ENERGY)
  assertEqual(state.lastOrder, nil, 'nor right after: the cooldown runs from when the round was last under way')

  state.teamUnitsByDefs = {701, 702, 703, 704}
  state.defIDs[703] = 7
  state.health[703] = {health = 10, maxHealth = 100, build = 0.1}
  state.positions[703] = {1048, 0, 1000}
  api.setPass({[703] = 1000000}, 1000000)
  assertEqual(#api.assistCandidates('energy'), 0, 'about to finish: no longer an assist candidate')
  api.placeForNeeds(1000, STARVED_ENERGY)
  assertEqual(state.lastOrder, nil, 'yet an unfinished building of the type still blocks placement')
  api.setPass({}, 0)

  state.teamUnitsByDefs = {701, 702, 704}
  api.placeForNeeds(2000, {power = 0, energy = 0.5, mMM = 0})
  assertEqual(state.lastOrder, nil, 'a moderate need does not place')

  -- a row of 45 with one building missing near the east end; the builder stands at the west end
  state.teamUnitsByDefs = {}
  for i = 1, 45 do
    local unitID = 800 + i
    if i ~= 44 then
      state.teamUnitsByDefs[#state.teamUnitsByDefs + 1] = unitID
    end
    state.defIDs[unitID] = 7
    state.health[unitID] = {health = 100, maxHealth = 100, build = 1}
    state.positions[unitID] = {1000 + 48 * i, 0, 1000}
  end
  state.positions[110] = {1000, 0, 1000}
  state.openSpots = {['3112,1000'] = true}
  api.placeForNeeds(2500, STARVED_ENERGY)
  assertEqual(state.lastOrder and state.lastOrder.params[4], 3112, 'a hole near the far end of a long cluster is found')
  state.lastOrder = nil

  -- build power: a nano turret next to the existing one, but only while the builders there are busy
  -- and the resources feed more build power than the team has
  UnitDefs[11] = unitDef({name = 'armnanotc', buildSpeed = 200, canAssist = true, canMove = false, isBuilder = true})
  UnitDefs[10].buildOptions = {8, 9, 11}
  initialize({110}, {[110] = 10, [901] = 11, [902] = 8, [903] = 11})
  state.teamUnitsByDefs = {901, 903}
  state.health = {[901] = {health = 100, maxHealth = 100, build = 1}, [903] = {health = 100, maxHealth = 100, build = 1}}
  state.positions = {[110] = {5000, 0, 5100}, [901] = {5000, 0, 5000}, [903] = {5064, 0, 5000}}
  state.openSpots = {['5032,5000'] = true}
  -- 400 build points per second on a fusion costing 0.1 metal and 1 energy per build point
  local buildPowerNeed = {power = 1, energy = 0, mMM = 0}
  state.teamResources.energy = {5000, 10000, 400, 2000, 400, 0, 0, 0}
  -- 1000 more build power stands idle while the resources would feed 600 more: only idleness holds it back
  api.setPass({[902] = 400}, 1400)
  state.teamResources.metal = {5000, 10000, 40, 500, 40, 0, 0, 0}
  api.placeForNeeds(100, buildPowerNeed)
  assertEqual(state.lastOrder, nil, 'no turret while most build power is idle')
  api.setPass({[902] = 400}, 400)
  state.teamResources.metal = {5000, 10000, 40, 40, 40, 0, 0, 0}
  api.placeForNeeds(100, buildPowerNeed)
  assertEqual(state.lastOrder, nil, 'no turret while the metal is spoken for')
  state.teamResources.metal = {5000, 10000, 40, 70, 40, 0, 0, 0}
  api.placeForNeeds(400, buildPowerNeed)
  assertEqual(state.lastOrder and state.lastOrder.params[2], -11, 'a turret once the existing build power is busy and fed')
  state.lastOrder = nil
  state.teamResources.metal = nil
  state.teamResources.energy = nil
  api.setPass({}, 0)
  UnitDefs[11] = nil

  local savedGetTeamUnitDefCount = Spring.GetTeamUnitDefCount
  Spring.GetTeamUnitDefCount = function() error('boom') end
  state.echoes = {}
  api.runPlacement(3000, STARVED_ENERGY)
  assertEqual(#state.echoes, 1, 'a fault inside placement is reported, not raised')
  Spring.GetTeamUnitDefCount = savedGetTeamUnitDefCount
  api.runPlacement(4000, STARVED_ENERGY)
  assertEqual(state.lastOrder, nil, 'and placement stays off for the rest of the game')

  state.openSpots = nil
  state.featureSpots = nil
  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
  UnitDefs[7], UnitDefs[8], UnitDefs[9], UnitDefs[10] = nil, nil, nil, nil
end)

test('resources are sampled on a fixed frame cadence independent of the builder roster', function()
  initialize()
  widget:GameFrame(30)
  assertEqual(state.teamResourceCalls, 2, 'sample frame reads both resources once')
  widget:GameFrame(31)
  assertEqual(state.teamResourceCalls, 2, 'builder frames do not sample resources')
  widget:GameFrame(60)
  assertEqual(state.teamResourceCalls, 4, 'next sample frame reads again')
end)

test('purged command queues are filtered, cached, and invalidatable', function()
  initialize({101}, {[101] = 1})
  state.health[501] = {health = 100, maxHealth = 100, build = 1}
  state.commands[101] = {
    {id = CMD.REPAIR, params = {501}, tag = 1},
    {id = CMD.MOVE, params = {10, 0, 10}, tag = 2}
  }
  api.beginPass()

  local queue, count = api.queues():get(101)
  assertEqual(count, 1, 'invalid repair removed from logical queue')
  assertEqual(queue[1].id, CMD.MOVE, 'valid command remains')
  assertEqual(state.commandCalls, 1, 'first fetch reaches engine')
  assertEqual(state.removeOrderBatches, 1, 'invalid command removal issued')

  local _, cachedCount = api.queues():get(101)
  assertEqual(cachedCount, 1, 'cached filtered queue count')
  assertEqual(state.commandCalls, 1, 'cached fetch avoids engine')

  state.commands[101] = {{id = CMD.WAIT, params = {}, tag = 3}}
  api.queues():drop(101)
  queue, count = api.queues():get(101)
  assertEqual(count, 1, 'invalidated queue refetch count')
  assertEqual(queue[1].id, CMD.WAIT, 'invalidated queue refetch content')
  assertEqual(state.commandCalls, 2, 'invalidation reaches engine')
end)

test('a stale command is removed once while its REMOVE is on the way, and again if it outlives that', function()
  initialize({101}, {[101] = 1})
  state.health[501] = {health = 100, maxHealth = 100, build = 1}
  state.commands[101] = {{id = CMD.REPAIR, params = {501}, tag = 1}}
  state.gameFrame = 200
  api.beginPass()
  local _, count = api.queues():get(101)
  assertEqual(count, 0, 'stale repair leaves the logical queue')
  assertEqual(state.removeOrderBatches, 1, 'removal issued')

  state.gameFrame = 201
  api.beginPass()
  _, count = api.queues():get(101)
  assertEqual(count, 0, 'still out of the logical queue while the removal travels')
  assertEqual(state.removeOrderBatches, 1, 'no second removal a frame later')

  state.gameFrame = 215
  api.beginPass()
  api.queues():get(101)
  assertEqual(state.removeOrderBatches, 2, 'removal resent when the command is still there')

  state.gameFrame = nil
  state.health[501] = nil
end)

test('a nano turret keeps the FIGHT order that a mobile builder loses over a finished building', function()
  UnitDefs[6] = unitDef({buildSpeed = 100, canAssist = true, canMove = false, isBuilder = true, translatedHumanName = 'nano turret'})
  initialize({101, 102}, {[101] = 1, [102] = 6, [601] = 4})
  state.health[601] = {health = 100, maxHealth = 100, build = 1}
  state.unitsInCylinder = {601}
  local fight = {{id = CMD.FIGHT, params = {50, 0, 50}, tag = 1}}
  state.commands[101] = fight
  state.commands[102] = fight
  api.beginPass()

  local _, mobileCount = api.queues():get(101)
  assertEqual(mobileCount, 0, 'mobile builder FIGHT over a finished building is purged')
  assertEqual(state.removeOrderBatches, 1, 'one removal issued')
  local _, turretCount = api.queues():get(102)
  assertEqual(turretCount, 1, 'nano turret FIGHT stays')
  assertEqual(state.removeOrderBatches, 1, 'no removal issued for the turret')

  state.health[602] = {health = 40, maxHealth = 100, build = 1}
  state.outOfRange = {[602] = true}
  local walkedOff = {{id = CMD.REPAIR, params = {602}, tag = 2}}
  state.commands[101] = walkedOff
  state.commands[102] = walkedOff
  api.beginPass()
  _, mobileCount = api.queues():get(101)
  assertEqual(mobileCount, 1, 'a mobile builder keeps a repair order beyond its range: it can walk')
  _, turretCount = api.queues():get(102)
  assertEqual(turretCount, 0, 'a turret loses a repair order it can never reach')
  assertEqual(state.removeOrderBatches, 2, 'one more removal, for the turret')
  state.outOfRange = nil
  state.health[602] = nil

  state.unitsInCylinder = nil
  state.health[601] = nil
  UnitDefs[6] = nil
end)

test('resource and upkeep scans avoid redundant full-team engine calls', function()
  initialize({301, 302}, {[301] = 3, [302] = 3})
  state.teamResources.metal = {100, 1000, 10, 20, 0, 0, 0, 5}
  state.teamResources.energy = {200, 2000, 15, 30, 0, 0, 0, 7}
  state.resources[301] = {10, 3, 20, 5}
  state.resources[302] = {4, 1, 6, 2}
  local pass = api.beginPass()

  local flows = pass:flows()
  assertEqual(flows.metal.change, 15, 'metal: received plus every unit\'s make minus use')
  assertEqual(flows.energy.change, 26, 'energy likewise')
  assertEqual(state.teamUnitCalls, 1, 'both resources share one team scan')
  assertEqual(state.unitResourceCalls, 2, 'both resources share one unit-resource call per unit')

  pass:flows()
  assertEqual(state.teamUnitCalls, 1, 'resource results remain cached')
  assertEqual(state.unitResourceCalls, 2, 'cached resources avoid unit calls')

  initialize({101, 102, 301}, {[101] = 1, [102] = 1, [301] = 3})
  state.resources[101] = {2, 4, 3, 8}
  state.resources[102] = {1, 5, 2, 7}
  api.beginPass():builderDraw()
  assertEqual(state.teamUnitCalls, 0, 'builder draw iterates the roster')
  assertEqual(state.unitResourceCalls, 2, 'and reads builders only')
end)

test('candidate scoring and radius-aware squared range preserve behavior', function()
  local scores = Defs.build(UnitDefs, Game, WeaponDefNames).score
  assertNear(Dispatch.score({defId = 4}, {power = 0.2, energy = 0.3, mMM = 0.5}, scores), 0.44, 0.000001, 'each need weighs its def score')

  local builderSnapshot = {builder = {def = {buildDistance = 100, canMove = true}}, x = 0, z = 0, radius = 10}
  assertTrue(Assign.isWithinBuildRange(builderSnapshot, {x = 117, z = 0, radius = 20}), 'inside surface range')
  assertFalse(Assign.isWithinBuildRange(builderSnapshot, {x = 118, z = 0, radius = 20}), 'strict range boundary')

  local turretSnapshot = {builder = {def = {buildDistance = 100, canMove = false}}, x = 0, z = 0, radius = 30}
  assertTrue(Assign.isWithinBuildRange(turretSnapshot, {x = 119, z = 0, radius = 20}), 'turret reaches buildDistance + target radius')
  assertFalse(Assign.isWithinBuildRange(turretSnapshot, {x = 121, z = 0, radius = 20}), 'turret own radius adds no reach')
end)

test('nearby build-range checks receive target unit IDs, not definition IDs', function()
  initialize({101}, {[101] = 1, [401] = 4})
  state.positions[101] = {0, 0, 0}
  state.unitsInCylinder = {101, 401}
  state.health[401] = {health = 50, maxHealth = 100, build = 0.5}

  local tick = api.scanAround(assert(api.roster():get(101)))
  assertEqual(#tick.unfinished, 1, 'unfinished candidate is found')
  assertEqual(tick.unfinished[1].id, 401, 'candidate unit ID')
  assertEqual(state.lastBuildRangeBuilderID, 101, 'range builder ID')
  assertEqual(state.lastBuildRangeTargetID, 401, 'range target uses unit ID')
  state.unitsInCylinder = nil
end)

test('batch snapshots fetch builder commands, positions, and radii once', function()
  initialize({101, 102, 103}, {[101] = 1, [102] = 1, [103] = 1})
  state.positions = {[101] = {0, 0, 0}, [102] = {10, 0, 0}, [103] = {20, 0, 0}}
  state.radii = {[101] = 10, [102] = 10, [103] = 10}
  state.selectedUnits = {}
  api.refreshSelectedUnits()
  resetCounters()

  local snapshots = api.builderSnapshots(100)
  assertEqual(#snapshots, 3, 'snapshot count')
  assertEqual(state.commandCalls, 3, 'one command fetch per builder')
  assertEqual(state.positionCalls, 3, 'one position fetch per candidate builder')
  assertEqual(state.radiusCalls, 3, 'one radius fetch per candidate builder')

  state.teamUnitsByDefs = {401, 402}
  state.defIDs[401] = 4
  state.defIDs[402] = 4
  state.health[401] = {health = 50, maxHealth = 100, build = 0.5}
  state.health[402] = {health = 60, maxHealth = 100, build = 0.6}
  state.positions[401] = {100, 0, 100}
  state.positions[402] = {200, 0, 200}
  state.radii[401] = 15
  state.radii[402] = 20
  resetCounters()
  local candidates = api.assistCandidates('power')
  assertEqual(#candidates, 2, 'candidate count')
  assertEqual(state.positionCalls, 2, 'one position fetch per candidate')
  assertEqual(state.radiusCalls, 2, 'one radius fetch per candidate')
end)

test('a need with an unfinished building of its type sends the free builders in range to it', function()
  scenario.assist()

  local orders, arrayOrders, decisionsOf = runFrame(60)
  assertEqual(#arrayOrders, 1, 'one batch order')
  local batch = arrayOrders[1]
  assertEqual(table.concat(batch.unitIDs, ','), '101,102', 'both free builders')
  assertEqual(batch.params[2], CMD.REPAIR, 'to assist')
  assertEqual(batch.params[4], 501, 'the unfinished energy building')
  assertEqual(#decisionsOf('assign_energy'), 2, 'reported per builder as the energy need')
  assertEqual(#orders, 0, 'the assigned builders get nothing else this pass')

  resetScenario()
end)

test('a builder waiting while a resource overflows is woken', function()
  scenario.waiting()

  local orders, _, decisionsOf = runFrame(60)
  assertEqual(#orders, 1, 'one order')
  assertEqual(orders[1].cmdID, CMD.REMOVE, 'the WAIT is removed')
  assertEqual(orders[1].options[1], 'ctrl', 'by position')
  assertEqual(#decisionsOf('unwait'), 1, 'and reported')

  resetScenario()
end)

test('an idle builder reclaims the weakest wreck that gives what is short', function()
  scenario.wreck()

  local orders, _, decisionsOf = runFrame(60)
  assertTrue(#orders > 0, 'a reclaim is ordered')
  for _, order in ipairs(orders) do
    assertEqual(order.params[2], CMD.RECLAIM, 'every order reclaims')
    assertEqual(order.params[4], Game.maxUnits + 9003, 'the weaker of the metal-and-energy wrecks')
  end
  assertEqual(#decisionsOf('reclaim'), #orders, 'each reported')

  resetScenario()
end)

test('the wreck of an evolved commander is left to resurrect', function()
  UnitDefs[7] = unitDef({name = 'armcomlvl5', customParams = {iscommander = '1'}})
  scenario.wreck()
  state.featureResurrect = {[9002] = 'armstump', [9003] = 'armcomlvl5'}

  local orders = runFrame(60)
  assertTrue(#orders > 0, 'a reclaim is ordered')
  for _, order in ipairs(orders) do
    assertEqual(order.params[4], Game.maxUnits + 9002, 'the other metal-and-energy wreck')
  end

  UnitDefs[7] = nil
  resetScenario()
end)

test('a builder finishes the further-along frame of the same building next to its own', function()
  scenario.neighbour()

  local orders, _, decisionsOf = runFrame(60)
  assertEqual(#orders, 1, 'one order')
  assertEqual(orders[1].params[2], CMD.REPAIR, 'to assist')
  assertEqual(orders[1].params[4], 402, 'the frame further along')
  local finished = decisionsOf('finish_neighbour')
  assertEqual(#finished, 1, 'reported')
  assertEqual(finished[1].targetID, 402, 'with its target')

  resetScenario()
end)

test('a builder leaves a frame that others are about to finish for its own next build', function()
  scenario.skipAhead()

  local orders, _, decisionsOf = runFrame(60)
  assertEqual(#orders, 1, 'one order')
  assertEqual(orders[1].cmdID, CMD.REMOVE, 'the build it assists is dropped from its queue')
  assertEqual(orders[1].params[1], 11, 'by tag')
  local skipped = decisionsOf('skip_assisted')
  assertEqual(#skipped, 1, 'reported')
  assertEqual(skipped[1].targetID, 401, 'with the frame it left')

  resetScenario()
end)

test('spectator initialization returns immediately after removing the widget', function()
  WG.eco_cons = nil
  state.spectating = true
  state.widgetRemovals = 0
  widget:Initialize()
  assertEqual(state.widgetRemovals, 1, 'spectator removes widget')
  assertEqual(WG.eco_cons, nil, 'spectator does not register WG API')
  state.spectating = false
end)

test('widget loads when BAR omits the _G binding', function()
  local savedGlobalBinding = _G
  ECO_CONS_TEST = true
  _G = nil
  local ok, exports = pcall(dofile, 'Widgets/eco_cons/eco_cons.lua')
  _G = savedGlobalBinding
  ECO_CONS_TEST = nil
  assertTrue(ok, '_G-less widget load')
  assertTrue(type(exports) == 'table', 'test exports remain available without _G')
end)

fake.run('eco_cons')
