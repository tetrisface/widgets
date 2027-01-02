-- Run with: lua tests/cmd_grid_snap_test.lua
-- luacheck: globals widget widgetHandler WG CMD Game Spring UnitDefs gl GL include unpack math
-- luacheck: globals assert dofile error pcall print setmetatable

unpack = unpack or table.unpack

local CONVERTER, FUSION, SMALL_FUSION, MEX, BUILDER, GATE = 1, 2, 3, 4, 5, 6
local SHIFT, SNAP_KEY = 304, 295
local MY_TEAM = 0

local function def(squares, depth, extra)
	local result = { xsize = squares * 2, zsize = (depth or squares) * 2, extractsMetal = 0, needGeo = false, floatOnWater = true }
	for key, value in pairs(extra or {}) do
		result[key] = value
	end
	return result
end

UnitDefs = {
	[CONVERTER] = def(4), [FUSION] = def(6), [SMALL_FUSION] = def(5), [GATE] = def(16, 12),
	[MEX] = def(4, 4, { extractsMetal = 0.001 }), [BUILDER] = def(2),
}
Game = { mapSizeX = 6144, mapSizeZ = 6144 }
CMD = { STOP = 0, INSERT = 1, REMOVE = 2, MOVE = 10, OPT_META = 4, OPT_SHIFT = 32, OPT_CTRL = 64, OPT_ALT = 128 }
GL = setmetatable({}, { __index = function() return 0 end })
gl = setmetatable({ CreateList = function(draw) draw() return {} end }, {
	__index = function()
		return function(_, callback, ...)
			if type(callback) == 'function' then callback(...) end
		end
	end,
})

--------------------------------------------------------------------------------
-- A fake engine: the screen is the map from above, orders arrive when deliver() runs
--------------------------------------------------------------------------------

local world

local function has(bits, bit)
	return math.floor(bits / bit) % 2 == 1
end

