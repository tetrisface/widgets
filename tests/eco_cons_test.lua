-- Run with: lua tests/eco_cons_test.lua
-- luacheck: globals ECO_CONS_TEST IsInBuildRange _G assert dofile error pcall print type

local function assertEqual(actual, expected, message)
  if actual ~= expected then
    error(string.format('%s: expected %s, got %s', message or 'assertEqual', tostring(expected), tostring(actual)))
  end
end

local function assertNear(actual, expected, epsilon, message)
  if math.abs(actual - expected) > epsilon then
    error(string.format('%s: expected %.6f, got %.6f', message or 'assertNear', expected, actual))
  end
end

local function assertTrue(value, message)
  assertEqual(value, true, message)
end

local function assertFalse(value, message)
  assertEqual(value, false, message)
end

local function newSetList()
  local setList = {hash = {}, list = {}, count = 0}

  function setList:Add(key)
    if self.hash[key] ~= nil then return end
    self.count = self.count + 1
    self.hash[key] = self.count
    self.list[self.count] = key
  end

  function setList:Remove(key)
    local index = self.hash[key]
    if not index then return end
    if index ~= self.count then
      local lastKey = self.list[self.count]
      self.list[index] = lastKey
      self.hash[lastKey] = index
    end
    self.list[self.count] = nil
    self.hash[key] = nil
    self.count = self.count - 1
  end

  return setList
end

local function unitDef(overrides)
  local result = {
    buildDistance = 100,
    buildOptions = {},
    name = 'testunit',
    xsize = 4,
    zsize = 4,
    buildSpeed = 0,
    buildTime = 1000,
    canAssist = false,
    canMove = true,
    cost = 100,
    customParams = {},
    energyCost = 1000,
    energyMake = 0,
    energyUpkeep = 0,
    extractsMetal = 0,
    isBuilder = false,
    isBuilding = false,
    isFactory = false,
    makesMetal = 0,
    metalMake = 0,
    metalCost = 100,
    onOffable = false,
    speed = 50,
    tidalGenerator = 0,
    translatedHumanName = 'test unit',
    windGenerator = 0
  }
  for key, value in pairs(overrides or {}) do
    result[key] = value
  end
  return result
end

local state = {
  commands = {},
  defIDs = {},
  echoes = {},
  featureResources = {},
  health = {},
  positions = {},
  radii = {},
  resources = {},
  rulesParams = {},
  selectedUnits = {},
  teamResources = {},
  teamUnits = {},
  teamUnitsByDefs = {}
}

local function resetCounters()
  state.commandCalls = 0
  state.positionCalls = 0
  state.radiusCalls = 0
  state.removeOrderBatches = 0
  state.rulesMessages = 0
  state.spotlights = 0
  state.teamResourceCalls = 0
  state.teamUnitCalls = 0
  state.unitResourceCalls = 0
  state.lastRulesMessage = nil
end

widget = {}
WG = {}
KEYSYMS = {L = 76, T = 84}
CMD = {
  FIGHT = 16,
  GUARD = 25,
  INSERT = 1,
  MOVE = 10,
  OPT_CTRL = 64,
  OPT_SHIFT = 32,
  RECLAIM = 90,
  REMOVE = 2,
  REPAIR = 40,
  WAIT = 5
}
Game = {maxUnits = 32000, tidal = 10, windMax = 20, windMin = 5}
UnitDefs = {
  [1] = unitDef({
    buildOptions = {4},
    buildSpeed = 100,
    canAssist = true,
    isBuilder = true,
    metalMake = 1,
    energyMake = 2,
    translatedHumanName = 'constructor'
  }),
  [2] = unitDef({
    energyUpkeep = 60,
    isBuilding = true,
    makesMetal = 2,
    onOffable = true,
    translatedHumanName = 'metal maker'
  }),
  [3] = unitDef({energyUpkeep = 20, translatedHumanName = 'radar'}),
  [4] = unitDef({
    buildSpeed = 50,
    energyMake = 20,
    extractsMetal = 1,
    isBuilding = true,
    translatedHumanName = 'eco target'
  })
}

IsInBuildRange = function(builderID, targetID)
  state.lastBuildRangeBuilderID = builderID
  state.lastBuildRangeTargetID = targetID
  return not (state.outOfRange and state.outOfRange[targetID])
end

