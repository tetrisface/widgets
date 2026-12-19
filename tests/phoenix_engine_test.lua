-- Tests for phoenix_engine.lua
-- Run this with: lua tests/phoenix_engine_test.lua

local function assertTrue(condition, message)
  if condition ~= true then
    error(string.format('Assertion failed: %s', message or 'Expected true'))
  end
end

local function assertFalse(condition, message)
  if condition ~= false then
    error(string.format('Assertion failed: %s', message or 'Expected false'))
  end
end

local function assertNil(value, message)
  if value ~= nil then
    error(string.format('Assertion failed: %s', message or 'Expected nil'))
  end
end

print('Running Phoenix Engine Tests...')

local pipelinePolicy = dofile('Widgets/phoenix_engine/include/pipeline_policy.lua')
local replacementPolicy = dofile('Widgets/phoenix_engine/include/replacement_policy.lua')

local mockBuilderID = 100

local RECLAIM_SEQUENTIAL_MODE = true
local MAX_CONCURRENT_RECLAIMS = 2

-- The reclaim window is positional over currentlyProcessing: the list only
-- contains incomplete builds (completed ones are removed by the caller), so
-- only its first MAX_CONCURRENT_RECLAIMS entries may reclaim. Builds under
-- construction keep their slot until completion.
local function shouldReclaimForBuild(pipeline, positionInQueue)
  local eligibility = pipelinePolicy.getReclaimEligibility(
    pipeline.currentlyProcessing,
    RECLAIM_SEQUENTIAL_MODE,
    MAX_CONCURRENT_RECLAIMS
  )
  return eligibility[pipeline.currentlyProcessing[positionInQueue]] == true
end

local function makeBuild(order, x, z)
  return {cmdID = -1, params = {x, 0, z}, xsize = 4, zsize = 4, facing = 0, order = order}
end

-- Test 1: Only the first MAX_CONCURRENT_RECLAIMS builds are eligible
print('Test 1: Positional window limits reclaim to first ' .. MAX_CONCURRENT_RECLAIMS .. ' builds')
do
  local pipeline = {
    builderID = mockBuilderID,
    currentlyProcessing = {
      makeBuild(1, 100, 100),
      makeBuild(2, 200, 200),
      makeBuild(3, 300, 300),
      makeBuild(4, 400, 400)
    }
  }

  assertTrue(shouldReclaimForBuild(pipeline, 1), 'Position 1 should pre-reclaim')
  assertTrue(shouldReclaimForBuild(pipeline, 2), 'Position 2 should pre-reclaim')
  assertFalse(shouldReclaimForBuild(pipeline, 3), 'Position 3 should NOT pre-reclaim')
  assertFalse(shouldReclaimForBuild(pipeline, 4), 'Position 4 should NOT pre-reclaim')

  print('  [PASS] Only the first ' .. MAX_CONCURRENT_RECLAIMS .. ' incomplete builds pre-reclaim')
end

-- Test 2: A build under construction still occupies its slot.
-- Issuing the build order does not free reclaim capacity; only completion
-- (removal from currentlyProcessing) advances the window.
print('Test 2: Under-construction build keeps its slot')
do
  local underConstruction = makeBuild(1, 100, 100)
  local pipeline = {
    builderID = mockBuilderID,
    buildingsUnderConstruction = {[1] = {position = {100, 100}, footprint = {16, 16}}},
    currentlyProcessing = {
      underConstruction,
      makeBuild(2, 200, 200),
      makeBuild(3, 300, 300)
    }
  }

  assertTrue(shouldReclaimForBuild(pipeline, 2), 'Position 2 should pre-reclaim')
  assertFalse(shouldReclaimForBuild(pipeline, 3), 'Position 3 should NOT pre-reclaim while position 1 is still under construction')

  print('  [PASS] Build order issuance does not free reclaim capacity')
end

