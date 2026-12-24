-- luacheck: globals pcall setmetatable tostring
-- Placement: when a need has nothing to assist, fill the holes in the player's clusters of the most
-- efficient family of that type, in the builder's own version. With no hole left, one building
-- next to the family is only suggested: where the layout grows is the player's call.

local function sibling(name)
  return include('Widgets/eco_cons/include/' .. name .. '.lua')
end

local Defs = sibling('defs')
local Economy = sibling('economy')
local Queues = sibling('queues')

local PLACE_NEED = 0.9                 -- a need at or above this with nothing to assist may place a building
local PLACE_COOLDOWN_FRAMES = 300      -- per eco type, from when a round was last under way: lets what was finished show in the need
local PLACE_ANCHOR_TRIES = 400         -- anchors tried for an open adjacent spot, innermost first
local PLACE_BATCH_MAX = 6              -- buildings placed per round at most
local PLACE_QUEUE_SCAN_DEPTH = 200     -- orders read per builder when collecting what is already queued
local PLACE_AFFORD_SECONDS = 20        -- a round costs no more metal than is stored plus this much income
local PLACE_MAX_INTERRUPTION = 3       -- who may place: 1 only builders with nothing to do, 2 also guarding ones, 3 also ones on their own build queue
local PLACE_BLOCK_MAX = 4              -- buildings per block where a small gap stops a chain explosion: what one explosion may cost
local PLACE_POWER_UTILIZATION = 0.75   -- build power is only placed while at least this share of the existing one is building
-- Spring.TestBuildOrder never returns the documented 3 (open): the engine folds it into 2
-- (reclaimable) for backward compatibility, and a feature in the way comes back as a second value.
local BUILD_SPOT_OPEN = 2

local Placement = {}
Placement.__index = Placement

-- engine: Spring. context: {teamId, unitDefs, game, defs (Defs.build), roster, orders,
-- suggest(ecoType, builderId, unitDefID, unitName, spots), report(kind, builderId),
-- isSelected(unitId), allowOrder(builderId, frame), echo(message)}.
function Placement.new(engine, context)
  return setmetatable({
    engine = engine,
    context = context,
    lastFrame = {}, -- eco type -> frame a round of it was last placed or still under way
    pending = {},   -- eco type -> {builderId, unitDefID} of the round its builder still has to work off
    enabled = true  -- cleared for the rest of the game when placement faults
  }, Placement)
end

function Placement.halfExtents(unitDef, facing)
  local rotated = facing % 2 == 1
  local halfX = (rotated and unitDef.zsize or unitDef.xsize) * 4
  local halfZ = (rotated and unitDef.xsize or unitDef.zsize) * 4
  return halfX, halfZ
end

-- The four positions whose footprint touches the anchor's.
function Placement.adjacentPositions(anchorX, anchorZ, anchorHalfX, anchorHalfZ, halfX, halfZ)
  return {
    {anchorX + anchorHalfX + halfX, anchorZ},
    {anchorX - anchorHalfX - halfX, anchorZ},
    {anchorX, anchorZ + anchorHalfZ + halfZ},
    {anchorX, anchorZ - anchorHalfZ - halfZ}
  }
end

-- What one building of the type gives per second: energy made, energy a converter can use up, build power.
function Placement:perBuilding(ecoType, unitDef)
  if ecoType == 'energy' then
    return Defs.energyMake(unitDef, self.context.game)
  end
  if ecoType == 'mMM' then
    return tonumber((unitDef.customParams or {}).energyconv_capacity) or 0
  end
  return unitDef.buildSpeed or 0
end

-- What a round of the type should cover, in the unit of perBuilding; 0 where that cannot be told.
-- Energy converters use is surplus, as for the energy need.
function Placement.shortfall(ecoType, eco, drains)
  if ecoType == 'energy' then
    return Economy.energyShortfall(eco.energy, eco.conversion)
  end
  if ecoType == 'mMM' then
    return eco.energy.supply - eco.energy.expenseActual
  end
  return Economy.buildPowerShortfall(eco.metal, eco.energy, drains) or 0
end

