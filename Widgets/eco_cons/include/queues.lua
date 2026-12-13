-- luacheck: globals setmetatable
-- Builders' command queues as eco cons reads them: stale commands are removed on the way, the
-- cleaned queue is cached for the rest of the builder pass, and units seen being reclaimed are
-- remembered for two passes (a pass reads only some builders' queues). Also the queue-shape
-- predicates the decisions are made on.

local Queues = {}
Queues.__index = Queues

local QUEUE_READ_DEPTH = 100
local REMOVE_RESEND_FRAMES = 15 -- a REMOVE needs a few frames to reach its unit; resend only if the command outlives this
local EARLY_GAME_REPAIR_FRAMES = 60 * 30 -- ~1 minute; below this, queued REPAIR is honored
local CTRL = {'ctrl'}

-- slot 1 commands that mean the builder is busy with a manual/explicit action
local BUSY_COMMANDS = {[CMD.GUARD] = true, [CMD.MOVE] = true, [CMD.RECLAIM] = true}

-- True if the builder has its own build order (negative cmd id) in slot 1 or 2.
-- Slot 2 is checked as a safety against weird padding commands leading the queue.
function Queues.hasOwnBuildOrder(queue)
  return queue and ((queue[1] and queue[1].id < 0) or (queue[2] and queue[2].id < 0))
end

function Queues.isBusyCommand(command)
  return command ~= nil and BUSY_COMMANDS[command.id] == true
end

-- True if slot 1 is GUARD / MOVE / RECLAIM (busy with a manual/explicit action).
function Queues.isManualOrBusy(queue)
  return queue and Queues.isBusyCommand(queue[1])
end

-- True if slot 1 is REPAIR within the early-game window (queued repairs are honored early).
function Queues.isEarlyRepair(queue, gameFrame)
  return queue and queue[1] and queue[1].id == CMD.REPAIR and gameFrame < EARLY_GAME_REPAIR_FRAMES
end

-- True if both slots are build orders: the multi-item build queue the skip-ahead may fast-forward.
function Queues.hasMultiSlotBuildQueue(queue)
  if not queue or not queue[1] then return false end
  return queue[1].id < 0 and queue[2] and queue[2].id and queue[2].id < 0
end

-- engine: Spring. context: {teamId, unitDefs, defs (Defs.build), roster, newSetList,
-- isInBuildRange(builderId, targetId), report(kind, builderId), giveRemovals(builderId, removals)
-- for the REMOVEs of stale commands, onLost(builderId) for a builder whose queue can no longer be
-- read}.
function Queues.new(engine, context)
  return setmetatable({
    engine = engine,
    context = context,
    cleaned = {},                          -- builderId -> cleaned queue, this pass
    reclaimed = context.newSetList(),      -- units a RECLAIM was seen on, this pass
    reclaimedBefore = context.newSetList() -- and the pass before
  }, Queues)
end

function Queues:beginPass()
  self.cleaned = {}
end

function Queues:endPass()
  self.reclaimedBefore = self.reclaimed
  self.reclaimed = self.context.newSetList()
end

-- An order was given: the cached queue no longer is the builder's.
function Queues:drop(builderId)
  self.cleaned[builderId] = nil
end

function Queues:isBeingReclaimed(unitId)
  return self.reclaimedBefore.hash[unitId] ~= nil or self.reclaimed.hash[unitId] ~= nil
end

function Queues:forgetReclaimed(unitId)
  self.reclaimed:Remove(unitId)
  self.reclaimedBefore:Remove(unitId)
end

-- The builder's cleaned queue and its length; nil, 0 when the builder is gone.
function Queues:get(builderId)
  local cached = self.cleaned[builderId]
  if cached then
    return cached, #cached
  end
  local queue = self.engine.GetUnitCommands(builderId, QUEUE_READ_DEPTH)
  if queue == nil then
    self.context.onLost(builderId)
    return nil, 0
  end
  queue = self:clean(builderId, queue)
  return queue, #queue
end

local function isComplete(health, maxHealth, build)
  return build ~= nil and health ~= nil and build >= 1 and health >= maxHealth
end

-- 'purge_repair' for a REPAIR of a finished or reclaimed unit, 'purge_unreachable' for one a nano
-- turret can never reach, else nil.
function Queues:staleRepair(builderId, builder, command)
  local targetId = command.params[1]
  local health, maxHealth, _, _, build = self.engine.GetUnitHealth(targetId)
  if isComplete(health, maxHealth, build) or self:isBeingReclaimed(targetId) then
    if not build then
      self:forgetReclaimed(targetId)
    end
    return 'purge_repair'
  end
  if not builder.def.canMove and health ~= nil and #command.params == 1 and not self.context.isInBuildRange(builderId, targetId) then
    -- e.g. a damaged unit that walked off: the engine keeps the order and the turret waits on it forever
    return 'purge_unreachable'
  end
end

-- True for a build or FIGHT order over a building that is finished or being reclaimed.
function Queues:staleBuild(command)
  local context = self.context
  local unitsThere = self.engine.GetUnitsInCylinder(command.params[1], command.params[3], 5, context.teamId)
  local unitId = unitsThere and unitsThere[1]
  if not unitId then
    return false
  end
  local defId = self.engine.GetUnitDefID(unitId)
  -- dont purge upgrades and when covered by con
  if not context.unitDefs[defId].isBuilding or context.defs.upgradableFrom[defId] or context.defs.upgradableTo[-command.id] then
    return false
  end
  local health, maxHealth, _, _, build = self.engine.GetUnitHealth(unitId)
  if isComplete(health, maxHealth, build) then
    return true
  end
  if self:isBeingReclaimed(unitId) then
    self:forgetReclaimed(unitId)
    return true
  end
  return false
end

-- Why the command is stale, or nil. BAR's ImmobileBuilder widget keeps nano turrets on a FIGHT
-- order and answers an idle turret with an unshifted one, which also wipes whatever was ordered in
-- between. Theirs stays.
function Queues:staleKind(builderId, builder, command)
  if command.id == CMD.REPAIR then
    return self:staleRepair(builderId, builder, command)
  end
  if command.id < 0 then
    return self:staleBuild(command) and 'purge_build' or nil
  end
  if command.id == CMD.FIGHT and builder.def.canMove then
    return self:staleBuild(command) and 'purge_fight' or nil
  end
end

-- The queue without its stale commands, which are removed from the builder too. A REMOVE takes a few
-- frames to arrive, so one is resent only if its command outlives REMOVE_RESEND_FRAMES.
function Queues:clean(builderId, queue)
  local builder = self.context.roster:get(builderId)
  local frame = self.engine.GetGameFrame()
  local sentBefore = builder.removeSentFrames or {}
  local sent, removals, kept = {}, {}, {}
  for _, command in ipairs(queue) do
    if command.id == CMD.RECLAIM and #command.params == 1 then
      self.reclaimed:Add(command.params[1])
    end
    local kind = self:staleKind(builderId, builder, command)
    if kind then
      local sentFrame = sentBefore[command.tag]
      local isOnItsWay = sentFrame and frame - sentFrame < REMOVE_RESEND_FRAMES
      sent[command.tag] = isOnItsWay and sentFrame or frame
      if not isOnItsWay then
        removals[#removals + 1] = {CMD.REMOVE, {command.tag}, CTRL}
        self.context.report(kind, builderId)
      end
    else
      kept[#kept + 1] = command
    end
  end
  builder.removeSentFrames = sent
  if #removals > 0 then
    self.context.giveRemovals(builderId, removals)
  end
  self.cleaned[builderId] = kept
  return kept
end

return Queues