-- Test 3: Completion advances the window
print('Test 3: Completed build removal advances the window')
do
  local pipeline = {
    builderID = mockBuilderID,
    currentlyProcessing = {
      makeBuild(1, 100, 100),
      makeBuild(2, 200, 200),
      makeBuild(3, 300, 300)
    }
  }

  assertFalse(shouldReclaimForBuild(pipeline, 3), 'Position 3 should NOT pre-reclaim initially')

  -- Build 1 completes: the caller removes it from currentlyProcessing
  table.remove(pipeline.currentlyProcessing, 1)

  assertTrue(shouldReclaimForBuild(pipeline, 1), 'Old position 2 should pre-reclaim')
  assertTrue(shouldReclaimForBuild(pipeline, 2), 'Old position 3 should pre-reclaim after a completion')

  print('  [PASS] Window advances only when a build completes')
end

-- Test 4: Sequential mode disabled
print('Test 4: Sequential mode disabled')
do
  RECLAIM_SEQUENTIAL_MODE = false

  local pipeline = {
    builderID = mockBuilderID,
    currentlyProcessing = {
      makeBuild(1, 100, 100),
      makeBuild(2, 200, 200),
      makeBuild(3, 300, 300)
    }
  }

  assertTrue(shouldReclaimForBuild(pipeline, 1), 'Should pre-reclaim with mode off')
  assertTrue(shouldReclaimForBuild(pipeline, 2), 'Should pre-reclaim with mode off')
  assertTrue(shouldReclaimForBuild(pipeline, 3), 'Should pre-reclaim with mode off')

  RECLAIM_SEQUENTIAL_MODE = true -- restore
  print('  [PASS] Sequential mode disabled allows all pre-reclaim')
end

-- Test 5: Yardmapped families remain protected from Phoenix reclaim. Nanos are
-- intentionally handled by the directional policy below because they have no yardmap.
print('Test 5: Yardmapped evolving economy families are protected')
do
  for _, faction in ipairs({'arm', 'cor', 'leg'}) do
    for _, family in ipairs({'evfus', 'evconv'}) do
      for level = 1, 30 do
        assertTrue(
          replacementPolicy.isProtectedEvolvingUnitName(faction .. family .. level),
          faction .. family .. level .. ' should be protected'
        )
      end
    end

    for level = 1, 30 do
      assertFalse(
        replacementPolicy.isProtectedEvolvingUnitName(faction .. 'evnano' .. level),
        faction .. 'evnano' .. level .. ' should use directional replacement'
      )
    end
  end

  for _, unitName in ipairs({'armnanotct3', 'armevnano', 'armevnano0', 'scavevnano1', 'armevnano1_scav'}) do
    assertFalse(replacementPolicy.isProtectedEvolvingUnitName(unitName), unitName .. ' should not match the whitelist')
  end
  assertFalse(replacementPolicy.isProtectedEvolvingUnitName(nil), 'nil unit names should not match the whitelist')

  print('  [PASS] Yardmapped families are protected and evnano uses directional replacement')
end

-- Test 6: Every faction pairing follows the same strict evnano level ladder.
print('Test 6: Evolving nanos replace only lower evolving nano levels')
do
  local factions = {'arm', 'cor', 'leg'}
  for _, existingFaction in ipairs(factions) do
    for _, placingFaction in ipairs(factions) do
      for existingLevel = 1, 30 do
        for placingLevel = 1, 30 do
          local existingName = existingFaction .. 'evnano' .. existingLevel
          local placingName = placingFaction .. 'evnano' .. placingLevel
          local actual = replacementPolicy.getEvolvingNanoReplacementDecision(existingName, placingName)
          local expected = placingLevel > existingLevel
          if expected then
            assertTrue(actual, placingName .. ' should replace ' .. existingName)
          else
            assertFalse(actual, placingName .. ' should not replace ' .. existingName)
          end
        end
      end
    end
  end

  assertNil(
    replacementPolicy.getEvolvingNanoReplacementDecision('armevconv1', 'armevnano2'),
    'mixed evolving families should defer to normal Phoenix rules'
  )
  assertNil(
    replacementPolicy.getEvolvingNanoReplacementDecision('armnanotct3', 'armevnano2'),
    'non-evolving nanos should defer to normal Phoenix rules'
  )

  print('  [PASS] Same and descending levels are rejected; ascending levels are allowed cross-faction')
end