-- How many to place in one round: enough to cover the shortfall the need stands for, one where
-- that cannot be told, at most PLACE_BATCH_MAX and no more than can be paid for soon. A single
-- wind turbine does nothing for a stall; three fusions at once would start a metal stall instead.
-- Build power rounds down and may be none: one turret over break-even is a stall.
function Placement:batchSize(ecoType, unitDef, eco, drains)
  local perBuilding, shortfall = self:perBuilding(ecoType, unitDef), Placement.shortfall(ecoType, eco, drains)
  local isPower = ecoType == 'power'
  if perBuilding <= 0 or shortfall <= 0 then
    return isPower and 0 or 1
  end
  local affordable = math.floor((eco.metal.current + eco.metal.income * PLACE_AFFORD_SECONDS) / Defs.unitCost(unitDef))
  if isPower then
    return math.min(PLACE_BATCH_MAX, affordable, math.floor(shortfall / perBuilding))
  end
  return math.max(1, math.min(PLACE_BATCH_MAX, affordable, math.ceil(shortfall / perBuilding)))
end

-- How many more of the def the team may own. The engine starts none past maxThisUnit, frames included,
-- and counts each faction's and the scavengers' version on its own.
function Placement:roomFor(unitDefID)
  local owned = self.engine.GetTeamUnitDefCount(self.context.teamId, unitDefID) or 0
  return self.context.unitDefs[unitDefID].maxThisUnit - owned
end

-- True when the unit limit is all that keeps the team's builders from placing the family.
function Placement:isFull(family)
  local isPlaceable = false
  for _, builder in self.context.roster:iterate() do
    local byFamily = self.context.defs.placeableByBuilderDef[builder.defID]
    local unitDefID = byFamily and byFamily[family]
    if unitDefID then
      if self:roomFor(unitDefID) > 0 then
        return false
      end
      isPlaceable = true
    end
  end
  return isPlaceable
end

-- The most efficient family the player owns, a frame counting as owned: nothing less efficient is
-- extended once something better is built, so the base fills with the best eco there is, not
-- with what was spammed early. Only a family at its unit limit gives way to the next best. What was
-- put into a family (units x cost) only breaks a tie.
function Placement:bestFamily(ecoType)
  local defs, unitDefs = self.context.defs, self.context.unitDefs
  local best, bestEfficiency, bestInvestment = nil, 0, 0
  for family, familyType in pairs(defs.familyEcoType) do
    if familyType == ecoType then
      local investment = 0
      for _, unitDefID in ipairs(defs.familyDefIds[family]) do
        investment = investment + (self.engine.GetTeamUnitDefCount(self.context.teamId, unitDefID) or 0) * Defs.unitCost(unitDefs[unitDefID])
      end
      local efficiency = defs.familyEfficiency[family]
      local isBetter = efficiency > bestEfficiency or (efficiency == bestEfficiency and investment > bestInvestment)
      if investment > 0 and (not best or isBetter) and not self:isFull(family) then
        best, bestEfficiency, bestInvestment = family, efficiency, investment
      end
    end
  end
  return best
end

