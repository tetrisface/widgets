-- Fake Recoil engine and test runner for the eco cons widget tests. Sets the globals the widget
-- reads; each test file loads the widget itself and returns the shared helpers from here.
-- luacheck: globals IsInBuildRange assert dofile error io load print tostring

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
    maxThisUnit = 32000,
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
  actions = {},
  camera = {name = 'spring', dist = 1000},
  config = {},
  minimap = {0, 760, 460, 320, false, false},
  mouse = {300, 400},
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
WeaponDefNames = {}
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
      local file = assert(io.open((path:gsub('^LuaUI/', '')), 'r'))
      local source = file:read('a')
      file:close()
      -- as BAR's sandbox: an include without an environment gets an empty one
      return assert(load(source, '@' .. path, 't', {}))()
    end
    return nil
  end
}

-- widget.include: LuaUI-relative path, loaded with the widget's environment
include = function(path) return dofile(path) end

widgetHandler = {
  RemoveWidget = function()
    state.widgetRemovals = (state.widgetRemovals or 0) + 1
  end,
  -- actions run from the console (/name) or a uikeys bind
  AddAction = function(_, name, action) state.actions[name] = action end,
  RemoveAction = function(_, name) state.actions[name] = nil end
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
  GetFeatureResurrect = function(featureID) return state.featureResurrect and state.featureResurrect[featureID] end,
  GetFeaturesInCylinder = function() return state.features or {} end,
  GetGameFrame = function() return state.gameFrame or 100 end,
  GetMyTeamID = function() return 1 end,
  GetSelectedUnits = function() return state.selectedUnits end,
  SelectUnitArray = function(unitIDs)
    local selected = {}
    for i, unitID in ipairs(unitIDs) do selected[i] = unitID end
    state.selectedUnits = selected
    -- as the engine: the command card follows a new selection one update later
    state.commandsLag = 1
  end,
  -- camera, mouse and command card, recorded for the hint navigation tests
  GetCameraState = function() return state.camera end,
  SetCameraState = function(cameraState) state.cameraSet = cameraState end,
  SetCameraTarget = function(x, y, z) state.cameraTarget = {x, y, z} end,
  GetMouseState = function() return state.mouse[1], state.mouse[2] end,
  WarpMouse = function(x, y) state.mouse = {x, y} end,
  -- a fixed projection: screen = world + (1000, 2000) on x and z
  WorldToScreenCoords = function(x, _, z) return x + 1000, z + 2000, 0 end,
  GetCmdDescIndex = function(cmdID)
    state.cmdDescQueries = (state.cmdDescQueries or 0) + 1
    if (state.commandsLag or 0) > 0 then
      state.commandsLag = state.commandsLag - 1
      return nil
    end
    return state.cmdDescIndex and state.cmdDescIndex[cmdID]
  end,
  SetActiveCommand = function(index) state.activeCommand = index end,
  SetBuildFacing = function(facing) state.buildFacing = facing end,
  GetKeyCode = function(name) return ({w = 119, e = 101})[name] end,
  -- left, bottom, width, height, minimized, maximized
  GetMiniMapGeometry = function() return table.unpack(state.minimap) end,
  GetConfigString = function(key, default) return state.config[key] or default end,
  GetViewGeometry = function() return 1920, 1080, 0, 0 end,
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

local function initialize(teamUnits, defIDs)
  state.teamUnits = teamUnits or {}
  state.defIDs = defIDs or {}
  state.rulesParams = {}
  state.spectating = false
  resetCounters()
  widget:Initialize()
  resetCounters()
end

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
  state.features, state.featureResources, state.featureHealth, state.featureResurrect = nil, {}, nil, nil
  state.openSpots = nil
  UnitDefs[20] = nil
end

-- The per-builder scenarios, each set up on a freshly initialized widget.
local scenario = {}

-- an energy stall with an unfinished energy building in reach of two idle builders
function scenario.assist()
  UnitDefs[20] = unitDef({name = 'armsolar', energyMake = 20, canMove = false, isBuilding = true})
  initialize({101, 102}, {[101] = 1, [102] = 1, [501] = 20})
  state.teamUnitsByDefs = {501}
  state.health = {[501] = {health = 50, maxHealth = 100, build = 0.5}}
  state.positions = {[101] = {0, 0, 0}, [102] = {10, 0, 0}, [501] = {50, 0, 0}}
  state.selectedUnits = {}
  state.teamResources.metal = COMFORTABLE_METAL
  state.teamResources.energy = {5, 1000, 50, 10, 50, 0, 0, 0}
end

-- a builder on WAIT while energy overflows
function scenario.waiting()
  initialize({101}, {[101] = 1})
  state.commands[101] = {{id = CMD.WAIT, params = {}, tag = 7}}
  state.teamResources.metal = COMFORTABLE_METAL
  state.teamResources.energy = {1000, 1000, 0, 100, 10, 0, 0, 0}
end

-- an idle builder by three wrecks while metal stalls
function scenario.wreck()
  initialize({101}, {[101] = 1})
  state.positions = {[101] = {0, 0, 0}}
  state.features = {9001, 9002, 9003}
  state.featureResources = {[9001] = {50, 0, 0}, [9002] = {20, 0, 10}, [9003] = {20, 0, 10}}
  state.featureHealth = {[9002] = 300, [9003] = 50}
  state.teamResources.metal = {5, 1000, 50, 10, 50, 0, 0, 0}
  state.teamResources.energy = {500, 1000, 0, 100, 50, 0, 0, 0}
end

-- a builder on frame 401 next to the same building further along (402)
function scenario.neighbour()
  initialize({101}, {[101] = 1, [401] = 4, [402] = 4})
  state.positions = {[101] = {0, 0, 0}}
  state.buildTargets = {[101] = 401}
  state.commands[101] = {{id = CMD.REPAIR, params = {401}, tag = 1}}
  state.unitsInCylinder = {401, 402}
  state.health = {[401] = {health = 30, maxHealth = 100, build = 0.3}, [402] = {health = 60, maxHealth = 100, build = 0.6}}
  state.teamResources.metal = COMFORTABLE_METAL
  state.teamResources.energy = COMFORTABLE_ENERGY
end

-- two builders on a frame about to finish, one with two builds of its own queued
function scenario.skipAhead()
  initialize({101, 102}, {[101] = 1, [102] = 1, [401] = 4})
  state.positions = {[101] = {0, 0, 0}, [102] = {10, 0, 0}}
  state.buildTargets = {[101] = 401, [102] = 401}
  state.commands[101] = {{id = -4, params = {50, 0, 50, 0}, tag = 11}, {id = -4, params = {150, 0, 50, 0}, tag = 12}}
  state.health = {[401] = {health = 90, maxHealth = 100, build = 0.9}}
  state.teamResources.metal = COMFORTABLE_METAL
  state.teamResources.energy = COMFORTABLE_ENERGY
end

local tests = {}

local function test(name, callback)
  tests[#tests + 1] = {name = name, callback = callback}
end

local function run(suite)
  print('Running ' .. suite .. ' tests...')
  for _, current in ipairs(tests) do
    current.callback()
    print('  [PASS] ' .. current.name)
  end
  print(string.format('Passed %d %s tests.', #tests, suite))
end

return {
  state = state,
  unitDef = unitDef,
  initialize = initialize,
  resetCounters = resetCounters,
  runFrame = runFrame,
  resetScenario = resetScenario,
  scenario = scenario,
  assertEqual = assertEqual,
  assertNear = assertNear,
  assertTrue = assertTrue,
  assertFalse = assertFalse,
  test = test,
  run = run
}