-- Test 7: Base Builder is identified by display name and never replaced
print('Test 7: Protected display names')
do
  assertTrue(replacementPolicy.isProtectedHumanName('Base Builder'), 'Base Builder should be protected')
  assertFalse(replacementPolicy.isProtectedHumanName('Construction Turret'), 'Ordinary nanos should not be protected by display name')
  assertFalse(replacementPolicy.isProtectedHumanName('base builder'), 'Display name match should be exact')
  assertFalse(replacementPolicy.isProtectedHumanName(nil), 'nil display names should not match')

  print('  [PASS] Base Builder display name is protected')
end

-- Tests 8-10 run the widget's callins against a small fake engine. The fake keeps the engine
-- rules the pipeline depends on: an order reaches a unit a frame after it is given, a queued
-- build order that is given a second time cancels the first (shift-click toggle), and a build
-- order for a blocked position is dropped.
-- luacheck: globals widget VFS KEYSYMS CMD Spring UnitDefs UnitDefNames gl GL dofile print
local WIND, FUSION, BUILDER, TURRET, RADAR = 1, 2, 3, 4, 5
local BUILDER_ID, TURRET_ID = 10, 11
local RECLAIM_FRAMES, BUILD_FRAMES = 60, 200

UnitDefs = {
  [WIND] = {name = 'armwin', isBuilding = true, xsize = 4, zsize = 4, customParams = {unitgroup = 'energy'}},
  [FUSION] = {name = 'armfus', isBuilding = true, xsize = 8, zsize = 8, customParams = {unitgroup = 'energy'}},
  [BUILDER] = {name = 'armack', isBuilder = true, canMove = true, xsize = 4, zsize = 4},
  [TURRET] = {name = 'armnanotc', isBuilder = true, buildDistance = 5000, xsize = 4, zsize = 4},
  [RADAR] = {name = 'armrad', isBuilding = true, xsize = 4, zsize = 4}
}
UnitDefNames = {}
for id, def in pairs(UnitDefs) do
  def.id = id
  UnitDefNames[def.name] = def
end
CMD = {STOP = 0, INSERT = 1, RECLAIM = 90, OPT_SHIFT = 32}
GL = {}
VFS = {
  Include = function(path)
    if path:find('keysym') then
      KEYSYMS = {F14 = 14}
      return
    end
    return dofile((path:gsub('^LuaUI/', '')))
  end
}

-- An immobile unit whose footprint overlaps the footprint of a build
local function findBlocker(world, defID, x, z)
  local def = UnitDefs[defID]
  for _, unit in pairs(world.units) do
    local unitDef = UnitDefs[unit.defID]
    local isOverlapping = math.abs(unit.x - x) < (def.xsize + unitDef.xsize) * 4 and
      math.abs(unit.z - z) < (def.zsize + unitDef.zsize) * 4
    if isOverlapping and not unitDef.canMove then
      return unit
    end
  end
end

local function newWorld(builderFreeAt)
  local world = {frame = 0, nextId = 100, orders = {}, queue = {}, cancelCount = 0, boxCount = 0, builderFreeAt = builderFreeAt or 0}
  world.units = {
    [BUILDER_ID] = {defID = BUILDER, x = -1000, z = 0},
    [TURRET_ID] = {defID = TURRET, x = -1000, z = 500}
  }
  return world
end

local function addUnit(world, defID, x, z, fields)
  local unit = fields or {}
  unit.defID, unit.x, unit.z = defID, x, z
  world.nextId = world.nextId + 1
  world.units[world.nextId] = unit
end

