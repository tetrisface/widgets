-- luacheck: no self
function widget:GetInfo()
	return {
		name = 'Grid Snap',
		desc = 'Snaps buildings into the boxes of the building grid. F14: tap turns it on or off, hold and move shifts the dragged block or, with nothing to place, the build queue (scroll to slice it).',
		author = 'tetrisface',
		date = '2027-01-02',
		license = 'GNU GPL, v2 or later',
		-- After the menus and the minimap (0), before Extractor Snap and Pregame Build (1).
		layer = 0.5,
		enabled = true,
		control = true,
	}
end

local SNAP_KEY = 295 -- F14
local ESCAPE_KEY = 27
local SHIFT_KEYS = { [303] = true, [304] = true }

local MAX_BUILDINGS = 300 -- in one drag; the game itself stops a player at 700 in 6 s
local MOVE_START = 16 -- elmos the mouse travels before the queue follows it
local READ_SECONDS = 0.3
local LAND_SECONDS = 1

local INCLUDE = 'Widgets/cmd_grid_snap/include/'
local Lattice = include(INCLUDE .. 'lattice.lua')
local KeyHold = include(INCLUDE .. 'key_hold.lua')
local QueueSlice = include(INCLUDE .. 'queue_slice.lua')
local Placement = include(INCLUDE .. 'placement.lua')
local InGame = include(INCLUDE .. 'source_in_game.lua')
local Pregame = include(INCLUDE .. 'source_pregame.lua')
local Overlay = include(INCLUDE .. 'overlay.lua')

local spGetMouseState = Spring.GetMouseState

local isSnapping = true
local hold = KeyHold.new()
local source = Pregame
local startTimer = Spring.GetTimer()
local font

local hover -- the building at the cursor, where it will land
local drag -- the block between press and release of the left button
local mover -- the build queue while the key is held and there is nothing to place
local pendingMoves = {} -- moves of the queue that the builders do not show yet
local shownCursor
local sinceCheck = 0

--------------------------------------------------------------------------------
-- Shared
--------------------------------------------------------------------------------

local function seconds()
	return Spring.DiffTimers(Spring.GetTimer(), startTimer)
end

-- shift: whether the order goes to the end of the queue
local function readKeys()
	local alt, ctrl, meta, shift = Spring.GetModKeyState()
	if Spring.GetInvertQueueKey() then
		shift = not shift
	end
	return { alt = alt, ctrl = ctrl, meta = meta, shift = shift }
end

local function pitch(defID, facing)
	local width, depth = Placement.footprint(defID, facing)
	local gap = source.spacing() * 16
	return width + gap, depth + gap
end

local function snap(defID, facing, x, z, pitchX, pitchZ)
	local width, depth = Placement.footprint(defID, facing)
	return Lattice.snapAxis(x, width, pitchX, Game.mapSizeX), Lattice.snapAxis(z, depth, pitchZ, Game.mapSizeZ)
end

local function shapeAt(defID, facing, x, z, isFree)
	local width, depth = Placement.footprint(defID, facing)
	return {
		defID = defID, facing = facing, x = x, y = Placement.height(defID, x, z, facing), z = z,
		width = width, depth = depth, alpha = 0.55, ok = isFree,
	}
end

--------------------------------------------------------------------------------
-- Before the click
--------------------------------------------------------------------------------

local function clearHover()
	if hover then
		hover = nil
		Overlay.hide()
	end
end

local function updateHover(dt)
	local defID = isSnapping and source.activeBuild()
	if not defID or Placement.needsSpot(defID) then
		return clearHover()
	end
	local x, z = Placement.cursorPosition(defID, spGetMouseState())
	if not x then
		return clearHover()
	end
	local facing = Spring.GetBuildFacing()
	x, z = snap(defID, facing, x, z, pitch(defID, facing))
	sinceCheck = sinceCheck + dt
	local isSame = hover and hover.defID == defID and hover.facing == facing and hover.x == x and hover.z == z
	if isSame and sinceCheck < READ_SECONDS then
		return
	end
	sinceCheck = 0
	local isFree = source.isFree(defID, x, z, facing)
	if isSame and hover.ok == isFree then
		return
	end
	hover = shapeAt(defID, facing, x, z, isFree)
	Overlay.showPlacement({ hover })
end

--------------------------------------------------------------------------------
-- The dragged block
--------------------------------------------------------------------------------

local function blockShape(keys)
	if keys.alt then
		return keys.ctrl and 'hollow' or 'filled'
	end
	return keys.ctrl and 'straight' or 'line'
end

