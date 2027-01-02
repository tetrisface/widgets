-- luacheck: globals Test SyncedRun Spring VFS Game CMD WG widgetHandler UnitDefNames UnitDefs
-- luacheck: no unused (SyncedRun hands the locals of the function that calls it to the synced side)
-- Grid Snap inside the real engine and the real sandbox for user widgets. BAR's test runner runs this
-- file: tests/engine/run_grid_snap.ps1 puts it in LuaUI/Tests. One line per scene goes to the log,
-- marked GRID_SNAP.

local SYNCED_FRAMES = 900
local KEY, SHIFT = 295, 304
local BOX = 192

local grid, probe

local function skip()
	return Spring.GetGameFrame() <= 0
end

local function report(scene, text, ...)
	Spring.Echo('GRID_SNAP scene=' .. scene .. ' ' .. string.format(text, ...))
end

local function clearMap()
	SyncedRun(function()
		for _, unitID in ipairs(Spring.GetAllUnits()) do Spring.DestroyUnit(unitID, false, true, nil, false) end
		for _, featureID in ipairs(Spring.GetAllFeatures()) do Spring.DestroyFeature(featureID) end
		for _, kind in ipairs({ 'ms', 'es', 'm', 'e' }) do Spring.SetTeamResource(0, kind, 1000000) end
	end, SYNCED_FRAMES)
	Test.waitFrames(30)
end

--- units: { name, x, z } each. Returns their IDs in the same order.
local function place(units)
	-- Not a tail call: SyncedRun reads the locals of this function.
	local placed = SyncedRun(function(locals)
		local made = {}
		for i, item in ipairs(locals.units) do
			made[i] = Spring.CreateUnit(item[1], item[2], Spring.GetGroundHeight(item[2], item[3]), item[3], 0, 0)
		end
		return made
	end, SYNCED_FRAMES)
	return placed
end

-- The corner of a field of boxes where a building fits everywhere, near the middle of the map.
local function flatField(name, columns, rows)
	local defID, size = UnitDefNames[name].id, UnitDefNames[name].xsize * 8
	local function isFlat(left, top)
		for x = left + size / 2, left + columns * BOX - size / 2, size do
			for z = top + size / 2, top + rows * BOX - size / 2, size do
				if Spring.TestBuildOrder(defID, x, Spring.GetGroundHeight(x, z), z, 0) ~= 2 then return false end
			end
		end
		return true
	end
	local middleX, middleZ = math.floor(Game.mapSizeX / 2 / BOX), math.floor(Game.mapSizeZ / 2 / BOX)
	for ring = 0, 20 do
		for column = -ring, ring do
			for row = -ring, ring do
				local left, top = (middleX + column) * BOX, (middleZ + row) * BOX
				if math.max(math.abs(column), math.abs(row)) == ring and left >= 0 and top >= 0 and isFlat(left, top) then
					return left, top
				end
			end
		end
	end
	error('no flat field for ' .. name)
end

local function look(x, z, distance)
	Spring.SetCameraTarget(x, Spring.GetGroundHeight(x, z), z, 0)
	local state = Spring.GetCameraState()
	state.dist, state.height = distance, distance
	Spring.SetCameraState(state, 0)
	Test.waitFrames(10)
end

local function mouseTo(x, z)
	local screenX, screenY = Spring.WorldToScreenCoords(x, Spring.GetGroundHeight(x, z), z)
	probe.x, probe.y = math.floor(screenX + 0.5), math.floor(screenY + 0.5)
	probe.ground = { x, Spring.GetGroundHeight(x, z), z }
	Test.waitFrames(6)
end

local function button(number)
	probe.left = number == 1
	return grid:MousePress(probe.x, probe.y, number)
end

local function release()
	probe.left = false
	grid:MouseRelease(probe.x, probe.y, 1)
	Test.waitFrames(15)
end

local function keyDown() grid:KeyPress(KEY, {}, false) Test.waitFrames(4) end
local function keyUp() grid:KeyRelease(KEY) Test.waitFrames(4) end

local function pick(units, name)
	Spring.SelectUnitArray(units)
	Test.waitFrames(10)
	if name then
		Spring.SetActiveCommand(Spring.GetCmdDescIndex(-UnitDefNames[name].id))
		Test.waitFrames(4)
	end
