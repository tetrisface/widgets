-- luacheck: globals pcall coroutine next
-- luacheck: no self
function widget:GetInfo()
	return {
		name = 'Chain Explosions',
		desc = 'Shows which buildings die in a death-explosion chain, verdicts a placement before the click and warns when an ally plans a building that dooms yours. Colour, shape and digits only.',
		author = 'tetrisface',
		date = '2026',
		license = 'GNU GPL, v2 or later',
		layer = -99989,
		enabled = true,
		depends = { 'gl4' },
	}
end

local Config = {
	majorCost = 3000,
	hoverDwellSeconds = 0.15,
	beaconSeconds = 30,
	seenSeconds = 2,
	shareSeconds = 60,
	workBudgetMs = 1,
	placementBudgetMs = 2,
	liveRefreshSeconds = 1,
	overview = false,
}

local INCLUDE = 'LuaUI/Widgets/gui_chain_explosions/include/'
local Defs = VFS.Include(INCLUDE .. 'defs.lua')
local Graph = VFS.Include(INCLUDE .. 'graph.lua')
local Cascade = VFS.Include(INCLUDE .. 'cascade.lua')
local Placement = VFS.Include(INCLUDE .. 'placement.lua')
local QueueFeed = VFS.Include(INCLUDE .. 'queue_feed.lua')
local Notify = VFS.Include(INCLUDE .. 'notify.lua')
local Render = VFS.Include(INCLUDE .. 'render_gl4.lua')
local minimapLoaded, minimapUtils = pcall(VFS.Include, 'luaui/Include/minimap_utils.lua')
if not minimapLoaded then
	minimapUtils = nil
end

local KIND, COLOUR = Render.KIND, Render.COLOUR
local REACH_COLOUR = { 1, 1, 1, 0.6 }
local VERDICT = {
	red = { colour = COLOUR.red, pulse = 2 },
	orange = { colour = COLOUR.orange, pulse = 1 },
	yellow = { colour = COLOUR.yellow, pulse = 0.5 },
	teal = { colour = COLOUR.teal, pulse = 0 },
}
local ACTIONS = { 'chain_explosions_overview', 'chain_explosions_jump', 'chain_explosions_share', 'chain_explosions_debug' }
local SCAN_BATCH = 8
local OVERVIEW_BATCH = 8
local DEBUG_ECHO_SECONDS = 5
local MINIMAP_RING_RADIUS = 160

local myTeam, myAllyTeam

local state = {
	startTimer = nil,
	scanned = false,
	scanCo = nil,
	pending = {},
	pendingSet = {},
	pendingResume = {},
	placement = { cell = nil, result = nil, ghost = nil },
	cache = { version = nil, results = {} },
	hover = { key = nil, since = 0 },
	selection = {},
	selectionVersion = 0,
	seedView = { hover = nil, selection = nil, epoch = nil },
	seedResult = nil,
	overview = { version = nil, counts = {} },
	overviewCo = nil,
	overviewVersion = nil,
	shared = nil,
	sweep = { keys = {}, index = 1 },
	epoch = 0,
	seen = { version = nil, topologyVersion = nil, at = 0 },
	dirty = false,
	debug = false,
	debugTimer = 0,
	stats = { placementMs = 0, workerMs = 0 },
}
widget._state = state
widget._config = Config

local function now()
	return Spring.DiffTimers(Spring.GetTimer(), state.startTimer)
end

local function markDirty()
	state.dirty = true
end

-- Derived state (placement cache and memo, seed view, overview) is keyed on
-- an epoch rather than the graph version. Structural changes advance it at
-- once; live changes (health, armour facing) at most once per
-- liveRefreshSeconds, so a base under fire does not recompute every frame.
local function advanceEpoch()
	local graph, seen = state.graph, state.seen
	if graph.version == seen.version then
		return
	end
	local structural = graph.topologyVersion ~= seen.topologyVersion
	local t = now()
	if not structural and t - seen.at < Config.liveRefreshSeconds then
		return
	end
	state.seen = { version = graph.version, topologyVersion = graph.topologyVersion, at = t }
	state.epoch = state.epoch + 1
