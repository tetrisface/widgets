-- luacheck: globals dofile
-- Batch assignment: which free builders assist which unfinished building, for each need in turn.
-- Pure: the caller reads the builders and the candidates from the engine and gives the orders.

local function sibling(name)
  local path = 'LuaUI/Widgets/eco_cons/include/' .. name .. '.lua'
  if VFS and VFS.Include then
    return VFS.Include(path)
  end
  return dofile((path:gsub('^LuaUI/', '')))
end

local Defs = sibling('defs')

local Assign = {}

-- The engine (CBuilderCAI::IsInBuildRange) accepts a target whose 2D center distance is within
-- buildDistance + the target's buildee radius. A nano turret ordered beyond that keeps the order at
-- its queue front and stands still until others finish the target, so it gets exactly the engine's
-- reach; a mobile builder walks the last elmos and keeps a wider one.
function Assign.isWithinBuildRange(builderSnapshot, candidate)
  if not builderSnapshot.x or not builderSnapshot.z or not candidate.x or not candidate.z then
    return false
  end

  local builderDef = builderSnapshot.builder.def
  local centerRange = builderDef.buildDistance + candidate.radius
  if builderDef.canMove then
    centerRange = centerRange + builderSnapshot.radius - 12
  end
  local deltaX = builderSnapshot.x - candidate.x
  local deltaZ = builderSnapshot.z - candidate.z
  return deltaX * deltaX + deltaZ * deltaZ < centerRange * centerRange
end

-- The positive needs that have something to assist, {name, value, candidates}, largest first. Values
-- are scaled down only when together they claim more than every builder: scaling up would hand a
-- small residual need (e.g. energy 0.19 at 99% storage) all builders whenever the dominant need has
-- nothing to assist. candidatesOf(ecoType) lists the unfinished buildings of the type.
function Assign.rankNeeds(need, candidatesOf)
  local ranked = {}
  for _, ecoType in ipairs(Defs.ECO_TYPES) do
    local value = need[ecoType]
    if value and value > 0 then
      local candidates = candidatesOf(ecoType)
      if #candidates > 0 then
        ranked[#ranked + 1] = {name = ecoType, value = value, candidates = candidates}
      end
    end
  end

  table.sort(ranked, function(a, b)
    if a.value == b.value then
      return a.name < b.name
    end
    return a.value > b.value
  end)

  local sum = 0
  for _, entry in ipairs(ranked) do
    sum = sum + entry.value
  end
  local scale = math.max(1, sum)
  for _, entry in ipairs(ranked) do
    entry.value = entry.value / scale
  end
  return ranked
end

local function byWeightedProgress(a, b)
  return (a.buildSpeed * a.build) > (b.buildSpeed * b.build)
end

-- Notes on each candidate the free builders in range of it; returns how many builders count towards
-- the need's share: those that could take an order, or those working on something, whichever is more.
local function gatherBuilders(candidates, snapshots, assigned)
  local working, available = 0, 0
  for _, snapshot in ipairs(snapshots) do
    local builder = snapshot.builder
    if not assigned[builder.id] and not snapshot.busy and builder.targetId ~= builder.id then
      if snapshot.targetDefID then
        working = working + 1
      end
      if snapshot.isCandidate then
        available = available + 1
        for _, candidate in ipairs(candidates) do
          if Assign.isWithinBuildRange(snapshot, candidate) then
            candidate.buildSpeed = candidate.buildSpeed + builder.def.buildSpeed
            if builder.targetId == candidate.id then
              candidate.alreadyBuilding[builder.id] = true
            end
            candidate.builderIds[#candidate.builderIds + 1] = builder.id
          end
        end
      end
    end
  end
  return math.max(working, available)
end

-- Builders for the need's share, from the best-progressed frames first; a builder already on its
-- frame is counted but gets no order. Returns targetId -> {builderId...}.
local function chooseBuilders(candidates, assigned, share, total)
  local targets, assignedCount, fulfilled = {}, 0, 0
  for _, candidate in ipairs(candidates) do
    for _, builderId in ipairs(candidate.builderIds) do
      if not assigned[builderId] then
        if fulfilled >= share then
          break
        end
        targets[candidate.id] = targets[candidate.id] or {}
        assigned[builderId] = true
        assignedCount = assignedCount + 1
        fulfilled = assignedCount / total
        if not candidate.alreadyBuilding[builderId] then
          table.insert(targets[candidate.id], builderId)
        end
      end
    end
    if fulfilled >= share then
      break
    end
  end
  return targets
end

-- The orders, {ecoType, share, total, targetId, builderIds}, that hand each ranked need its share of
-- the builders. snapshots: {builder, busy, targetDefID, isCandidate, x, z, radius} per builder.
-- The candidates are scratch: builders in range are noted on them.
function Assign.plan(rankedNeeds, snapshots)
  local assigned, orders = {}, {}
  for _, need in ipairs(rankedNeeds) do
    local total = gatherBuilders(need.candidates, snapshots, assigned)
    table.sort(need.candidates, byWeightedProgress)
    if total > 0 then
      for targetId, builderIds in pairs(chooseBuilders(need.candidates, assigned, need.value, total)) do
        if #builderIds > 0 then
          orders[#orders + 1] = {ecoType = need.name, share = need.value, total = total, targetId = targetId, builderIds = builderIds}
        end
      end
    end
  end
  return orders
end

return Assign