local function applyOrder(world, order)
  if order.cmdID == CMD.INSERT then
    local target = world.units[order.params[4]]
    if target and #order.unitIDs > 0 then
      target.reclaimedAt = target.reclaimedAt or world.frame + RECLAIM_FRAMES
    end
    return
  end
  local defID, x, z = -order.cmdID, order.params[1], order.params[3]
  local blocker = findBlocker(world, defID, x, z)
  if #order.unitIDs == 0 or (blocker and not (blocker.beingBuilt and blocker.defID == defID)) then
    return
  end
  for index, queued in ipairs(world.queue) do
    if queued.defID == defID and queued.x == x and queued.z == z then
      table.remove(world.queue, index)
      world.cancelCount = world.cancelCount + 1
      return
    end
  end
  world.queue[#world.queue + 1] = {defID = defID, x = x, z = z}
end

local function step(world)
  world.frame = world.frame + 1
  local orders = world.orders
  world.orders = {}
  for _, order in ipairs(orders) do
    applyOrder(world, order)
  end
  for id, unit in pairs(world.units) do
    if unit.reclaimedAt and world.frame >= unit.reclaimedAt then
      world.units[id] = nil
    elseif unit.finishedAt and world.frame >= unit.finishedAt then
      unit.beingBuilt, unit.finishedAt = false, nil
    end
  end
  -- The builder works on the first build of its queue once it is free
  local build = world.queue[1]
  if not build or world.frame < world.builderFreeAt then
    return
  end
  local blocker = findBlocker(world, build.defID, build.x, build.z)
  if not blocker then
    addUnit(world, build.defID, build.x, build.z, {beingBuilt = true, finishedAt = world.frame + BUILD_FRAMES})
  elseif not blocker.beingBuilt then
    table.remove(world.queue, 1)
  end
end

local function loadPhoenix(world)
  local function unitField(field)
    return function(unitID)
      return world.units[unitID] and world.units[unitID][field]
    end
  end
  Spring = {
    I18N = {set = function() end},
    Echo = function() end,
    GetSelectedUnits = function() return {BUILDER_ID} end,
    GetMyTeamID = function() return 0 end,
    GetUnitTeam = function() return 0 end,
    GetUnitDefID = unitField('defID'),
    GetUnitHealth = unitField('defID'),
    GetUnitIsBeingBuilt = unitField('beingBuilt'),
    GetUnitBuildFacing = function() return 0 end,
    GetUnitRulesParam = function() end,
    GetGroundHeight = function() return 0 end,
    GetGameFrame = function() return world.frame end,
    GetUnitPosition = function(unitID)
      local unit = world.units[unitID]
      if unit then
        return unit.x, 0, unit.z
      end
    end,
    GetTeamUnits = function()
      local unitIDs = {}
      for id in pairs(world.units) do
        unitIDs[#unitIDs + 1] = id
      end
      return unitIDs
    end,
    GetUnitsInRectangle = function(x1, z1, x2, z2)
      local unitIDs = {}
      for id, unit in pairs(world.units) do
        if unit.x >= x1 and unit.x <= x2 and unit.z >= z1 and unit.z <= z2 then
          unitIDs[#unitIDs + 1] = id
        end
      end
      return unitIDs
    end,
    TestBuildOrder = function(defID, x, _, z)
      return findBlocker(world, defID, x, z) and 0 or 2
    end,
    GetUnitCommands = function(unitID)
      local commands = {}
      for _, queued in ipairs(unitID == BUILDER_ID and world.queue or {}) do
        commands[#commands + 1] = {id = -queued.defID, params = {queued.x, 0, queued.z, 0}}
      end
      return commands
    end,
    GiveOrderToUnitArray = function(unitIDs, cmdID, params)
      world.orders[#world.orders + 1] = {unitIDs = unitIDs, cmdID = cmdID, params = {params[1], params[2], params[3], params[4]}}
    end
  }
  gl = {
    PushAttrib = function() end,
    PopAttrib = function() end,
    Color = function() end,
    DepthTest = function() end,
    LineWidth = function() end,
    BeginEnd = function(mode)
      if mode == GL.LINE_LOOP then
        world.boxCount = world.boxCount + 1
      end
    end
  }
  GL.LINE_LOOP, GL.LINES = 2, 1
  widget = {}
  dofile('Widgets/phoenix_engine.lua')
  return widget
end

local function placeFusion(phoenix, x, z)
  assertTrue(phoenix:CommandNotify(-FUSION, {x, 0, z, 0}, {}), 'Phoenix should take over a blocked build order')
end

local function run(world, phoenix, frames)
  for _ = 1, frames do
    step(world)
    phoenix:GameFrame(world.frame)
  end
end

local function countOrangeBoxes(world, phoenix)
  world.boxCount = 0
  phoenix:DrawWorld()
  return world.boxCount
end

local function hasFinished(world, defID, x, z)
  for _, unit in pairs(world.units) do
    if unit.defID == defID and unit.x == x and unit.z == z and not unit.beingBuilt then
      return true
    end
  end
  return false
end

-- Test 8: A builder that is busy, far away or waiting for units to leave the spot starts the
-- build seconds after the old building is gone. Its order must stay queued all that time.
print('Test 8: A late builder keeps its build order')
do
  for builderFreeAt = 0, 600, 10 do
    local world = newWorld(builderFreeAt)
    addUnit(world, WIND, 0, 0)
    local phoenix = loadPhoenix(world)
    placeFusion(phoenix, 0, 0)
    run(world, phoenix, 1500)

    local case = ' (builder free at frame ' .. builderFreeAt .. ')'
    assertTrue(world.cancelCount == 0, 'The queued build order should never be cancelled' .. case)
    assertTrue(hasFinished(world, FUSION, 0, 0), 'The replacement should be built' .. case)
    assertTrue(countOrangeBoxes(world, phoenix) == 0, 'No orange box should remain' .. case)
  end

  print('  [PASS] The order stays queued and the replacement completes whenever the builder arrives')
end

-- Test 9: Placing the same replacement twice must not make the two entries cancel each other.
print('Test 9: The same replacement placed twice')
do
  local world = newWorld()
  addUnit(world, WIND, 0, 0)
  local phoenix = loadPhoenix(world)
  placeFusion(phoenix, 0, 0)
  placeFusion(phoenix, 0, 0)
  run(world, phoenix, 1500)

  assertTrue(hasFinished(world, FUSION, 0, 0), 'The replacement should be built')
  assertTrue(countOrangeBoxes(world, phoenix) == 0, 'No orange box should remain')

  print('  [PASS] A repeated placement is built once')
end

-- Test 10: A new order of the player empties the queue of the builder. Phoenix gives the build
-- order again, as long as the build has not started.
print('Test 10: A builder that lost the build order gets it again')
do
  local world = newWorld(400)
  addUnit(world, WIND, 0, 0)
  local phoenix = loadPhoenix(world)
  placeFusion(phoenix, 0, 0)
  run(world, phoenix, 200)
  assertTrue(#world.queue == 1, 'The builder should have the build order')
  world.queue = {}
  run(world, phoenix, 1300)

  assertTrue(hasFinished(world, FUSION, 0, 0), 'The replacement should be built')
  assertTrue(countOrangeBoxes(world, phoenix) == 0, 'No orange box should remain')

  print('  [PASS] The build order comes back')
end

-- Test 11: A replacement that stays blocked by something Phoenix may not reclaim must not hold
-- a reclaim slot for good: the builds behind it still get their turn.
print('Test 11: A replacement blocked for good leaves the pipeline')
do
  local world = newWorld()
  for _, x in ipairs({0, 200, 400}) do
    addUnit(world, WIND, x, 0)
  end
  addUnit(world, RADAR, 40, 0)
  addUnit(world, RADAR, 240, 0)
  local phoenix = loadPhoenix(world)
  for _, x in ipairs({0, 200, 400}) do
    placeFusion(phoenix, x, 0)
  end
  run(world, phoenix, 1500)

  assertTrue(hasFinished(world, FUSION, 400, 0), 'The replacement behind the blocked ones should be built')
  assertTrue(countOrangeBoxes(world, phoenix) == 0, 'No orange box should remain')

  print('  [PASS] Blocked replacements are dropped and the next one is built')
end

-- Test 12: The modifier of a placement also holds for the reclaim that follows it.
print('Test 12: A placement with the modifier replaces a building outside the economy')
do
  local world = newWorld()
  addUnit(world, RADAR, 0, 0)
  local phoenix = loadPhoenix(world)
  phoenix:KeyPress(KEYSYMS.F14, nil, false)
  placeFusion(phoenix, 0, 0)
  run(world, phoenix, 1500)

  assertTrue(hasFinished(world, FUSION, 0, 0), 'The replacement should be built')
  assertTrue(countOrangeBoxes(world, phoenix) == 0, 'No orange box should remain')

  print('  [PASS] The reclaim uses the modifier of the placement')
end

print('\n=== All tests passed! ===')
