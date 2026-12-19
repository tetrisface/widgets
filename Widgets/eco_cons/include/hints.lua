-- luacheck: globals setmetatable
-- Hint mode: what eco cons would have ordered, kept as at most one hint per eco need for the player
-- to act on. It takes the place of the orders object (same methods), so batch assignment and
-- placement keep deciding while nothing is ordered. The per-builder moves are not hinted.
-- In every mode it also holds placement's suggestions: buildings eco cons never orders itself.

local function sibling(name)
  return include('Widgets/eco_cons/include/' .. name .. '.lua')
end

local Defs = sibling('defs')

local Hints = {}
Hints.__index = Hints

local PLACE_HINT_FRAMES = 600 -- two placement cooldowns: a round still needed is offered again within this
local SPOT_REACH = 8          -- elmos: a queued build this close to a spot is on it (build positions snap to 8)
local BUILD_SPOT_BLOCKED = 0  -- Spring.TestBuildOrder: a building stands there
local MUTE_FRAMES = 60 * 30   -- a muted need stays quiet this long at most
local MUTE_NEED_DROP = 0.15   -- or until its need falls this far below where it was muted

-- engine: Spring. context: {unitDefs}.
function Hints.new(engine, context)
  return setmetatable({
    engine = engine,
    context = context,
    byType = {},   -- eco type -> hint
    ordered = {},  -- the hints, most urgent first
    previous = {}, -- scratch for telling whether the order changed
    need = {},     -- eco type -> need, from the last refresh
    muted = {},    -- eco type -> {untilFrame, need}: its hint is kept up to date but not listed
    changes = 0
  }, Hints)
end

-- per-builder orders and queue cleanup give nothing to hint
function Hints.insertFront() end
function Hints.remove() end
function Hints.removeStale() end

-- Bumps whenever the list or what it shows changes, so a view rebuilds only then.
function Hints:version()
  return self.changes
end

function Hints:changed()
  self.changes = self.changes + 1
end

function Hints:list()
  return self.ordered
end

function Hints:labelOf(unitDefID)
  local unitDef = self.context.unitDefs[unitDefID]
  return unitDef and unitDef.translatedHumanName or '?'
end

local function sameIds(a, b)
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

-- The plan entry becomes its type's assist hint unless that hint is held. The same target offered
-- again keeps the hint, and with it whether the player has been to it.
function Hints:offerAssist(entry)
  local current = self.byType[entry.ecoType]
  if current and current.held then
    return
  end
  if current and current.kind == 'assist' and current.targetId == entry.targetId then
    if not sameIds(current.builderIds, entry.builderIds) then
      current.builderIds = entry.builderIds
      self:changed()
    end
    return
  end
  local engine = self.engine
  local x, y, z = engine.GetUnitBasePosition(entry.targetId)
  if not x then
    return
  end
  local unitDefID = engine.GetUnitDefID(entry.targetId)
  self.byType[entry.ecoType] = {
    ecoType = entry.ecoType,
    kind = 'assist',
    targetId = entry.targetId,
    builderIds = entry.builderIds,
    unitDefID = unitDefID,
    label = self:labelOf(unitDefID),
    x = x,
    y = y,
    z = z,
    visited = false,
    held = false
  }
  self:changed()
end

-- plan: Assign.plan's entries. Per eco type the entry with the most builders is hinted; a type the
-- plan leaves out loses its unheld assist hint.
function Hints:assignPlan(plan)
  local best = {}
  for _, entry in ipairs(plan) do
    local current = best[entry.ecoType]
    if not current or #entry.builderIds > #current.builderIds then
      best[entry.ecoType] = entry
    end
  end
  for _, ecoType in ipairs(Defs.ECO_TYPES) do
    local current = self.byType[ecoType]
    if best[ecoType] then
      self:offerAssist(best[ecoType])
    elseif current and current.kind == 'assist' and not current.held then
      self.byType[ecoType] = nil
      self:changed()
    end
  end
  self:sort()
end

