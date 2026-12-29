-- luacheck: globals pcall type tonumber tostring setmetatable pairs ipairs next unpack error Game WeaponDefs FeatureDefs Engine
-- luacheck: no self
function widget:GetInfo()
	return {
		name = 'Game Rewind',
		desc = 'Shows an earlier moment of the running game in the main view, and goes back to the live game with one key. It records what you could see. The game itself is not touched, so nothing can go out of sync.',
		author = 'tetrisface',
		date = '2026',
		license = 'GNU GPL, v2 or later',
		-- A low layer draws late in a call-in: the stage puts a copy of the screen back in
		-- DrawScreenEffects, over the health bars and names of the live game (-90 and up), and before
		-- the blur behind the panels (gfx_guishader, -990000). In DrawWorldPreUnit it keeps the ground
		-- before the game draws the planned buildings of the live game on it (gfx_DrawUnitShape_GL4,
		-- -9999), so those go with the live units.
		layer = -9998,
		enabled = true,
	}
end

-- The widget wires the modules to the game. include/: codec (world values as u16), history (the
-- recorded log), ballistics (the flight of a shot), recorder (game events to records), poses (how
-- each type of unit looks at work), features (the trees, rocks and wrecks over time), view (the
-- recorded world at a frame), timeline (the clock of the rewind), stage_gl4 (the drawing in the
-- world), panel (the bar on the screen).
-- include() hands the module this widget's environment; BAR's sandbox runs a VFS.Include without
-- one in an empty environment.
local INCLUDE = 'Widgets/gui_game_rewind/include/'
local Codec = include(INCLUDE .. 'codec.lua')
local History = include(INCLUDE .. 'history.lua')
local Ballistics = include(INCLUDE .. 'ballistics.lua')
local Recorder = include(INCLUDE .. 'recorder.lua')
local Poses = include(INCLUDE .. 'poses.lua')
local Features = include(INCLUDE .. 'features.lua')
local View = include(INCLUDE .. 'view.lua')
local Timeline = include(INCLUDE .. 'timeline.lua')
local Stage = include(INCLUDE .. 'stage_gl4.lua')
local Panel = include(INCLUDE .. 'panel.lua')

local Config = {
	maxMegabytes = 48, -- of history; the oldest part goes when it is over
	replaySeconds = 10, -- how far back the instant replay starts
	stepSeconds = 5, -- one step of the arrow keys
	showChip = true, -- the small button that starts a rewind, while the game is live
}

local floor, max = math.floor, math.max
local spGetUnitDefID, spGetUnitTeam, spGetUnitIsDead, spGetUnitLosState = Spring.GetUnitDefID, Spring.GetUnitTeam, Spring.GetUnitIsDead, Spring.GetUnitLosState
local spGetUnitHealth, spGetUnitNoDraw = Spring.GetUnitHealth, Spring.GetUnitNoDraw

local ACTIONS = {}
local FRAME_PIXELS = 3 -- of the frame around the view during a rewind, at a 1440 px tall view
local EAGER_FRAMES = 900 -- how close to the live game the rewind makes the recorder write every sample

-- The bar and the chip
local font
local viewX, viewY, uiScale = 1, 1, 1
local layout
local chipList
local ui = { menu = false, hover = nil, hoverValue = nil, hoverX = nil, dragging = false, state = {} }

local codec, history, recorder, poses, view, timeline
local features -- nil when the rewind cannot be drawn
local liveSelection = {} -- what was selected when the rewind started
local stage -- nil when the graphics card or the engine cannot draw the rewind
local myAllyTeam, fullView = nil, false
local mobileDef, heightDef, ignoredDef = {}, {}, {}
local unfoldingDef = {} -- types whose script gives them another pose when they start to work
local factoryDef = {} -- of those, the factories: they open while they build
local workDef = {} -- of those, the types that stand: a recorded one has that pose only while it worked
local walkDef = {} -- types that move on the ground: their top speed in elmos per frame
local builtAt = {} -- per factory in sight: the last frame it was seen building
local treeDef = {} -- feature types the game draws as trees
local plateDef = {} -- unit types with a dark plate on the ground under them: its size and its place in the game's plate picture
local featurePlateDef = {} -- the same for wrecks
-- A plan is a building in a builder's queue. It is recorded like a unit that stands still, under an
-- ID from PLAN_BASE on, which no unit has.
local PLAN_BASE = 32768
local plans = {} -- per plan ID: x, y, z, heading, unit def, team
local planOf = {} -- the game's name of a queued building -> plan ID
local freePlans, planCount = {}, 0
local queueCallbacks -- what was registered with the game's builder queue interface
local weaponProfile = {} -- per weapon def: Ballistics profile, false for a weapon without shots
local aiTeam = {} -- teams no player gives orders to
-- Units in sight that the game itself does not draw (a hat not yet given, a mex under a turret).
-- They are not recorded until the game draws them.
local hiddenUnits = {}
local CHECK_FRAMES = 30 -- between two looks at the hidden units and at the poses

-- The kinds of order the rewind shows, by command ID (a build order is a negative ID).
local ORDER_KIND = {
	[10] = 1, -- move
	[16] = 2, -- fight
	[20] = 3, -- attack
	[15] = 4, -- patrol
	[25] = 6, [40] = 6, -- guard, repair
	[90] = 7, [125] = 7, [130] = 7, -- reclaim, resurrect, capture
	[75] = 8, [80] = 8, [81] = 8, -- load, unload
}
local BUILD_KIND = 5

