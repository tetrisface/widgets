-- luacheck: globals setmetatable
-- Every order eco cons gives goes through here. What an order entails besides itself is a property
-- of its kind, stated once in POLICY: the builder's cached queue is dropped, since it has changed;
-- the decision is reported; kinds that commit the builder to a target start its order throttle, so
-- it is left to that work for a while; and some light the builder up.

local Orders = {}
Orders.__index = Orders

local ALT, CTRL = {'alt'}, {'ctrl'}

local POLICY = {
  reclaim = {},
  clear_wreck = {},
  unwait = {},
  skip_assisted = {},
  repair_damaged = {throttle = true},
  finish_neighbour = {throttle = true, highlight = {1, 1, 0, 1}},
  assign = {throttle = true, highlight = {0, 1, 0, 1}},
  place = {throttle = true, highlight = {0, 0.5, 1, 1}}
}

-- engine: GiveOrderToUnit, GiveOrderToUnitArray and GiveOrderArrayToUnit (Spring). effects:
-- dropQueue(builderId), throttle(builderId), highlight(builderId, colour), retarget(builderId,
-- targetId) and report(decision, builderId, targetId).
function Orders.new(engine, effects)
  return setmetatable({engine = engine, effects = effects}, Orders)
end

function Orders:committed(kind, builderId)
  local policy, effects = POLICY[kind], self.effects
  effects.dropQueue(builderId)
  if policy.throttle then
    effects.throttle(builderId)
  end
  if policy.highlight then
    effects.highlight(builderId, policy.highlight)
  end
end

-- REPAIR, RECLAIM or GUARD the target ahead of the builder's queue, which it returns to afterwards.
function Orders:insertFront(kind, builderId, cmdId, cmdOpt, targetId)
  self.engine.GiveOrderToUnit(builderId, CMD.INSERT, {0, cmdId, cmdOpt, targetId}, ALT)
  self:committed(kind, builderId)
  self.effects.report(kind, builderId, targetId)
end

-- Removes the command with the tag, or with no tag the first one. targetId is only reported.
function Orders:remove(kind, builderId, tag, targetId)
  self.engine.GiveOrderToUnit(builderId, CMD.REMOVE, {tag}, CTRL)
  self:committed(kind, builderId)
  self.effects.report(kind, builderId, targetId)
end

-- Each entry's builders assist its target for its eco type's need (Assign.plan's entries).
function Orders:assignPlan(plan)
  local effects = self.effects
  for _, entry in ipairs(plan) do
    for _, builderId in ipairs(entry.builderIds) do
      effects.retarget(builderId, entry.targetId)
    end
    self.engine.GiveOrderToUnitArray(entry.builderIds, CMD.INSERT, {0, CMD.REPAIR, CMD.OPT_CTRL, entry.targetId}, ALT)
    local decision = 'assign_' .. entry.ecoType
    for _, builderId in ipairs(entry.builderIds) do
      self:committed('assign', builderId)
      effects.report(decision, builderId, entry.targetId)
    end
  end
end

-- REMOVEs of stale commands, {CMD.REMOVE, {tag}, options} each, from Queues:clean.
function Orders:removeStale(builderId, removals)
  self.engine.GiveOrderArrayToUnit(builderId, removals)
end

-- One build order per spot {x, y, z, facing}, queued in order ahead of the builder's own queue.
function Orders:place(ecoType, builderId, unitDefID, unitName, spots)
  local decision = 'place_' .. ecoType .. ':' .. unitName
  for position, spot in ipairs(spots) do
    self.engine.GiveOrderToUnit(builderId, CMD.INSERT, {position - 1, -unitDefID, 0, spot.x, spot.y, spot.z, spot.facing}, ALT)
    self.effects.report(decision, builderId)
  end
  self:committed('place', builderId)
end

return Orders