-- A placement round: the builder, the building and its spots {x, y, z, facing}.
function Hints:place(ecoType, builderId, unitDefID, _unitName, spots)
  self:offerPlace(ecoType, builderId, unitDefID, spots, false)
end

-- One building the player places, at its spot or anywhere else: the best family has no hole left.
function Hints:suggest(ecoType, builderId, unitDefID, _unitName, spots)
  self:offerPlace(ecoType, builderId, unitDefID, spots, true)
end

-- The player ordered a building of the def: a suggestion of its family is taken up, wherever it goes
-- and whichever faction's version it is.
function Hints:onBuildOrder(unitDefID)
  local unitDefs = self.context.unitDefs
  local ordered = unitDefs[unitDefID]
  if not ordered then
    return
  end
  local family = Defs.familyKey(ordered.name)
  for ecoType, hint in pairs(self.byType) do
    if hint.isSuggestion and Defs.familyKey(unitDefs[hint.unitDefID].name) == family then
      self.byType[ecoType] = nil
      self:changed()
    end
  end
  self:sort()
end

function Hints:offerPlace(ecoType, builderId, unitDefID, spots, isSuggestion)
  local current = self.byType[ecoType]
  if current and current.held then
    return
  end
  local first = spots[1]
  local frame = self.engine.GetGameFrame()
  local isSameRound = current and current.kind == 'place' and current.unitDefID == unitDefID and
    current.isSuggestion == isSuggestion and current.builderIds[1] == builderId and
    current.x == first.x and current.z == first.z
  if isSameRound then
    current.offeredFrame = frame
    if #current.spots ~= #spots then
      current.spots = spots
      self:changed()
    end
    return
  end
  self.byType[ecoType] = {
    ecoType = ecoType,
    kind = 'place',
    isSuggestion = isSuggestion,
    builderIds = {builderId},
    unitDefID = unitDefID,
    label = self:labelOf(unitDefID),
    spots = spots,
    facing = first.facing,
    x = first.x,
    y = first.y,
    z = first.z,
    offeredFrame = frame,
    visited = false,
    held = false
  }
  self:changed()
  self:sort()
end