--------------------------------------------------------------------------------
-- Units in sight
--------------------------------------------------------------------------------

-- @return boolean whether the player sees other units than before. A spectator who sees all teams
-- sees the same units whichever team is watched.
local function readView()
	local _, full = Spring.GetSpectatingState()
	local ally = Spring.GetLocalAllyTeamID()
	local changed = full ~= fullView or (not full and ally ~= myAllyTeam)
	fullView, myAllyTeam = full, ally
	return changed
end

-- Whether a unit is at work, nil for one out of sight. The engine sets a unit active when it takes off
-- or is switched on; that starts the script which unfolds it. A factory is at work while it builds,
-- and stays open between two units of its queue.
local function atWork(unitID, unitDefID)
	local active = Spring.GetUnitIsActive(unitID)
	if active == nil or not factoryDef[unitDefID or spGetUnitDefID(unitID)] then
		return active
	end
	-- What a factory builds is told for allied units only.
	if not (fullView or Spring.IsUnitAllied(unitID)) then
		return nil
	end
	local frame = Spring.GetGameFrame()
	if Spring.GetUnitIsBuilding(unitID) then
		builtAt[unitID] = frame
	end
	return frame - (builtAt[unitID] or -1000) <= 90
end

-- The game draws a dark plate on the ground under this live building. In a rewind the stage takes it
-- out of the picture: the recorded buildings have plates of their own.
local function addLivePlate(unitID, unitDefID)
	local plate = plateDef[unitDefID]
	local x, y, z = Spring.GetUnitPosition(unitID)
	if plate and x then
		stage:livePlate(unitID, x, y, z, (Spring.GetUnitHeading(unitID) or 0) * math.pi / 32768, plate[1], plate[2])
	end
end

local function addUnit(unitID, unitDefID, unitTeam)
	unitDefID = unitDefID or spGetUnitDefID(unitID)
	-- GetUnitIsDead is nil for a unit this player cannot see.
	if not unitDefID or ignoredDef[unitDefID] or spGetUnitIsDead(unitID) ~= false then
		return
	end
	if not fullView and (spGetUnitLosState(unitID, nil, true) or 0) % 2 == 0 then
		return
	end
	if spGetUnitNoDraw(unitID) then
		hiddenUnits[unitID] = true
		return
	end
	recorder:unitAdded(unitID, unitDefID, unitTeam or spGetUnitTeam(unitID) or 0)
	if unfoldingDef[unitDefID] then
		poses:add(unitID, unitDefID)
	elseif walkDef[unitDefID] then
		poses:addWalker(unitID, unitDefID)
	end
	if timeline.rewinding then
		addLivePlate(unitID, unitDefID)
	end
end

local function removeUnit(unitID, died)
	hiddenUnits[unitID], builtAt[unitID] = nil, nil
	poses:remove(unitID)
	recorder:unitRemoved(unitID, died)
	if timeline.rewinding then
		stage:livePlateGone(unitID)
	end
end

-- A building came into a builder's queue (WG.BuilderQueueApi, the interface the game's own Show
-- Builder Queue draws from). The game puts its preview on the ground, or on the water for a ship.
local function planAdded(command, entry)
	if planOf[command] or entry.isCreated or planCount - #freePlans >= 32768 then
		return
	end
	local id = table.remove(freePlans)
	if not id then
		id, planCount = PLAN_BASE + planCount, planCount + 1
	end
	local x, z, unitDef = entry.positionX, entry.positionZ, UnitDefs[entry.unitDefId]
	local y = Spring.GetGroundHeight(x, z)
	if unitDef and unitDef.floatOnWater then
		y = max(y, -unitDef.waterline)
	end
	plans[id], planOf[command] = { x, y - 0.01, z, (entry.rotation or 0) * 16384, entry.unitDefId, entry.teamId }, id
	recorder:unitAdded(id, entry.unitDefId, entry.teamId)
end