end

local function picture(name)
	if not grid.PICTURES then return end
	probe.picture = name
	Test.waitFrames(6)
	-- Saving stops the engine for a moment, and the frames it then catches up on carry no new orders.
	Test.waitTime(1500, 3000)
end

local function queueOf(unitID)
	local texts = {}
	for i, command in ipairs(Spring.GetUnitCommands(unitID, -1)) do
		texts[i] = command.id < 0 and string.format('%d,%d', command.params[1], command.params[3]) or 'cmd' .. command.id
	end
	return texts
end

local function rest(texts, from)
	return table.concat(texts, ' ', from)
end

-- Places for count buildings in the snake order of a filled block, from a corner.
local function snake(left, top, columns, rows, size)
	local texts = {}
	for row = 0, rows - 1 do
		for i = 0, columns - 1 do
			local column = row % 2 == 0 and i or columns - 1 - i
			texts[#texts + 1] = string.format('%d,%d', left + (column + 0.5) * size, top + (row + 0.5) * size)
		end
	end
	return texts
end

local scenes = {}

--- Each building, from a drag over one box that starts and ends anywhere inside the corner buildings.
function scenes.box()
	local left, top = flatField('armafus', 3, 3)
	local builders = place({ { 'armack', left - 100, top - 100 }, { 'armck', left - 160, top - 100 } })
	look(left + 1.5 * BOX, top + 1.5 * BOX, 1500)
	for _, item in ipairs({ { 'armmmkr', 3, 1 }, { 'armafus', 2, 1 }, { 'armwin', 4, 2 } }) do
		local name, side = item[1], item[2]
		local units = { builders[item[3]] }
		local size = BOX / side
		pick(units, name)
		probe.shift, probe.alt = true, true
		mouseTo(left + BOX + size * 0.3, top + BOX + size * 0.7)
		local took = button(1)
		mouseTo(left + 2 * BOX - size * 0.6, top + 2 * BOX - size * 0.3)
		picture('box_' .. name)
		release()
		probe.shift, probe.alt = false, false
		grid:KeyRelease(SHIFT)
		local queue = queueOf(units[1])
		report('box', '%s taken=%s orders=%d exact=%s', name, tostring(took), #queue, tostring(rest(queue) == rest(snake(left + BOX, top + BOX, side, side, size))))
		Spring.GiveOrderToUnit(units[1], CMD.STOP, {}, 0)
		Test.waitFrames(15)
	end
end

--- Two builders at work on a queue that moves one box to the right.
function scenes.move()
	local left, top = flatField('armmmkr', 4, 3)
	local units = place({ { 'armack', left - 60, top - 60 }, { 'armack', left - 60, top + 60 } })
	look(left + 2 * BOX, top + 1.5 * BOX, 1700)
	pick(units, 'armmmkr')
	probe.shift, probe.alt = true, true
	mouseTo(left + 32, top + 32) button(1)
	mouseTo(left + 2 * BOX - 32, top + 2 * BOX - 32) release()
	probe.shift, probe.alt = false, false
	grid:KeyRelease(SHIFT)
	local wanted = snake(left, top, 6, 6, 64)
	local before = queueOf(units[1])
	report('move', 'queued=%d exact=%s', #before, tostring(rest(before) == rest(wanted)))

	local started
	Test.waitUntil(function()
		started = Spring.GetUnitIsBuilding(units[1])
		return started ~= nil
	end, 1800)
	Test.waitFrames(20)
	probe.idle = 0
	mouseTo(left + 96, top + 32)
	keyDown()
	mouseTo(left + 96 + BOX + 20, top + 32 + 10)
	picture('move')
	grid:KeyRelease(KEY)
	local shortest, frames = math.huge, 0
	repeat
		Test.waitFrames(1)
		frames = frames + 1
		shortest = math.min(shortest, #Spring.GetUnitCommands(units[1], -1), #Spring.GetUnitCommands(units[2], -1))
	until #Spring.GetUnitCommands(units[1], -1) ~= #before and #Spring.GetUnitCommands(units[1], -1) <= #before and frames > 10 or frames > 90
	Test.waitFrames(15)
	local moved = snake(left + BOX, top, 6, 6, 64)
	for i, unitID in ipairs(units) do
		local queue = queueOf(unitID)
		report('move', 'builder=%d queue=%d first=%s rest_exact=%s idle=%d shortest=%d still_building=%s', i, #queue, tostring(queue[1] == wanted[1]),
			tostring(rest(queue, 2) == rest(moved, 2)), probe.idle, shortest, tostring(Spring.GetUnitIsBuilding(unitID) == started))
	end
end

--- The last three of six move down, then the first two move further down.
function scenes.slice()
	local left, top = flatField('armmmkr', 3, 3)
	local units = place({ { 'armack', left - 400, top - 400 } })
	look(left + 1.5 * BOX, top + 1.5 * BOX, 1500)
	pick(units, 'armmmkr')
	probe.shift = true
	mouseTo(left + 32, top + 32) button(1)
	mouseTo(left + 6 * 64 - 32, top + 32) release()
	probe.shift = false
	grid:KeyRelease(SHIFT)
	mouseTo(left + 5 * 64, top + 32)
	keyDown()
	for _ = 1, 3 do grid:MouseWheel(true, 1) end
	mouseTo(left + 5 * 64, top + 32 + 128)
	picture('slice')
	button(1) release()
	Test.waitFrames(30)
	for _ = 1, 7 do grid:MouseWheel(false, -1) end
	mouseTo(left + 32, top + 160)
	button(3)
	mouseTo(left + 32, top + 160 + 256)
	picture('slice_second')
	keyUp()
	Test.waitFrames(30)
	local queue = rest(queueOf(units[1]))
	local function at(column, row) return string.format('%d,%d', left + column * 64 + 32, top + row * 64 + 32) end
	local wanted = rest({ at(0, 4), at(1, 4), at(2, 0), at(3, 2), at(4, 2), at(5, 2) })
	report('slice', 'exact=%s queue=%s wanted=%s', tostring(queue == wanted), queue, wanted)
end

--- A block over wind turbines: Phoenix Engine takes the blocked ones, the rest are normal orders.
function scenes.phoenix()
	local left, top = flatField('armmmkr', 3, 3)
	local x, z = left + BOX, top + BOX
	local all = { { 'armack', x - 60, z - 60 }, { 'armwin', x + 24, z + 24 }, { 'armwin', x + 168, z + 168 } }
	for i = 0, 15 do all[#all + 1] = { 'armnanotc', x - 40 - 48 * (i % 2), z - 90 + 48 * math.floor(i / 2) } end
	local units = place(all)
	look(x + 96, z + 96, 1300)
	pick({ units[1] }, 'armmmkr')
	probe.shift, probe.alt = true, true
	mouseTo(x + 32, z + 32) button(1)
	mouseTo(x + BOX - 32, z + BOX - 32)
	picture('phoenix')
	release()
	probe.shift, probe.alt = false, false
	grid:KeyRelease(SHIFT)
	local ordered = #queueOf(units[1])
	Spring.SelectUnitArray({})
	Spring.SendCommands('setmaxspeed 10', 'setminspeed 10')
	local function built()
		local count = 0
		for _, unitID in ipairs(Spring.GetTeamUnitsByDefs(0, UnitDefNames.armmmkr.id)) do
			if not Spring.GetUnitIsBeingBuilt(unitID) then count = count + 1 end
		end
		return count
	end
	local start = Spring.GetGameFrame()
	repeat Test.waitFrames(30) until built() == 9 or Spring.GetGameFrame() - start > 9000
	Spring.SendCommands('setminspeed 2', 'setmaxspeed 2')
	report('phoenix', 'ordered=%d converters=%d turbines=%d frames=%d', ordered, built(), #Spring.GetTeamUnitsByDefs(0, UnitDefNames.armwin.id), Spring.GetGameFrame() - start)
end

--- Pictures only: the outline before the click, blocked places in a block, and a queue of three kinds.
function scenes.looks()
	local left, top = flatField('armafus', 4, 3)
	local units = place({ { 'armack', left - 100, top - 100 }, { 'armsolar', left + 1.5 * BOX, top + 1.5 * BOX } })
	look(left + 2 * BOX, top + 1.5 * BOX, 1300)
	pick({ units[1] }, 'armmmkr')
	mouseTo(left + BOX + 90, top + 100)
	picture('hover')
	probe.shift, probe.alt = true, true
	mouseTo(left + 32, top + 32) button(1)
	mouseTo(left + 2 * BOX + 32, top + 2 * BOX - 32)
	picture('blocked')
	button(3)
	probe.left, probe.alt = false, false
	for row, name in ipairs({ 'armmmkr', 'armafus', 'armgmm' }) do
		if Spring.GetCmdDescIndex(-UnitDefNames[name].id) then
			pick({ units[1] }, name)
			mouseTo(left + 48, top + (row - 1) * BOX + 48) button(1)
			mouseTo(left + 1.9 * BOX, top + (row - 1) * BOX + 48) release()
		end
	end
	probe.shift = false
	grid:KeyRelease(SHIFT)
	mouseTo(left + 1.5 * BOX, top + BOX + 48)
	keyDown()
	probe.ctrl = true
	grid:MouseWheel(true, 1)
	probe.ctrl = false
	picture('mixed')
	mouseTo(left + 2.5 * BOX, top + 2 * BOX + 48)
	picture('mixed_moved')
	keyUp()
	report('looks', 'queue=%s', rest(queueOf(units[1])))
end

--- What a move of 200 builds costs when 20 builders share them: the longest frame, at a speed where
--- the frames follow each other without a pause.
function scenes.load()
	local left, top = flatField('armwin', 6, 3)
	local names = {}
	for i = 1, 20 do names[i] = { 'armck', left - 100 - 40 * (i % 4), top + 40 * math.floor(i / 4) } end
	local units = place(names)
	look(left + 3 * BOX, top + 1.5 * BOX, 2500)
	local function longestFrame(frames)
		local longest = 0
		for _ = 1, frames do
			local timer = Spring.GetTimer()
			Test.waitFrames(1)
			longest = math.max(longest, Spring.DiffTimers(Spring.GetTimer(), timer, true))
		end
		return longest
	end
	Spring.SendCommands('setmaxspeed 50', 'setminspeed 50')
	local orders = {}
	for i = 0, 199 do
		local x, z = left + 24 + 48 * (i % 20), top + 24 + 48 * math.floor(i / 20)
		orders[#orders + 1] = { -UnitDefNames.armwin.id, { x, Spring.GetGroundHeight(x, z), z, 0 }, CMD.OPT_SHIFT }
		if #orders == 100 then
			Spring.GiveOrderArrayToUnitArray(units, orders)
			orders = {}
		end
	end
	local placed = longestFrame(60)
	pick(units)
	mouseTo(left + 24, top + 24)
	keyDown()
	Test.waitFrames(60)
	local before = longestFrame(60)
	mouseTo(left + 24 + BOX, top + 24)
	local held = longestFrame(60)
	keyUp()
	local after = longestFrame(60)
	Spring.SendCommands('setminspeed 2', 'setmaxspeed 2')
	local queue = queueOf(units[1])
	report('load', 'queue=%d last=%s wanted=%d,%d longest_ms placed=%.1f before=%.1f held=%.1f moved=%.1f widget builds=%.1f move=%.1f hasLanded=%.1f', #queue, queue[#queue],
		left + 24 + 48 * 19 + BOX, top + 24 + 48 * 9, placed, before, held, after, probe.cost.builds or 0, probe.cost.move or 0, probe.cost.hasLanded or 0)
end

local function setup()
	grid = widgetHandler:FindWidget('Grid Snap')
	assert(grid, 'Grid Snap did not load')
	probe = grid.probe
end

local function test()
	local config = VFS.Include('LuaUI/grid_snap_config.lua', nil, VFS.RAW)
	grid.PICTURES = config.pictures
	if config.pictures then widgetHandler:EnableWidget('Building Grid GL4') end
	Spring.SendCommands('setminspeed ' .. config.speed, 'setmaxspeed ' .. config.speed)
	report('start', 'phoenix=%s split=%s insert=%s shapes=%s', tostring(WG.PhoenixEngine ~= nil), tostring(WG.build_split ~= nil), tostring(WG.CommandInsert ~= nil), tostring(WG.DrawUnitShapeGL4 ~= nil))
	for name in config.scenes:gmatch('%S+') do
		clearMap()
		scenes[name]()
	end
end

return { skip = skip, setup = setup, cleanup = clearMap, test = test }