-- Drops the hint's dead builders; false once none is left.
function Hints:keepLiveBuilders(hint)
  local engine = self.engine
  local alive = 0
  for _, builderId in ipairs(hint.builderIds) do
    if engine.GetUnitDefID(builderId) ~= nil then
      alive = alive + 1
    end
  end
  if alive == #hint.builderIds then
    return alive > 0
  end
  local live = {}
  for _, builderId in ipairs(hint.builderIds) do
    if engine.GetUnitDefID(builderId) ~= nil then
      live[#live + 1] = builderId
    end
  end
  hint.builderIds = live
  self:changed()
  return alive > 0
end

-- Whether the hint still asks for something: an assist until its target is finished or a builder
-- works on it; a place round until every spot is built on or queued, or for PLACE_HINT_FRAMES after
-- it was last offered unless the player is on it.
function Hints:isOpen(hint, frame)
  if not self:keepLiveBuilders(hint) then
    return false
  end
  local engine = self.engine
  if hint.kind == 'assist' then
    local build = select(5, engine.GetUnitHealth(hint.targetId))
    if not build or build >= 1 then
      return false
    end
    for _, builderId in ipairs(hint.builderIds) do
      if engine.GetUnitIsBuilding(builderId) == hint.targetId then
        return false
      end
    end
    return true
  end
  if not self:keepOpenSpots(hint) then
    return false
  end
  return hint.held or frame - hint.offeredFrame <= PLACE_HINT_FRAMES
end

-- Taken: a building stands on the spot, or the round's builder has the build queued there.
function Hints:isSpotTaken(hint, spot, queue)
  if self.engine.TestBuildOrder(hint.unitDefID, spot.x, spot.y, spot.z, spot.facing) == BUILD_SPOT_BLOCKED then
    return true
  end
  for _, command in ipairs(queue) do
    if
      command.id == -hint.unitDefID and math.abs(command.params[1] - spot.x) < SPOT_REACH and
        math.abs(command.params[3] - spot.z) < SPOT_REACH
     then
      return true
    end
  end
  return false
end

-- Drops the place round's taken spots, moving the hint to the first one left; false once none is.
function Hints:keepOpenSpots(hint)
  local queue = self.engine.GetUnitCommands(hint.builderIds[1], 20) or {}
  local open
  for i, spot in ipairs(hint.spots) do
    if self:isSpotTaken(hint, spot, queue) then
      if not open then
        open = {}
        for j = 1, i - 1 do
          open[j] = hint.spots[j]
        end
      end
    elseif open then
      open[#open + 1] = spot
    end
  end
  if not open then
    return true
  end
  if #open == 0 then
    return false
  end
  local first = open[1]
  hint.spots, hint.x, hint.y, hint.z, hint.facing = open, first.x, first.y, first.z, first.facing
  self:changed()
  return true
end

-- The player cannot act on the need's hint now: it is not listed for MUTE_FRAMES, or until the
-- need falls MUTE_NEED_DROP below need (its level now).
function Hints:mute(ecoType, need)
  self.muted[ecoType] = {untilFrame = self.engine.GetGameFrame() + MUTE_FRAMES, need = need or 0}
  local hint = self.byType[ecoType]
  if hint then
    hint.held = false
  end
  self:changed()
  self:sort()
end

function Hints:unmuteAll()
  self.muted = {}
  self:changed()
  self:sort()
end

-- Whether a muted need has a hint waiting.
function Hints:hasMuted()
  for ecoType in pairs(self.muted) do
    if self.byType[ecoType] then
      return true
    end
  end
  return false
end

function Hints:isListed(hint)
  for _, listed in ipairs(self.ordered) do
    if listed == hint then
      return true
    end
  end
  return false
end

-- Drops what is satisfied or stale, ends mutes that ran out, and orders the rest by need.
-- need: eco type -> 0..1.
function Hints:refresh(need)
  self.need = need
  local frame = self.engine.GetGameFrame()
  for ecoType, mute in pairs(self.muted) do
    if frame >= mute.untilFrame or mute.need - (need[ecoType] or 0) >= MUTE_NEED_DROP - 1e-6 then
      self.muted[ecoType] = nil
      self:changed()
    end
  end
  for ecoType, hint in pairs(self.byType) do
    if not self:isOpen(hint, frame) then
      self.byType[ecoType] = nil
      self:changed()
    end
  end
  self:sort()
end

-- The unmuted hints, most urgent first, ties in Defs.ECO_TYPES order; in place, so an unchanged
-- order costs nothing.
function Hints:sort()
  local ordered, previous, need = self.ordered, self.previous, self.need
  local previousCount = #ordered
  for i = 1, previousCount do
    previous[i] = ordered[i]
    ordered[i] = nil
  end
  for _, ecoType in ipairs(Defs.ECO_TYPES) do
    if self.byType[ecoType] and not self.muted[ecoType] then
      ordered[#ordered + 1] = self.byType[ecoType]
    end
  end
  for i = 2, #ordered do
    local hint, j = ordered[i], i - 1
    while j >= 1 and (need[ordered[j].ecoType] or 0) < (need[hint.ecoType] or 0) do
      ordered[j + 1] = ordered[j]
      j = j - 1
    end
    ordered[j + 1] = hint
  end
  local isSame = previousCount == #ordered
  for i = 1, previousCount do
    isSame = isSame and previous[i] == ordered[i]
    previous[i] = nil
  end
  if not isSame then
    self:changed()
  end
end

-- The player went to the hint: it stays as it is until satisfied or released.
function Hints:hold(hint)
  hint.held = true
  self:changed()
end

function Hints:releaseAll()
  for _, hint in pairs(self.byType) do
    hint.held = false
  end
  self:changed()
end

function Hints:clear()
  self.byType = {}
  self.muted = {}
  self:sort()
  self:changed()
end

return Hints