-- With Shift + Ctrl over a building the engine puts the new ones around it.
local function goesAround(x, y, keys)
	if not (keys.shift and keys.ctrl) then
		return false
	end
	if Spring.TraceScreenRay(x, y) == 'unit' then
		return true
	end
	local groundX, groundZ = Placement.cursorPosition(nil, x, y)
	for _, build in ipairs(groundX and source.builds() or {}) do
		local width, depth = Placement.footprint(build.defID, build.facing)
		if math.abs(build.x - groundX) < width / 2 and math.abs(build.z - groundZ) < depth / 2 then
			return true
		end
	end
	return false
end

local function startDrag()
	drag = {
		defID = hover.defID, facing = hover.facing,
		anchorX = hover.x, anchorZ = hover.z, -- the first building
		endX = hover.x, endZ = hover.z, -- where the block is dragged to
		slackX = 0, slackZ = 0, -- from there to the mouse, after a shift of the block
		shapes = { hover },
	}
	hover = nil
	source.suspend()
	if WG.buildinggrid and WG.buildinggrid.setForceShow then
		WG.buildinggrid.setForceShow('cmd_grid_snap', true, drag.defID)
	end
end

local function endDrag()
	drag = nil
	Overlay.hide()
	if WG.buildinggrid and WG.buildinggrid.setForceShow then
		WG.buildinggrid.setForceShow('cmd_grid_snap', false)
	end
end

local function gripBlock(x, z)
	drag.grip = {
		x = x, z = z, anchorX = drag.anchorX, anchorZ = drag.anchorZ, endX = drag.endX, endZ = drag.endZ,
	}
end

local function shiftBlock(x, z, pitchX, pitchZ)
	local grip = drag.grip
	local dx, dz = Lattice.roundTo(x - grip.x, pitchX), Lattice.roundTo(z - grip.z, pitchZ)
	if dx ~= 0 or dz ~= 0 then
		hold:use()
	end
	drag.anchorX, drag.anchorZ = grip.anchorX + dx, grip.anchorZ + dz
	drag.endX, drag.endZ = grip.endX + dx, grip.endZ + dz
	drag.slackX, drag.slackZ = x - drag.endX, z - drag.endZ
end

local function isShown(positions)
	local shapes = drag.shapes
	if #shapes ~= #positions or shapes[1].facing ~= drag.facing then
		return false
	end
	for i, position in ipairs(positions) do
		if shapes[i].x ~= position.x or shapes[i].z ~= position.z then
			return false
		end
	end
	return true
end

local function updateDrag(mouseX, mouseY)
	local keys = readKeys()
	if keys.shift then
		-- Shift often goes up just before the button: the block then stays as it was.
		drag.keys, drag.shape = keys, blockShape(keys)
	end
	local x, z = Placement.cursorPosition(drag.defID, mouseX, mouseY)
	if not x then
		return
	end
	drag.facing = Spring.GetBuildFacing()
	local pitchX, pitchZ = pitch(drag.defID, drag.facing)
	if not drag.shape then
		drag.anchorX, drag.anchorZ = snap(drag.defID, drag.facing, x, z, pitchX, pitchZ)
		drag.endX, drag.endZ = drag.anchorX, drag.anchorZ
	elseif hold.isDown then
		if not drag.grip then
			gripBlock(x, z)
		end
		shiftBlock(x, z, pitchX, pitchZ)
	else
		drag.grip = nil
		drag.endX, drag.endZ = x - drag.slackX, z - drag.slackZ
	end
	local positions = Lattice.block(
		drag.shape or 'line', drag.anchorX, drag.anchorZ, drag.endX, drag.endZ, pitchX, pitchZ, MAX_BUILDINGS
	)
	if isShown(positions) then
		return
	end
	for i, position in ipairs(positions) do
		local isFree = source.isFree(drag.defID, position.x, position.z, drag.facing)
		positions[i] = shapeAt(drag.defID, drag.facing, position.x, position.z, isFree)
	end
	drag.shapes = positions
	Overlay.showPlacement(positions)
end

local function finishDrag(mouseX, mouseY)
	updateDrag(mouseX, mouseY)
	local placed, live = drag, readKeys()
	endDrag()
	source.place(placed.defID, placed.facing, placed.shapes, placed.keys or live)
	if live.shift then
		source.resume(placed.defID)
	else
		source.shiftReleased()
	end
end

local function cancelDrag()
	local defID = drag.defID
	endDrag()
	source.resume(defID)
end

--------------------------------------------------------------------------------
-- The build queue
--------------------------------------------------------------------------------

local function queueShapes()
	local shapes = {}
	for i, build in ipairs(mover.builds) do
		local width, depth = Placement.footprint(build.defID, build.facing)
		shapes[i] = { defID = build.defID, x = build.x, y = build.y, z = build.z, width = width, depth = depth }
	end
	return shapes
end

