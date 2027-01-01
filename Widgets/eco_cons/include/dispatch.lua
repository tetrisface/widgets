-- luacheck: globals setmetatable
-- What one builder does in a builder pass, in order: wake from a WAIT while a resource overflows;
-- when idle or assisting, repair the most damaged unit around, reclaim wrecks for what is short or
-- clear weak ones; leave a frame others are about to finish for its own next build; reclaim for a
-- stall on the way; finish the further-along frame of the building it is on.

local function sibling(name)
  return include('Widgets/eco_cons/include/' .. name .. '.lua')
end

local Defs = sibling('defs')
local Queues = sibling('queues')

local CANDIDATE_SCAN_PADDING = 250 -- buildDistance + this == idle-candidate scan radius
local WANT_LEVEL = 0.9             -- a resource stored below this share is worth reclaiming wrecks for
local SEVERE_DAMAGED_MAX = 5       -- a repair is abandoned for wrecks only while fewer units than this are damaged
local SMALL_BUILDER_SHARE = 0.2    -- a builder with less than this share of all build power may leave a stalling target
local NEAR_EMPTY_LEVEL = 0.05      -- both resources below this: every builder may leave a stalling target
local CLEAR_CHANCE = 0.16          -- per pass, that a builder with nothing better clears a weak wreck
local CLEAR_MAX_HEALTH = 81        -- a wreck with less health left is weak
-- Units injected by game tweaks have no stable def name, so they are matched by display name.
local BASE_BUILDER_NAME = 'Base Builder'
local BASE_BUILDER_CLEAR_CHANCE = 0.6

-- A builder whose share of a target's build power is below `share` moves on once the target is done
-- within `seconds` times the time it takes the builder to travel 45 elmos.
local MOVE_ON = {
  {share = 0.75, seconds = 1.2},
  {share = 0.5, seconds = 3.4},
  {share = 0.15, seconds = 8},
  {share = 0.05, seconds = 12}
}

local NO_WRECKS = {metalenergy = {}, metal = {}, energy = {}, all = {}}
local NO_UNITS = {}

local Dispatch = {}
Dispatch.__index = Dispatch

-- The names of all commanders, evolved and scavenger ones too: their wrecks are left to resurrect.
local function commanderNames(unitDefs)
  local names = {}
  for _, unitDef in pairs(unitDefs) do
    local customParams = unitDef.customParams or {}
    if customParams.iscommander or customParams.isscavcommander then
      names[unitDef.name] = true
    end
  end
  return names
end

-- engine: Spring. context: {teamId, unitDefs, maxUnits, defs (Defs.build), queues, orders,
-- forwarded (SetList of targets a builder was skipped ahead from), isInBuildRange(builderId, unitId),
-- allowOrder(builderId, frame, waitFrames), isLogged(unitId), log(...)}.
function Dispatch.new(engine, context)
  return setmetatable({engine = engine, context = context, isCommander = commanderNames(context.unitDefs)}, Dispatch)
end

-- What the candidate is worth to the needs: each eco type's need times the def's score for it.
function Dispatch.score(candidate, need, scores)
  if not candidate or not candidate.defId then
    return 0
  end
  local total = 0
  for _, ecoType in ipairs(Defs.ECO_TYPES) do
    total = total + need[ecoType] * (scores[ecoType][candidate.defId] or 0)
  end
  return total
end

local function byEcoPriority(a, b)
  if a.score ~= b.score then
    return a.score > b.score
  end
  if a.build ~= b.build then
    return a.build > b.build
  end
  return a.id < b.id
end

-- Less health left than the other's by more than a thirtieth of each one's max health.
local function isClearlyWeaker(health, maxHealth, otherHealth, otherMaxHealth)
  return health + (maxHealth or 0) / 30 < otherHealth - (otherMaxHealth or 0) / 30
end

local function mostDamaged(units)
  local weakest = units[1]
  for i = 2, #units do
    local unit = units[i]
    if isClearlyWeaker(unit.health, unit.maxHealth, weakest.health, weakest.maxHealth) then
      weakest = unit
    end
  end
  return weakest
end

