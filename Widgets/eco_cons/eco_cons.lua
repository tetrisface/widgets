-- luacheck: globals ECO_CONS_TEST IsInBuildRange
-- luacheck: no self

function widget:GetInfo()
  return {
    desc = 'Some snippets copied from gui_build_costs.lua by Milan Satala',
    author = 'tetrisface',
    version = '',
    date = 'feb, 2016',
    name = 'eco cons',
    license = '',
    layer = -99990,
    enabled = true
  }
end

-- todo make idle builders repair adjacent buildings (testing)
-- todo make idle builders guard adjacent active builders (limit distance to building)
-- todo make (eco?) builders rearrange queue for max build power assistance
-- todo make builders push back unnecessary eco types

-- The widget wires the modules to the engine: it samples the economy, runs the builder passes and
-- hands out batch orders. What is decided lives in include/: defs (unit-def knowledge), economy
-- (needs), pass (who builds what, stall forecast), queues (cleaned command queues), orders (giving
-- them), dispatch (one builder's turn), assign (batch assignment) and placement.
-- include() hands the module this widget's environment; BAR's sandbox runs a VFS.Include without
-- one in an empty environment.
local INCLUDE = 'Widgets/eco_cons/include/'
local Assign = include(INCLUDE .. 'assign.lua')
local Defs = include(INCLUDE .. 'defs.lua')
local Dispatch = include(INCLUDE .. 'dispatch.lua')
local Economy = include(INCLUDE .. 'economy.lua')
local Hints = include(INCLUDE .. 'hints.lua')
local Panel = include(INCLUDE .. 'hint_panel.lua')
local Navigator = include(INCLUDE .. 'navigator.lua')
local Numbers = include(INCLUDE .. 'numbers.lua')
local Orders = include(INCLUDE .. 'orders.lua')
local Pass = include(INCLUDE .. 'pass.lua')
local Placement = include(INCLUDE .. 'placement.lua')
local Queues = include(INCLUDE .. 'queues.lua')
local Roster = include(INCLUDE .. 'roster.lua')
local NewSetList = VFS.Include('common/SetList.lua').NewSetList
VFS.Include('LuaUI/Widgets/helpers.lua')

local GetTeamResources = Spring.GetTeamResources
local GetTeamUnits = Spring.GetTeamUnits
local GetUnitBasePosition = Spring.GetUnitBasePosition
local GetUnitBuildeeRadius = Spring.GetUnitBuildeeRadius
local GetUnitCommands = Spring.GetUnitCommands
local GetUnitDefID = Spring.GetUnitDefID
local GetUnitHealth = Spring.GetUnitHealth
local GetUnitRadius = Spring.GetUnitRadius
local interpolate = Numbers.interpolate

local RESOURCE_SAMPLE_INTERVAL = 30 -- frames between resource samples; matches engine TEAM_SLOWUPDATE_RATE
local FORWARDED_CLEANUP_INTERVAL = 100 -- frames between forwardedFromTargetIds purges
local BUILDER_RESCAN_INTERVAL = 300    -- frames between full builder roster rescans
local BATCH_ORDER_INTERVAL = 4         -- frames between batch orders
local MIN_ASSIGN_SECONDS = 1           -- a target its current builders finish sooner gets nobody else: the order would land on a finished unit
local RESPONSIVENESS_PRESETS = {1, 1.5, 2, 3, 4}
local HIGHLIGHT_OPTIONS = {duration = 25, radius = 2, heightCoefficient = 5}
local LEFT_BUTTON, RIGHT_BUTTON = 1, 3

local responsivenessSpeed = 1
local waitGameFramesDefault = 30
local frameStaggeringModuloMultiplier = 1
local gameFrameModulo = 1
local buildersJitterModulo = 1

local myTeamId = Spring.GetMyTeamID()
local defs, roster, queues, dispatch, placement, passContext
-- orders: what decisions go through, controlOrders or, in hint mode, hints
local orders, controlOrders, hints
local navigator -- takes the player to hints and back
local keyGo, keyBack -- Ctrl+W and Ctrl+E, taken only while there is something to go to or come back from
local hasOrderedSinceGo = false -- the player gave an order since the last hint gone to
-- the hint buttons, laid out again only when the hints or the view change
local panel = {buttons = {}, version = -1, isDirty = true, fontSize = 0, seconds = 0}
local forcedHintMode = false -- the developer toggle, for trying hint mode where orders are allowed
local eco = Economy.initial() -- the last resource sample, judged
local pass                    -- the last builder pass
local trendWindow
local forwardedFromTargetIds  -- targets a builder skipped ahead from, never skipped again
local selectedUnits = {}
local isUnitLogActive = false

-- Observer seam: an evaluator (eco_cons_eval.lua) installs a sink via WG.eco_cons to see every order given.
local decisionSink
local function emitDecision(kind, builderId, targetId)
  if decisionSink then
    decisionSink(kind, builderId, targetId)
  end
end

local function log(...)
  if isUnitLogActive then
    Spring.Echo(...)
  end
end

local function applyResponsivenessSpeed(speed)
  responsivenessSpeed = speed
  frameStaggeringModuloMultiplier = 1 / speed
  waitGameFramesDefault = math.max(2, math.floor(30 / speed))
end

local function isLogged(unitId)
  return isUnitLogActive and selectedUnits[unitId] == true
end

local function refreshSelectedUnits()
  selectedUnits = {}
  for _, unitId in ipairs(Spring.GetSelectedUnits()) do
    selectedUnits[unitId] = true
  end
end

local function setUnitLogActive(active)
  isUnitLogActive = active == true
  Spring.Echo('eco cons unit logging: ' .. (isUnitLogActive and 'enabled' or 'disabled'))
end

local function highlight(builderId, colour)
  local spotlight = WG['ObjectSpotlight']
  if spotlight and spotlight.addSpotlight then
    spotlight.addSpotlight('unit', 'me', builderId, colour, HIGHLIGHT_OPTIONS)
  end
end

-- A builder takes a new order only once its last one has had waitFrames to show.
local function allowOrder(builderId, frame, waitFrames)
  local builder = roster:get(builderId)
  return builder ~= nil and builder.lastOrder < frame - (waitFrames or waitGameFramesDefault)
end

local function throttle(builderId)
  local builder = roster:get(builderId)
  if builder then
    builder.lastOrder = Spring.GetGameFrame()
  end
end

-- A builder still under construction can take no order yet; UnitFinished adds it once it is done.
local function addBuilder(unitId, unitDefId)
  local _, _, _, _, build = GetUnitHealth(unitId)
  if build and build < 1 then
    return
  end
  roster:add(unitId, unitDefId, UnitDefs[unitDefId])
end

local function rescanBuilders()
  for _, unitId in ipairs(GetTeamUnits(myTeamId)) do
    addBuilder(unitId, GetUnitDefID(unitId))
  end
end

-- ============================================================
-- Economy sample
-- ============================================================
local function readConversion()
  return Economy.conversion(
    Spring.GetTeamRulesParam(myTeamId, 'mmLevel'),
    Spring.GetTeamRulesParam(myTeamId, 'mmUse'),
    Spring.GetTeamRulesParam(myTeamId, 'mmCapacity')
  )
end

local function readResources()
  return Economy.resource(GetTeamResources(myTeamId, 'metal')), Economy.resource(GetTeamResources(myTeamId, 'energy'))
end

local function sampleEconomy()
  local metal, energy = readResources()
  Economy.recordTrend(trendWindow, metal, energy)
  eco = Economy.sample({
    metal = metal,
    energy = energy,
    conversion = readConversion(),
    window = trendWindow,
    drains = pass:drains(),
    willMStall = pass.willMStall,
    willEStall = pass.willEStall
  })
  return eco
end

local function levelPercent(level)
  return math.floor(level * 100 + 0.5)
end

local function sendNudgedConversionLevel()
  local conversion = eco.conversion
  if not conversion or not conversion.available then return false end

  local target = Economy.nudgedConversionLevel(conversion, eco.metal.level, eco.energy.leaking)
  if not target then return false end

  local percent = levelPercent(target)
  if percent == levelPercent(conversion.level) then return false end

  Spring.SendLuaRulesMsg(string.format(string.char(137) .. '%i', percent))
  emitDecision(target > conversion.level and 'mm_up' or 'mm_down')
  return true
end

-- ============================================================
-- Batch assignment
-- ============================================================
-- Unfinished buildings of the type that their builders will not finish within MIN_ASSIGN_SECONDS.
local function assistCandidates(ecoType)
  local candidates = {}
  for _, unitId in ipairs(Spring.GetTeamUnitsByDefs(myTeamId, defs.ofType[ecoType])) do
    local build = select(5, GetUnitHealth(unitId))
    if build and build < 1 and pass:secondsLeft(unitId) >= MIN_ASSIGN_SECONDS then
      local x, _, z = GetUnitBasePosition(unitId)
      candidates[#candidates + 1] = {
        id = unitId,
        build = build,
        buildSpeed = 0,
        builderIds = {},
        alreadyBuilding = {},
        x = x,
        z = z,
        radius = GetUnitBuildeeRadius(unitId) or 0
      }
    end
  end
  return candidates
end

-- Every builder, with its position where it could take an order: idle or assisting, unselected and
-- not throttled.
local function builderSnapshots(frame)
  local snapshots = {}
  for _, builder in roster:iterate() do
    local queue = GetUnitCommands(builder.id, 3)
    local first = queue and queue[1]
    local busy = first ~= nil and (Queues.isBusyCommand(first) or first.id < 0)
    local snapshot = {
      builder = builder,
      busy = busy,
      targetDefID = builder.targetId and GetUnitDefID(builder.targetId)
    }
    if not busy and builder.targetId ~= builder.id and not selectedUnits[builder.id] and allowOrder(builder.id, frame) then
      local x, _, z = GetUnitBasePosition(builder.id)
      snapshot.x, snapshot.z = x, z
      snapshot.radius = GetUnitRadius(builder.id) or 0
      snapshot.isCandidate = x ~= nil and z ~= nil
    end
    snapshots[#snapshots + 1] = snapshot
  end
  return snapshots
end

local NO_PLAN = {}

local function logPlan(plan, frame)
  for _, order in ipairs(plan) do
    log(
      string.format(
        '%s batch %.2f builders %s/%s %s target %s',
        order.ecoType, order.share, #order.builderIds, order.total, table.tostring(order.builderIds), order.targetId
      ),
      UnitDefs[GetUnitDefID(order.targetId)].translatedHumanName,
      frame
    )
  end
end

-- Always hands over a plan, an empty one when nothing needs assisting, so stale hints go.
local function batchOrder(frame)
  local rankedNeeds = Assign.rankNeeds(eco.need, assistCandidates)
  local plan = #rankedNeeds > 0 and Assign.plan(rankedNeeds, builderSnapshots(frame)) or NO_PLAN
  if isUnitLogActive then
    logPlan(plan, frame)
  end
  orders:assignPlan(plan)
end

-- ============================================================
-- Builder pass
-- ============================================================
local function GameFrameModulo()
  local nBuilderUnitIds = roster:count()
  return math.max(
    1,
    math.floor(
      0.5 +
        ((nBuilderUnitIds > 200 and interpolate(nBuilderUnitIds, 201, 300, 40, 90) or
          nBuilderUnitIds > 100 and interpolate(nBuilderUnitIds, 101, 200, 21, 40) or
          nBuilderUnitIds > 50 and interpolate(nBuilderUnitIds, 51, 100, 11, 20) or
          nBuilderUnitIds > 15 and interpolate(nBuilderUnitIds, 15, 50, 2, 15) or
          1) *
          frameStaggeringModuloMultiplier)
    )
  )
end

local function BuildersJitterModulo()
  local nBuilderUnitIds = roster:count()
  local modulo =
    (nBuilderUnitIds > 200 and interpolate(nBuilderUnitIds, 200, 350, 5, 8) or
    nBuilderUnitIds > 100 and interpolate(nBuilderUnitIds, 100, 200, 3, 5) or
    nBuilderUnitIds > 30 and interpolate(nBuilderUnitIds, 30, 100, 2, 3) or
    1)
  modulo = math.floor(0.5 + (modulo * frameStaggeringModuloMultiplier))
  return modulo > 1 and math.random(modulo - 1, modulo + 1) or 1
end

local function beginPass()
  queues:beginPass()
  pass = Pass.read(Spring, passContext)
  return pass
end

-- BAR replaces every GiveOrder* of a user widget that may not control units with one that raises.
local function isHintMode()
  return forcedHintMode or widget.canControlUnits == false
end

local function runPass(frame)
  beginPass()
  refreshSelectedUnits()
  if frame % BATCH_ORDER_INTERVAL == 0 then
    batchOrder(frame)
  end
  -- in either mode: placement's suggestions are hints too
  hints:refresh(eco.need)
  if isHintMode() then
    queues:endPass()
    return
  end
  local halfTurnSeconds = ((gameFrameModulo * buildersJitterModulo) / 30) / 2
  for index, builder in roster:iterate() do
    -- Debug mode deliberately opts selected builders into processing so
    -- per-selected-unit diagnostics can observe the real decision path.
    if
      index % buildersJitterModulo == 0 and (not selectedUnits[builder.id] or isUnitLogActive) and
        allowOrder(builder.id, frame)
     then
      dispatch:run(builder, frame, eco, pass, halfTurnSeconds)
    end
  end
  queues:endPass()
end

local function forgetFinishedSkips()
  -- backwards: a removal swaps in the last entry, which is already visited
  for i = forwardedFromTargetIds.count, 1, -1 do
    local targetId = forwardedFromTargetIds.list[i]
    local _, _, _, _, build = GetUnitHealth(targetId)
    if build == nil or build == 1 then
      forwardedFromTargetIds:Remove(targetId)
    end
  end
end

-- Decisions go to the orders, or in hint mode to the hints; placement is built around the one in use.
local function applyMode()
  if isHintMode() then
    orders = hints
  else
    orders = controlOrders
    navigator:back()
    hints:clear()
  end
  placement = Placement.new(Spring, {
    teamId = myTeamId,
    unitDefs = UnitDefs,
    game = Game,
    defs = defs,
    roster = roster,
    orders = orders,
    suggest = function(...) hints:suggest(...) end,
    report = emitDecision,
    isSelected = function(unitId) return selectedUnits[unitId] == true end,
    allowOrder = allowOrder,
    echo = function(message) Spring.Echo(message) end
  })
end

-- The hint stays as it is while the player acts on it. False without a hint, leaving the key to
-- other binds.
local function goToHint(hint)
  if not hint then
    return false
  end
  hints:hold(hint)
  navigator:go(hint)
  hasOrderedSinceGo = false
  return true
end

local function muteHint(hint)
  hints:mute(hint.ecoType, eco.need[hint.ecoType])
end

-- Ctrl+W again with no order given since the last one means "not now": that hint is muted and the
-- next one gone to. With every hint muted, Ctrl+W brings them all back.
local function goToNextHint()
  hints:refresh(eco.need)
  local skipped = navigator:isRunning() and navigator:lastGoneTo()
  if skipped and not hasOrderedSinceGo and hints:isListed(skipped) then
    muteHint(skipped)
  end
  if #hints:list() == 0 and hints:hasMuted() then
    hints:unmuteAll()
  end
  return goToHint(navigator:nextOf(hints:list()))
end

local function toggleHintMode()
  forcedHintMode = not forcedHintMode
  applyMode()
  Spring.Echo('eco cons hint mode: ' .. (isHintMode() and 'on' or 'off'))
end

-- ============================================================
-- Widget callbacks
-- ============================================================
function widget:Initialize()
  if Spring.GetSpectatingState() or Spring.IsReplay() then
    widgetHandler:RemoveWidget()
    return
  end

  myTeamId = Spring.GetMyTeamID()
  defs = Defs.build(UnitDefs, Game, WeaponDefNames)
  roster = Roster.new(NewSetList)
  forwardedFromTargetIds = NewSetList()
  trendWindow = Economy.newTrendWindow()
  eco = Economy.initial()
  queues = Queues.new(Spring, {
    teamId = myTeamId,
    unitDefs = UnitDefs,
    defs = defs,
    roster = roster,
    newSetList = NewSetList,
    isInBuildRange = IsInBuildRange,
    report = emitDecision,
    giveRemovals = function(builderId, removals) orders:removeStale(builderId, removals) end,
    onLost = function(builderId) roster:remove(builderId) end
  })
  controlOrders = Orders.new(Spring, {
    dropQueue = function(builderId) queues:drop(builderId) end,
    throttle = throttle,
    highlight = highlight,
    retarget = function(builderId, targetId) roster:get(builderId).targetId = targetId end,
    report = emitDecision
  })
  hints = Hints.new(Spring, {unitDefs = UnitDefs})
  navigator = Navigator.new(Spring)
  keyGo, keyBack = Spring.GetKeyCode('w'), Spring.GetKeyCode('e')
  panel.language = Spring.GetConfigString('language', 'en')
  panel.viewSizeX, panel.viewSizeY = Spring.GetViewGeometry()
  panel.isDirty = true
  dispatch = Dispatch.new(Spring, {
    teamId = myTeamId,
    unitDefs = UnitDefs,
    maxUnits = Game.maxUnits,
    defs = defs,
    queues = queues,
    orders = controlOrders,
    forwarded = forwardedFromTargetIds,
    isInBuildRange = IsInBuildRange,
    allowOrder = allowOrder,
    isLogged = isLogged,
    log = log
  })
  passContext = {teamId = myTeamId, unitDefs = UnitDefs, roster = roster}
  pass = Pass.new(Spring, passContext, {}, 0)
  applyMode()
  rescanBuilders()
  widgetHandler:AddAction('eco_cons_hint_mode', toggleHintMode, nil, 't')

  WG['eco_cons'] = {
    getResponsivenessSpeed = function() return responsivenessSpeed end,
    setResponsivenessSpeed = function(value)
      applyResponsivenessSpeed(math.max(0.25, math.min(4, value)))
    end,
    setDecisionSink = function(sink) decisionSink = sink end,
    ecoTypeOf = function(unitDefID) return defs.ecoType[unitDefID] end,
    getDecisionState = function()
      return {
        powerNeed = eco.need.power,
        energyNeed = eco.need.energy,
        mMMNeed = eco.need.mMM,
        isMetalStalling = eco.metal.stalling,
        isEnergyStalling = eco.energy.stalling,
        isMetalLeaking = eco.metal.leaking,
        isEnergyLeaking = eco.energy.leaking,
        anyBuildWillMStall = pass.willMStall,
        anyBuildWillEStall = pass.willEStall
      }
    end
  }
end

function widget:UnitFinished(unitID, unitDefID, unitTeam)
  if unitTeam == myTeamId then
    addBuilder(unitID, unitDefID)
  end
end

function widget:UnitDestroyed(unitID, _unitDefID, unitTeam)
  if unitTeam == myTeamId then
    roster:remove(unitID)
  end
end

function widget:UnitGiven(unitID, unitDefID, unitTeam, oldTeam)
  widget:UnitFinished(unitID, unitDefID, unitTeam)
  widget:UnitDestroyed(unitID, nil, oldTeam)
end

function widget:UnitTaken(unitID, unitDefID, unitTeam, oldTeam)
  widget:UnitFinished(unitID, unitDefID, unitTeam)
  widget:UnitDestroyed(unitID, nil, oldTeam)
end

function widget:GameFrame(gameFrame)
  if gameFrame % RESOURCE_SAMPLE_INTERVAL == 0 then
    sampleEconomy()
    sendNudgedConversionLevel()
    placement:run(gameFrame, eco, pass)
  end

  gameFrameModulo = GameFrameModulo()
  if gameFrame % gameFrameModulo == 0 then
    buildersJitterModulo = BuildersJitterModulo()
    runPass(gameFrame)
  end

  if gameFrame % FORWARDED_CLEANUP_INTERVAL == 0 then
    forgetFinishedSkips()
  end

  if gameFrame % BUILDER_RESCAN_INTERVAL == 0 then
    rescanBuilders()
  end
end

function widget:KeyPress(key, mods, _isRepeat)
  if key == KEYSYMS.L and mods['ctrl'] then
    setUnitLogActive(not isUnitLogActive)
    return true
  end
  if key == KEYSYMS.T and mods['ctrl'] and mods['shift'] then
    local currentIndex = 1
    for i, preset in ipairs(RESPONSIVENESS_PRESETS) do
      if preset == responsivenessSpeed then
        currentIndex = i
        break
      end
    end
    local nextIndex = (currentIndex % #RESPONSIVENESS_PRESETS) + 1
    applyResponsivenessSpeed(RESPONSIVENESS_PRESETS[nextIndex])
    Spring.Echo('eco cons responsiveness: ' .. responsivenessSpeed .. 'x')
    return true
  end
  if not mods['ctrl'] or mods['alt'] then
    return false
  end
  if key == keyGo then
    return goToNextHint()
  end
  if key == keyBack and navigator:isRunning() then
    navigator:back()
    hints:releaseAll()
    return true
  end
  return false
end

function widget:Update(deltaSeconds)
  panel.seconds = panel.seconds + (deltaSeconds or 0)
  navigator:update()
end

local function measureText(text)
  if panel.font then
    return panel.font:GetTextWidth(text) * panel.fontSize
  end
  return #text * panel.fontSize * 0.5
end

-- The minimap can be resized or minimized while buttons show; the layout follows it.
local function panelButtons()
  local minimapLeft, _, minimapWidth, _, minimapMinimized = Spring.GetMiniMapGeometry()
  local minimapRight = minimapMinimized and 0 or minimapLeft + minimapWidth
  if minimapRight ~= panel.minimapRight then
    panel.minimapRight, panel.isDirty = minimapRight, true
  end
  if hints:version() == panel.version and not panel.isDirty then
    return panel.buttons
  end
  if not panel.font then
    panel.font = (WG.fonts and WG.fonts.getFont(2)) or (gl and gl.LoadFont and gl.LoadFont('FreeSansBold.otf', 24, 6, 2))
  end
  local position = WG.topbar and WG.topbar.GetPosition and WG.topbar.GetPosition()
  local topbar = position and {
    position = position,
    skew = WG.topbar.GetSkewConfig and WG.topbar.GetSkewConfig(),
    elementMargin = WG.FlowUI and WG.FlowUI.elementMargin
  }
  local area = Panel.area(panel.viewSizeX, panel.viewSizeY, topbar, {Spring.GetMiniMapGeometry()})
  panel.fontSize = Panel.fontSize(area)
  panel.buttons = Panel.layout(hints:list(), area, measureText, panel.language)
  panel.version, panel.isDirty = hints:version(), false
  return panel.buttons
end

function widget:ViewResize(viewSizeX, viewSizeY)
  panel.viewSizeX, panel.viewSizeY, panel.isDirty = viewSizeX, viewSizeY, true
end

function widget:IsAbove(x, y)
  return #hints:list() > 0 and Panel.hit(panelButtons(), x, y) ~= nil
end

-- A click on a button is the button's, even when its hint turns out to be over.
-- Left-click goes to the button's hint, right-click mutes it. A click on a button is the button's,
-- even when its hint turns out to be over.
function widget:MousePress(x, y, button)
  if (button ~= LEFT_BUTTON and button ~= RIGHT_BUTTON) or #hints:list() == 0 then
    return false
  end
  local hint = Panel.hit(panelButtons(), x, y)
  if not hint then
    return false
  end
  hints:refresh(eco.need)
  if hints:isListed(hint) then
    if button == RIGHT_BUTTON then
      muteHint(hint)
    else
      goToHint(hint)
    end
  end
  return true
end

-- Any order the player gives counts as acting on the hint gone to; a build order takes up a
-- suggestion of its family.
function widget:CommandNotify(cmdID)
  hasOrderedSinceGo = true
  if cmdID < 0 then
    hints:onBuildOrder(-cmdID)
  end
  return false
end

function widget:DrawScreen()
  if #hints:list() > 0 then
    Panel.draw(gl, GL, panelButtons(), panel.seconds, panel.font, panel.fontSize)
  end
end

local function footprintOf(unitDefID, facing)
  return Placement.halfExtents(UnitDefs[unitDefID], facing)
end

function widget:DrawWorld()
  if #hints:list() > 0 then
    Panel.drawSpots(gl, GL, hints:list(), footprintOf, Spring.GetGroundHeight)
  end
end

-- A player who becomes a spectator (resigned, or the team died) has no builders to direct.
function widget:PlayerChanged()
  if Spring.GetSpectatingState() then
    widgetHandler:RemoveWidget()
  end
end

function widget:Shutdown()
  widgetHandler:RemoveAction('eco_cons_hint_mode')
  WG['eco_cons'] = nil
end

function widget:GetConfigData()
  return { responsivenessSpeed = responsivenessSpeed }
end

function widget:SetConfigData(data)
  if data.responsivenessSpeed then
    applyResponsivenessSpeed(data.responsivenessSpeed)
  end
end

if ECO_CONS_TEST then
  -- the engine's current resources with the given needs, as a placement round reads them; the
  -- trend window is left alone
  local function currentEconomy(need)
    local metal, energy = readResources()
    return {metal = metal, energy = energy, conversion = readConversion(), need = need}
  end

  return {
    roster = function() return roster end,
    queues = function() return queues end,
    pass = function() return pass end,
    hints = function() return hints end,
    panelButtons = panelButtons,
    rescanBuilders = rescanBuilders,
    setResponsivenessSpeed = applyResponsivenessSpeed,
    gameFrameModulo = GameFrameModulo,
    refreshSelectedUnits = refreshSelectedUnits,
    isSelected = function(unitId) return selectedUnits[unitId] == true end,
    setUnitLogActive = setUnitLogActive,
    isLogged = isLogged,
    highlight = highlight,
    readConversion = readConversion,
    sample = sampleEconomy,
    sendNudgedConversionLevel = sendNudgedConversionLevel,
    beginPass = beginPass,
    setPass = function(targetBuildSpeed, total)
      pass = Pass.new(Spring, passContext, targetBuildSpeed, total)
      return pass
    end,
    buildPowerShortfall = function()
      local current = currentEconomy()
      return Economy.buildPowerShortfall(current.metal, current.energy, pass:drains())
    end,
    batchSize = function(ecoType, unitDef)
      return placement:batchSize(ecoType, unitDef, currentEconomy(), pass:drains())
    end,
    placeForNeeds = function(frame, need) placement:forNeeds(frame, currentEconomy(need), pass) end,
    runPlacement = function(frame, need) placement:run(frame, currentEconomy(need), pass) end,
    rankNeeds = function(need) return Assign.rankNeeds(need, assistCandidates) end,
    assistCandidates = assistCandidates,
    builderSnapshots = builderSnapshots,
    scanAround = function(builder)
      local tick = {builder = builder}
      dispatch:scanAround(tick)
      return tick
    end
  }
end