-- It left the queue: cancelled, or a builder began it.
local function planRemoved(command)
	local id = planOf[command]
	if id then
		recorder:unitRemoved(id, false)
		plans[id], planOf[command] = nil, nil
		freePlans[#freePlans + 1] = id
	end
end

-- The interface is another widget's: it can come later than this one, or not at all.
local function watchQueues()
	local api = WG.BuilderQueueApi
	if queueCallbacks or not api or Game.maxUnits > PLAN_BASE then
		return
	end
	queueCallbacks = {
		api.OnBuildCommandAdded(planAdded),
		api.OnBuildCommandRemoved(planRemoved),
		api.OnUnitCreated(function(_, _, command) planRemoved(command) end),
		api.OnUnitFinished(function(_, command) planRemoved(command) end),
	}
	api.ForEachActiveBuildCommand(planAdded)
end

-- A hidden unit that the game draws now comes into the recording.
local function checkHidden()
	for unitID in pairs(hiddenUnits) do
		if spGetUnitIsDead(unitID) ~= false then
			hiddenUnits[unitID] = nil
		elseif not spGetUnitNoDraw(unitID) then
			hiddenUnits[unitID] = nil
			addUnit(unitID)
		end
	end
end

-- The player sees the game with other eyes now (became a spectator, changed the team watched).
local function lookAgain()
	local all = recorder.all
	for i = #all, 1, -1 do
		recorder:unitRemoved(all[i], false)
	end
	for unitID in pairs(hiddenUnits) do
		hiddenUnits[unitID] = nil
	end
	local units = Spring.GetAllUnits()
	for i = 1, #units do
		addUnit(units[i])
	end
	for id, plan in pairs(plans) do
		recorder:unitAdded(id, plan[5], plan[6])
	end
end

function widget:UnitCreated(unitID, unitDefID, unitTeam)
	addUnit(unitID, unitDefID, unitTeam)
end

function widget:UnitFinished(unitID, unitDefID, unitTeam)
	if recorder:has(unitID) then
		recorder:finished(unitID)
	else
		addUnit(unitID, unitDefID, unitTeam)
	end
end

function widget:UnitDestroyed(unitID)
	removeUnit(unitID, true)
end

function widget:UnitEnteredLos(unitID, unitTeam, _, unitDefID)
	if not fullView then
		addUnit(unitID, unitDefID, unitTeam)
	end
end

function widget:UnitLeftLos(unitID)
	if not fullView then
		removeUnit(unitID, false)
	end
end

function widget:UnitGiven(unitID, unitDefID, newTeam)
	removeUnit(unitID, false)
	addUnit(unitID, unitDefID, newTeam)
end

function widget:UnitTaken(unitID)
	removeUnit(unitID, false)
end

function widget:PlayerChanged()
	if readView() then
		lookAgain()
	end
end

function widget:UnitDamaged(unitID)
	recorder:damaged(unitID)
end

-- The game hands every widget the explosions of a frame the player can see.
function widget:VisibleExplosionBatch(events, count)
	recorder:explosions(events, count)
end

function widget:UnitCommand(unitID, _, unitTeam, cmdID, cmdParams, cmdOpts)
	local kind = cmdID < 0 and BUILD_KIND or ORDER_KIND[cmdID]
	if not kind or aiTeam[unitTeam] or not recorder:has(unitID) then
		return
	end
	local x, y, z = cmdParams[1], cmdParams[2], cmdParams[3]
	if not z then
		-- One number is a unit or, counted on from the unit IDs, a feature.
		if not x then
			return
		end
		if x < Game.maxUnits then
			x, y, z = Spring.GetUnitPosition(x)
		else
			x, y, z = Spring.GetFeaturePosition(x - Game.maxUnits)
		end
		if not x then
			return
		end
	end
	recorder:order(unitID, kind, cmdOpts and cmdOpts.shift or false, x, y, z)
end

function widget:GameFrame(n)
	recorder:frame(n)
	poses:frame()
	if n % CHECK_FRAMES == 0 then
		checkHidden()
		poses:check(n)
		watchQueues()
		if features then
			features:trim(history:range() or n)
		end
	end
end

--------------------------------------------------------------------------------
-- The rewind
--------------------------------------------------------------------------------

-- The oldest and the newest frame the rewind can show. A moving unit is known up to its last
-- sample, so the newest frame is one sample interval behind the game.
local function range()
	local first, last = history:range()
	if not first then
		return nil
	end
	return first, max(first, last - recorder.interval - 1)
end

-- A tree, a rock or a wreck of the live game: its type, its place, its heading, its team and its up
-- direction. A wreck lies as the slope under it does.
local function readFeature(featureID)
	local x, y, z = Spring.GetFeaturePosition(featureID)
	if x then
		local _, _, _, _, _, _, upX, upY, upZ = Spring.GetFeatureDirection(featureID)
		return Spring.GetFeatureDefID(featureID), x, y, z, Spring.GetFeatureHeading(featureID) * math.pi / 32768, Spring.GetFeatureTeam(featureID), upX, upY, upZ
	end
end

-- The game draws a tree at 0.9 to 1.1 of its size, by its ID (TREE_RANDOMIZATION in
-- modelmaterials_gl4/templates/cus_gl4.vert.glsl).
local function putFeature(featureID, featureDefID, x, y, z, heading, team, upX, upY, upZ)
	local size = treeDef[featureDefID] and 0.9 + 0.2 * (featureID % 65536 * 0.01 % 1) or 1
	stage:feature(featureID, featureDefID, x, y, z, heading, size, team, upX, upY, upZ)
end

-- The game draws a dark plate on the ground under this live wreck. The stage takes it out of the
-- picture, as it does under a live building.
local function addLiveFeaturePlate(featureID)
	local plate = featurePlateDef[Spring.GetFeatureDefID(featureID) or false]
	if plate then
		local _, x, y, z, heading, _, upX, _, upZ = readFeature(featureID)
		stage:livePlate(-1 - featureID, x, y, z, heading, plate[1], plate[2], upX, upZ)
	end
end

local function leave()
	if not timeline.rewinding then
		return
	end
	timeline:exit()
	recorder.eager = false
	Spring.SelectUnitArray(liveSelection)
	view:forgetAll()
	features:stop()
	ui.menu, ui.dragging = false, false
	layout = nil
	stage.clear()
	stage:clearFeatures()
	stage:clearLivePlates()
	stage:deleteCopies()
end

-- Runs a step of the rewind. An error in it ends the rewind, not the widget: the recording goes on.
local function safely(action, ...)
	local ok, message = pcall(action, ...)
	if not ok then
		Spring.Echo('Game Rewind: back to the live game after an error: ' .. tostring(message))
		pcall(gl.UseShader, 0)
		pcall(leave)
	end
end

-- A call-in that has work only while the rewind is on.
local function whileRewinding(action)
	return function(...)
		if timeline.rewinding then
			safely(action, ...)
		end
	end
end

function widget:FeatureCreated(featureID)
	if features then
		features:created(Spring.GetGameFrame(), featureID)
		if timeline.rewinding then
			safely(addLiveFeaturePlate, featureID)
		end
	end
end

function widget:FeatureDestroyed(featureID)
	if features then
		features:destroyed(Spring.GetGameFrame(), featureID)
		if timeline.rewinding then
			stage:livePlateGone(-1 - featureID)
		end
	end
end

local function show()
	local frame = floor(timeline.playhead)
	if frame == view.frame then
		return
	end
	if view:advance(frame) then
		features:show(frame)
	else
		leave()
	end
end

local function start(secondsBack, playing)
	recorder.eager = true
	recorder:flush()
	local first, head = range()
	if not first then
		recorder.eager = false
		return
	end
	liveSelection = Spring.GetSelectedUnits()
	Spring.SelectUnitArray({})
	timeline:enter(head)
	local lying = Spring.GetAllFeatures()
	features:start(lying)
	for i = 1, #lying do
		addLiveFeaturePlate(lying[i])
	end
	local live = recorder.all
	for i = 1, #live do
		addLivePlate(live[i], spGetUnitDefID(live[i]))
	end
	if secondsBack then
		timeline:step(-secondsBack, first, head)
		timeline.playing = playing or false
	end
	layout = nil
	show()
end

--- @param secondsBack number|nil where the rewind starts, behind the game
--- @param playing boolean|nil
local function enter(secondsBack, playing)
	if not timeline.rewinding and stage then
		safely(start, secondsBack, playing)
	end
end

widget.Update = whileRewinding(function(_, seconds)
	local first, head = range()
	if not first or timeline:update(seconds, first, head) == 'live' then
		leave()
		return
	end
	-- Close to the live game every sample is written, so the rewind can show up to the last one.
	-- Further back that would only fill the history faster.
	recorder.eager = head - timeline.playhead < EAGER_FRAMES
	show()
end)

local function step(seconds)
	local first, head = range()
	if first and timeline.rewinding then
		timeline:step(seconds, first, head)
	end
end

ACTIONS.game_rewind = function()
	if timeline.rewinding then
		leave()
	else
		enter()
	end
end
ACTIONS.game_rewind_replay = function()
	leave()
	enter(Config.replaySeconds, true)
end
ACTIONS.game_rewind_live = leave
ACTIONS.game_rewind_back = function()
	if not timeline.rewinding then
		enter()
	end
	step(-Config.stepSeconds)
end
ACTIONS.game_rewind_forward = function() step(Config.stepSeconds) end
ACTIONS.game_rewind_playpause = function()
	if timeline.rewinding then
		timeline:toggle()
	end
end
ACTIONS.game_rewind_faster = function() timeline:faster() end
ACTIONS.game_rewind_slower = function() timeline:slower() end
ACTIONS.game_rewind_reverse = function() timeline:reverse() end
ACTIONS.game_rewind_chip = function()
	Config.showChip = not Config.showChip
end
ACTIONS.game_rewind_stats = function()
	local counts = recorder.counts
	local first, last = history:range()
	Spring.Echo(string.format('Game Rewind: %d units in sight, %d mobile, a sample every %d frames; %.1f MB for frames %s to %s; records: %d moves, %d health, %d shots, %d orders',
		#recorder.all, #recorder.mobile, recorder.interval, history:size() / 1048576, tostring(first), tostring(last), counts.seg, counts.hp, counts.shot, counts.order))
end

-- Key codes as widget:KeyPress gives them (luaui/Headers/keysym.h.lua).
local KEYS = {
	[32] = 'game_rewind_playpause', -- space
	[276] = 'game_rewind_back', -- left
	[275] = 'game_rewind_forward', -- right
	[273] = 'game_rewind_faster', -- up
	[274] = 'game_rewind_slower', -- down
	[27] = 'game_rewind_live', -- escape
	[8] = 'game_rewind_live', -- backspace
}

-- The keys of the rewind work only while it is on, without a modifier key, and not while the
-- player types in the chat. A key that is held down counts once, but for the steps.
local REPEATS = { game_rewind_back = true, game_rewind_forward = true }

function widget:KeyPress(key, mods, isRepeat)
	local action = timeline.rewinding and KEYS[key]
	if not action or mods.ctrl or mods.alt or mods.meta or (WG.chat and WG.chat.isInputActive and WG.chat.isInputActive()) then
		return false
	end
	if not isRepeat or REPEATS[action] then
		ACTIONS[action]()
	end
	return true
end

-- The live units stay where they are under the picture of the past, so a click could give them an
-- order by accident: nothing stays selected during a rewind.
function widget:SelectionChanged(selected)
	if timeline.rewinding and #selected > 0 then
		return {}
	end
end

--------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------

widget.DrawShadowUnitsLua = whileRewinding(function()
	stage:drawShadows(timeline.playhead)
end)

widget.DrawPreDecals = whileRewinding(function()
	stage:beforeDecals()
end)

widget.DrawWorldPreUnit = whileRewinding(function()
	stage:copyWorld()
end)

widget.DrawUnitsPostDeferred = whileRewinding(function()
	stage:copyWorldLate()
end)

-- The engine calls this after its units, its features and the models of its shots are in the
-- picture, once for what is under the water and once for what is over it.
widget.DrawAlphaUnitsLua = whileRewinding(function(_, drawReflection, drawRefraction)
	if not (drawReflection or drawRefraction) and stage:restoreWorld() then
		stage:drawUnits(timeline.playhead)
	end
end)

widget.DrawWorldPreParticles = whileRewinding(function(_, drawAboveWater, _, drawReflection, drawRefraction)
	if drawAboveWater and not (drawReflection or drawRefraction) then
		stage:copyScene()
	end
end)

widget.DrawScreenEffects = whileRewinding(function()
	-- The game's sharpening widget says how much it sharpens; it is not there when the player has it off.
	local sharpening = WG.cas
	stage:restoreScene(sharpening and sharpening.getSharpness and sharpening.getSharpness() or nil)
	-- The bars are there when the game's are, at the size the player gave those.
	local shown = WG.healthbars
	stage:drawEffects(timeline.playhead, shown and shown.getScale and shown.getScale(), shown and shown.getVariableSizes and shown.getVariableSizes())
	-- The blur behind the panels uses a shared copy of the screen: it has to be made again.
	local copies = WG.screencopymanager
	if copies and copies.InvalidateScreenCopy then
		copies.InvalidateScreenCopy()
	end
end)

--------------------------------------------------------------------------------
-- The bar on the screen
--------------------------------------------------------------------------------

local function currentLayout()
	if not layout then
		layout = Panel.layout({ viewX = viewX, viewY = viewY, scale = uiScale, rewinding = timeline.rewinding, menu = ui.menu, speeds = timeline.speeds })
	end
	return layout
end

local function deleteChip()
	if chipList then
		gl.DeleteList(chipList)
		chipList = nil
	end
end

function widget:DrawScreen()
	if not stage or not font then
		return
	end
	if not timeline.rewinding then
		-- Live: one stored drawing, nothing is worked out per frame.
		if Config.showChip then
			chipList = chipList or gl.CreateList(Panel.drawChip, gl, font, currentLayout())
			gl.CallList(chipList)
		end
		return
	end
	local first, head = range()
	if not first then
		return
	end
	local x, y = Spring.GetMouseState()
	local hover, value = Panel.hit(currentLayout(), x, y)
	-- The speeds open while the cursor is on the speed or on the open menu.
	local menu = hover == 'speed' or hover == 'menu'
	if menu ~= ui.menu then
		ui.menu, layout = menu, nil
	end
	local state = ui.state
	state.playing, state.speed, state.direction = timeline.playing, timeline:speed(), timeline.direction
	state.first, state.head, state.playhead, state.framesPerSecond = first, head, timeline.playhead, Game.gameSpeed
	state.hover, state.hoverValue, state.hoverX = ui.dragging and 'track' or hover, value, x
	Panel.drawFrame(gl, viewX, viewY, max(2, floor(FRAME_PIXELS * uiScale + 0.5)))
	Panel.draw(gl, font, currentLayout(), state)
end

function widget:IsAbove(x, y)
	if not stage or not (timeline.rewinding or Config.showChip) then
		return false
	end
	return Panel.hit(currentLayout(), x, y) ~= nil
end

local function seekToCursor(x)
	local first, head = range()
	if first then
		timeline:seek(Panel.frameAt(currentLayout(), x, first, head), first, head)
	end
end

function widget:MousePress(x, y, button)
	if button ~= 1 or not stage or not (timeline.rewinding or Config.showChip) then
		return false
	end
	local name, value = Panel.hit(currentLayout(), x, y)
	if not name then
		return false
	end
	if name == 'chip' then
		enter()
	elseif name == 'play' then
		timeline:toggle()
	elseif name == 'live' then
		leave()
	elseif name == 'track' then
		ui.dragging = true
		seekToCursor(x)
	elseif name == 'menu' then
		if value == 'reverse' then
			timeline:reverse()
		else
			timeline:setSpeed(value)
		end
	end
	return true
end

function widget:MouseMove(x)
	if ui.dragging then
		seekToCursor(x)
	end
end

function widget:MouseRelease()
	ui.dragging = false
	return false
end

-- The wheel over the bar steps a second.
function widget:MouseWheel(up)
	if not timeline.rewinding then
		return false
	end
	local x, y = Spring.GetMouseState()
	if not Panel.hit(currentLayout(), x, y) then
		return false
	end
	step(up and 1 or -1)
	return true
end

function widget:ViewResize()
	viewX, viewY = Spring.GetViewGeometry()
	uiScale = viewY / 1440 * Spring.GetConfigFloat('ui_scale', 1)
	font = WG.fonts and WG.fonts.getFont(2) or nil
	layout = nil
	deleteChip()
	if stage then
		stage:resize()
	end
end

--------------------------------------------------------------------------------
-- Start and end
--------------------------------------------------------------------------------

function widget:Initialize()
	-- The dark plate the game draws under a building (gui_ground_ao_plates_gl4.lua): the unit def has
	-- its size in squares of 16 elmos, the game's list has its place in one picture of all plates. A
	-- plate that is not in that list is left to the game.
	local found, plates = pcall(VFS.Include, 'unittextures/decals/unitaoplates_atlas.lua')
	plates = found and type(plates) == 'table' and plates or {}
	for unitDefID, unitDef in pairs(UnitDefs) do
		local params = unitDef.customParams
		mobileDef[unitDefID] = not unitDef.isImmobile
		heightDef[unitDefID] = unitDef.height or 20
		ignoredDef[unitDefID] = params.not_drawn and true or nil
		-- A factory opens when it builds: most factories of a game do most of the time.
		factoryDef[unitDefID] = unitDef.isFactory or nil
		workDef[unitDefID] = unitDef.isFactory or (unitDef.isImmobile and (unitDef.activateWhenBuilt or unitDef.onOffable)) or nil
		unfoldingDef[unitDefID] = unitDef.canFly or workDef[unitDefID]
		walkDef[unitDefID] = not (unitDef.isImmobile or unitDef.canFly) and (unitDef.speed or 0) > 0 and unitDef.speed / Game.gameSpeed or nil
		local rect = params.buildinggrounddecaltype and plates['unittextures/' .. params.buildinggrounddecaltype:lower()]
		local width, length = tonumber(params.buildinggrounddecalsizex), tonumber(params.buildinggrounddecalsizey)
		local used = params.usebuildinggrounddecal
		if rect and width and length and used ~= '0' and used ~= 'false' then
			plateDef[unitDefID] = { width * 16, length * 16, tonumber(params.buildinggrounddecalalpha) or 1, rect[1], 1 - rect[4], rect[2], 1 - rect[3] }
		end
	end
	-- The trees of the game's unit shader: marked in their def, or in its list of older map features.
	local listed, knownTrees = pcall(VFS.Include, 'modelmaterials_gl4/known_feature_trees.lua')
	knownTrees = listed and type(knownTrees) == 'table' and knownTrees or {}
	for featureDefID, featureDef in pairs(FeatureDefs) do
		local params = featureDef.customParams
		treeDef[featureDefID] = ((params and params.treeshader == 'yes') or knownTrees[featureDef.name]) and true or nil
	end
	-- The plates under wrecks (gui_ground_ao_plates_features_gl4.lua), found by the game's own lookup.
	-- It gets no texture functions, so it makes no texture of its own: a plate that is not in the
	-- game's one picture of all plates is left to the game.
	local featurePlates
	local included, lookup = pcall(VFS.Include, 'LuaUI/Include/GroundAOAtlas.lua', {
		table = setmetatable({ sortedKeys = function(of)
			local keys = {}
			for key in pairs(of) do
				keys[#keys + 1] = key
			end
			table.sort(keys)
			return keys
		end }, { __index = table }),
		math = math, string = string, type = type, tonumber = tonumber, tostring = tostring, pairs = pairs, ipairs = ipairs, next = next,
		pcall = pcall, select = select, unpack = unpack, error = error, setmetatable = setmetatable,
		VFS = VFS, GL = GL, gl = {}, Spring = { Echo = function() end, GetConfigInt = Spring.GetConfigInt },
	})
	if included and type(lookup) == 'table' and lookup.Create then
		local read, list = pcall(VFS.Include, 'unittextures/decals_features/featureaoplates_atlas.lua')
		local made, result = pcall(lookup.Create, read and list or {}, 'unittextures/decals_features', FeatureDefs, 'feature')
		featurePlates = made and read and list.atlasimage
		for featureDefID, plate in pairs(featurePlates and result.plates or {}) do
			local uv = plate.uv
			if plate.atlasIndex == 0 and uv then
				-- 0.66: how dark the game makes the plate of a wreck
				featurePlateDef[featureDefID] = { plate.sizeX, plate.sizeZ, plate.alpha * 0.66, uv[1], uv[4], uv[2], uv[3] }
			end
		end
	end
	local read, unitShader = pcall(VFS.LoadFile, 'modelmaterials_gl4/templates/cus_gl4.frag.glsl')
	local gravity = Game.gravity / (Game.gameSpeed * Game.gameSpeed)
	for weaponDefID, weaponDef in pairs(WeaponDefs) do
		weaponProfile[weaponDefID] = Ballistics.profile(weaponDef, gravity) or false
	end
	for _, teamID in ipairs(Spring.GetTeamList()) do
		local _, _, _, isAI = Spring.GetTeamInfo(teamID, false)
		aiTeam[teamID] = isAI or teamID == Spring.GetGaiaTeamID() or (Spring.GetTeamLuaAI(teamID) or '') ~= ''
	end
	local function weapon(weaponDefID)
		return weaponProfile[weaponDefID] or nil
	end

	local minHeight, maxHeight = Spring.GetGroundExtremes()
	codec = Codec.new(Game.mapSizeX, Game.mapSizeZ, minHeight, maxHeight)
	history = History.new({
		maxBytes = Config.maxMegabytes * 1048576,
		pack = function(array, count)
			if count == 0 then
				return ''
			end
			array[count + 1] = nil -- VFS.PackU16 stops at the first hole
			return VFS.PackU16(array)
		end,
		unpack = function(packed)
			return VFS.UnpackU16(packed, 1, -1)
		end,
	})
	recorder = Recorder.new({
		history = history,
		codec = codec,
		frame = Spring.GetGameFrame(),
		-- A plan answers like a unit that stands at its building site.
		engine = {
			position = function(unitID)
				local plan = plans[unitID]
				if plan then
					return plan[1], plan[2], plan[3]
				end
				return Spring.GetUnitPosition(unitID)
			end,
			heading = function(unitID)
				local plan = plans[unitID]
				return plan and plan[4] or Spring.GetUnitHeading(unitID)
			end,
			health = function(unitID)
				if plans[unitID] then
					return 1, 1
				end
				local health, maxHealth, _, _, build = spGetUnitHealth(unitID)
				if health then
					return maxHealth > 0 and health / maxHealth or 1, build
				end
			end,
			active = function(unitID, unitDefID)
				if workDef[unitDefID] and not plans[unitID] then
					return atWork(unitID, unitDefID)
				end
			end,
			-- How a unit that moves leans: a tank on a slope, a plane in a turn.
			lean = function(unitID)
				if plans[unitID] then
					return 0, 0
				end
				local _, _, _, _, _, _, upX, _, upZ = Spring.GetUnitDirection(unitID)
				return upX or 0, upZ or 0
			end,
		},
		defs = {
			mobile = function(unitDefID) return mobileDef[unitDefID] end,
			height = function(unitDefID) return heightDef[unitDefID] or 20 end,
			weapon = weapon,
			flight = Ballistics.flight,
		},
	})
	poses = Poses.new({
		active = function(unitID) return atWork(unitID) end,
		speed = function(unitID)
			local _, _, _, speed = Spring.GetUnitVelocity(unitID)
			return speed
		end,
		-- A unit that aims has its body turned, one in a transport does not walk.
		calm = function(unitID)
			for number = 1, 3 do
				if (Spring.GetUnitWeaponTarget(unitID, number) or 0) ~= 0 then
					return false
				end
			end
			return not Spring.GetUnitTransporter(unitID)
		end,
		walks = function(unitDefID) return walkDef[unitDefID] end,
		pieceCount = function(unitID) return #Spring.GetUnitPieceList(unitID) end,
		matrix = Spring.GetUnitPieceMatrix,
	})
	timeline = Timeline.new({ framesPerSecond = Game.gameSpeed })
	-- The game's fragment shader for units and features, with the settings the game gives it for the
	-- picture pass (modelmaterials_gl4/templates/defaultMaterialTemplate.lua and
	-- luarules/gadgets/cus_gl4.lua). The stage draws the recorded world with it, so it looks as the
	-- live one does.
	local look
	if read and type(unitShader) == 'string' then
		local settings = table.concat({
			'#version 430 core', '#extension GL_ARB_uniform_buffer_object : require', '#extension GL_ARB_shader_storage_buffer_object : require',
			'#extension GL_ARB_shading_language_420pack: require', '#define RENDERING_MODE 0', '#define SUNMULT pbrParams[6]',
			'#define EXPOSURE pbrParams[7]', '#define SPECULAR_AO', '#define ROUGHNESS_AA 1.0',
			'#define ENV_SMPL_NUM ' .. Spring.GetConfigInt('ENV_SMPL_NUM', 64), '#define USE_ENVIRONMENT_DIFFUSE 1', '#define USE_ENVIRONMENT_SPECULAR 1',
			'#define TONEMAP(c) CustomTM(c)', '#define SHIFT_RGBHSV', '#define USEQUATERNIONS ' .. ((Engine.FeatureSupport and Engine.FeatureSupport.transformsInGL4) and 1 or 0), '',
		}, '\n')
		local body = unitShader:gsub('%%%%[%a_]+%%%%', '')
		-- The looks the game has for a unit, by its textures and its kind, as the game sorts them. The
		-- options are bits: shadows 1, normal map 2, shade per vertex 8, lights that flash 16, damage
		-- toward the wreck's textures 128, the damage look of raptors 512, fog 1024, wind 2048, a matte
		-- surface 4096. The moving tracks and the shaking of damaged units need the live unit and are
		-- left out.
		local BLANK = 'unittextures/blank_normal.dds'
		local WRECKS = {
			arm = { 'unittextures/Arm_wreck_color.dds', 'unittextures/Arm_wreck_other.dds', 'unittextures/Arm_wreck_color_normal.dds' },
			cor = { 'unittextures/cor_color_wreck.dds', 'unittextures/cor_other_wreck.dds', 'unittextures/cor_color_wreck_normal.dds' },
			leg = { 'unittextures/leg_wreck_color.dds', 'unittextures/leg_wreck_shader.dds', 'unittextures/leg_wreck_normal.dds' },
		}
		local WRECK_NORMAL = { ['arm_wreck_color.dds'] = WRECKS.arm[3], ['cor_color_wreck.dds'] = WRECKS.cor[3], ['leg_wreck_color.dds'] = WRECKS.leg[3] }
		look = {
			fragment = {
				unit = settings .. '#define ENABLE_OPTION_HEALTH_TEXTURING 1\n#define ENABLE_OPTION_TREADS 1\n#define ENABLE_OPTION_HEALTH_DISPLACE 1\n' .. body,
				feature = settings .. '#define USE_LOSMAP\n' .. body,
				tree = settings .. '#define USE_LOSMAP\n#define HASALPHASHADOWS\n#define TREE_RANDOMIZATION\n' .. body,
			},
			lookup = 'modelmaterials_gl4/brdf_0.png', noise = 'LuaUI/images/noisetextures/noise64_cube_3.dds',
			material = function(unitDefID)
				local unitDef = UnitDefs[unitDefID]
				local params = unitDef.customParams
				local normal = params.normaltex and VFS.FileExists(params.normaltex) and params.normaltex or BLANK
				local wreck = WRECKS[(unitDef.model.textures.tex1 or ''):lower():sub(1, 3)]
				local options = 1027
				if params.useskinning then
					wreck = nil
				elseif params.israptor then
					options, wreck = 1027 + 8 + 16 + 512, nil
				elseif wreck then
					options = 1027 + 8 + 16 + 128
				end
				local displacement = wreck and params.isscavenger and 0.4 or 0
				wreck = wreck or { normal, normal, normal }
				return { key = options .. ' ' .. displacement, options = options, displacement = displacement, normal, wreck[1], wreck[2], wreck[3] }
			end,
			-- A tree, a wreck, a thing of metal, or any other feature (the game's "Init Feature bins").
			featureMaterial = function(featureDefID)
				local featureDef = FeatureDefs[featureDefID]
				local name, params = featureDef.name, featureDef.customParams or {}
				local tex1 = featureDef.model.textures.tex1 or ''
				local normal = params.normaltex and VFS.FileExists(params.normaltex) and params.normaltex or WRECK_NORMAL[tex1:lower()]
				for _, ending in ipairs(normal and {} or { '_normals.', '_normal.' }) do
					local path = 'unittextures/' .. tex1:gsub('%.', ending)
					normal = normal or (VFS.FileExists(path) and path)
				end
				local tree = treeDef[featureDefID] and not name:find('raptor_egg', 1, true)
				local shiny = name:find('raptor_egg', 1, true) or name:find('_dead', 1, true) or name:find('_heap', 1, true) or name:find('pilha_crystal', 1, true) or params.cuspbr
				local options = tree and 1027 + 2048 + 4096 or shiny and 1027 or 1027 + 4096
				normal = normal or BLANK
				return { key = options .. ' ' .. normal:lower(), options = options, tree = tree or nil, normal }
			end,
		}
	end
	-- The game's bars over units (gui_healthbars_gl4.lua): its own geometry and fragment shader, with
	-- the settings and the sizes that widget gives them.
	local bars
	local loaded, barGeometry = pcall(VFS.LoadFile, 'LuaUI/Shaders/HealthbarsGL4.geom.glsl')
	local alsoLoaded, barFragment = pcall(VFS.LoadFile, 'LuaUI/Shaders/HealthbarsGL4.frag.glsl')
	if loaded and alsoLoaded and type(barGeometry) == 'string' and type(barFragment) == 'string' then
		local height = WG.healthbars and WG.healthbars.getHeight and WG.healthbars.getHeight() or 0.9
		local corner = 0.06 + height / 9
		bars = {
			geometry = barGeometry, fragment = barFragment, texture = 'LuaUI/Images/healtbars_exo4.tga',
			defines = table.concat({
				'#define HEIGHTOFFSET 3', '#define MAXVERTICES 40', '#define CLIPTOLERANCE 1.2', '#define BARWIDTH 2.56', '#define BARHEIGHT ' .. height,
				'#define BGBOTTOMCOLOR vec4(0.25, 0.25, 0.25, 0.8)', '#define BGTOPCOLOR vec4(0.1, 0.1, 0.1, 0.8)', '#define BARSCALE 4.0',
				'#define PERCENT_VISIBILITY_MAX 0.99', '#define TIMER_VISIBILITY_MIN 0.0', '#define BARROWSTEP 1.15', '#define BOTTOMDARKENFACTOR 0.5',
				'#define BARFADESTART 3200', '#define BARFADEEND 3800', '#define ATLASSTEP 0.0625', '#define MINALPHA 0.2',
				'#define BARCORNER ' .. corner, '#define SMALLERCORNER ' .. corner * 0.6, '',
			}, '\n'),
			scale = function(unitDefID)
				local unitDef = UnitDefs[unitDefID]
				local radius = Spring.GetUnitDefDimensions(unitDefID).radius
				return math.min(1.45, max(0.85, radius / 150 + math.min(0.6, unitDef.power / 4000))) + math.min(0.6, unitDef.health / 22000)
			end,
		}
	end
	local made, result = pcall(Stage.new, {
		weapon = weapon, arc = Ballistics.arc, poses = poses, look = look, bars = bars,
		plate = function(unitDefID) return plateDef[unitDefID] end, plateTexture = plates.atlasimage,
		featurePlate = function(featureDefID) return featurePlateDef[featureDefID] end, featurePlateTexture = featurePlates,
	})
	if made then
		stage = result
		view = View.new(history, codec, stage)
		features = Features.new({
			read = readFeature, put = putFeature,
			take = function(featureID) stage:featureGone(featureID) end,
			settled = function(x, y, z) return y >= Spring.GetGroundHeight(x, z) - 8 end,
		})
	else
		Spring.Echo('Game Rewind: recording only, the rewind cannot be drawn: ' .. tostring(result))
	end

	widget:ViewResize()
	readView()
	lookAgain()
	watchQueues()
	for name, action in pairs(ACTIONS) do
		widgetHandler:AddAction(name, action, nil, 'p')
	end
end

function widget:Shutdown()
	if timeline then
		leave()
	end
	local api = WG.BuilderQueueApi
	for i = 1, queueCallbacks and api and #queueCallbacks or 0 do
		api.UnregisterCallback(queueCallbacks[i].eventName, queueCallbacks[i].callback)
	end
	for name in pairs(ACTIONS) do
		widgetHandler:RemoveAction(name)
	end
	deleteChip()
	if stage then
		stage:delete()
	end
end

function widget:GetConfigData()
	return { showChip = Config.showChip }
end

function widget:SetConfigData(data)
	if data and data.showChip ~= nil then
		Config.showChip = data.showChip
	end
end
