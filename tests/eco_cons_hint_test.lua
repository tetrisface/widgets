-- Run with: lua tests/eco_cons_hint_test.lua
-- luacheck: globals ECO_CONS_TEST assert dofile error include pcall

local fake = dofile('tests/eco_cons_fake_engine.lua')
local state, unitDef, initialize, runFrame, resetScenario = fake.state, fake.unitDef, fake.initialize, fake.runFrame, fake.resetScenario
local assertEqual, assertTrue, assertFalse, test = fake.assertEqual, fake.assertTrue, fake.assertFalse, fake.test

ECO_CONS_TEST = true
local api = assert(dofile('Widgets/eco_cons/eco_cons.lua'))
ECO_CONS_TEST = nil

local Hints = include('Widgets/eco_cons/include/hints.lua')

-- The units the hints look at, read through a fake engine.
local function newWorld()
  local world = {frame = 100, health = {}, building = {}, positions = {}, defIDs = {}, commands = {}, built = {}}
  world.engine = {
    GetGameFrame = function() return world.frame end,
    GetUnitHealth = function(unitId)
      local build = world.health[unitId]
      if build == nil then return nil end
      return 100, 100, 0, 0, build
    end,
    GetUnitIsBuilding = function(unitId) return world.building[unitId] end,
    GetUnitBasePosition = function(unitId)
      local position = world.positions[unitId]
      if not position then return nil end
      return position[1], position[2], position[3]
    end,
    GetUnitDefID = function(unitId) return world.defIDs[unitId] end,
    GetUnitCommands = function(unitId) return world.commands[unitId] or {} end,
    -- as the engine: 0 where something stands, 2 (open) elsewhere
    TestBuildOrder = function(_, x, _, z) return world.built[x .. ',' .. z] and 0 or 2 end
  }
  return world
end

local UNIT_DEFS = {
  [7] = {name = 'corfus', translatedHumanName = 'Fusion Reactor'},
  [11] = {name = 'armnanotc', translatedHumanName = 'Construction Turret'}
}
local BUILDER = 1

-- builders 101-104 alive; energy frames 501, 502 and a power frame 601 half built
local function newHints()
  local world = newWorld()
  for _, builderId in ipairs({101, 102, 103, 104, 110}) do
    world.defIDs[builderId] = BUILDER
  end
  for _, frameId in ipairs({501, 502}) do
    world.defIDs[frameId], world.health[frameId], world.positions[frameId] = 7, 0.5, {frameId, 0, 10}
  end
  world.defIDs[601], world.health[601], world.positions[601] = 11, 0.5, {601, 0, 20}
  return Hints.new(world.engine, {unitDefs = UNIT_DEFS}), world
end

local function hintOf(hints, ecoType)
  for _, hint in ipairs(hints:list()) do
    if hint.ecoType == ecoType then return hint end
  end
end

local PLAN = {
  {ecoType = 'energy', share = 0.5, total = 4, targetId = 501, builderIds = {101, 102}},
  {ecoType = 'energy', share = 0.5, total = 4, targetId = 502, builderIds = {103}},
  {ecoType = 'power', share = 0.25, total = 4, targetId = 601, builderIds = {104}}
}
local NEED = {power = 0.8, energy = 0.95, mMM = 0}
local SPOTS = {{x = 1048, y = 0, z = 1000, facing = 1}, {x = 1144, y = 0, z = 1000, facing = 1}}

