-- luacheck: globals setmetatable
-- Takes the player to hints and back. A run starts with the first go: it saves the camera, mouse
-- and selection, which back restores however many hints were visited in between. Nothing here
-- gives an order; the player does, with the builders selected and the mouse on the target.

local Navigator = {}
Navigator.__index = Navigator

-- The command card follows a new selection only after an update or more, so a place hint's build
-- command is looked for on up to this many updates.
local ARM_TRIES = 10

-- engine: Spring.
function Navigator.new(engine)
  return setmetatable({engine = engine}, Navigator)
end

function Navigator:isRunning()
  return self.saved ~= nil
end

-- The hint this run went to last; nil outside a run.
function Navigator:lastGoneTo()
  return self.last
end

local function liveBuilders(engine, builderIds)
  local live = {}
  for _, builderId in ipairs(builderIds) do
    if engine.GetUnitDefID(builderId) ~= nil then
      live[#live + 1] = builderId
    end
  end
  return live
end

local function hasLiveBuilder(engine, hint)
  for _, builderId in ipairs(hint.builderIds) do
    if engine.GetUnitDefID(builderId) ~= nil then
      return true
    end
  end
  return false
end

-- The hint after the one last gone to in this run, wrapping round; hints whose builders are all gone
-- are passed over. nil when none is left.
function Navigator:nextOf(hints)
  local start = 0
  for i, hint in ipairs(hints) do
    if hint == self.last then
      start = i
    end
  end
  for step = 1, #hints do
    local hint = hints[(start + step - 1) % #hints + 1]
    if hasLiveBuilder(self.engine, hint) then
      return hint
    end
  end
end

-- Selects the hint's builders and centres the camera on it; the mouse follows on the next update,
-- once the camera has moved.
function Navigator:go(hint)
  local engine = self.engine
  if not self.saved then
    local mouseX, mouseY = engine.GetMouseState()
    self.saved = {camera = engine.GetCameraState(), mouseX = mouseX, mouseY = mouseY, selection = engine.GetSelectedUnits()}
  end
  engine.SelectUnitArray(liveBuilders(engine, hint.builderIds))
  engine.SetCameraTarget(hint.x, hint.y, hint.z, 0)
  hint.visited = true
  self.last = hint
  self.pending = hint
  self.isWarped = false
  self.armTries = hint.kind == 'place' and ARM_TRIES or 0
end

function Navigator:warpTo(hint)
  local screenX, screenY = self.engine.WorldToScreenCoords(hint.x, hint.y, hint.z)
  self.engine.WarpMouse(math.floor(screenX + 0.5), math.floor(screenY + 0.5))
end

-- Puts the mouse on the hint gone to, once the camera has moved there. For a place hint it then
-- arms the build command as soon as the selection's command card has it, putting the mouse back on
-- the spot, and gives up after ARM_TRIES updates when it never does.
function Navigator:update()
  local hint = self.pending
  if not hint then
    return
  end
  if not self.isWarped then
    self:warpTo(hint)
    self.isWarped = true
  end
  if self.armTries <= 0 then
    self.pending = nil
    return
  end
  self.armTries = self.armTries - 1
  local engine = self.engine
  local commandIndex = engine.GetCmdDescIndex(-hint.unitDefID)
  if commandIndex then
    engine.SetActiveCommand(commandIndex)
    engine.SetBuildFacing(hint.facing)
    self:warpTo(hint)
    self.pending = nil
  end
end

-- Restores what the run started from and ends it; false when no run is going.
function Navigator:back()
  local saved = self.saved
  if not saved then
    return false
  end
  local engine = self.engine
  engine.SetCameraState(saved.camera, 0)
  engine.WarpMouse(saved.mouseX, saved.mouseY)
  engine.SelectUnitArray(saved.selection)
  self.saved, self.last, self.pending = nil, nil, nil
  return true
end

return Navigator