-- Every standing building of the family as a footprint {x, z, halfX, halfZ, facing}.
function Placement:standingAnchors(family)
  local engine = self.engine
  local anchors = {}
  for _, unitId in ipairs(engine.GetTeamUnitsByDefs(self.context.teamId, self.context.defs.familyDefIds[family])) do
    local x, _, z = engine.GetUnitBasePosition(unitId)
    if x then
      local facing = engine.GetUnitBuildFacing(unitId) or 0
      local halfX, halfZ = Placement.halfExtents(self.context.unitDefs[engine.GetUnitDefID(unitId)], facing)
      anchors[#anchors + 1] = {x = x, z = z, halfX = halfX, halfZ = halfZ, facing = facing}
    end
  end
  return anchors
end

-- Build orders still waiting in the mobile builders' queues, as footprints that also carry their
-- unitDefID. The engine's build test knows nothing of these: to it a queued spot is open ground.
function Placement:queuedFootprints()
  local unitDefs = self.context.unitDefs
  local footprints = {}
  for _, builder in self.context.roster:iterate() do
    if builder.def.canMove and #builder.def.buildOptions > 0 then
      for _, command in ipairs(self.engine.GetUnitCommands(builder.id, PLACE_QUEUE_SCAN_DEPTH) or {}) do
        local unitDef = command.id < 0 and unitDefs[-command.id]
        if unitDef and command.params[3] then
          local facing = command.params[4] or 0
          local halfX, halfZ = Placement.halfExtents(unitDef, facing)
          footprints[#footprints + 1] = {
            x = command.params[1],
            z = command.params[3],
            halfX = halfX,
            halfZ = halfZ,
            facing = facing,
            unitDefID = -command.id
          }
        end
      end
    end
  end
  return footprints
end

local function footprintKey(x, z)
  return math.floor(x / 8 + 0.5) .. ':' .. math.floor(z / 8 + 0.5)
end

-- The family's footprints: the standing buildings plus its queued ones, so a building the player
-- has queued counts as part of the layout it belongs to. Each spot once: a group's builders all hold
-- the same order, and a frame's builder still holds the order for it.
function Placement:withQueuedAnchors(anchors, family, queued)
  local isFamilyDef = {}
  for _, unitDefID in ipairs(self.context.defs.familyDefIds[family]) do
    isFamilyDef[unitDefID] = true
  end
  local footprints, isListed = {}, {}
  for i, anchor in ipairs(anchors) do
    footprints[i] = anchor
    isListed[footprintKey(anchor.x, anchor.z)] = true
  end
  for _, footprint in ipairs(queued) do
    local key = footprintKey(footprint.x, footprint.z)
    if isFamilyDef[footprint.unitDefID] and not isListed[key] then
      isListed[key] = true
      footprints[#footprints + 1] = footprint
    end
  end
  return footprints
end

-- The unitDefID this mobile builder places for the family, and how much of an interruption that
-- is to it: 1 nothing of its own to do, 2 guarding, 3 on its own build queue. The order is
-- inserted ahead of its queue, so it goes back to either afterwards. Never a builder that is
-- selected, moving or reclaiming, and never one that would leave a frame only it works on: an
-- abandoned frame starts to decay.
function Placement:placementDefFor(builder, family, frame, pass)
  local context = self.context
  local byFamily = builder.def.canMove and context.defs.placeableByBuilderDef[builder.defID]
  local unitDefID = byFamily and byFamily[family]
  if not unitDefID or context.isSelected(builder.id) or not context.allowOrder(builder.id, frame) then
    return
  end
  if self:roomFor(unitDefID) <= 0 then
    return
  end
  -- no queue: the builder died since the last roster rescan
  local queue = self.engine.GetUnitCommands(builder.id, 2)
  local first = queue and queue[1]
  if not queue or (first and (first.id == CMD.MOVE or first.id == CMD.RECLAIM)) then
    return
  end
  local interruption = 1
  if Queues.hasOwnBuildOrder(queue) then
    local othersBuildSpeed = (pass.targetBuildSpeed[builder.targetId] or 0) - builder.def.buildSpeed
    if builder.targetId and othersBuildSpeed <= 0 then
      return
    end
    interruption = 3
  elseif first and first.id == CMD.GUARD then
    interruption = 2
  end
  if interruption > PLACE_MAX_INTERRUPTION then
    return
  end
  return unitDefID, interruption
end

-- The builder it interrupts least, and among those the one nearest an anchor.
function Placement:leastBusyBuilder(family, anchors, frame, pass)
  local bestId, bestDefID, bestInterruption, bestDistanceSq
  for _, builder in self.context.roster:iterate() do
    local unitDefID, interruption = self:placementDefFor(builder, family, frame, pass)
    local x, z
    if unitDefID then
      x, _, z = self.engine.GetUnitBasePosition(builder.id)
    end
    if x then
      for _, anchor in ipairs(anchors) do
        local deltaX, deltaZ = anchor.x - x, anchor.z - z
        local distanceSq = deltaX * deltaX + deltaZ * deltaZ
        if
          not bestId or interruption < bestInterruption or
            (interruption == bestInterruption and distanceSq < bestDistanceSq)
         then
          bestId, bestDefID, bestInterruption, bestDistanceSq = builder.id, unitDefID, interruption, distanceSq
        end
      end
    end
  end
  return bestId, bestDefID
end

-- Footprints in lists of those joined to one another, directly or through others in the list. Only
-- pairs at most maxDistance apart along x are tried.
local function groupsOf(footprints, maxDistance, isJoined)
  local byX = {}
  for i, footprint in ipairs(footprints) do
    byX[i] = footprint
  end
  table.sort(byX, function(a, b) return a.x < b.x end)

  local parent = {}
  for i = 1, #byX do
    parent[i] = i
  end
  local function root(i)
    while parent[i] ~= i do
      parent[i] = parent[parent[i]]
      i = parent[i]
    end
    return i
  end
  for i = 1, #byX do
    local a = byX[i]
    for j = i + 1, #byX do
      local b = byX[j]
      if b.x - a.x > maxDistance then break end
      if isJoined(a, b) then
        parent[root(j)] = root(i)
      end
    end
  end

  local byRoot, groups = {}, {}
  for i, footprint in ipairs(byX) do
    local group = byRoot[root(i)]
    if not group then
      group = {}
      byRoot[root(i)] = group
      groups[#groups + 1] = group
    end
    group[#group + 1] = footprint
  end
  return groups
end

local function distanceSq(a, b)
  local deltaX, deltaZ = a.x - b.x, a.z - b.z
  return deltaX * deltaX + deltaZ * deltaZ
end

-- Footprints grouped into clusters {members, minX, maxX, minZ, maxZ, x, z}, largest first. Two are
-- in one cluster when the gap between them, along each axis, would hold at most one more of them:
-- a hole the player left to fill, not the spacing they keep between clusters. A gap that stops a
-- chain explosion is such spacing however small (chainReach: Defs.chainReach, 0 for none).
function Placement.clusters(footprints, chainReach)
  local maxDistance = 0
  for _, footprint in ipairs(footprints) do
    maxDistance = math.max(maxDistance, 4 * math.max(footprint.halfX, footprint.halfZ))
  end
  local groups = groupsOf(footprints, maxDistance, function(a, b)
    local width = 2 * math.min(math.max(a.halfX, a.halfZ), math.max(b.halfX, b.halfZ))
    local gapX = math.abs(a.x - b.x) - a.halfX - b.halfX
    local gapZ = math.abs(a.z - b.z) - a.halfZ - b.halfZ
    local isTouching = gapX <= 0 and gapZ <= 0
    return gapX <= width and gapZ <= width and
      (chainReach == 0 or isTouching or distanceSq(a, b) <= chainReach * chainReach)
  end)

  local clusters = {}
  for i, members in ipairs(groups) do
    local cluster = {members = members, minX = math.huge, maxX = -math.huge, minZ = math.huge, maxZ = -math.huge}
    for _, footprint in ipairs(members) do
      cluster.minX = math.min(cluster.minX, footprint.x - footprint.halfX)
      cluster.maxX = math.max(cluster.maxX, footprint.x + footprint.halfX)
      cluster.minZ = math.min(cluster.minZ, footprint.z - footprint.halfZ)
      cluster.maxZ = math.max(cluster.maxZ, footprint.z + footprint.halfZ)
    end
    cluster.x, cluster.z = (cluster.minX + cluster.maxX) / 2, (cluster.minZ + cluster.maxZ) / 2
    clusters[i] = cluster
  end
  table.sort(clusters, function(a, b) return #a.members > #b.members end)
  return clusters
end

-- The mean position {x, z} of every building in the clusters.
local function middleOf(clusters)
  local sumX, sumZ, count = 0, 0, 0
  for _, cluster in ipairs(clusters) do
    for _, member in ipairs(cluster.members) do
      sumX, sumZ, count = sumX + member.x, sumZ + member.z, count + 1
    end
  end
  return {x = sumX / count, z = sumZ / count}
end

-- Footprints in lists of those one chain explosion can take together; none where the reach is 0.
function Placement.blastBlocks(footprints, chainReach)
  if chainReach == 0 then
    return {}
  end
  return groupsOf(footprints, chainReach, function(a, b) return distanceSq(a, b) <= chainReach * chainReach end)
end

-- The blast blocks a building at the spot would be part of: with two or more it would join them into one.
local function blocksReachedFrom(round, spot)
  local reached = {}
  for _, block in ipairs(round.blocks) do
    for _, member in ipairs(block) do
      if distanceSq(member, spot) <= round.chainReach * round.chainReach then
        reached[#reached + 1] = block
        break
      end
    end
  end
  return reached
end

-- The gap that keeps two of the def out of each other's chain reach, on the 16 elmo build grid; nil where
-- none is needed or it would take more than one building's width.
local function chainGap(unitDef, chainReach)
  local width = math.min(unitDef.xsize, unitDef.zsize) * 8
  local gap = (math.floor((chainReach - width) / 16) + 1) * 16
  if chainReach > 0 and gap <= width then
    return gap
  end
end

local function overlapsAny(footprints, x, z, halfX, halfZ)
  for _, footprint in ipairs(footprints) do
    if math.abs(x - footprint.x) < halfX + footprint.halfX and math.abs(z - footprint.z) < halfZ + footprint.halfZ then
      return true
    end
  end
  return false
end

-- How many of the def are queued: builders ordered as a group all hold the same order, counted once.
local function countQueued(queued, unitDefID)
  local isCounted, count = {}, 0
  for _, footprint in ipairs(queued) do
    local key = footprintKey(footprint.x, footprint.z)
    if footprint.unitDefID == unitDefID and not isCounted[key] then
      isCounted[key] = true
      count = count + 1
    end
  end
  return count
end

-- The spot {x, y, z, facing, halfX, halfZ} when the round's def can be built there: on open ground, not
-- where something is queued, and part of at most maxBlocks blast blocks.
function Placement:openSpotAt(round, x, z, facing, maxBlocks)
  local engine = self.engine
  local y = engine.GetGroundHeight(x, z)
  local status, blockingFeatureID = engine.TestBuildOrder(round.unitDefID, x, y, z, facing)
  if status ~= BUILD_SPOT_OPEN or blockingFeatureID then
    return
  end
  local halfX, halfZ = Placement.halfExtents(round.unitDef, facing)
  if overlapsAny(round.queued, x, z, halfX, halfZ) then
    self.context.report('avoided_queued_spot')
    return
  end
  local spot = {x = x, y = y, z = z, facing = facing, halfX = halfX, halfZ = halfZ}
  if #blocksReachedFrom(round, spot) > maxBlocks then
    self.context.report('avoided_chain')
    return
  end
  return spot
end

-- Up to `count` open spots, each `gap` away (0: touching) from a member or a spot chosen before it, none
-- overlapping another. With keepOutline only holes inside the cluster's outline (the rectangle its
-- members span) count: that outline is the player's and orders never extend it. Members are tried
-- nearest the cluster's middle first.
-- round: {unitDefID, unitDef, queued, chainReach, blocks (Placement.blastBlocks)}.
function Placement:openAdjacentSpots(round, cluster, count, keepOutline, gap)
  local innermostFirst = {}
  local occupied = {}
  for i, member in ipairs(cluster.members) do
    innermostFirst[i] = {anchor = member, distanceSq = distanceSq(member, cluster)}
    occupied[footprintKey(member.x, member.z)] = true
  end
  table.sort(innermostFirst, function(a, b) return a.distanceSq < b.distanceSq end)
  local function isInsideOutline(x, z, halfX, halfZ)
    return x - halfX >= cluster.minX - 0.5 and x + halfX <= cluster.maxX + 0.5 and
      z - halfZ >= cluster.minZ - 0.5 and z + halfZ <= cluster.maxZ + 0.5
  end

  local spots = {}
  local function takeOpenSpotsAround(anchor)
    local facing = anchor.facing
    local halfX, halfZ = Placement.halfExtents(round.unitDef, facing)
    for _, position in ipairs(Placement.adjacentPositions(anchor.x, anchor.z, anchor.halfX + gap, anchor.halfZ + gap, halfX, halfZ)) do
      local x, z = position[1], position[2]
      -- a member's centre: inside a packed cluster, the test below would only say taken
      local isFree = #spots < count and (not keepOutline or isInsideOutline(x, z, halfX, halfZ)) and
        not occupied[footprintKey(x, z)] and not overlapsAny(spots, x, z, halfX, halfZ)
      -- a gap away starts a block of its own; touching belongs to the anchor's
      local spot = isFree and self:openSpotAt(round, x, z, facing, gap > 0 and 0 or 1)
      if spot then
        spots[#spots + 1] = spot
        -- the next spots keep their distance from this one's block too
        local block = blocksReachedFrom(round, spot)[1]
        if block then
          block[#block + 1] = spot
        end
      end
    end
  end

  for i = 1, math.min(#innermostFirst, PLACE_ANCHOR_TRIES) do
    if #spots >= count then break end
    takeOpenSpotsAround(innermostFirst[i].anchor)
  end
  -- still short: continue from the spots chosen so far
  local grownFrom = 1
  while #spots < count and grownFrom <= #spots do
    takeOpenSpotsAround(spots[grownFrom])
    grownFrom = grownFrom + 1
  end
  return spots
end

-- The open spot touching the cluster that keeps its outline most square; of equals the one nearest another
-- blast block, which lines the blocks up. nil when none is open.
function Placement:squarestSpot(round, cluster)
  local best, bestSide, bestDistanceSq
  for _, member in ipairs(cluster.members) do
    local halfX, halfZ = Placement.halfExtents(round.unitDef, member.facing)
    for _, position in ipairs(Placement.adjacentPositions(member.x, member.z, member.halfX, member.halfZ, halfX, halfZ)) do
      local spot = self:openSpotAt(round, position[1], position[2], member.facing, 1)
      if spot then
        local side = math.max(
          math.max(cluster.maxX, spot.x + halfX) - math.min(cluster.minX, spot.x - halfX),
          math.max(cluster.maxZ, spot.z + halfZ) - math.min(cluster.minZ, spot.z - halfZ)
        )
        local own, nearestSq = blocksReachedFrom(round, spot)[1], math.huge
        for _, block in ipairs(round.blocks) do
          for _, other in ipairs(block ~= own and block or {}) do
            nearestSq = math.min(nearestSq, distanceSq(other, spot))
          end
        end
        if not best or side < bestSide or (side == bestSide and nearestSq < bestDistanceSq) then
          best, bestSide, bestDistanceSq = spot, side, nearestSq
        end
      end
    end
  end
  return best
end

-- Where one more building goes once no hole is left: touching the family, or where a small gap stops
-- their chain explosion, in the block nearest to full, or at the start of a new one when all are.
function Placement:suggestedSpot(round, clusters)
  local gap = chainGap(round.unitDef, round.chainReach)
  for _, cluster in ipairs(clusters) do
    local spot = gap and #cluster.members < PLACE_BLOCK_MAX and self:squarestSpot(round, cluster)
    if spot then
      return spot
    end
  end
  if gap then
    -- new blocks go around the middle of them all, or they would trail off in a line
    local middle = middleOf(clusters)
    table.sort(clusters, function(a, b) return distanceSq(a, middle) < distanceSq(b, middle) end)
  end
  for _, cluster in ipairs(clusters) do
    local spot = self:openAdjacentSpots(round, cluster, 1, false, gap or 0)[1]
    if spot then
      return spot
    end
  end
end

function Placement:placeOne(ecoType, frame, eco, pass)
  local report = self.context.report
  local family = self:bestFamily(ecoType)
  if not family then return report('noplace_family') end
  local anchors = self:standingAnchors(family)
  if #anchors == 0 then return report('noplace_anchor') end
  local builderId, unitDefID = self:leastBusyBuilder(family, anchors, frame, pass)
  if not builderId then return report('noplace_builder') end
  local unitDef = self.context.unitDefs[unitDefID]
  local wanted = self:batchSize(ecoType, unitDef, eco, pass:drains())
  if wanted == 0 then
    self.lastFrame[ecoType] = frame
    return report('noplace_batch')
  end
  -- read the queues only now that a builder is found: it is the costly part of a round
  local queued = self:queuedFootprints()
  wanted = math.min(wanted, self:roomFor(unitDefID) - countQueued(queued, unitDefID))
  if wanted <= 0 then
    self.lastFrame[ecoType] = frame
    return report('noplace_limit')
  end
  local footprints = self:withQueuedAnchors(anchors, family, queued)
  local chainReach = self.context.defs.familyChainReach[family]
  local round = {
    unitDefID = unitDefID,
    unitDef = unitDef,
    queued = queued,
    chainReach = chainReach,
    blocks = Placement.blastBlocks(footprints, chainReach)
  }
  local clusters = Placement.clusters(footprints, chainReach)
  local spots = {}
  for _, cluster in ipairs(clusters) do
    -- a lone building's outline is itself: nothing to fill, and its spacing is kept
    if #spots == 0 and #cluster.members > 1 then
      spots = self:openAdjacentSpots(round, cluster, wanted, true, 0)
    end
  end
  local isSuggestion = #spots == 0
  if isSuggestion then
    spots = {self:suggestedSpot(round, clusters)}
  end
  if #spots == 0 then return report('noplace_spot') end

  if isSuggestion then
    report('suggest')
    self.context.suggest(ecoType, builderId, unitDefID, unitDef.name, spots)
  else
    if #spots < wanted then report('short_of_spots') end
    self.context.orders:place(ecoType, builderId, unitDefID, unitDef.name, spots)
  end
  self.lastFrame[ecoType] = frame
  self.pending[ecoType] = {builderId = builderId, unitDefID = unitDefID}
end

-- True while a round of the type is still being worked off: its builder holds one of the build
-- orders (it may still be walking there), or any building of the type is unfinished. This looks at
-- every unfinished one; the assist candidates leave out those about to finish.
function Placement:isUnderWay(ecoType)
  local engine = self.engine
  local pending = self.pending[ecoType]
  if pending then
    for _, command in ipairs(engine.GetUnitCommands(pending.builderId, 20) or {}) do
      if command.id == -pending.unitDefID then
        return true
      end
    end
    self.pending[ecoType] = nil
  end
  for _, unitId in ipairs(engine.GetTeamUnitsByDefs(self.context.teamId, self.context.defs.ofType[ecoType])) do
    local build = select(5, engine.GetUnitHealth(unitId))
    if build and build < 1 then
      return true
    end
  end
  return false
end

-- One round per type at a time, and the next only once nothing of the type has been under way
-- for the cooldown: a building that just finished gets to show in the need before more is added.
-- The power need only says metal is piling up. More build power is the answer to that only while
-- the builders already there are busy; with most of them idle, what is missing is something to build.
function Placement:forNeeds(frame, eco, pass)
  for _, ecoType in ipairs({'energy', 'mMM', 'power'}) do
    local isDue = false
    if eco.need[ecoType] >= PLACE_NEED and (ecoType ~= 'power' or pass.utilization >= PLACE_POWER_UTILIZATION) then
      if self:isUnderWay(ecoType) then
        self.lastFrame[ecoType] = frame
      else
        isDue = frame - (self.lastFrame[ecoType] or -PLACE_COOLDOWN_FRAMES) >= PLACE_COOLDOWN_FRAMES
      end
    end
    if isDue then
      self:placeOne(ecoType, frame, eco, pass)
    end
  end
end

-- Placement is the one part that acts on the map. A fault in it switches placement off for the
-- rest of the game instead of taking the widget, and with it all assisting, down.
function Placement:run(frame, eco, pass)
  if not self.enabled then return end
  local ok, fault = pcall(self.forNeeds, self, frame, eco, pass)
  if not ok then
    self.enabled = false
    self.context.echo('eco cons: placement disabled after error: ' .. tostring(fault))
  end
end

return Placement