end

local function isAllied(team)
	return team ~= nil and Spring.GetTeamAllyTeamID(team) == myAllyTeam
end

local engine = {
	unitDefID = function(unitID) return Spring.GetUnitDefID(unitID) end,
	unitTeam = function(unitID) return Spring.GetUnitTeam(unitID) end,
	unitPosition = function(unitID) return Spring.GetUnitPosition(unitID, true) end,
	unitHealth = function(unitID)
		local health, maxHealth, _, _, buildProgress = Spring.GetUnitHealth(unitID)
		return health, maxHealth, buildProgress
	end,
	unitColVol = function(unitID) return Spring.GetUnitCollisionVolumeData(unitID) end,
	unitBuildFacing = function(unitID) return Spring.GetUnitBuildFacing(unitID) end,
	unitArmored = function(unitID) return Spring.GetUnitArmored(unitID) end,
	unitFlanking = function(unitID)
		local mode, _, flankMin, flankMax, dx, dy, dz = Spring.GetUnitFlanking(unitID)
		if mode == nil then
			return nil
		end
		return mode, dx, dy, dz, flankMin, flankMax
	end,
	isAlliedTeam = isAllied,
}

local output = {
	playSound = function() Spring.PlaySoundFile('beep4', 0.6, 'ui') end,
	markerPoint = function(x, y, z, text) Spring.MarkerAddPoint(x, y, z, text, false) end,
	markerLine = function(x1, y1, z1, x2, y2, z2) Spring.MarkerAddLine(x1, y1, z1, x2, y2, z2, false) end,
	markerErase = function(x, y, z) Spring.MarkerErasePosition(x, y, z) end,
	cameraTarget = function(x, y, z) Spring.SetCameraTarget(x, y, z, 0.5) end,
}

-- notifications ------------------------------------------------------------