-- The wreck with the least health left, and that health; nil when none can be read.
local function weakestWreck(engine, featureIds)
  local weakestId, weakestHealth, weakestMaxHealth
  for _, featureId in ipairs(featureIds) do
    local health, maxHealth = engine.GetFeatureHealth(featureId)
    if health and (not weakestId or isClearlyWeaker(health, maxHealth, weakestHealth, weakestMaxHealth)) then
      weakestId, weakestHealth, weakestMaxHealth = featureId, health, maxHealth
    end
  end
  return weakestId, weakestHealth
end

-- Wrecks in reach as feature id lists by what they give: {metalenergy, metal, energy, all}.
function Dispatch:wrecksAround(x, z, radius)
  local engine = self.engine
  local wrecks = {metalenergy = {}, metal = {}, energy = {}, all = {}}
  for _, featureId in ipairs(engine.GetFeaturesInCylinder(x, z, radius)) do
    if not self.isCommander[engine.GetFeatureResurrect(featureId)] then
      local metal, _, energy = engine.GetFeatureResources(featureId)
      table.insert(wrecks.all, featureId)
      if metal > 0 and energy > 0 then
        table.insert(wrecks.metalenergy, featureId)
      elseif metal > 0 then
        table.insert(wrecks.metal, featureId)
      elseif energy > 0 then
        table.insert(wrecks.energy, featureId)
      end
    end
  end
  return wrecks
end

-- Reclaims the weakest wreck that gives what is wanted: metal and energy at once where both are,
-- else the one wanted. Energy counts as wanted whenever the economy needs it.
function Dispatch:reclaimFor(tick, wrecks, wantMetal, wantEnergy)
  wantEnergy = wantEnergy or tick.eco.needEnergy
  local bucket
  if wantMetal and wantEnergy and #wrecks.metalenergy > 0 then
    bucket = wrecks.metalenergy
  elseif wantMetal and #wrecks.metal > 0 then
    bucket = wrecks.metal
  elseif wantEnergy and #wrecks.energy > 0 then
    bucket = wrecks.energy
  end
  local featureId = bucket and weakestWreck(self.engine, bucket)
  if featureId then
    self.context.orders:insertFront('reclaim', tick.builder.id, CMD.RECLAIM, CMD.OPT_SHIFT, self.context.maxUnits + featureId)
  end
end

function Dispatch:wakeIfLeaking(tick)
  local queue, eco = tick.queue, tick.eco
  if queue and tick.queueSize > 0 and (eco.metal.leaking or eco.energy.leaking) and queue[1].id == CMD.WAIT then
    self.context.orders:remove('unwait', tick.builder.id)
    return true
  end
  return false
end

-- Damaged and unfinished units in the builder's reach.
function Dispatch:scanAround(tick)
  local engine, context = self.engine, self.context
  local builder = tick.builder
  local x, _, z = engine.GetUnitBasePosition(builder.id)
  tick.x, tick.z = x, z
  local damaged, unfinished = {}, {}
  local radius = builder.def.buildDistance + CANDIDATE_SCAN_PADDING
  for _, unitId in ipairs(engine.GetUnitsInCylinder(x, z, radius, context.teamId)) do
    if unitId ~= builder.id then
      local health, maxHealth, _, _, build = engine.GetUnitHealth(unitId)
      if health ~= nil and maxHealth ~= nil and (health < maxHealth or build < 1) and context.isInBuildRange(builder.id, unitId) then
        local defId = engine.GetUnitDefID(unitId)
        local candidate = {
          id = unitId,
          defId = defId,
          def = context.unitDefs[defId],
          health = health,
          maxHealth = maxHealth,
          build = build,
          healthRatio = health / maxHealth
        }
        table.insert(build < 1 and unfinished or damaged, candidate)
      end
    end
  end
  tick.damaged, tick.unfinished = damaged, unfinished
end

-- Repairs the most damaged unit around instead of the target, unless the target is worse off.
function Dispatch:repairMostDamaged(tick)
  tick.repairing, tick.targetHealthRatio = false, 1
  if #tick.damaged == 0 or not tick.targetId then
    return
  end
  local damaged = mostDamaged(tick.damaged)
  local targetHealth, targetMaxHealth = self.engine.GetUnitHealth(tick.targetId)
  local targetHealthRatio = targetHealth / targetMaxHealth
  tick.targetHealthRatio = targetHealthRatio
  if
    tick.targetId ~= damaged.id and (targetHealthRatio == 0 or damaged.healthRatio * 0.95 < targetHealthRatio) and
      not self.context.queues:isBeingReclaimed(damaged.id) and self.context.allowOrder(tick.builder.id, tick.frame) and
      not tick.multiSlot
   then
    self.context.orders:insertFront('repair_damaged', tick.builder.id, CMD.REPAIR, CMD.OPT_CTRL, damaged.id)
    tick.repairing = true
  end