test('each need gets the planned assist with the most builders', function()
  local hints = newHints()
  hints:assignPlan(PLAN)
  hints:refresh(NEED)
  assertEqual(#hints:list(), 2, 'one hint per need')
  local energy = hintOf(hints, 'energy')
  assertEqual(energy.kind, 'assist', 'an assist')
  assertEqual(energy.targetId, 501, 'the frame with the most builders')
  assertEqual(table.concat(energy.builderIds, ','), '101,102', 'its builders')
  assertEqual(energy.label, 'Fusion Reactor', 'named after the target')
  assertEqual(energy.x .. ',' .. energy.z, '501,10', 'located at the target')
end)

test('a new plan replaces unheld assist hints and an empty plan clears them', function()
  local hints = newHints()
  hints:assignPlan(PLAN)
  hints:assignPlan({{ecoType = 'energy', share = 1, total = 1, targetId = 502, builderIds = {103}}})
  hints:refresh(NEED)
  assertEqual(#hints:list(), 1, 'power is no longer planned')
  assertEqual(hintOf(hints, 'energy').targetId, 502, 'energy moved to the new target')
  hints:assignPlan({})
  hints:refresh(NEED)
  assertEqual(#hints:list(), 0, 'nothing planned, nothing hinted')
end)

test('re-offering the same assist keeps the hint and its version', function()
  local hints = newHints()
  hints:assignPlan(PLAN)
  hints:refresh(NEED)
  local energy, version = hintOf(hints, 'energy'), hints:version()
  energy.visited = true
  hints:assignPlan(PLAN)
  hints:refresh(NEED)
  assertTrue(hintOf(hints, 'energy') == energy, 'the same hint object')
  assertTrue(energy.visited, 'it stays visited')
  assertEqual(hints:version(), version, 'nothing to redraw')
end)

test('hints are ordered by need, most urgent first', function()
  local hints = newHints()
  hints:assignPlan(PLAN)
  hints:refresh(NEED)
  assertEqual(hints:list()[1].ecoType, 'energy', 'energy is needed most')
  hints:refresh({power = 1, energy = 0.95, mMM = 0})
  assertEqual(hints:list()[1].ecoType, 'power', 'the order follows the need')
end)

test('a held hint survives plans until a builder builds its target or the target is finished', function()
  local hints, world = newHints()
  hints:assignPlan(PLAN)
  hints:refresh(NEED)
  local energy = hintOf(hints, 'energy')
  hints:hold(energy)
  hints:assignPlan({})
  hints:refresh(NEED)
  assertTrue(hintOf(hints, 'energy') == energy, 'held through an empty plan')
  world.building[102] = 501
  hints:refresh(NEED)
  assertEqual(hintOf(hints, 'energy'), nil, 'a builder on the target satisfies it')

  hints:assignPlan(PLAN)
  hints:refresh(NEED)
  local power = hintOf(hints, 'power')
  hints:hold(power)
  world.health[601] = 1
  hints:refresh(NEED)
  assertEqual(hintOf(hints, 'power'), nil, 'a finished target satisfies it')

  world.building[102] = nil
  hints:assignPlan(PLAN)
  hints:refresh(NEED)
  hints:hold(hintOf(hints, 'energy'))
  hints:releaseAll()
  hints:assignPlan({})
  hints:refresh(NEED)
  assertEqual(#hints:list(), 0, 'released, it goes with the next plan')
end)

test('a hint loses dead builders and goes with the last of them', function()
  local hints, world = newHints()
  hints:assignPlan(PLAN)
  world.defIDs[101] = nil
  hints:refresh(NEED)
  assertEqual(table.concat(hintOf(hints, 'energy').builderIds, ','), '102', 'the dead builder is gone')
  world.defIDs[102] = nil
  hints:refresh(NEED)
  assertEqual(hintOf(hints, 'energy'), nil, 'no builder left, no hint')
end)

test('a place round lasts until every spot is built on or queued, or 600 frames pass', function()
  local hints, world = newHints()
  world.frame = 100
  hints:place('energy', 110, 7, 'corfus', SPOTS)
  world.frame = 699
  hints:refresh(NEED)
  local energy = hintOf(hints, 'energy')
  assertEqual(energy.kind, 'place', 'a place hint')
  assertEqual(energy.unitDefID, 7, 'for the round\'s building')
  assertEqual(table.concat(energy.builderIds, ','), '110', 'by the round\'s builder')
  assertEqual(energy.x .. ',' .. energy.z .. ',' .. energy.facing, '1048,1000,1', 'at the first spot, its facing')
  assertEqual(#energy.spots, 2, 'every spot of the round')
  assertEqual(energy.label, 'Fusion Reactor', 'named after the building')
  world.frame = 701
  hints:refresh(NEED)
  assertEqual(hintOf(hints, 'energy'), nil, 'a round not offered again for 600 frames is gone')

  hints:place('energy', 110, 7, 'corfus', SPOTS)
  world.commands[110] = {{id = -7, params = {1048, 0, 1000, 1}, tag = 1}}
  hints:refresh(NEED)
  energy = hintOf(hints, 'energy')
  assertEqual(#energy.spots, 1, 'a queued spot drops')
  assertEqual(energy.x .. ',' .. energy.z, '1144,1000', 'the hint moves to the spot still to place')
  world.commands[110][2] = {id = -7, params = {1144, 0, 1000, 1}, tag = 2}
  hints:refresh(NEED)
  assertEqual(hintOf(hints, 'energy'), nil, 'every spot queued: the round is done')
end)

test('a held place round still ends once its spots are built on', function()
  local hints, world = newHints()
  hints:place('energy', 110, 7, 'corfus', SPOTS)
  hints:refresh(NEED)
  hints:hold(hintOf(hints, 'energy'))
  world.built['1048,1000'] = true
  hints:refresh(NEED)
  assertEqual(#hintOf(hints, 'energy').spots, 1, 'a built spot drops, held or not')
  world.built['1144,1000'] = true
  hints:refresh(NEED)
  assertEqual(hintOf(hints, 'energy'), nil, 'the last one ends the round though the player is on it')
end)

test('per-builder orders and queue removals are no-ops', function()
  local hints = newHints()
  hints:assignPlan(PLAN)
  hints:refresh(NEED)
  local count, version = #hints:list(), hints:version()
  hints:insertFront('reclaim', 101, 90, 32, 32001)
  hints:remove('unwait', 101)
  hints:removeStale(101, {{2, {1}, {'ctrl'}}})
  assertEqual(#hints:list(), count, 'no hint added or dropped')
  assertEqual(hints:version(), version, 'nothing changed')
end)

test('a muted need hides its hint for a minute', function()
  local hints, world = newHints()
  world.frame = 100
  hints:assignPlan(PLAN)
  hints:mute('energy', 0.95)
  hints:refresh(NEED)
  assertEqual(hintOf(hints, 'energy'), nil, 'muted, the energy hint is hidden')
  assertTrue(hintOf(hints, 'power') ~= nil, 'the other need still shows')
  assertTrue(hints:hasMuted(), 'something is muted')
  world.frame = 1899
  hints:refresh(NEED)
  assertEqual(hintOf(hints, 'energy'), nil, 'still muted just before the minute is up')
  world.frame = 1900
  hints:refresh(NEED)
  assertTrue(hintOf(hints, 'energy') ~= nil, 'back after a minute')
end)

test('a muted need comes back once its need falls 0.15 below where it was muted', function()
  local hints = newHints()
  hints:assignPlan(PLAN)
  hints:mute('energy', 0.95)
  hints:refresh({power = 0.8, energy = 0.81, mMM = 0})
  assertEqual(hintOf(hints, 'energy'), nil, 'a small drop keeps it muted')
  hints:refresh({power = 0.8, energy = 0.8, mMM = 0})
  assertTrue(hintOf(hints, 'energy') ~= nil, 'a drop of 0.15 brings it back')
end)

test('a muted hint keeps up with the plans and is back at once when unmuted', function()
  local hints = newHints()
  hints:assignPlan(PLAN)
  hints:mute('energy', 0.95)
  hints:assignPlan({{ecoType = 'energy', share = 1, total = 1, targetId = 502, builderIds = {103}}})
  hints:unmuteAll()
  hints:refresh(NEED)
  assertEqual(hintOf(hints, 'energy').targetId, 502, 'showing the latest plan')
  assertTrue(not hints:hasMuted(), 'nothing muted')
end)

-- Hint mode in the widget: BAR raises on every order a user widget gives without unit control.
local ORDER_CALLS = {'GiveOrderToUnit', 'GiveOrderToUnitArray', 'GiveOrderArrayToUnit', 'GiveOrderArrayToUnitArray'}

local function forbidOrders()
  local saved = {}
  for _, name in ipairs(ORDER_CALLS) do
    saved[name] = Spring[name]
    Spring[name] = function() error("User 'unit control' widgets disallowed on this game", 2) end
  end
  return function()
    for _, name in ipairs(ORDER_CALLS) do
      Spring[name] = saved[name]
    end
  end
end

local function inHintMode(callback)
  widget.canControlUnits = false
  local allowOrders = forbidOrders()
  callback()
  allowOrders()
  widget.canControlUnits = nil
end

test('hint mode runs the scenarios without giving an order', function()
  inHintMode(function()
    for _, name in ipairs({'assist', 'waiting', 'wreck', 'neighbour', 'skipAhead'}) do
      fake.scenario[name]()
      local ok, fault = pcall(runFrame, 60)
      assertTrue(ok, name .. ': ' .. tostring(fault))
      resetScenario()
    end
  end)
end)

test('an assist the control mode would order becomes a hint', function()
  inHintMode(function()
    fake.scenario.assist()
    runFrame(60)
    local list = api.hints():list()
    assertEqual(#list, 1, 'one hint')
    assertEqual(list[1].ecoType, 'energy', 'for the energy need')
    assertEqual(list[1].targetId, 501, 'on the unfinished energy building')
    assertEqual(table.concat(list[1].builderIds, ','), '101,102', 'with the builders that would have gone')
    resetScenario()
  end)
end)

test('a placement round becomes a place hint', function()
  UnitDefs[7] = unitDef({name = 'corfus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[8] = unitDef({name = 'armfus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[9] = unitDef({name = 'armfus_scav', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[10] = unitDef({buildOptions = {8, 9}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'armck'})
  inHintMode(function()
    initialize({110, 701, 702, 704}, {[110] = 10, [701] = 7, [702] = 7, [704] = 7})
    state.teamUnitsByDefs = {701, 702, 704}
    for _, unitID in ipairs(state.teamUnitsByDefs) do
      state.health[unitID] = {health = 100, maxHealth = 100, build = 1}
    end
    state.positions = {[110] = {0, 0, 0}, [701] = {1000, 0, 1000}, [702] = {1096, 0, 1000}, [704] = {1192, 0, 1000}}
    state.openSpots = {['1048,1000'] = true}
    state.selectedUnits = {}
    api.refreshSelectedUnits()

    api.placeForNeeds(100, {power = 0, energy = 0.95, mMM = 0})
    local list = api.hints():list()
    assertEqual(#list, 1, 'one hint')
    assertEqual(list[1].kind, 'place', 'to place a building')
    assertEqual(list[1].unitDefID, 9, 'the builder\'s scav version')
    assertEqual(list[1].x .. ',' .. list[1].z, '1048,1000', 'on the open spot')
    assertEqual(table.concat(list[1].builderIds, ','), '110', 'by the free builder')
    state.openSpots = nil
    resetScenario()
  end)
  UnitDefs[7], UnitDefs[8], UnitDefs[9], UnitDefs[10] = nil, nil, nil, nil
end)

test('the developer toggle switches modes and leaving hint mode clears the hints', function()
  fake.scenario.assist()
  state.actions.eco_cons_hint_mode()
  local orders, arrayOrders = runFrame(60)
  assertEqual(#orders + #arrayOrders, 0, 'forced hint mode gives no order')
  assertEqual(#api.hints():list(), 1, 'it hints instead')

  state.actions.eco_cons_hint_mode()
  assertEqual(#api.hints():list(), 0, 'leaving hint mode clears the hints')
  local _, laterArrayOrders = runFrame(120)
  assertEqual(#laterArrayOrders, 1, 'and orders flow again')
  resetScenario()
end)

-- Going to hints: two assist hints, energy (frame 501, builders 101 and 102) more urgent than power
-- (frame 601, builder 104).
local CTRL, KEY_W, KEY_E = {ctrl = true}, 119, 101

local function twoHints()
  initialize({101, 102, 104}, {[101] = 1, [102] = 1, [104] = 1, [501] = 4, [601] = 4})
  state.positions = {[101] = {0, 0, 0}, [102] = {10, 0, 0}, [104] = {20, 0, 0}, [501] = {500, 0, 500}, [601] = {600, 0, 600}}
  state.health = {[501] = {health = 50, maxHealth = 100, build = 0.5}, [601] = {health = 50, maxHealth = 100, build = 0.5}}
  state.selectedUnits, state.mouse, state.camera = {900}, {300, 400}, {name = 'spring', dist = 1000}
  local hints = api.hints()
  hints:assignPlan({
    {ecoType = 'energy', share = 0.5, total = 3, targetId = 501, builderIds = {101, 102}},
    {ecoType = 'power', share = 0.5, total = 3, targetId = 601, builderIds = {104}}
  })
  -- the widget orders hints by its own sample's need
  api.sample().need = NEED
  hints:refresh(NEED)
  return hints
end

local function hintOfType(hints, ecoType)
  for _, hint in ipairs(hints:list()) do
    if hint.ecoType == ecoType then return hint end
  end
end

test('Ctrl+W goes to the most urgent hint: its builders selected, camera on the target, mouse on it the next frame', function()
  inHintMode(function()
    local hints = twoHints()
    assertTrue(widget:KeyPress(KEY_W, CTRL, false), 'Ctrl+W is taken')
    assertEqual(table.concat(state.selectedUnits, ','), '101,102', 'its builders are selected')
    assertEqual(state.cameraTarget[1] .. ',' .. state.cameraTarget[3], '500,500', 'the camera is on the target')
    assertEqual(state.mouse[1] .. ',' .. state.mouse[2], '300,400', 'the mouse waits for the camera')
    widget:Update(0.016)
    assertEqual(state.mouse[1] .. ',' .. state.mouse[2], '1500,2500', 'then it is on the target')
    assertTrue(hintOfType(hints, 'energy').visited, 'the hint is visited')
    resetScenario()
  end)
end)

test('a second Ctrl+W goes to the next hint and Ctrl+E restores camera, mouse and selection from before the first', function()
  inHintMode(function()
    twoHints()
    local cameraBefore = state.camera
    widget:KeyPress(KEY_W, CTRL, false)
    widget:Update(0.016)
    widget:KeyPress(KEY_W, CTRL, false)
    widget:Update(0.016)
    assertEqual(table.concat(state.selectedUnits, ','), '104', 'the power hint\'s builder')
    assertEqual(state.cameraTarget[1], 600, 'on the power frame')
    assertTrue(widget:KeyPress(KEY_E, CTRL, false), 'Ctrl+E is taken during a run')
    assertTrue(state.cameraSet == cameraBefore, 'the camera from before the first Ctrl+W')
    assertEqual(state.mouse[1] .. ',' .. state.mouse[2], '300,400', 'the mouse from before')
    assertEqual(table.concat(state.selectedUnits, ','), '900', 'the selection from before')
    assertFalse(widget:KeyPress(KEY_E, CTRL, false), 'the run is over')
    resetScenario()
  end)
end)

test('Ctrl+W without a hint and Ctrl+E outside a run are left to other binds', function()
  inHintMode(function()
    initialize({101}, {[101] = 1})
    assertFalse(widget:KeyPress(KEY_W, CTRL, false), 'no hint, Ctrl+W passes')
    assertFalse(widget:KeyPress(KEY_E, CTRL, false), 'no run, Ctrl+E passes')
    resetScenario()
  end)
end)

test('Ctrl+W skips a hint whose builders are gone', function()
  inHintMode(function()
    twoHints()
    state.defIDs[101], state.defIDs[102] = nil, nil
    assertTrue(widget:KeyPress(KEY_W, CTRL, false), 'Ctrl+W is taken')
    assertEqual(table.concat(state.selectedUnits, ','), '104', 'it goes to the hint that still has builders')
    resetScenario()
  end)
end)

local function placeHint()
  initialize({110}, {[110] = 1})
  state.selectedUnits = {}
  state.openSpots = {['1048,1000'] = true, ['1144,1000'] = true}
  local hints = api.hints()
  hints:place('energy', 110, 7, 'corfus', {{x = 1048, y = 0, z = 1000, facing = 1}, {x = 1144, y = 0, z = 1000, facing = 1}})
  hints:refresh(NEED)
  return hints
end

test('a place hint arms its build command once the selection\'s commands are there, with its facing, mouse on the first spot', function()
  inHintMode(function()
    placeHint()
    state.cmdDescIndex = {[-7] = 42}
    widget:KeyPress(KEY_W, CTRL, false)
    widget:Update(0.016)
    assertEqual(state.activeCommand, nil, 'the new selection\'s commands are not there yet')
    widget:Update(0.016)
    assertEqual(table.concat(state.selectedUnits, ','), '110', 'the round\'s builder')
    assertEqual(state.activeCommand, 42, 'its build command armed')
    assertEqual(state.buildFacing, 1, 'with the round\'s facing')
    assertEqual(state.mouse[1] .. ',' .. state.mouse[2], '2048,3000', 'the mouse on the first spot')
    state.cmdDescIndex, state.activeCommand, state.buildFacing = nil, nil, nil
    resetScenario()
  end)
end)

test('a place hint the selection cannot build moves camera and selection without arming', function()
  inHintMode(function()
    placeHint()
    state.cmdDescQueries = 0
    widget:KeyPress(KEY_W, CTRL, false)
    for _ = 1, 15 do widget:Update(0.016) end
    assertEqual(state.activeCommand, nil, 'nothing armed')
    assertTrue(state.cmdDescQueries <= 10, 'and it stops asking')
    assertEqual(state.cameraTarget[1], 1048, 'the camera still moved')
    assertEqual(table.concat(state.selectedUnits, ','), '110', 'the builder is still selected')
    resetScenario()
  end)
end)

test('a place hint the player is on outlines the spots still to place until the last is taken', function()
  inHintMode(function()
    local hints = placeHint()
    widget:KeyPress(KEY_W, CTRL, false)
    state.commands[110] = {{id = -7, params = {1048, 0, 1000, 1}, tag = 1}}
    hints:refresh(NEED)
    assertEqual(#hints:list(), 1, 'the first spot queued, the hint stays')
    assertEqual(#hints:list()[1].spots, 1, 'outlining the spot still to place')
    state.openSpots['1144,1000'] = nil
    hints:refresh(NEED)
    assertEqual(#hints:list(), 0, 'built on the last spot, the hint is gone while the player is still on it')
    widget:KeyPress(KEY_E, CTRL, false)
    resetScenario()
  end)
end)

test('Ctrl+W passes over a hint whose target is gone', function()
  inHintMode(function()
    twoHints()
    state.health[501] = nil
    assertTrue(widget:KeyPress(KEY_W, CTRL, false), 'Ctrl+W is taken')
    assertEqual(table.concat(state.selectedUnits, ','), '104', 'it goes to the hint whose target stands')
    resetScenario()
  end)
end)

test('the hint gone to is held until Ctrl+E', function()
  inHintMode(function()
    local hints = twoHints()
    widget:KeyPress(KEY_W, CTRL, false)
    hints:assignPlan({})
    hints:refresh(NEED)
    assertTrue(hintOfType(hints, 'energy') ~= nil, 'the energy hint is held through an empty plan')
    assertEqual(hintOfType(hints, 'power'), nil, 'the other one goes')
    widget:KeyPress(KEY_E, CTRL, false)
    hints:assignPlan({})
    hints:refresh(NEED)
    assertEqual(hintOfType(hints, 'energy'), nil, 'released by Ctrl+E, it goes with the next plan')
    resetScenario()
  end)
end)

test('switching hint mode off during a run restores the camera and frees the keys', function()
  twoHints()
  state.actions.eco_cons_hint_mode()
  local hints = api.hints()
  hints:assignPlan({{ecoType = 'energy', share = 1, total = 2, targetId = 501, builderIds = {101, 102}}})
  hints:refresh(NEED)
  local cameraBefore = state.camera
  assertTrue(widget:KeyPress(KEY_W, CTRL, false), 'in a run')
  state.actions.eco_cons_hint_mode()
  assertTrue(state.cameraSet == cameraBefore, 'the camera is back')
  assertFalse(widget:KeyPress(KEY_E, CTRL, false), 'Ctrl+E is free again')
  assertFalse(widget:KeyPress(KEY_W, CTRL, false), 'and so is Ctrl+W')
  resetScenario()
end)

-- The buttons: left of the top bar, clear of the minimap.
local Panel = include('Widgets/eco_cons/include/hint_panel.lua')
-- As BAR's top bar reports it (gui_top_bar.lua:1541-1569): the metal panel's top-left corner at
-- x 800, its left edge slanting "\" (20 degrees) over the 60 px bar; GetPosition()[1] is that
-- corner plus the slant and FlowUI's element margin (4).
local SKEW_TAN = 0.364
local TOPBAR = {position = {825, 1000, 1600, 1060, 1, 1000}, skew = {useSkew = true, skewTan = SKEW_TAN}, elementMargin = 4}
local function metalPanelEdge(y) return 800 + (1060 - y) * SKEW_TAN end
local function minimap(right, minimized) return {0, 760, right, 320, minimized == true, false} end
local function measure(text) return #text * 6 end
local function assistHint(ecoType, label, builderCount)
  local builderIds = {}
  for i = 1, builderCount do builderIds[i] = 100 + i end
  return {ecoType = ecoType, kind = 'assist', label = label, builderIds = builderIds, visited = false}
end

test('buttons stack down from the top bar\'s top edge, left of it, most urgent first', function()
  local energy, power = assistHint('energy', 'Fusion Reactor', 4), assistHint('power', 'Construction Turret', 1)
  local area = Panel.area(1920, 1080, TOPBAR, minimap(460))
  assertEqual(area.left .. ',' .. area.right .. ',' .. area.top, '468,792,1060', 'between the minimap and the top bar')
  local buttons = Panel.layout({energy, power}, area, measure, 'en')
  assertEqual(#buttons, 2, 'a button per hint')
  assertTrue(buttons[1].hint == energy, 'the most urgent on top')
  assertEqual(buttons[1].x1, 792, 'left of the top bar')
  assertEqual(buttons[1].y1, 1060, 'at its top')
  assertTrue(buttons[2].y1 < buttons[1].y0, 'the next one below')
  assertTrue(buttons[2].x1 > buttons[1].x1, 'further right, along the top bar\'s slant')
  assertEqual(buttons[1].text, 'assist Fusion Reactor · 4 Ctrl+W', 'the first one shows the key')
  assertEqual(buttons[2].text, 'assist Construction Turret · 1', 'the others do not')
  assertTrue(buttons[1].pulse, 'the first, unvisited one pulses')
  assertFalse(buttons[2].pulse, 'the others are calm')
  energy.visited = true
  assertFalse(Panel.layout({energy, power}, area, measure, 'en')[1].pulse, 'a visited one is calm')
end)

test('buttons keep clear of the top bar\'s slanted edge', function()
  local hints = {assistHint('energy', 'Fusion Reactor', 4), assistHint('power', 'Construction Turret', 1)}
  for _, button in ipairs(Panel.layout(hints, Panel.area(1920, 1080, TOPBAR, minimap(460)), measure, 'en')) do
    assertTrue(button.x1 <= metalPanelEdge(button.y1) - 7.9, 'its top-right corner')
    assertTrue(button.x1 + button.skew <= metalPanelEdge(button.y0) - 7.9, 'its bottom-right corner')
  end
end)

test('a narrow gap drops the key, then the name, then the verb', function()
  local energy = assistHint('energy', 'Fusion Reactor', 4)
  local function textBesideMinimapEndingAt(right)
    local buttons = Panel.layout({energy}, Panel.area(1920, 1080, TOPBAR, minimap(right)), measure, 'en')
    assertTrue(buttons[1].x0 >= right + 8, 'it fits beside the minimap')
    return buttons[1].text
  end
  assertEqual(textBesideMinimapEndingAt(574), 'assist Fusion Reactor · 4', 'no room for the key')
  assertEqual(textBesideMinimapEndingAt(664), 'assist · 4', 'nor for the name')
  assertEqual(textBesideMinimapEndingAt(724), '4', 'only the count next to the glyph')
end)

test('no button reaches into the minimap', function()
  local hints = {assistHint('energy', 'Fusion Reactor', 4), assistHint('power', 'Construction Turret', 1)}
  assertEqual(#Panel.layout(hints, Panel.area(1920, 1080, TOPBAR, minimap(780)), measure, 'en'), 0, 'no room even for the count: no button')
  assertEqual(#Panel.layout(hints, Panel.area(1920, 1080, TOPBAR, minimap(900)), measure, 'en'), 0, 'nor with the minimap past the top bar')
  local buttons = Panel.layout(hints, Panel.area(1920, 1080, TOPBAR, minimap(780, true)), measure, 'en')
  assertEqual(buttons[1].text, 'assist Fusion Reactor · 4 Ctrl+W', 'a minimized minimap leaves room for the text')
end)

test('without a top bar the buttons sit under the screen\'s top edge', function()
  local area = Panel.area(1920, 1080, nil, minimap(460))
  local buttons = Panel.layout({assistHint('energy', 'Fusion Reactor', 4)}, area, measure, 'en')
  assertEqual(buttons[1].x1 .. ',' .. buttons[1].y1, '576,1080', 'where BAR\'s top bar starts, at the top')
end)

test('labels in English and Swedish', function()
  local assist = assistHint('energy', 'Fusion Reactor', 4)
  local place = {ecoType = 'energy', kind = 'place', label = 'Fusion Reactor', builderIds = {110}}
  assertEqual(Panel.label(assist, 'en', 'full'), 'assist Fusion Reactor · 4', 'English assist')
  assertEqual(Panel.label(assist, 'sv', 'full'), 'assistera Fusion Reactor · 4', 'Swedish assist')
  assertEqual(Panel.label(place, 'en', 'full'), 'place Fusion Reactor · 1', 'English place')
  assertEqual(Panel.label(place, 'sv', 'full'), 'placera Fusion Reactor · 1', 'Swedish place')
  assertEqual(Panel.label(assist, 'en', 'short'), 'assist · 4', 'short English')
  assertEqual(Panel.label(assist, 'sv', 'short'), 'assistera · 4', 'short Swedish')
  assertEqual(Panel.label(assist, 'en', 'count'), '4', 'the count alone')
end)

local function withTopbar(callback)
  WG.topbar = {
    GetPosition = function() return TOPBAR.position end,
    GetSkewConfig = function() return TOPBAR.skew end
  }
  WG.FlowUI = {elementMargin = TOPBAR.elementMargin}
  callback()
  WG.topbar, WG.FlowUI = nil, nil
end

test('a click on a button goes to its hint', function()
  inHintMode(function()
    withTopbar(function()
      twoHints()
      assertFalse(widget:MousePress(100, 100, 1), 'a click elsewhere is not taken')
      assertTrue(widget:IsAbove(780, 1045), 'the first button is under the mouse')
      assertTrue(widget:MousePress(780, 1045, 1), 'a click on it is taken')
      assertEqual(table.concat(state.selectedUnits, ','), '101,102', 'it goes to the energy hint')
      widget:KeyPress(KEY_E, CTRL, false)
      resetScenario()
    end)
  end)
end)

test('a click on a button whose builders are gone leaves the selection alone', function()
  inHintMode(function()
    withTopbar(function()
      twoHints()
      api.panelButtons()
      state.defIDs[101], state.defIDs[102] = nil, nil
      assertTrue(widget:MousePress(780, 1045, 1), 'the click on the button is taken')
      assertEqual(table.concat(state.selectedUnits, ','), '900', 'the selection is untouched')
      assertFalse(widget:KeyPress(KEY_E, CTRL, false), 'no run started')
      resetScenario()
    end)
  end)
end)

test('buttons move out of a minimap restored while they show', function()
  inHintMode(function()
    withTopbar(function()
      state.minimap = {0, 760, 460, 320, true, false}
      twoHints()
      assertTrue(api.panelButtons()[1].text:find('Ctrl+W', 1, true) ~= nil, 'a minimized minimap leaves room for the key')
      state.minimap = {0, 760, 700, 320, false, false}
      local buttons = api.panelButtons()
      assertTrue(buttons[1].x0 >= 708, 'the buttons now keep clear of it')
      assertEqual(buttons[1].text:find('Ctrl+W', 1, true), nil, 'with a shorter label')
      state.minimap = {0, 760, 460, 320, false, false}
      resetScenario()
    end)
  end)
end)

-- Silencing: right-click a button, or Ctrl+W again without an order in between.
local RIGHT = 3

test('a right-click on a button mutes its need', function()
  inHintMode(function()
    withTopbar(function()
      local hints = twoHints()
      assertTrue(widget:MousePress(780, 1045, RIGHT), 'the right-click is taken')
      assertEqual(hintOfType(hints, 'energy'), nil, 'the energy hint is muted')
      assertTrue(hintOfType(hints, 'power') ~= nil, 'the power hint stays')
      assertEqual(table.concat(state.selectedUnits, ','), '900', 'nothing selected or moved')
      resetScenario()
    end)
  end)
end)

test('a second Ctrl+W without an order in between mutes the skipped hint and goes to the next', function()
  inHintMode(function()
    local hints = twoHints()
    widget:KeyPress(KEY_W, CTRL, false)
    widget:KeyPress(KEY_W, CTRL, false)
    assertEqual(table.concat(state.selectedUnits, ','), '104', 'on to the power hint')
    assertEqual(hintOfType(hints, 'energy'), nil, 'the skipped energy hint is muted')
    widget:KeyPress(KEY_E, CTRL, false)
    resetScenario()
  end)
end)

test('an order given after Ctrl+W keeps the hint when Ctrl+W goes on', function()
  inHintMode(function()
    local hints = twoHints()
    widget:KeyPress(KEY_W, CTRL, false)
    assertFalse(widget:CommandNotify(CMD.REPAIR, {501}, {}), 'the order is not taken')
    widget:KeyPress(KEY_W, CTRL, false)
    assertEqual(table.concat(state.selectedUnits, ','), '104', 'on to the power hint')
    assertTrue(hintOfType(hints, 'energy') ~= nil, 'the energy hint, acted on, is not muted')
    widget:KeyPress(KEY_E, CTRL, false)
    resetScenario()
  end)
end)

test('Ctrl+W with only muted hints unmutes them and goes to the most urgent', function()
  inHintMode(function()
    local hints = twoHints()
    hints:mute('energy', 0.95)
    hints:mute('power', 0.8)
    hints:refresh(NEED)
    assertEqual(#hints:list(), 0, 'all muted')
    assertTrue(widget:KeyPress(KEY_W, CTRL, false), 'Ctrl+W is taken')
    assertEqual(#hints:list(), 2, 'both back')
    assertEqual(table.concat(state.selectedUnits, ','), '101,102', 'at the most urgent one')
    widget:KeyPress(KEY_E, CTRL, false)
    resetScenario()
  end)
end)

test('with orders allowed, a best family without a hole gets one building suggested, never ordered', function()
  UnitDefs[7] = unitDef({name = 'corafus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[8] = unitDef({name = 'armafus', energyMake = 100, canMove = false, xsize = 6, zsize = 6})
  UnitDefs[10] = unitDef({buildOptions = {8}, buildSpeed = 100, canAssist = true, isBuilder = true, name = 'armck'})
  initialize({110, 701}, {[110] = 10, [701] = 7})
  state.teamUnitsByDefs = {701}
  state.health = {[701] = {health = 100, maxHealth = 100, build = 1}}
  state.positions = {[110] = {0, 0, 0}, [701] = {1000, 0, 1000}}
  state.openSpots = {['1048,1000'] = true}
  state.selectedUnits = {}
  api.refreshSelectedUnits()
  state.lastOrder = nil
  assertFalse(widget:KeyPress(KEY_W, CTRL, false), 'nothing suggested: Ctrl+W is left to other binds')

  api.placeForNeeds(100, {power = 0, energy = 0.95, mMM = 0})
  assertEqual(state.lastOrder, nil, 'nothing is ordered')
  local list = api.hints():list()
  assertEqual(#list, 1, 'one suggestion')
  assertEqual(list[1].kind .. ',' .. #list[1].spots, 'place,1', 'to place one building')
  assertEqual(list[1].unitDefID, 8, 'the builder\'s version')
  assertEqual(list[1].x .. ',' .. list[1].z, '1048,1000', 'touching the lone one')

  assertTrue(widget:KeyPress(KEY_W, CTRL, false), 'Ctrl+W is taken while it shows')
  assertEqual(table.concat(state.selectedUnits, ','), '110', 'its builder selected')
  widget:CommandNotify(-7, {2000, 0, 2000, 0}, {})
  assertEqual(#api.hints():list(), 0, 'the other faction\'s version ordered anywhere takes it up')
  widget:KeyPress(KEY_E, CTRL, false)
  assertFalse(widget:KeyPress(KEY_W, CTRL, false), 'and Ctrl+W is free again')

  state.lastOrder = nil
  resetScenario()
  UnitDefs[7], UnitDefs[8], UnitDefs[10] = nil, nil, nil
end)

fake.run('eco_cons_hint')