local function showMover()
	local first, last = QueueSlice.range(mover.slice, #mover.builds)
	local shapes, targets = queueShapes(), nil
	mover.targets = nil
	if mover.dx ~= 0 or mover.dz ~= 0 then
		mover.targets = QueueSlice.plan(
			mover.builds, mover.slice, mover.dx, mover.dz, Placement.footprint, source.isFree
		)
		targets = {}
		for i, target in ipairs(mover.targets) do
			targets[i] = shapeAt(target.build.defID, target.build.facing, target.x, target.z, target.ok)
		end
	end
	Overlay.showQueue(shapes, first, last, targets)
	Overlay.showStrip(shapes, first, last, font)
end

-- Takes hold of the build of the slice that is nearest to the mouse. That one follows the mouse from
-- box to box, and the rest of the slice keeps its place beside it.
local function gripQueue(mouseX, mouseY)
	local x, z = Placement.cursorPosition(nil, mouseX, mouseY)
	local first, last = QueueSlice.range(mover.slice, #mover.builds)
	local nearest, nearestDistance = mover.builds[first], math.huge
	for i = first, last do
		local build = mover.builds[i]
		local distance = x and (build.x - x) ^ 2 + (build.z - z) ^ 2 or 0
		if distance < nearestDistance then
			nearest, nearestDistance = build, distance
		end
	end
	mover.grip = { x = x, z = z, build = nearest }
	mover.dx, mover.dz = 0, 0
	showMover()
end

local function startMover(mouseX, mouseY)
	local builds, units = source.builds()
	if #builds == 0 then
		return
	end
	clearHover()
	mover = { builds = builds, units = units, slice = QueueSlice.whole(), sinceRead = 0 }
	gripQueue(mouseX, mouseY)
end

local function endMover()
	mover = nil
	Overlay.hide()
end

local function offsetAt(x, z)
	local grip, build = mover.grip, mover.grip.build
	local dx, dz = x - grip.x, z - grip.z
	grip.isMoving = grip.isMoving or math.max(math.abs(dx), math.abs(dz)) >= MOVE_START
	if not grip.isMoving then
		return 0, 0
	end
	if not isSnapping then
		return Lattice.roundTo(dx, 16), Lattice.roundTo(dz, 16)
	end
	local width, depth = Placement.footprint(build.defID, build.facing)
	local targetX, targetZ = snap(build.defID, build.facing, build.x + dx, build.z + dz, width, depth)
	return targetX - build.x, targetZ - build.z
end

local function hasSameBuilds(builds)
	if #builds ~= #mover.builds then
		return false
	end
	for i, build in ipairs(builds) do
		if build.key ~= mover.builds[i].key then
			return false
		end
	end
	return true
end

-- The builders go on with their work while the key is held.
local function readQueueAgain()
	local builds, units = source.builds()
	if #builds == 0 then
		return endMover()
	end
	mover.units = units
	if hasSameBuilds(builds) then
		return
	end
	mover.slice = QueueSlice.follow(mover.slice, mover.builds, builds)
	mover.builds = builds
	showMover()
end

local function updateMover(mouseX, mouseY, dt)
	if source.activeBuild() then
		return endMover()
	end
	mover.sinceRead = mover.sinceRead + dt
	if mover.sinceRead >= READ_SECONDS and #pendingMoves == 0 then
		mover.sinceRead = 0
		readQueueAgain()
		if not mover then
			return
		end
	end
	local x, z = Placement.cursorPosition(nil, mouseX, mouseY)
	if not x or not mover.grip.x then
		return
	end
	local dx, dz = offsetAt(x, z)
	if dx == mover.dx and dz == mover.dz then
		return
	end
	hold:use()
	mover.dx, mover.dz = dx, dz
	showMover()
end

--- Puts the slice down where it is shown and takes a new grip.
local function dropSlice(mouseX, mouseY)
	local moves, count = QueueSlice.moves(mover.targets or {}, Placement.height)
	if count > 0 then
		pendingMoves[#pendingMoves + 1] = { moves = moves, units = mover.units, age = 0 }
		local builds = {}
		for i, build in ipairs(mover.builds) do
			local move = moves[build.key]
			builds[i] = move and {
				key = move.key, defID = build.defID, facing = build.facing, x = move.x, y = move.y, z = move.z,
			} or build
		end
		mover.builds = builds
	end
	gripQueue(mouseX, mouseY)
end

-- One move at a time: the next one reads the queues that the last one left.
local function sendMoves(dt)
	local move = pendingMoves[1]
	if not move then
		return
	end
	if move.age == 0 then
		source.move(move.moves, move.units)
	end
	move.age = move.age + dt
	if source.hasLanded(move.moves) or move.age > LAND_SECONDS then
		table.remove(pendingMoves, 1)
	end
end

--------------------------------------------------------------------------------
-- Callins
--------------------------------------------------------------------------------

function widget:Initialize()
	if Spring.GetSpectatingState() then
		widgetHandler:RemoveWidget()
		return
	end
	source = Spring.GetGameFrame() > 0 and InGame or Pregame
	Overlay.setTeam(Spring.GetMyTeamID())
	widget:ViewResize()
	widgetHandler:AddAction('buildspacing', function(_, _, words)
		if source == Pregame and words and (words[1] == 'inc' or words[1] == 'dec') then
			Pregame.changeSpacing(words[1] == 'inc')
		end
	end, nil, 'p')
end

function widget:Shutdown()
	if drag then
		cancelDrag()
	end
	Overlay.hide()
	widgetHandler:RemoveAction('buildspacing', 'p')
end

function widget:GameStart()
	if drag then
		endDrag()
	end
	if mover then
		endMover()
	end
	clearHover()
	source = InGame
end

function widget:PlayerChanged()
	if Spring.GetSpectatingState() then
		widgetHandler:RemoveWidget()
		return
	end
	Overlay.setTeam(Spring.GetMyTeamID())
end

function widget:ViewResize()
	font = WG.fonts.getFont(2)
end

function widget:Update(dt)
	sendMoves(dt)
	local mouseX, mouseY, isLeftDown = spGetMouseState()
	if hold.isDown then
		hold:move(mouseX, mouseY)
	end
	if drag then
		if not isLeftDown then
			return cancelDrag() -- the release went somewhere else
		end
		return updateDrag(mouseX, mouseY)
	end
	if mover then
		return updateMover(mouseX, mouseY, dt)
	end
	updateHover(dt)
end

function widget:KeyPress(key, _, isRepeat)
	if key == ESCAPE_KEY and drag then
		cancelDrag()
		return true
	end
	if key ~= SNAP_KEY then
		return false
	end
	if not isRepeat then
		local mouseX, mouseY = spGetMouseState()
		hold:press(seconds(), mouseX, mouseY)
		if not drag and not source.activeBuild() then
			startMover(mouseX, mouseY)
		end
	end
	return true
end

function widget:KeyRelease(key)
	if SHIFT_KEYS[key] then
		source.shiftReleased()
		return false
	end
	if key ~= SNAP_KEY then
		return false
	end
	if mover then
		dropSlice(spGetMouseState())
		endMover()
	end
	if hold:release(seconds()) then
		isSnapping = not isSnapping
		Spring.Echo('Grid Snap: ' .. (isSnapping and 'on' or 'off'))
	end
	return true
end

function widget:MousePress(x, y, button)
	if drag then
		cancelDrag() -- another button while the left one is down
		return true
	end
	if Spring.IsAboveMiniMap(x, y) then
		return false
	end
	if mover then
		if button == 1 then
			dropSlice(x, y)
		elseif button == 3 then
			gripQueue(x, y)
		end
		return button == 1 or button == 3
	end
	local keys = readKeys()
	if source == Pregame and (button == 4 or button == 5) and keys.shift and not keys.ctrl and not keys.meta then
		Pregame.changeSpacing(button == 4)
		return false
	end
	if button ~= 1 or source.isOverPanel(shownCursor) then
		return false
	end
	updateHover(0)
	if not hover or goesAround(x, y, keys) then
		return false
	end
	startDrag()
	return true
end

function widget:MouseRelease(x, y, button)
	if button ~= 1 then
		return false
	end
	if drag then
		finishDrag(x, y)
	elseif mover then
		dropSlice(x, y)
	end
	return false
end

function widget:MouseWheel(isUp)
	if not mover then
		return false
	end
	local _, ctrl, _, shift = Spring.GetModKeyState()
	if shift then
		mover.slice = QueueSlice.slide(mover.slice, isUp)
	elseif ctrl then
		mover.slice = QueueSlice.scrollKind(mover.slice, mover.builds, isUp)
	else
		mover.slice = QueueSlice.scroll(mover.slice, #mover.builds, isUp)
	end
	hold:use()
	if mover.dx == 0 and mover.dz == 0 then
		gripQueue(spGetMouseState())
	else
		showMover()
	end
	return true
end

function widget:DrawWorldPreUnit()
	-- The game's build squares and pregame preview read the place of a snapped building here. Extractor
	-- Snap clears it in each update.
	if hover and WG.ExtractorSnap then
		WG.ExtractorSnap.position = hover
	end
	Overlay.drawWorld()
end

function widget:DrawScreen()
	Overlay.drawScreen()
end

function widget:DrawScreenPost()
	if hover then
		shownCursor = Spring.GetMouseCursor()
	end
end