local function queueNotify(key)
	if state.pendingSet[key] then
		return
	end
	state.pendingSet[key] = true
	state.pending[#state.pending + 1] = key
end

local function clearPending(key)
	state.pendingSet[key] = nil
	state.pendingResume[key] = nil
end

local function nextPending()
	while #state.pending > 0 do
		local key = table.remove(state.pending, 1)
		if state.pendingSet[key] then
			state.pendingSet[key] = nil
			return key
		end
	end
	return nil
end

local function workerExhausted()
	return Spring.DiffTimers(Spring.GetTimer(), state.workerStart, true) >= Config.workBudgetMs
end

local function evaluatePending(key)
	local node = state.graph.nodes[key]
	local resume = state.pendingResume[key]
	state.pendingResume[key] = nil
	if not node or node.team == myTeam then
		return
	end
	local result
	if resume then
		result = resume(workerExhausted)
	else
		result = state.evaluator:evaluateNode(key, workerExhausted)
	end
	if result and result.partial then
		state.pendingResume[key] = result.resume
		queueNotify(key)
		return
	end
	local decision = result and state.notifier:decide(node, result, state.graph.nodes)
	if not decision then
		return
	end
	state.notifier:raise(decision, now())
	output.playSound()
	markDirty()
end

local function dropNode(key)
	state.graph:remove(key)
	state.notifier:retract(key)
	clearPending(key)
	markDirty()
end

-- A queued order became a unit: the node, a pending evaluation and any beacon
-- follow it under the unit's key. Works in either callin order (ours or the
-- Builder Queue API's first).
local function promoteQueued(queuedKey, unitID)
	local wasPending = state.pendingSet[queuedKey]
	clearPending(queuedKey)
	if state.graph:has(unitID) then
		state.graph:remove(queuedKey)
	else
		state.graph:promote(queuedKey, unitID)
	end
	state.notifier:rekey(queuedKey, unitID)
	if wasPending then
		queueNotify(unitID)
	end
	markDirty()
end

local feedHandlers = {
	added = function(key, defID, team, x, y, z, facing)
		local node = state.graph:addQueued(key, defID, team, x, y, z, facing)
		if not node then
			return
		end
		markDirty()
		if state.scanned and team ~= myTeam then
			queueNotify(key)
		end
	end,
	removed = function(key)
		if state.graph:has(key) then
			dropNode(key)
		end
	end,
	created = function(key, unitID)
		if state.graph:has(key) then
			promoteQueued(key, unitID)
		end
	end,
}

-- budgeted worker ------------------------------------------------------------

local function scanAllUnits()
	local all = Spring.GetAllUnits()
	for i = 1, #all do
		local unitID = all[i]
		local _, _, _, _, progress = Spring.GetUnitHealth(unitID)
		local node = state.graph:addUnit(unitID, (progress or 1) >= 1)
		if node then
			node.fresh = false
		end
		if i % SCAN_BATCH == 0 then
			coroutine.yield()
		end
	end
	state.feed:replay()
	state.scanned = true
	markDirty()
end

local function overviewPass()
	local keys = {}
	for key, node in pairs(state.graph.nodes) do
		if node.state == 'finished' and node.explosion then
			keys[#keys + 1] = key
		end
	end
	local counts = {}
	for i, key in ipairs(keys) do
		if state.graph:has(key) then
			local n = 0
			for _ in pairs(Cascade.run(state.graph, { [key] = true }, 'now', 'certain')) do
				n = n + 1
			end
			counts[key] = n
		end
		if i % OVERVIEW_BATCH == 0 then
			coroutine.yield()
		end
	end
	state.overview.counts = counts
	markDirty()
end

local function resume(co)
	local ok, err = coroutine.resume(co)
	if not ok then
		Spring.Echo('Chain explosions: ' .. tostring(err))
	end
	return coroutine.status(co) == 'dead'
end

local function stepOverview()
	if not Config.overview or state.overview.version == state.epoch then
		return false
	end
	if not state.overviewCo then
		state.overviewVersion = state.epoch
		state.overviewCo = coroutine.create(overviewPass)
	end
	if resume(state.overviewCo) then
		state.overviewCo = nil
		state.overview.version = state.overviewVersion
	end
	return true
end

local function stepWorker()
	if state.scanCo then
		if resume(state.scanCo) then
			state.scanCo = nil
		end
		return true
	end
	local key = nextPending()
	if key then
		evaluatePending(key)
		return true
	end
	return stepOverview()
end

local function runWorker()
	state.workerStart = Spring.GetTimer()
	repeat
		local worked = stepWorker()
	until not worked or workerExhausted()
	state.stats.workerMs = Spring.DiffTimers(Spring.GetTimer(), state.workerStart, true)
end

-- placement ------------------------------------------------------------------

local function clearPlacement()
	if state.placement.result then
		state.placement = { cell = nil, result = nil, ghost = nil }
		markDirty()
	end
end

local function activeBuildDef()
	local _, cmdID = Spring.GetActiveCommand()
	if not cmdID or cmdID >= 0 then
		return nil
	end
	local defID = -cmdID
	if not state.defs:get(defID) then
		return nil
	end
	return defID
end

local function cachedEvaluation(cell, defID, bx, by, bz, facing)
	if state.cache.version ~= state.epoch then
		state.cache = { version = state.epoch, results = {} }
	end
	local cached = state.cache.results[cell]
	if cached then
		return cached
	end
	local t0 = Spring.GetTimer()
	local function budgetSpent()
		return Spring.DiffTimers(Spring.GetTimer(), t0, true) >= Config.placementBudgetMs
	end
	local current = state.placement
	local ghost, result
	if current.cell == cell and current.result and current.result.resume then
		ghost = current.ghost
		result = current.result.resume(budgetSpent)
	else
		ghost = state.graph:ghost(defID, bx, by, bz, facing, myTeam)
		result = state.evaluator:evaluate(ghost, budgetSpent)
	end
	cached = { result = result, ghost = ghost }
	state.stats.placementMs = Spring.DiffTimers(Spring.GetTimer(), t0, true)
	-- a partial verdict is shown but not cached, so the next Update continues it from the memo
	if not cached.result.partial then
		state.cache.results[cell] = cached
	end
	return cached
end

local function updatePlacement()
	local defID = activeBuildDef()
	if not defID then
		clearPlacement()
		return
	end
	local mx, my = Spring.GetMouseState()
	local _, pos = Spring.TraceScreenRay(mx, my, true)
	if not pos then
		clearPlacement()
		return
	end
	local facing = Spring.GetBuildFacing() or 0
	local bx, by, bz = Spring.Pos2BuildPos(defID, pos[1], pos[2], pos[3], facing)
	local cell = defID .. ':' .. bx .. ':' .. bz .. ':' .. facing
	local cached = cachedEvaluation(cell, defID, bx, by, bz, facing)
	if state.placement.result ~= cached.result then
		state.placement = { cell = cell, result = cached.result, ghost = cached.ghost }
		markDirty()
	end
end

-- seed view ------------------------------------------------------------------

local function seedCascades(seeds)
	local nodes = state.graph.nodes
	local mode = 'now'
	for key in pairs(seeds) do
		if nodes[key].state ~= 'finished' then
			mode = 'planned'
		end
	end
	local certain = Cascade.run(state.graph, seeds, mode, 'certain')
	local possible = Cascade.run(state.graph, seeds, mode, 'possible')
	local certainList, possibleList = {}, {}
	for key in pairs(certain) do
		certainList[#certainList + 1] = key
	end
	for key in pairs(possible) do
		if not certain[key] then
			possibleList[#possibleList + 1] = key
		end
	end
	return { seeds = seeds, certain = certainList, possible = possibleList, certainCount = #certainList, possibleCount = #possibleList }
end

local function hoveredKey()
	if state.placement.result then
		return nil
	end
	local mx, my = Spring.GetMouseState()
	local kind, data = Spring.TraceScreenRay(mx, my)
	if kind == 'unit' and state.graph:has(data) then
		return data
	end
	return nil
end

-- The hovered node once the cursor has dwelt on it, or nil.
local function armedHover(dt)
	local key = hoveredKey()
	if key ~= state.hover.key then
		state.hover.key = key
		state.hover.since = 0
	end
	state.hover.since = state.hover.since + dt
	if key and state.hover.since >= Config.hoverDwellSeconds then
		return key
	end
	return nil
end

-- Recomputed only when one of its inputs changes: the armed hover, the
-- selection (SelectionChanged, which the handler fires from its own diff)
-- or the epoch.
local function updateSeeds(dt)
	local hover, view = armedHover(dt), state.seedView
	if hover == view.hover and state.selectionVersion == view.selection and state.epoch == view.epoch then
		return
	end
	state.seedView = { hover = hover, selection = state.selectionVersion, epoch = state.epoch }
	local seeds = {}
	if hover then
		seeds[hover] = true
	end
	for _, unitID in ipairs(state.selection) do
		if state.graph:has(unitID) then
			seeds[unitID] = true
		end
	end
	local result = next(seeds) and seedCascades(seeds) or nil
	if result == nil and state.seedResult == nil then
		return
	end
	state.seedResult = result
	markDirty()
end

-- beacons and sharing --------------------------------------------------------

local function isOnScreen(x, y, z)
	local sx, sy, sz = Spring.WorldToScreenCoords(x, y, z)
	if not sx or not sz or sz < 0 or sz > 1 then
		return false
	end
	local vsx, vsy = Spring.GetViewGeometry()
	return sx >= 0 and sx <= vsx and sy >= 0 and sy <= vsy
end

local function eraseShared()
	if not state.shared then
		return
	end
	for _, intent in ipairs(state.notifier:eraseIntents(state.shared.intents)) do
		output.markerErase(intent.x, intent.y, intent.z)
	end
	state.shared = nil
end

local function updateBeacons(dt)
	local before = #state.notifier:beacons()
	state.notifier:tick(now(), dt, isOnScreen)
	if #state.notifier:beacons() ~= before then
		markDirty()
	end
	if state.shared and now() - state.shared.at >= Config.shareSeconds then
		eraseShared()
	end
end

local function shareNewest()
	if state.shared then
		eraseShared()
		return true
	end
	local beacon = state.notifier:newest()
	if not beacon then
		return true
	end
	local intents = state.notifier:shareIntents(beacon, state.graph.nodes)
	for _, intent in ipairs(intents) do
		if intent.kind == 'point' then
			output.markerPoint(intent.x, intent.y, intent.z, intent.text)
		else
			output.markerLine(intent.x1, intent.y1, intent.z1, intent.x2, intent.y2, intent.z2)
		end
	end
	state.shared = { intents = intents, at = now() }
	return true
end

local function jumpToNewest()
	local beacon = state.notifier:newest()
	if beacon then
		output.cameraTarget(beacon.decision.x, beacon.decision.y, beacon.decision.z)
	end
	return true
end

local function toggleOverview()
	Config.overview = not Config.overview
	state.overview.version = nil
	markDirty()
	return true
end

local function toggleDebug()
	state.debug = not state.debug
	return true
end

local function debugEcho(dt)
	if not state.debug then
		return
	end
	state.debugTimer = state.debugTimer + dt
	if state.debugTimer < DEBUG_ECHO_SECONDS then
		return
	end
	state.debugTimer = 0
	Spring.Echo(string.format('Chain explosions: placement %.2f ms, worker %.2f ms, nodes %d', state.stats.placementMs, state.stats.workerMs, #state.sweep.keys))
end

-- instances ------------------------------------------------------------------

local function addRing(buffer, x, y, z, radius, kind, colour, pulse)
	buffer:add(x, y, z, radius, colour, kind, pulse, 0)
end

local function addVictims(buffer, certainKeys, possibleKeys, pulse)
	local nodes = state.graph.nodes
	for _, key in ipairs(certainKeys) do
		local node = nodes[key]
		if node then
			addRing(buffer, node.x, node.y, node.z, node.footRadius, KIND.solid, COLOUR.red, pulse)
		end
	end
	for _, key in ipairs(possibleKeys) do
		local node = nodes[key]
		if node then
			addRing(buffer, node.x, node.y, node.z, node.footRadius, KIND.hollow, COLOUR.red, pulse)
		end
	end
end

local function addPlacement(buffer)
	local placement = state.placement
	if not placement.result then
		return
	end
	addVictims(buffer, placement.result.certain, placement.result.possible, 2)
	local ghost = placement.ghost
	if ghost.explosion then
		addRing(buffer, ghost.x, ghost.y, ghost.z, ghost.explosion.R, KIND.reach, REACH_COLOUR, 0)
	end
	local verdict = VERDICT[placement.result.verdict]
	addRing(buffer, ghost.x, ghost.y, ghost.z, ghost.footRadius + 8, KIND.verdict, verdict.colour, verdict.pulse)
end

local function addSeeds(buffer)
	local seedResult = state.seedResult
	if not seedResult then
		return
	end
	addVictims(buffer, seedResult.certain, seedResult.possible, 0.5)
	for key in pairs(seedResult.seeds) do
		local node = state.graph.nodes[key]
		if node and node.explosion then
			addRing(buffer, node.x, node.y, node.z, node.explosion.R, KIND.reach, REACH_COLOUR, 0)
		end
	end
end

local function addBeacons(buffer)
	for _, beacon in ipairs(state.notifier:beacons()) do
		local d = beacon.decision
		local info = state.defs:get(d.defID)
		local verdict = VERDICT[d.colour]
		addRing(buffer, d.x, d.y, d.z, (info and info.footRadius or 48) + 8, KIND.verdict, verdict.colour, 3)
		local certain, possible = {}, {}
		for _, key in ipairs(d.victims) do
			if d.tiers[key] == 'certain' then
				certain[#certain + 1] = key
			else
				possible[#possible + 1] = key
			end
		end
		addVictims(buffer, certain, possible, 1)
	end
end

local function overviewColour(count)
	if count >= 6 then
		return COLOUR.red
	end
	if count >= 3 then
		return COLOUR.orange
	end
	if count >= 1 then
		return COLOUR.yellow
	end
	return nil
end

local function addOverview(buffer)
	if not Config.overview then
		return
	end
	for key, count in pairs(state.overview.counts) do
		local node = state.graph.nodes[key]
		local colour = overviewColour(count)
		if node and colour then
			addRing(buffer, node.x, node.y, node.z, node.footRadius + 4, KIND.overview, colour, 0)
		end
	end
end

local function rebuildInstances()
	local buffer = state.buffer
	buffer:reset()
	addPlacement(buffer)
	if not state.placement.result then
		addSeeds(buffer)
	end
	addBeacons(buffer)
	addOverview(buffer)
	state.renderer:upload(buffer.flat, buffer.count)
end

-- health sweep ---------------------------------------------------------------

local function sweepHealth()
	local sweep = state.sweep
	if sweep.index > #sweep.keys then
		sweep.keys = {}
		for key, node in pairs(state.graph.nodes) do
			if node.unitID then
				sweep.keys[#sweep.keys + 1] = key
			end
		end
		sweep.index = 1
	end
	for _ = 1, math.ceil(#sweep.keys / 30) do
		local key = sweep.keys[sweep.index]
		if key == nil then
			break
		end
		state.graph:refresh(key)
		sweep.index = sweep.index + 1
	end
end

-- callins --------------------------------------------------------------------

function widget:Initialize()
	myTeam = Spring.GetMyTeamID()
	myAllyTeam = Spring.GetMyAllyTeamID()
	state.startTimer = Spring.GetTimer()
	state.defs = Defs.new(UnitDefs, WeaponDefNames, Spring.GetUnitDefDimensions)
	state.graph = Graph.new(state.defs, engine)
	state.evaluator = Placement.new(state.graph, Cascade, function() return state.epoch end)
	state.notifier = Notify.new(Config, myTeam, state.defs)
	state.renderer = Render.new(gl, GL, Spring.Echo)
	state.buffer = Render.newBuffer()
	state.feed = QueueFeed.new(state.defs, isAllied, feedHandlers)
	if not state.feed:attach(WG.BuilderQueueApi) then
		Spring.Echo('Chain explosions: WG.BuilderQueueApi not found, queued build orders are not tracked')
	end
	state.scanCo = coroutine.create(scanAllUnits)
	local actionHandlers = { toggleOverview, jumpToNewest, shareNewest, toggleDebug }
	for i, name in ipairs(ACTIONS) do
		widgetHandler:AddAction(name, actionHandlers[i], nil, 'p')
	end
	return state.renderer:init()
end

function widget:Shutdown()
	eraseShared()
	for _, name in ipairs(ACTIONS) do
		widgetHandler:RemoveAction(name)
	end
	if state.feed then
		state.feed:detach()
	end
	if state.renderer then
		state.renderer:shutdown()
	end
end

function widget:Update(dt)
	advanceEpoch()
	runWorker()
	updatePlacement()
	updateSeeds(dt)
	updateBeacons(dt)
	debugEcho(dt)
	if state.dirty then
		rebuildInstances()
		state.dirty = false
	end
end

function widget:GameFrame()
	sweepHealth()
end

function widget:SelectionChanged(selection)
	state.selection = selection or {}
	state.selectionVersion = state.selectionVersion + 1
end

local function addLiveUnit(unitID)
	local _, _, _, _, progress = Spring.GetUnitHealth(unitID)
	if state.graph:addUnit(unitID, (progress or 1) >= 1) then
		markDirty()
	end
end

function widget:UnitCreated(unitID, unitDefID, unitTeam)
	if not isAllied(unitTeam) then
		return
	end
	local x, _, z = Spring.GetUnitPosition(unitID)
	local queuedKey = x and (unitDefID .. '_' .. math.floor(x) .. '_' .. math.floor(z))
	if queuedKey and state.graph:has(queuedKey) then
		promoteQueued(queuedKey, unitID)
		return
	end
	if not state.graph:addUnit(unitID, false) then
		return
	end
	markDirty()
	if state.scanned and unitTeam ~= myTeam then
		queueNotify(unitID)
	end
end

function widget:UnitFinished(unitID)
	if state.graph:has(unitID) then
		state.graph:setFinished(unitID)
		markDirty()
	end
end

function widget:UnitDestroyed(unitID)
	dropNode(unitID)
end

-- Fires before the engine assigns the new team (Unit.cpp:1543 then :1564), so
-- the node is only dropped here; UnitGiven re-adds it with the new team.
function widget:UnitTaken(unitID)
	dropNode(unitID)
end

function widget:UnitGiven(unitID, _, newTeam)
	if isAllied(newTeam) and not state.graph:has(unitID) then
		addLiveUnit(unitID)
	end
end

function widget:UnitEnteredLos(unitID, unitTeam)
	if isAllied(unitTeam) and not state.graph:has(unitID) then
		addLiveUnit(unitID)
	end
end

function widget:UnitLeftLos(unitID)
	if state.graph:has(unitID) then
		dropNode(unitID)
	end
end

function widget:UnitDamaged(unitID)
	state.graph:onHit(unitID)
end

-- drawing --------------------------------------------------------------------

function widget:DrawWorld()
	state.renderer:draw(now())
end

local function digitCount(result)
	if result.certainCount > 0 then
		return result.certainCount
	end
	return result.possibleCount
end

local function drawDigits(x, y, z, count)
	if count <= 0 then
		return
	end
	local sx, sy, sz = Spring.WorldToScreenCoords(x, y, z)
	if not sx or not sz or sz > 1 then
		return
	end
	gl.Text(tostring(count), sx, sy + 20, 18, 'oc')
end

function widget:DrawScreen()
	local placement = state.placement
	if placement.result then
		drawDigits(placement.ghost.x, placement.ghost.y, placement.ghost.z, digitCount(placement.result))
	elseif state.seedResult then
		for key in pairs(state.seedResult.seeds) do
			local node = state.graph.nodes[key]
			if node then
				drawDigits(node.x, node.y, node.z, digitCount(state.seedResult))
			end
		end
	end
	for _, beacon in ipairs(state.notifier:beacons()) do
		drawDigits(beacon.decision.x, beacon.decision.y, beacon.decision.z, #beacon.decision.victims)
	end
end

-- Matrix setup as luaui/Widgets/cmd_customformations2.lua DrawInMiniMap.
local function applyMinimapTransform()
	local rotation = 0
	if minimapUtils and minimapUtils.getCurrentMiniMapRotationOption then
		rotation = minimapUtils.getCurrentMiniMapRotationOption() or 0
	end
	local mapSizeX, mapSizeZ = Game.mapSizeX, Game.mapSizeZ
	if rotation == 1 then
		gl.Scale(-1 / mapSizeZ, 1 / mapSizeX, 1)
		gl.Rotate(90, 0, 0, 1)
	elseif rotation == 2 then
		gl.Translate(1, 0, 0)
		gl.Scale(1 / mapSizeX, 1 / mapSizeZ, 1)
		gl.Rotate(180, 0, 1, 0)
	elseif rotation == 3 then
		gl.Translate(1, 1, 0)
		gl.Scale(-1 / mapSizeZ, 1 / mapSizeX, 1)
		gl.Rotate(-90, 0, 0, 1)
	else
		gl.Translate(0, 1, 0)
		gl.Scale(1 / mapSizeX, -1 / mapSizeZ, 1)
	end
end

local function minimapRing(x, z)
	for i = 0, 15 do
		local angle = i / 16 * 2 * math.pi
		gl.Vertex(x + math.cos(angle) * MINIMAP_RING_RADIUS, z + math.sin(angle) * MINIMAP_RING_RADIUS)
	end
end

function widget:DrawInMiniMap()
	local beacons = state.notifier:beacons()
	if #beacons == 0 then
		return
	end
	gl.PushMatrix()
	gl.LoadIdentity()
	applyMinimapTransform()
	gl.LineWidth(2)
	for _, beacon in ipairs(beacons) do
		local colour = VERDICT[beacon.decision.colour].colour
		gl.Color(colour[1], colour[2], colour[3], 0.9)
		gl.BeginEnd(GL.LINE_LOOP, minimapRing, beacon.decision.x, beacon.decision.z)
	end
	gl.Color(1, 1, 1, 1)
	gl.LineWidth(1)
	gl.PopMatrix()
end