end

-- Wrecks are looked at only when there is nothing more useful to do (no unfinished targets, or a
-- stall overrides them). A repair is abandoned for them only while the economy needs it more than
-- the target needs health and few units are damaged.
local function shouldTendWrecks(tick)
  if tick.multiSlot then return false end
  local eco, pass = tick.eco, tick.pass
  if tick.repairing then
    local ratio = tick.targetHealthRatio
    local resourceNeedSevere =
      eco.need.energy > (1 - ratio) or eco.need.mMM > (1 - ratio) or eco.energy.level < ratio or eco.metal.level < ratio
    if not (resourceNeedSevere and #tick.damaged < SEVERE_DAMAGED_MAX) then return false end
  end
  return #tick.unfinished == 0 or eco.energy.stalling or eco.metal.stalling or
    ((pass.willEStall or pass.willMStall) and
      (tick.builder.def.buildSpeed < SMALL_BUILDER_SHARE * pass.total or
        (eco.metal.level < NEAR_EMPTY_LEVEL and eco.energy.level < NEAR_EMPTY_LEVEL)))
end

-- With nothing overflowing, reclaims for what is short unless busy building eco off its own
-- queue; otherwise now and then clears a weak wreck.
function Dispatch:tendWrecks(tick, isBuildingEco)
  local builder, eco = tick.builder, tick.eco
  local def = builder.def
  if not eco.metal.leaking and not eco.energy.leaking and (#def.buildOptions == 0 or tick.queueSize == 0 or not isBuildingEco) then
    tick.wrecks = self:wrecksAround(tick.x, tick.z, def.buildDistance)
    self:reclaimFor(tick, tick.wrecks, eco.metal.level < WANT_LEVEL, eco.needEnergy or eco.energy.level < WANT_LEVEL)
    return
  end
  if math.random() < (def.translatedHumanName == BASE_BUILDER_NAME and BASE_BUILDER_CLEAR_CHANCE or CLEAR_CHANCE) then
    tick.wrecks = self:wrecksAround(tick.x, tick.z, def.buildDistance)
    local featureId, health = weakestWreck(self.engine, tick.wrecks.all)
    if featureId and health < CLEAR_MAX_HEALTH then
      self.context.orders:insertFront('clear_wreck', builder.id, CMD.RECLAIM, CMD.OPT_SHIFT, self.context.maxUnits + featureId)
    end
  end
end

-- For a builder with nothing to do or assisting a target: repair, rank the unfinished units around
-- by the needs, and tend wrecks. Builders on their own build queue that is not eco are left alone.
function Dispatch:actIdle(tick)
  local engine, defs = self.engine, self.context.defs
  local first = tick.queue[1]
  local isBuildingEco =
    tick.queueSize == 0 or
    (first and
      ((first.id == CMD.REPAIR and defs.ecoType[engine.GetUnitDefID(first.params[1])] ~= nil) or
        (defs.ecoType[-first.id] ~= nil and engine.GetUnitIsBuilding(tick.builder.id) ~= nil)))
  if Queues.hasOwnBuildOrder(tick.queue) and not isBuildingEco and not tick.multiSlot then
    return
  end

  -- from here on only wrecks found here count for the rest of the builder's turn
  tick.wrecks = NO_WRECKS
  self:scanAround(tick)
  self:repairMostDamaged(tick)
  if #tick.unfinished > 0 and (not tick.repairing or tick.multiSlot) then
    for _, candidate in ipairs(tick.unfinished) do
      candidate.score = Dispatch.score(candidate, tick.eco.need, defs.score)
    end
    table.sort(tick.unfinished, byEcoPriority)
  end
  if shouldTendWrecks(tick) then
    self:tendWrecks(tick, isBuildingEco)
  end
end

local function isTimeToMoveOn(builderDef, targetBuildSpeed, secondsLeft, halfTurnSeconds)
  if not targetBuildSpeed then
    return false
  end
  local share = builderDef.buildSpeed / targetBuildSpeed
  local travel = 45 / builderDef.speed
  for _, rule in ipairs(MOVE_ON) do
    if share < rule.share and secondsLeft < (rule.seconds * travel + halfTurnSeconds) then
      return true
    end
  end
  return false
end

-- Leaves the frame it assists for its own next build once others finish it soon enough without a
-- stall, and never twice from the same frame.
function Dispatch:skipAssistedTarget(tick)
  local builder, targetId, pass = tick.builder, tick.targetId, tick.pass
  local isFresh = self.context.forwarded.hash[targetId] == nil
  local isTime = isFresh and isTimeToMoveOn(builder.def, pass.targetBuildSpeed[targetId], pass:secondsLeft(targetId), tick.halfTurnSeconds)
  local isSafe = isTime and not pass:forecast(targetId)
  if self.context.isLogged(builder.id) then
    self.context.log(builder.id, 'skip ahead: fresh', isFresh, 'time', isTime, 'no stall', isSafe, 'frame', tick.frame)
  end
  if isSafe then
    self.context.orders:remove('skip_assisted', builder.id, tick.queue[1].tag, targetId)
    self.context.forwarded:Add(targetId)
  end
end

-- Reclaims for a stall on the way: metal while metal stalls (unless energy overflows), energy
-- otherwise. Not for a builder busy with something of its own.
function Dispatch:reclaimOpportunistically(tick)
  local eco, queue = tick.eco, tick.queue
  if
    eco.metal.leaking or eco.energy.leaking or Queues.isManualOrBusy(queue) or Queues.isEarlyRepair(queue, tick.frame) or
      Queues.hasOwnBuildOrder(queue)
   then
    return
  end
  local wrecks = tick.wrecks
  if not wrecks then
    local x, _, z = self.engine.GetUnitBasePosition(tick.builder.id)
    wrecks = self:wrecksAround(x, z, tick.builder.def.buildDistance)
  end
  if #wrecks.all == 0 then
    return
  end
  if eco.metal.stalling and eco.energy.stalling then
    self:reclaimFor(tick, wrecks, true, true)
  elseif eco.metal.stalling and not eco.energy.leaking then
    self:reclaimFor(tick, wrecks, true, false)
  else
    self:reclaimFor(tick, wrecks, false, true)
  end
end

-- Switches to the unfinished frame of the same building around that is further along than its own.
function Dispatch:finishNeighbour(tick)
  local engine, context = self.engine, self.context
  local builderId, frame = tick.builder.id, tick.frame
  if not context.allowOrder(builderId, frame, 2) then
    return
  end
  local targetId = engine.GetUnitIsBuilding(builderId)
  if not targetId then
    return
  end
  local targetDefId = engine.GetUnitDefID(targetId)
  local _, _, _, _, targetBuild = engine.GetUnitHealth(targetId)
  for _, candidate in ipairs(tick.unfinished) do
    if
      candidate.defId == targetDefId and candidate.id ~= targetId and candidate.build and candidate.build < 1 and
        candidate.build > targetBuild and context.allowOrder(builderId, frame)
     then
      context.log('finish neighbour', candidate.id, candidate.def.translatedHumanName, candidate.build, 'instead of', targetId, targetBuild)
      context.orders:insertFront('finish_neighbour', builderId, CMD.REPAIR, CMD.OPT_CTRL, candidate.id)
      return
    end
  end
end

-- One builder's turn. eco: the last Economy.sample; pass: this Pass; halfTurnSeconds: half the time
-- until the builder's next turn.
function Dispatch:run(builder, frame, eco, pass, halfTurnSeconds)
  local queues = self.context.queues
  local tick = {builder = builder, frame = frame, eco = eco, pass = pass, halfTurnSeconds = halfTurnSeconds, unfinished = NO_UNITS}
  tick.queue, tick.queueSize = queues:get(builder.id)
  if self:wakeIfLeaking(tick) then
    tick.queue, tick.queueSize = queues:get(builder.id)
  end
  if not tick.queue then
    return
  end

  tick.targetId = builder.targetId
  tick.multiSlot = Queues.hasMultiSlotBuildQueue(tick.queue)
  if (tick.targetId and not Queues.isManualOrBusy(tick.queue)) or tick.queueSize == 0 then
    self:actIdle(tick)
  end
  if tick.targetId and tick.multiSlot then
    self:skipAssistedTarget(tick)
  end
  if not tick.multiSlot then
    self:reclaimOpportunistically(tick)
  end
  self:finishNeighbour(tick)
end

return Dispatch