VFS = {
  Include = function(path)
    if path == 'common/SetList.lua' then
      return {NewSetList = newSetList}
    end
    if path:find('^LuaUI/Widgets/eco_cons/') then
      return dofile((path:gsub('^LuaUI/', '')))
    end
    return nil
  end
}

widgetHandler = {
  RemoveWidget = function()
    state.widgetRemovals = (state.widgetRemovals or 0) + 1
  end
}

Spring = {
  Echo = function(...)
    state.echoes[#state.echoes + 1] = table.concat({...}, ' ')
  end,
  GetFeatureHealth = function(featureID) return state.featureHealth and state.featureHealth[featureID] or 100 end,
  GetFeatureResources = function(featureID)
    local resources = state.featureResources[featureID]
    if not resources then return nil end
    return resources[1], resources[2], resources[3]
  end,
  GetFeatureResurrect = function() return nil end,
  GetFeaturesInCylinder = function() return state.features or {} end,
  GetGameFrame = function() return state.gameFrame or 100 end,
  GetMyTeamID = function() return 1 end,
  GetSelectedUnits = function() return state.selectedUnits end,
  GetSpectatingState = function() return state.spectating == true end,
  GetTeamResources = function(_, resourceType)
    state.teamResourceCalls = state.teamResourceCalls + 1
    local values = state.teamResources[resourceType] or {100, 1000, 0, 10, 0, 0, 0, 0}
    return table.unpack(values)
  end,
  GetTeamRulesParam = function(_, name) return state.rulesParams[name] end,
  -- as the engine: every unit of the team, the buildings the tests list by def included
  GetTeamUnits = function()
    state.teamUnitCalls = state.teamUnitCalls + 1
    local units, isListed = {}, {}
    for _, list in ipairs({state.teamUnits, state.teamUnitsByDefs}) do
      for _, unitID in ipairs(list) do
        if not isListed[unitID] then
          isListed[unitID] = true
          units[#units + 1] = unitID
        end
      end
    end
    return units
  end,
  GetTeamUnitDefCount = function(_, unitDefID)
    local count = 0
    for _, unitID in ipairs(state.teamUnitsByDefs) do
      if state.defIDs[unitID] == unitDefID then count = count + 1 end
    end
    return count
  end,
  GetTeamUnitsByDefs = function(_, unitDefIDs)
    local wanted = {}
    for _, unitDefID in ipairs(unitDefIDs) do wanted[unitDefID] = true end
    local units = {}
    for _, unitID in ipairs(state.teamUnitsByDefs) do
      local defID = state.defIDs[unitID]
      if defID == nil or wanted[defID] then units[#units + 1] = unitID end
    end
    return units
  end,
  GetGroundHeight = function() return 0 end,
  GetUnitBuildFacing = function() return 0 end,
  -- as the engine: 2 for an open spot, 2 plus a feature id when a reclaimable feature is in the way
  TestBuildOrder = function(_, x, _, z)
    local spot = x .. ',' .. z
    if state.featureSpots and state.featureSpots[spot] then return 2, 9000 end
    return state.openSpots and state.openSpots[spot] and 2 or 0
  end,
  GetUnitBasePosition = function(unitID)
    state.positionCalls = state.positionCalls + 1
    local position = state.positions[unitID]
    if not position then return nil end
    return position[1], position[2] or 0, position[3]
  end,
  GetUnitCommands = function(unitID)
    state.commandCalls = state.commandCalls + 1
    return state.commands[unitID] or {}
  end,
  GetUnitDefID = function(unitID) return state.defIDs[unitID] end,
  GetUnitHealth = function(unitID)
    local health = state.health[unitID]
    if not health then return nil end
    return health.health, health.maxHealth, nil, nil, health.build
  end,
  GetUnitIsBuilding = function(unitID) return state.buildTargets and state.buildTargets[unitID] end,
  GetUnitBuildeeRadius = function(unitID)
    state.radiusCalls = state.radiusCalls + 1
    return state.radii[unitID] or 0
  end,
  GetUnitRadius = function(unitID)
    state.radiusCalls = state.radiusCalls + 1
    return state.radii[unitID] or 0
  end,
  GetUnitResources = function(unitID)
    state.unitResourceCalls = state.unitResourceCalls + 1
    local resources = state.resources[unitID] or {0, 0, 0, 0}
    return table.unpack(resources)
  end,
  GetUnitsInCylinder = function() return state.unitsInCylinder or {} end,
  GiveOrderArrayToUnit = function()
    state.removeOrderBatches = state.removeOrderBatches + 1
  end,
  GiveOrderArrayToUnitArray = function(unitIDs, orders)
    state.lastArrayOrders = {unitIDs = unitIDs, orders = orders}
  end,
  GiveOrderToUnit = function(unitID, cmdID, params, options)
    state.lastOrder = {unitID = unitID, cmdID = cmdID, params = params, options = options}
    if state.orders then state.orders[#state.orders + 1] = state.lastOrder end
  end,
  GiveOrderToUnitArray = function(unitIDs, cmdID, params, options)
    if state.arrayOrders then
      state.arrayOrders[#state.arrayOrders + 1] = {unitIDs = unitIDs, cmdID = cmdID, params = params, options = options}
    end
  end,
  IsReplay = function() return false end,
  SendLuaRulesMsg = function(message)
    state.rulesMessages = state.rulesMessages + 1
    state.lastRulesMessage = message
  end
}

table.tostring = function(value) return tostring(value) end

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

local function initialize(teamUnits, defIDs)
  state.teamUnits = teamUnits or {}
  state.defIDs = defIDs or {}
  state.rulesParams = {}
  state.spectating = false
  resetCounters()
  widget:Initialize()
  resetCounters()
end

local tests = {}

local function test(name, callback)
  tests[#tests + 1] = {name = name, callback = callback}
end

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

test('the family the player invested most in is extended, not the most numerous', function()
  UnitDefs[7] = unitDef({name = 'corfus', energyMake = 1000, canMove = false, cost = 4000, xsize = 6, zsize = 6})
  UnitDefs[8] = unitDef({name = 'armfus', energyMake = 1000, canMove = false, cost = 4000, xsize = 6, zsize = 6})
  UnitDefs[12] = unitDef({name = 'armwin', energyMake = 10, canMove = false, cost = 40})
  UnitDefs[10] = unitDef({buildOptions = {8, 12}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'armck'})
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

  api.placeForNeeds(100, STARVED_ENERGY)
  assertEqual(state.lastOrder and state.lastOrder.params[2], -8, 'two fusions outweigh three wind turbines')

  state.lastOrder = nil
  state.openSpots = nil
  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
  UnitDefs[7], UnitDefs[8], UnitDefs[10], UnitDefs[12] = nil, nil, nil, nil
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
  assertTrue(emitted.noplace_spot == true, 'and the log says no spot was found')

  WG.eco_cons.setDecisionSink(nil)
  state.openSpots = nil
  state.teamUnitsByDefs = {}
  state.health = {}
  state.positions = {}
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
  local scores = Defs.build(UnitDefs, Game).score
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

-- Per-builder scenarios, driven through widget:GameFrame: frame 60 samples the resources, runs the
-- placement round and the builder pass, and hands out batch orders (60 is a multiple of 30 and 4).
-- {current, storage, pull, income, expense, share, sent, received}
local COMFORTABLE_METAL = {500, 1000, 0, 50, 0, 0, 0, 0}
local COMFORTABLE_ENERGY = {900, 1000, 0, 500, 0, 0, 0, 0}

local function runFrame(frame)
  local decisions = {}
  WG.eco_cons.setDecisionSink(function(kind, builderID, targetID)
    decisions[#decisions + 1] = {kind = kind, builderID = builderID, targetID = targetID}
  end)
  state.orders, state.arrayOrders = {}, {}
  widget:GameFrame(frame)
  local orders, arrayOrders = state.orders, state.arrayOrders
  state.orders, state.arrayOrders = nil, nil
  WG.eco_cons.setDecisionSink(nil)
  return orders, arrayOrders, function(kind)
    local matching = {}
    for _, decision in ipairs(decisions) do
      if decision.kind == kind then matching[#matching + 1] = decision end
    end
    return matching
  end
end

local function resetScenario()
  state.teamResources.metal, state.teamResources.energy = nil, nil
  state.commands, state.health, state.positions = {}, {}, {}
  state.buildTargets, state.unitsInCylinder, state.teamUnitsByDefs = nil, nil, {}
  state.features, state.featureResources, state.featureHealth = nil, {}, nil
end

test('a need with an unfinished building of its type sends the free builders in range to it', function()
  UnitDefs[20] = unitDef({name = 'armsolar', energyMake = 20, canMove = false, isBuilding = true})
  initialize({101, 102}, {[101] = 1, [102] = 1, [501] = 20})
  state.teamUnitsByDefs = {501}
  state.health = {[501] = {health = 50, maxHealth = 100, build = 0.5}}
  state.positions = {[101] = {0, 0, 0}, [102] = {10, 0, 0}, [501] = {50, 0, 0}}
  state.selectedUnits = {}
  state.teamResources.metal = COMFORTABLE_METAL
  state.teamResources.energy = {5, 1000, 50, 10, 50, 0, 0, 0}

  local orders, arrayOrders, decisionsOf = runFrame(60)
  assertEqual(#arrayOrders, 1, 'one batch order')
  local batch = arrayOrders[1]
  assertEqual(table.concat(batch.unitIDs, ','), '101,102', 'both free builders')
  assertEqual(batch.params[2], CMD.REPAIR, 'to assist')
  assertEqual(batch.params[4], 501, 'the unfinished energy building')
  assertEqual(#decisionsOf('assign_energy'), 2, 'reported per builder as the energy need')
  assertEqual(#orders, 0, 'the assigned builders get nothing else this pass')

  resetScenario()
  UnitDefs[20] = nil
end)

test('a builder waiting while a resource overflows is woken', function()
  initialize({101}, {[101] = 1})
  state.commands[101] = {{id = CMD.WAIT, params = {}, tag = 7}}
  state.teamResources.metal = COMFORTABLE_METAL
  state.teamResources.energy = {1000, 1000, 0, 100, 10, 0, 0, 0}

  local orders, _, decisionsOf = runFrame(60)
  assertEqual(#orders, 1, 'one order')
  assertEqual(orders[1].cmdID, CMD.REMOVE, 'the WAIT is removed')
  assertEqual(orders[1].options[1], 'ctrl', 'by position')
  assertEqual(#decisionsOf('unwait'), 1, 'and reported')

  resetScenario()
end)

test('an idle builder reclaims the weakest wreck that gives what is short', function()
  initialize({101}, {[101] = 1})
  state.positions = {[101] = {0, 0, 0}}
  state.features = {9001, 9002, 9003}
  state.featureResources = {[9001] = {50, 0, 0}, [9002] = {20, 0, 10}, [9003] = {20, 0, 10}}
  state.featureHealth = {[9002] = 300, [9003] = 50}
  state.teamResources.metal = {5, 1000, 50, 10, 50, 0, 0, 0}
  state.teamResources.energy = {500, 1000, 0, 100, 50, 0, 0, 0}

  local orders, _, decisionsOf = runFrame(60)
  assertTrue(#orders > 0, 'a reclaim is ordered')
  for _, order in ipairs(orders) do
    assertEqual(order.params[2], CMD.RECLAIM, 'every order reclaims')
    assertEqual(order.params[4], Game.maxUnits + 9003, 'the weaker of the metal-and-energy wrecks')
  end
  assertEqual(#decisionsOf('reclaim'), #orders, 'each reported')

  resetScenario()
end)

test('a builder finishes the further-along frame of the same building next to its own', function()
  initialize({101}, {[101] = 1, [401] = 4, [402] = 4})
  state.positions = {[101] = {0, 0, 0}}
  state.buildTargets = {[101] = 401}
  state.commands[101] = {{id = CMD.REPAIR, params = {401}, tag = 1}}
  state.unitsInCylinder = {401, 402}
  state.health = {[401] = {health = 30, maxHealth = 100, build = 0.3}, [402] = {health = 60, maxHealth = 100, build = 0.6}}
  state.teamResources.metal = COMFORTABLE_METAL
  state.teamResources.energy = COMFORTABLE_ENERGY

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
  initialize({101, 102}, {[101] = 1, [102] = 1, [401] = 4})
  state.positions = {[101] = {0, 0, 0}, [102] = {10, 0, 0}}
  state.buildTargets = {[101] = 401, [102] = 401}
  state.commands[101] = {{id = -4, params = {50, 0, 50, 0}, tag = 11}, {id = -4, params = {150, 0, 50, 0}, tag = 12}}
  state.health = {[401] = {health = 90, maxHealth = 100, build = 0.9}}
  state.teamResources.metal = COMFORTABLE_METAL
  state.teamResources.energy = COMFORTABLE_ENERGY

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

print('Running eco_cons tests...')
for i = 1, #tests do
  local current = tests[i]
  current.callback()
  print('  [PASS] ' .. current.name)
end
print(string.format('Passed %d eco_cons tests.', #tests))