local function push(queue, id, params, bits)
	world.tag = world.tag + 1
	queue[#queue + 1] = { id = id, params = params, tag = world.tag, options = { coded = bits, shift = has(bits, CMD.OPT_SHIFT) } }
end

local function sameBuild(a, id, params)
	return a.id == id and id < 0 and a.params[1] == params[1] and a.params[3] == params[3]
end

-- CCommandAI::GiveAllowedCommand, ExecuteInsert (at the end) and ExecuteRemove.
local function execute(unitID, id, params, bits)
	local queue = world.queues[unitID]
	if id == CMD.INSERT then
		assert(params[1] == -1 and has(bits, CMD.OPT_ALT), 'only an insert at the end is modelled')
		push(queue, params[2], { unpack(params, 4) }, params[3])
	elseif id == CMD.REMOVE then
		for _, tag in ipairs(params) do
			for i = #queue, 1, -1 do
				if queue[i].tag == tag then
					table.remove(queue, i)
				end
			end
			world.idle = world.idle or #queue == 0
		end
	else
		if not has(bits, CMD.OPT_SHIFT) then
			for i = #queue, 1, -1 do queue[i] = nil end
		end
		for i = #queue, 1, -1 do
			if sameBuild(queue[i], id, params) then
				table.remove(queue, i)
				return
			end
		end
		push(queue, id, params, bits)
	end
end

local function send(unitID, id, params, bits)
	world.sent[#world.sent + 1] = { unitID = unitID, id = id, params = params, bits = bits }
end

local function deliver()
	for _, order in ipairs(world.sent) do
		execute(order.unitID, order.id, order.params, order.bits)
	end
	world.sent = {}
end

Spring = {
	DiffTimers = function(a, b) return a - b end,
	Echo = function(text) world.echoes[#world.echoes + 1] = text end,
	GetActiveCommand = function() return 1, world.command end,
	GetBuildFacing = function() return world.facing end,
	GetBuildSpacing = function() return world.spacing end,
	GetCmdDescIndex = function(id) return 100 - id end,
	GetGameFrame = function() return world.frame end,
	GetGroundHeight = function() return 0 end,
	GetInvertQueueKey = function() return false end,
	GetModKeyState = function() return world.alt or false, world.ctrl or false, world.meta or false, world.shift or false end,
	GetMouseCursor = function() return world.cursor end,
	GetMouseState = function() return world.x, world.z, world.left or false end,
	GetMyTeamID = function() return MY_TEAM end,
	GetSelectedUnits = function() return world.selected end,
	GetSelectedUnitsCount = function() return #world.selected end,
	GetSpectatingState = function() return false end,
	GetTeamColor = function() return 0, 0.5, 1 end,
	GetTeamRulesParam = function() return BUILDER end,
	GetTeamStartPosition = function() return unpack(world.start) end,
	GetTimer = function() return world.time end,
	GetUnitCommands = function(unitID)
		local copy = {}
		for i, command in ipairs(world.queues[unitID] or {}) do copy[i] = command end
		return copy
	end,
	GetUnitDefID = function(unitID) return world.frames[unitID] and world.frames[unitID].defID end,
	GetUnitsInRectangle = function(x1, z1, x2, z2)
		local found = {}
		for unitID, frame in pairs(world.frames) do
			if frame.x >= x1 and frame.x <= x2 and frame.z >= z1 and frame.z <= z2 then found[#found + 1] = unitID end
		end
		return found
	end,
	GiveOrder = function(id, params, bits)
		for _, unitID in ipairs(world.selected) do send(unitID, id, params, bits) end
	end,
	GiveOrderArrayToUnitArray = function(units, orders)
		world.arrays = world.arrays + 1
		-- CSelectedUnitsHandler::SendCommandsToUnits drops a packet that is too long.
		local length = 17 + 2 * #units
		for _, order in ipairs(orders) do length = length + 7 + 4 * #order[2] end
		if length > 8192 then return end
		for _, unitID in ipairs(units) do
			for _, order in ipairs(orders) do send(unitID, order[1], order[2], order[3]) end
		end
	end,
	GiveOrderToUnit = send,
	IsAboveMiniMap = function() return false end,
	Pos2BuildPos = function(_, x, _, z) return x, 7, z end,
	SetActiveCommand = function(index) world.command = index > 0 and 100 - index or nil end,
	TestBuildOrder = function(_, x, _, z)
		for _, blocked in ipairs(world.blocked) do
			if blocked.x == x and blocked.z == z then return 0 end
		end
		return 2
	end,
	TraceScreenRay = function(x, z, onlyGround)
		if not onlyGround then return world.pointsAt, 1 end
		return 'ground', { x, 0, z }
	end,
}

local function makeWorld(overrides)
	world = {
		time = 0, x = 0, z = 0, facing = 0, spacing = 0, frame = 100, cursor = 'build', tag = 0, arrays = 0,
		selected = { 11 }, queues = { [11] = {} }, frames = {}, blocked = {}, sent = {}, echoes = {},
		start = { 0, 0, 0 },
	}
	for key, value in pairs(overrides or {}) do world[key] = value end
	return world
end

local FONT = { GetTextWidth = function(_, text) return #tostring(text) end }
for _, name in ipairs({ 'Begin', 'End', 'Print', 'SetTextColor' }) do FONT[name] = function() end end

include = function(path) return dofile(path) end

local function loadWidget()
	widget = {}
	WG = {
		fonts = { getFont = function() return FONT end },
		ExtractorSnap = {},
		resource_spot_finder = {
			isMetalMap = world.isMetalMap or false,
			GetClosestMexSpot = function(x, z) return { x = x, z = z } end,
			IsMexPositionValid = function(_, x, z) return world.metalAt and world.metalAt.x == x and world.metalAt.z == z or nil end,
		},
		['pregame-build'] = world.pregame and {
			getPreGameDefID = function() return world.pregame.defID end,
			setPreGamestartDefID = function(defID) world.pregame.defID = defID end,
			getBuildQueue = function() return world.pregame.queue end,
			setBuildQueue = function(queue) world.pregame.queue = queue end,
			forceRefresh = function() end,
		},
	}
	-- The game answers a user widget that calls anything else on the handler with a function that does nothing.
	widgetHandler = setmetatable({
		AddAction = function(_, name, func) world.action = { name = name, func = func } end,
		RemoveAction = function() end,
		RemoveWidget = function() world.removed = true end,
	}, { __index = function(_, name) error('not available to user widgets: ' .. name) end })
	dofile('Widgets/cmd_grid_snap/cmd_grid_snap.lua')
	widget:Initialize()
	return widget
end

--- One frame with the mouse at a position.
local function moveTo(x, z, dt)
	world.x, world.z = x, z
	world.time = world.time + (dt or 0.05)
	widget:Update(dt or 0.05)
	widget:DrawWorldPreUnit()
	widget:DrawScreen()
	widget:DrawScreenPost()
end

local function press(button)
	world.left = button == 1 or world.left
	return widget:MousePress(world.x, world.z, button)
end

local function release()
	world.left = false
	widget:MouseRelease(world.x, world.z, 1)
end

local function keyDown(key) return widget:KeyPress(key or SNAP_KEY, {}, false) end
local function keyUp(key) return widget:KeyRelease(key or SNAP_KEY) end

local function places(commands)
	local texts = {}
	for i, command in ipairs(commands) do
		texts[i] = string.format('%d,%d', command.params[1], command.params[3])
	end
	return table.concat(texts, ' ')
end

local function orderedPlaces()
	deliver()
	return places(world.queues[world.selected[1]])
end

local function queueOf(defID, ...)
	local queue = {}
	for _, x in ipairs({ ... }) do push(queue, -defID, { x, 7, 32, 0 }, CMD.OPT_SHIFT) end
	return queue
end

--------------------------------------------------------------------------------

local passed = 0

local function eq(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

local function test(name, run)
	makeWorld()
	local ok, message = pcall(run)
	if not ok then
		error(name .. '\n  ' .. message, 0)
	end
	passed = passed + 1
end

local INCLUDE = 'Widgets/cmd_grid_snap/include/'
local Lattice = dofile(INCLUDE .. 'lattice.lua')
local KeyHold = dofile(INCLUDE .. 'key_hold.lua')
local QueueSlice = dofile(INCLUDE .. 'queue_slice.lua')

--------------------------------------------------------------------------------
-- Packing
--------------------------------------------------------------------------------

-- The different places the cursor can reach inside the box from 192 to 384, all of them inside it.
local function slotsPerBox(squares, gap)
	local size, seen, count = squares * 16, {}, 0
	for value = 192, 383 do
		local centre = Lattice.snapAxis(value, size, size + gap * 16, 6144)
		if centre - size / 2 >= 192 and centre + size / 2 <= 384 and not seen[centre] then
			seen[centre], count = true, count + 1
		end
	end
	return count * count
end

test('a box holds 9 advanced converters, 4 advanced fusions and 4 buildings of 5x5', function()
	eq(slotsPerBox(4, 0), 9, '4x4')
	eq(slotsPerBox(6, 0), 4, '6x6')
	eq(slotsPerBox(5, 0), 4, '5x5')
	eq(slotsPerBox(3, 0), 16, '3x3')
	eq(slotsPerBox(12, 0), 1, '12x12')
end)

test('build spacing stays between the buildings of a box', function()
	eq(slotsPerBox(4, 1), 4, '4x4 with a gap of 1')
	eq(slotsPerBox(5, 2), 4, '5x5 with a gap of 2 fills the box')
end)

test('a building larger than a box starts at a line, and none leaves the map', function()
	eq(Lattice.snapAxis(500, 256, 256, 6144), 384 + 128, '16 squares wide')
	eq(Lattice.snapAxis(0, 64, 64, 6144), 32, 'left edge')
	eq(Lattice.snapAxis(510, 96, 96, 512), 384 + 48, 'right edge in the middle of a box')
end)

test('a block goes on without gaps over the lines of the boxes', function()
	local row = Lattice.block('line', 40, 40, 40 + 4 * 80, 40, 80, 80, 300)
	eq(#row, 5, 'five buildings')
	for i, position in ipairs(row) do
		eq(position.x, 40 + (i - 1) * 80, 'place ' .. i)
		eq(position.z, 40, 'straight')
	end
end)

test('a slightly slanted drag stays one row, a diagonal one steps by whole buildings', function()
	for _, position in ipairs(Lattice.block('line', 32, 32, 32 + 320, 32 + 30, 64, 64, 300)) do
		eq(position.z, 32, 'row')
	end
	local diagonal = Lattice.block('line', 32, 32, 32 + 192, 32 + 192, 64, 64, 300)
	eq(#diagonal, 4, 'count')
	eq(diagonal[4].x, 224, 'x'); eq(diagonal[4].z, 224, 'z')
end)

test('filled and hollow blocks have each place once, next to the one before', function()
	for shape, expected in pairs({ filled = 12, hollow = 10 }) do
		local block, seen = Lattice.block(shape, 400, 400, 400 - 3 * 64, 400 + 2 * 64, 64, 64, 300), {}
		eq(#block, expected, shape)
		for i, position in ipairs(block) do
			local key = position.x .. ',' .. position.z
			eq(seen[key], nil, shape .. ' repeats ' .. key)
			seen[key] = true
			if i > 1 then
				eq(math.abs(position.x - block[i - 1].x) + math.abs(position.z - block[i - 1].z), 64, shape .. ' step ' .. i)
			end
		end
	end
	eq(#Lattice.block('filled', 0, 0, 6000, 6000, 16, 16, 300), 300, 'limit')
end)

--------------------------------------------------------------------------------
-- Tap or hold
--------------------------------------------------------------------------------

test('a tap is short or still, a hold that did something is never a tap', function()
	local hold = KeyHold.new()
	hold:press(0, 100, 100)
	eq(hold:release(2), true, 'long but still')
	hold:press(0, 100, 100); hold:move(180, 100)
	eq(hold:release(0.1), true, 'short while the mouse moves')
	hold:press(0, 100, 100); hold:move(180, 100)
	eq(hold:release(0.5), false, 'hold and move')
	hold:press(0, 100, 100); hold:use()
	eq(hold:release(0.1), false, 'used')
	eq(hold:release(0.2), false, 'a release without a press')
end)

--------------------------------------------------------------------------------
-- The slice of the queue
--------------------------------------------------------------------------------

test('the wheel goes from the last build over all to the first build', function()
	local slice = QueueSlice.whole()
	local function range() return table.concat({ QueueSlice.range(slice, 3) }, '-') end
	for _, expected in ipairs({ '2-3', '3-3', '3-3' }) do
		slice = QueueSlice.scroll(slice, 3, true)
		eq(range(), expected, 'up')
	end
	for _, expected in ipairs({ '2-3', '1-3', '1-2', '1-1', '1-1' }) do
		slice = QueueSlice.scroll(slice, 3, false)
		eq(range(), expected, 'down')
	end
	slice = QueueSlice.slide(slice, true)
	eq(range(), '2-2', 'slide to the middle')
	slice = QueueSlice.slide(QueueSlice.slide(slice, true), true)
	eq(range(), '3-3', 'slide stops at the end')
end)

test('Ctrl + wheel stops between two kinds of building', function()
	local builds = {}
	for i, defID in ipairs({ CONVERTER, CONVERTER, CONVERTER, FUSION, FUSION }) do builds[i] = { defID = defID } end
	local tail = QueueSlice.scrollKind(QueueSlice.whole(), builds, true)
	eq(table.concat({ QueueSlice.range(tail, 5) }, '-'), '4-5', 'the fusions')
	local head = QueueSlice.scrollKind(QueueSlice.whole(), builds, false)
	eq(table.concat({ QueueSlice.range(head, 5) }, '-'), '1-3', 'the converters')
end)

test('the slice keeps its builds when the front of the queue is done', function()
	local builds = { { key = 'a' }, { key = 'b' }, { key = 'c' }, { key = 'd' } }
	local slice = QueueSlice.follow({ ahead = 2, behind = 1 }, builds, { builds[2], builds[3], builds[4] })
	eq(slice.ahead, 1, 'ahead'); eq(slice.behind, 1, 'behind')
	slice = QueueSlice.follow({ ahead = 0, behind = 3 }, builds, { builds[2], builds[3] })
	eq(slice.ahead + slice.behind, 0, 'a slice that is done becomes the whole queue')
end)

--------------------------------------------------------------------------------
-- Placing buildings
--------------------------------------------------------------------------------

test('a click places the building where the outline shows it, not at the cursor', function()
	makeWorld({ command = -CONVERTER })
	loadWidget()
	moveTo(200, 250)
	eq(WG.ExtractorSnap.position.x, 224, 'the game draws its squares at the snapped place')
	eq(press(1), true, 'the widget takes the click')
	eq(world.command, nil, 'the engine draws no preview of its own')
	release()
	eq(orderedPlaces(), '224,224', 'order')
	eq(world.command, nil, 'the building is off the cursor')
end)

test('a Shift drag packs a row and keeps the building on the cursor', function()
	makeWorld({ command = -CONVERTER, shift = true })
	loadWidget()
	moveTo(220, 220); press(1); moveTo(220 + 4 * 64, 230); release()
	eq(orderedPlaces(), '224,224 288,224 352,224 416,224 480,224', 'row')
	eq(world.command, -CONVERTER, 'still placing')
	world.shift = false
	keyUp(SHIFT)
	eq(world.command, nil, 'the release of Shift ends it')
end)

test('hold and move shifts the whole block by whole buildings and does not toggle', function()
	makeWorld({ command = -CONVERTER, shift = true, alt = true })
	loadWidget()
	moveTo(224, 224); press(1); moveTo(224 + 128, 224 + 64)
	keyDown()
	moveTo(352, 288); moveTo(352 + 20, 288 + 75); moveTo(352 + 60, 288 + 75)
	keyUp()
	moveTo(352 + 60, 288 + 75)
	release()
	eq(orderedPlaces(), '288,288 352,288 416,288 416,352 352,352 288,352', 'the 3x2 block, one right and one down')
	eq(#world.echoes, 0, 'no toggle')
end)

test('a tap turns snapping off and on, also in the middle of placing', function()
	makeWorld({ command = -CONVERTER })
	loadWidget()
	moveTo(200, 200)
	keyDown(); eq(keyUp(), true, 'the key goes to nobody else')
	moveTo(201, 200)
	eq(press(1), false, 'the engine places as always')
	world.left = false
	keyDown(); keyUp()
	moveTo(200, 200)
	eq(press(1), true, 'on again')
end)

test('Phoenix Engine takes the blocked buildings, the free ones are ordered', function()
	makeWorld({ command = -CONVERTER, shift = true, blocked = { { x = 288, z = 224 } } })
	loadWidget()
	local taken = {}
	WG.PhoenixEngine = {
		TakeBuild = function(id, params)
			local isBlocked = Spring.TestBuildOrder(-id, unpack(params)) == 0
			if isBlocked then taken[#taken + 1] = { params = params } end
			return isBlocked
		end,
	}
	moveTo(220, 220); press(1); moveTo(220 + 128, 220); release()
	eq(places(taken), '288,224', 'replacement')
	eq(orderedPlaces(), '224,224 352,224', 'orders')
end)

test('Space splits the block over several builders, and inserts it for one', function()
	makeWorld({ command = -CONVERTER, shift = true, meta = true, selected = { 11, 12 }, queues = { [11] = {}, [12] = {} } })
	loadWidget()
	local split, inserted = {}, {}
	WG.build_split = {
		isActive = function() return world.meta end,
		splitBuildings = function(units, buildings, options) split = { units = units, buildings = buildings, options = options } end,
	}
	WG.CommandInsert = {
		GiveOrders = function(id, params, options, replacements)
			inserted[#inserted + 1] = { id = id, params = replacements[1].orders[1], options = options }
			return world.meta
		end,
	}
	moveTo(220, 220); press(1); moveTo(290, 220); release()
	eq(#split.buildings, 2, 'split')
	eq(split.buildings[2].position[1], 288, 'place')
	eq(#world.sent + #inserted, 0, 'a split order is not given twice')

	world.selected = { 11 }
	moveTo(220, 220); press(1); moveTo(290, 220); release()
	eq(places(inserted), '224,224 288,224', 'inserted')
	eq(inserted[1].options.coded, CMD.OPT_META + CMD.OPT_SHIFT, 'keys')
	eq(#world.sent, 0, 'an inserted order is not given twice')
end)

test('Shift may go up just before the button', function()
	makeWorld({ command = -CONVERTER, shift = true })
	loadWidget()
	moveTo(220, 220); press(1); moveTo(220 + 64, 220)
	world.shift = false
	moveTo(220 + 64, 220); release()
	eq(orderedPlaces(), '224,224 288,224', 'the row stays')
end)

test('another button or Escape cancels the drag and keeps the building', function()
	for _, cancel in ipairs({ function() press(3) end, function() keyDown(27) end }) do
		makeWorld({ command = -CONVERTER, shift = true })
		loadWidget()
		moveTo(220, 220); press(1); moveTo(400, 220)
		cancel()
		eq(world.command, -CONVERTER, 'building')
		release()
		eq(#world.sent, 0, 'orders')
	end
end)

test('clicks on panels and around a building stay with the game', function()
	makeWorld({ command = -CONVERTER, cursor = 'cursornormal' })
	loadWidget()
	moveTo(220, 220)
	eq(press(1), false, 'panel')
	makeWorld({ command = -CONVERTER, shift = true, ctrl = true, pointsAt = 'unit' })
	loadWidget()
	moveTo(220, 220)
	eq(press(1), false, 'around')
end)

test('extractors snap on metal maps only, elsewhere the metal spot wins', function()
	makeWorld({ command = -MEX })
	loadWidget()
	moveTo(220, 220)
	eq(press(1), false, 'spots')
	makeWorld({ command = -MEX, isMetalMap = true })
	loadWidget()
	moveTo(220, 220); press(1); release()
	eq(orderedPlaces(), '224,224', 'metal everywhere')
end)

--------------------------------------------------------------------------------
-- Moving the queue
--------------------------------------------------------------------------------

test('hold and move shifts the whole queue for all builders, and nobody runs out of work', function()
	makeWorld({ selected = { 11, 12 } })
	for _, unitID in ipairs(world.selected) do
		world.queues[unitID] = queueOf(CONVERTER, 32, 96, 160)
		push(world.queues[unitID], CMD.MOVE, { 999, 0, 999 }, CMD.OPT_SHIFT)
	end
	loadWidget()
	moveTo(96, 32); keyDown(); moveTo(96 + 64, 32); keyUp()
	moveTo(160, 32)
	eq(world.arrays, 1, 'builders with the same queue share the orders')
	deliver()
	for _, unitID in ipairs(world.selected) do
		eq(places(world.queues[unitID]), '96,32 160,32 224,32 999,999', 'queue of ' .. unitID)
	end
	eq(world.idle or false, false, 'no empty queue on the way')
	eq(#world.echoes, 0, 'no toggle')
end)

test('a queue of 400 builds moves without a loss', function()
	local queue = {}
	for i = 0, 399 do push(queue, -CONVERTER, { 32 + 64 * (i % 40), 7, 32 + 64 * math.floor(i / 40), 0 }, CMD.OPT_SHIFT) end
	world.queues[11] = queue
	loadWidget()
	moveTo(32, 32); keyDown(); moveTo(32, 32 + 64); keyUp(); moveTo(32, 96); deliver()
	eq(#queue, 400, 'builds')
	for i, command in ipairs(queue) do
		eq(command.params[1], 32 + 64 * ((i - 1) % 40), 'x of ' .. i)
		eq(command.params[3], 96 + 64 * math.floor((i - 1) / 40), 'z of ' .. i)
	end
end)

test('a slice moves alone, and a click puts it down and goes on', function()
	world.queues[11] = queueOf(CONVERTER, 32, 96, 160)
	loadWidget()
	moveTo(160, 32); keyDown()
	eq(widget:MouseWheel(true, 1), true, 'the camera does not zoom')
	widget:MouseWheel(true, 1)
	moveTo(160, 32); moveTo(160, 32 + 128)
	eq(press(1), true, 'click')
	release()
	moveTo(160, 160); deliver(); moveTo(160, 160)
	eq(places(world.queues[11]), '32,32 96,32 160,160', 'the last one moved')
	for _ = 1, 4 do widget:MouseWheel(false, -1) end
	moveTo(32, 160); moveTo(32, 32); press(3); moveTo(32, 32 + 64)
	keyUp(); moveTo(32, 96); deliver()
	eq(places(world.queues[11]), '32,96 96,32 160,160', 'then the first one')
end)

test('a second move waits until the builders show the first one', function()
	world.queues[11] = queueOf(CONVERTER, 32, 96)
	loadWidget()
	moveTo(32, 32); keyDown(); moveTo(32, 96); press(1); release()
	moveTo(32, 96)
	local first = #world.sent
	moveTo(32, 160); press(1); release(); moveTo(32, 160)
	eq(#world.sent, first, 'not yet')
	deliver(); moveTo(32, 160); moveTo(32, 160); deliver()
	keyUp()
	eq(places(world.queues[11]), '32,160 96,160', 'both moves')
end)

test('a build that cannot move stays, and so does what would land on it', function()
	world.queues[11] = queueOf(CONVERTER, 32, 96, 160)
	world.blocked = { { x = 224, z = 32 } }
	loadWidget()
	moveTo(32, 32); keyDown(); moveTo(96, 32); keyUp(); moveTo(96, 32); deliver()
	eq(places(world.queues[11]), '32,32 96,32 160,32', 'a full row has nowhere to go')
	world.blocked = { { x = 160, z = 96 } }
	moveTo(32, 32); keyDown(); moveTo(32, 96); keyUp(); moveTo(32, 96); deliver()
	eq(places(world.queues[11]), '32,96 96,96 160,32', 'only the blocked one stays')
end)

test('a build that has begun is not part of the queue to move', function()
	world.queues[11] = queueOf(CONVERTER, 32, 96)
	world.frames[50] = { defID = CONVERTER, x = 32, z = 32 }
	world.blocked = { { x = 32, z = 32 } }
	loadWidget()
	moveTo(96, 32); keyDown(); moveTo(96, 96); keyUp(); moveTo(96, 96); deliver()
	eq(places(world.queues[11]), '32,32 96,96', 'queue')
end)

test('an extractor in the queue moves only to metal', function()
	world.queues[11] = queueOf(MEX, 32)
	loadWidget()
	moveTo(32, 32); keyDown(); moveTo(32, 96); keyUp(); moveTo(32, 96); deliver()
	eq(places(world.queues[11]), '32,32', 'no metal there')
	world.metalAt = { x = 32, z = 96 }
	moveTo(32, 32); keyDown(); moveTo(32, 96); keyUp(); moveTo(32, 96); deliver()
	eq(places(world.queues[11]), '32,96', 'metal')
end)

test('the right button takes the move back', function()
	world.queues[11] = queueOf(CONVERTER, 32)
	loadWidget()
	moveTo(32, 32); keyDown(); moveTo(32, 160)
	eq(press(3), true, 'no move order')
	keyUp(); moveTo(32, 160)
	eq(#world.sent, 0, 'orders')
end)

test('without a queue the key only toggles and the wheel zooms', function()
	loadWidget()
	moveTo(32, 32); keyDown()
	eq(widget:MouseWheel(true, 1), false, 'wheel')
	keyUp()
	eq(world.echoes[1], 'Grid Snap: off', 'toggle')
end)

--------------------------------------------------------------------------------
-- Before the game starts
--------------------------------------------------------------------------------

local function pregameWorld(queue, defID, overrides)
	local settings = { frame = 0, pregame = { queue = queue, defID = defID } }
	for key, value in pairs(overrides or {}) do settings[key] = value end
	makeWorld(settings)
	loadWidget()
end

local function pregamePlaces()
	local texts = {}
	for i, entry in ipairs(world.pregame.queue) do texts[i] = string.format('%d,%d', entry[2], entry[4]) end
	return table.concat(texts, ' ')
end

test('pregame: a drag adds to the queue, beside the commander and not on it', function()
	pregameWorld({ { CONVERTER, 800, 0, 800, 0 } }, CONVERTER, { shift = true, start = { 288, 0, 224 } })
	moveTo(220, 220); press(1); moveTo(220 + 128, 220); release()
	eq(pregamePlaces(), '800,800 224,224 352,224', 'queue')
	eq(world.pregame.defID, CONVERTER, 'still placing')
end)

test('pregame: without Shift a click replaces the queue, and a click on a queued one removes it', function()
	pregameWorld({ { CONVERTER, 800, 0, 800, 0 } }, CONVERTER)
	moveTo(220, 220); press(1); release()
	eq(pregamePlaces(), '224,224', 'replaced')
	world.pregame.defID, world.shift = CONVERTER, true
	moveTo(221, 220); press(1); release()
	eq(pregamePlaces(), '', 'removed')
end)

test('pregame: the spacing keys count for the block', function()
	pregameWorld({}, CONVERTER, { shift = true })
	world.action.func(nil, nil, { 'inc' })
	moveTo(220, 220); press(1); moveTo(220 + 80, 220); release()
	eq(pregamePlaces(), '224,224 304,224', 'one square between')
end)

test('pregame: the queue moves, move orders stay', function()
	pregameWorld({ { CONVERTER, 32, 0, 32, 0 }, { -CMD.MOVE, 500, 0, 500 }, { FUSION, 240, 0, 48, 0 } })
	moveTo(32, 32); keyDown(); moveTo(32, 32 + 64); keyUp(); moveTo(32, 96)
	eq(pregamePlaces(), '32,96 500,500 240,112', 'queue')
end)

print(passed .. ' tests passed')
