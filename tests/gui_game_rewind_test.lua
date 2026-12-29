-- Run with: lua tests/gui_game_rewind_test.lua
-- luacheck: globals _G type setmetatable dofile print os pcall error next include assert select tostring
-- luacheck: globals GL gl Spring UnitDefs FeatureDefs WeaponDefs Engine Game WG VFS widget widgetHandler
-- Covers Game Rewind: what the recorder writes, and that the view shows a recorded game as it was:
-- unit moves across chunk borders, a unit ID that is used again, health, shots and orders.

local ROOT = 'Widgets/gui_game_rewind/include/'
function include(path)
	return dofile(path)
end
local Codec = dofile(ROOT .. 'codec.lua')
local History = dofile(ROOT .. 'history.lua')

local failures = 0

local function eq(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

local function near(actual, expected, tolerance, message)
	if type(actual) ~= 'number' or math.abs(actual - expected) > tolerance then
		error(string.format('%s: expected %s within %s, got %s', message, tostring(expected), tostring(tolerance), tostring(actual)), 2)
	end
end

local function test(name, body)
	local ok, message = pcall(body)
	print((ok and '  ok   ' or '  FAIL ') .. name)
	if not ok then
		failures = failures + 1
		print('         ' .. tostring(message))
	end
end

-- The engine packs with VFS.PackU16. This one refuses what that would damage silently.
local function pack(array, count)
	local parts = {}
	for i = 1, count do
		local value = array[i]
		assert(type(value) == 'number' and value == math.floor(value) and value >= 0 and value <= 65535, 'not a u16: ' .. tostring(value))
		parts[i] = string.char(value % 256, math.floor(value / 256))
	end
	return table.concat(parts)
end

local function unpack16(packed)
	local array = {}
	for i = 1, #packed / 2 do
		local low, high = packed:byte(2 * i - 1, 2 * i)
		array[i] = low + 256 * high
	end
	return array
end

local function newHistory(maxBytes)
	return History.new({ chunkFrames = 450, maxBytes = maxBytes or 1e9, pack = pack, unpack = unpack16 })
end

-- Seals every chunk that waits for it.
local function settle(history)
	for _ = 1, 100 do
		history:step()
	end
end

--------------------------------------------------------------------------------
print('codec')
--------------------------------------------------------------------------------

test('a position and a heading come back as they went in', function()
	local codec = Codec.new(16384, 12288, -300, 900)
	near(codec.unX(codec.x(8123.4)), 8123.4, 0.5, 'x')
	near(codec.unZ(codec.z(11.2)), 11.2, 0.5, 'z')
	near(codec.unY(codec.y(-250.7)), -250.7, 0.5, 'y')
	near(codec.unHeading(codec.heading(16384)), math.pi / 2, 0.001, 'east')
	near(codec.unHeading(codec.heading(-32768)), -math.pi, 0.001, 'north')
end)

test('the lean of a unit comes back within half a degree, and level is level', function()
	local codec = Codec.new(8192, 8192, 0, 500)
	local x, z = codec.unLean(codec.lean(0, 0))
	eq(x == 0 and z == 0, true, 'a unit on level ground')
	x, z = codec.unLean(codec.lean(0.5, -0.3))
	near(x, 0.5, 0.005, 'x of the up direction')
	near(z, -0.3, 0.005, 'z of the up direction')
	x, z = codec.unLean(codec.lean(-1.5, 7))
	eq(x == -1 and z == 1, true, 'a value off the range stops at its end')
end)

test('a value off the range stops at the end of the range', function()
	local codec = Codec.new(16384, 12288, -300, 900)
	eq(codec.x(-90000), 0, 'far west')
	eq(codec.x(90000), 65535, 'far east')
	eq(codec.y(1e9), 65535, 'far up')
	eq(codec.y(0 / 0), 0, 'not a number')
	near(codec.unX(codec.x(-1500)), -1500, 0.5, 'a plane just off the map keeps its place')
end)

--------------------------------------------------------------------------------
print('history')
--------------------------------------------------------------------------------

test('records read back the same before and after their chunk is sealed', function()
	local history = newHistory()
	history:roll(0)
	history:key(7, 31, 2, 100, 200, 300, 400, 255, 32639, 0)
	history:life(3, 9, 1, 44, 1, 10, 20, 30, 40, 513, 32639)
	history:hp(8, 9, 300)
	local function check(label)
		local chunk = history:read(history:find(5))
		eq(chunk.first, 0, label .. ' first frame')
		eq(chunk.n.key, History.STRIDE.key, label .. ' key values')
		eq(chunk.data.key[1], 7, label .. ' key id')
		eq(chunk.data.key[8], 255, label .. ' key health')
		eq(chunk.n.life, History.STRIDE.life, label .. ' life values')
		eq(chunk.data.life[1], 3 + History.BIAS, label .. ' life frame')
		eq(chunk.data.life[2], 9, label .. ' life id')
		eq(chunk.data.life[10], 513, label .. ' life health')
		eq(chunk.data.hp[3], 300, label .. ' hp')
	end
	check('open')
	history:roll(450)
	history:roll(900)
	settle(history)
	eq(history.chunks[history:find(5)].sealed, true, 'the chunk two back is sealed')
	check('sealed')
end)

test('a segment that ends in the next chunk is in both chunks', function()
	local history = newHistory()
	history:roll(0)
	history:roll(450)
	history:seg(440, 5, 30, 1, 2, 3, 4, 32639)
	local first, second = history:read(history:find(440)), history:read(history:find(450))
	eq(first.n.seg, History.STRIDE.seg, 'in the chunk it starts in')
	eq(first.data.seg[1], 440 + History.BIAS, 'start in the first chunk')
	eq(second.n.seg, History.STRIDE.seg, 'in the chunk it ends in')
	eq(second.data.seg[1], History.BIAS - 10, 'start before the second chunk')
	eq(second.data.seg[3], 30, 'duration')
end)

test('a record older than the open chunks is refused', function()
	local history = newHistory()
	history:roll(0)
	history:roll(450)
	history:roll(900)
	eq(history:hp(100, 1, 255), false, 'two chunks back')
	eq(history:hp(500, 1, 255), true, 'one chunk back')
end)

test('the oldest chunks go when the history is over its size', function()
	local history = newHistory(4000)
	for chunk = 0, 9 do
		history:roll(chunk * 450)
		for i = 1, 100 do
			history:hp(chunk * 450 + i, i, 255)
		end
		settle(history)
	end
	local first, last = history:range()
	eq(first > 0, true, 'the first chunk is gone')
	eq(last >= 9 * 450, true, 'the newest stays')
	eq(history:find(10), nil, 'a frame of a dropped chunk')
	eq(history:size() <= 4000 + 2 * 100 * 3 * 16, true, 'size near the limit')
end)

test('a frame outside the history is not found', function()
	local history = newHistory()
	eq(history:find(0), nil, 'empty history')
	eq(history:range(), nil, 'empty range')
	history:roll(450)
	history.now = 500
	eq(history:find(449), nil, 'before the first chunk')
	eq(history:find(450), history.tail, 'first frame')
	eq(history:find(500), history.tail, 'newest frame')
	eq(history:find(501), nil, 'after the newest frame')
end)

--------------------------------------------------------------------------------
-- A game small enough to script: units are tables the test moves, the recorder reads them through
-- its engine port as the widget reads the real game.
--------------------------------------------------------------------------------

local Ballistics = dofile(ROOT .. 'ballistics.lua')
local Recorder = dofile(ROOT .. 'recorder.lua')

local TANK, TURRET = 1, 2
local EAST = 16384

local function newGame(config, maxBytes)
	local game = { frame = 0, units = {} }
	game.codec = Codec.new(8192, 8192, 0, 500)
	game.history = newHistory(maxBytes)
	game.recorder = Recorder.new({
		history = game.history,
		codec = game.codec,
		config = config,
		engine = {
			position = function(id)
				local unit = game.units[id]
				if unit then
					return unit.x, unit.y, unit.z
				end
			end,
			heading = function(id)
				return game.units[id] and game.units[id].heading
			end,
			health = function(id)
				local unit = game.units[id]
				if unit then
					return unit.health, unit.build
				end
			end,
			lean = function(id)
				local unit = game.units[id]
				return unit and unit.lean or 0, 0
			end,
			-- Only a unit with a pose of its own for its work says whether it works.
			active = function(id)
				return game.units[id] and game.units[id].working
			end,
		},
		defs = {
			mobile = function(def) return def == TANK end,
			height = function() return 20 end,
			weapon = function(weapon) return game.weapons and game.weapons[weapon] end,
			flight = Ballistics.flight,
		},
	})

	function game:add(id, def, x, z, heading, team)
		self.units[id] = { x = x, y = 10, z = z, heading = heading or 0, health = 1, build = 1 }
		self.recorder:unitAdded(id, def, team or 0)
		return self.units[id]
	end

	function game:remove(id, died)
		self.recorder:unitRemoved(id, died)
		self.units[id] = nil
	end

	--- @param move function|nil called with the frame before the recorder sees it
	function game:run(frames, move)
		for _ = 1, frames do
			self.frame = self.frame + 1
			if move then
				move(self.frame)
			end
			self.recorder:frame(self.frame)
		end
	end

	return game
end

-- Records of a stream over the whole history. A move that is in two chunks counts once.
local function records(history, stream)
	local total = 0
	for index = history.head, history.tail do
		local chunk = history:read(index)
		for i = 1, chunk.n[stream], History.STRIDE[stream] do
			if stream == 'key' or chunk.data[stream][i] >= History.BIAS then
				total = total + 1
			end
		end
	end
	return total
end

--------------------------------------------------------------------------------
print('recorder')
--------------------------------------------------------------------------------

test('a unit that stands costs no record', function()
	local game = newGame()
	game:run(1)
	game:add(1, TANK, 1000, 1000)
	game:add(2, TURRET, 2000, 1000)
	game:run(1200)
	eq(records(game.history, 'seg'), 0, 'moves')
	eq(records(game.history, 'hp'), 0, 'health changes')
	eq(records(game.history, 'life'), 2, 'one record per unit that came in sight')
end)

test('a straight move costs a record per 150 frames, not per sample', function()
	local game = newGame()
	game:run(1)
	local tank = game:add(1, TANK, 1000, 1000, EAST)
	game:run(300, function() tank.x = tank.x + 2 end)
	local moves = records(game.history, 'seg')
	eq(moves >= 1 and moves <= 3, true, 'moves: ' .. moves)
end)

test('health is recorded when its level changes, not at every hit', function()
	local game = newGame()
	game:run(1)
	local turret = game:add(2, TURRET, 2000, 1000)
	game:run(10)
	turret.health = 0.5
	for _ = 1, 20 do
		game.recorder:damaged(2)
		game:run(1)
	end
	eq(records(game.history, 'hp'), 1, 'records')
	local chunk = game.history:read(game.history.tail)
	eq(chunk.data.hp[3], 128 + 255 * 256, 'half health, built')
end)

test('a repair is found without a hit', function()
	local game = newGame()
	game:run(1)
	local turret = game:add(2, TURRET, 2000, 1000)
	turret.health = 0.5
	game.recorder:damaged(2)
	game:run(5)
	turret.health = 1
	game:run(120)
	eq(records(game.history, 'hp'), 2, 'the hit and the repair')
end)

test('every unit in sight is in the keyframe of a new chunk', function()
	local game = newGame()
	game:run(1)
	game:add(1, TANK, 1000, 1000)
	game:add(2, TURRET, 2000, 1000)
	game:run(460)
	local chunk = game.history:read(game.history.tail)
	eq(chunk.first, 450, 'the chunk starts at a multiple of its length')
	eq(chunk.n.key, 2 * History.STRIDE.key, 'two units')
end)

--------------------------------------------------------------------------------
-- A stage that keeps what the view shows and places a unit as the vertex shader does: on the
-- straight line from pose A to pose B.
--------------------------------------------------------------------------------

local View = dofile(ROOT .. 'view.lua')

local function newStage()
	local stage = { units = {}, clears = 0, shotCount = 0, orderCount = 0 }
	stage.clear = function()
		stage.units, stage.clears = {}, stage.clears + 1
	end
	stage.unit = function(id, def, team, hp, build, ax, ay, az, ah, af, bx, by, bz, bh, bf, idle, leanA, _, leanB, _, walked)
		stage.units[id] = {
			def = def, team = team, hp = hp, build = build, ax = ax, ay = ay, az = az, ah = ah, af = af, bx = bx, by = by, bz = bz, bh = bh, bf = bf,
			idle = idle, leanA = leanA, leanB = leanB, walked = walked,
		}
	end

	--- @return number elmos the unit has walked at a frame: what its steps go by
	function stage:walked(id, frame)
		local unit = self.units[id]
		local t = unit.bf > unit.af and math.max(0, math.min(1, (frame - unit.af) / (unit.bf - unit.af))) or 1
		return unit.walked + t * math.sqrt((unit.bx - unit.ax) ^ 2 + (unit.bz - unit.az) ^ 2)
	end

	--- @return number how far the unit leans along x at a frame
	function stage:lean(id, frame)
		local unit = self.units[id]
		local t = unit.bf > unit.af and math.max(0, math.min(1, (frame - unit.af) / (unit.bf - unit.af))) or 1
		return unit.leanA + (unit.leanB - unit.leanA) * t
	end
	stage.unitGone = function(id)
		stage.units[id] = nil
	end
	stage.shots = function(array, count)
		stage.shotList, stage.shotCount = array, count
	end
	stage.orders = function(array, count)
		stage.orderList, stage.orderCount = array, count
	end

	--- @return number|nil x, z, heading in radians
	function stage:pose(id, frame)
		local unit = self.units[id]
		if not unit then
			return nil
		end
		local t = 1
		if unit.bf > unit.af then
			t = math.max(0, math.min(1, (frame - unit.af) / (unit.bf - unit.af)))
		end
		local turn = (unit.bh - unit.ah + math.pi) % (2 * math.pi) - math.pi
		return unit.ax + (unit.bx - unit.ax) * t, unit.az + (unit.bz - unit.az) * t, unit.ah + turn * t
	end

	return stage
end

-- Drives a unit like the engine does: a speed along its heading and a turn rate, per frame.
-- `script` is a list of { frames, speed, turn (engine heading units per frame) }.
local function driver(unit, script)
	local step, left = 1, script[1][1]
	return function()
		while left == 0 and script[step + 1] do
			step = step + 1
			left = script[step][1]
		end
		if left == 0 then
			return
		end
		left = left - 1
		local radians = unit.heading * math.pi / 32768
		unit.x = unit.x + math.sin(radians) * script[step][2]
		unit.z = unit.z + math.cos(radians) * script[step][2]
		unit.heading = (unit.heading + script[step][3] + 32768) % 65536 - 32768
	end
end

-- Runs the game and keeps where the unit was at every frame.
local function runAndKeep(game, unit, frames, move)
	local truth = {}
	game:run(frames, function(frame)
		move(frame)
		truth[frame] = { x = unit.x, z = unit.z, heading = unit.heading * math.pi / 32768 }
	end)
	return truth
end

-- The largest and the mean distance between the view and the game over the frames.
local function errors(stage, id, truth, first, last, show)
	local worst, sum, count = 0, 0, 0
	for frame = first, last do
		show(frame)
		local x, z = stage:pose(id, frame)
		if not x then
			error('unit ' .. id .. ' is not on the stage at frame ' .. frame, 2)
		end
		local off = math.sqrt((x - truth[frame].x) ^ 2 + (z - truth[frame].z) ^ 2)
		worst, sum, count = math.max(worst, off), sum + off, count + 1
	end
	return worst, sum / count
end

local PATH = { { 200, 2, 0 }, { 30, 2, 546 }, { 220, 2, 0 }, { 100, 0, 0 }, { 30, 1, -546 }, { 400, 3, 0 }, { 60, 0, 300 }, { 300, 2, 10 } }
local PATH_FRAMES = 1340

--------------------------------------------------------------------------------
print('view')
--------------------------------------------------------------------------------

test('a seek to any frame shows the unit where it was', function()
	local game = newGame()
	game:run(1)
	local tank = game:add(1, TANK, 1000, 1000, EAST)
	local truth = runAndKeep(game, tank, PATH_FRAMES, driver(tank, PATH))
	game.recorder:flush()
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	local worst, mean = errors(stage, 1, truth, 2, game.frame - 15, function(frame)
		eq(view:seek(frame), true, 'seek to ' .. frame)
	end)
	-- The path changes speed in one frame, which no unit of the game does: between two samples, 15
	-- frames apart, the view is then off by up to a quarter of the speed change times 15.
	eq(worst <= 11, true, 'largest error ' .. worst)
	eq(mean <= 2, true, 'mean error ' .. mean)
end)

test('playing forward shows the same as a seek, also in steps of several frames', function()
	for _, step in ipairs({ 1, 7 }) do
		local game = newGame()
		game:run(1)
		local tank = game:add(1, TANK, 1000, 1000, EAST)
		local truth = runAndKeep(game, tank, PATH_FRAMES, driver(tank, PATH))
		game.recorder:flush()
		local stage = newStage()
		local view = View.new(game.history, game.codec, stage)
		view:seek(2)
		local worst = errors(stage, 1, truth, 2, game.frame - 15, function(frame)
			if (frame - 2) % step == 0 then
				eq(view:advance(frame), true, 'advance to ' .. frame)
			end
		end)
		eq(stage.clears, 1, 'no seek while playing forward (step ' .. step .. ')')
		eq(worst <= 8 + 3 * step, true, 'largest error ' .. worst .. ' at step ' .. step)
	end
end)

test('playing forward through many sealed chunks, next to a seek in the same history, shows no unit twice moved', function()
	local game = newGame()
	game:run(1)
	local tanks, truth = {}, {}
	for id = 1, 6 do
		tanks[id] = game:add(id, TANK, 500, 400 * id, EAST)
	end
	game:run(12 * 450, function(frame)
		truth[frame] = {}
		for id = 1, 6 do
			tanks[id].x = tanks[id].x + 0.2 + 0.1 * id
			truth[frame][id] = tanks[id].x
		end
	end)
	game.recorder:flush()
	settle(game.history)
	local stage, other = newStage(), newStage()
	local view, second = View.new(game.history, game.codec, stage), View.new(game.history, game.codec, other)
	view:seek(10)
	local worst = 0
	for frame = 11, game.frame - 20, 3 do
		view:advance(frame)
		-- Another reader of the same history makes it drop the unpacked copy of the chunk the first
		-- one is on.
		if frame % 100 < 3 then
			second:seek(5)
			second:seek(460)
			second:seek(910)
			second:seek(1360)
		end
		for id = 1, 6 do
			worst = math.max(worst, math.abs(stage:pose(id, frame) - truth[frame][id]))
		end
	end
	eq(stage.clears, 1, 'no seek while playing forward')
	eq(worst <= 4, true, 'largest error ' .. worst)
end)

test('a rewind far behind a game that runs on stays right when its chunk is sealed under it', function()
	local game = newGame()
	game:run(1)
	local tank = game:add(1, TANK, 500, 500, EAST)
	local truth = {}
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	local worst = 0
	for frame = 2, 3600 do
		game:run(1, function()
			tank.x = tank.x + 0.5
			truth[frame] = tank.x
		end)
		local shown = frame - 800
		if shown == 10 then
			view:seek(shown)
		elseif shown > 10 then
			view:advance(shown)
			worst = math.max(worst, math.abs(stage:pose(1, shown) - truth[shown]))
		end
	end
	eq(stage.clears, 1, 'no seek')
	eq(worst <= 4, true, 'largest error ' .. worst)
end)

test('a unit that moves across a chunk border moves in the view right after it', function()
	local game = newGame()
	game:run(1)
	local tank = game:add(1, TANK, 1000, 1000, EAST)
	local truth = runAndKeep(game, tank, 520, function() tank.x = tank.x + 2 end)
	game.recorder:flush()
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	for _, frame in ipairs({ 450, 451, 455, 460, 470 }) do
		view:seek(frame)
		near(stage:pose(1, frame), truth[frame].x, 4, 'x at frame ' .. frame)
	end
end)

test('while the game runs on, the view keeps up with it', function()
	local game = newGame()
	game.recorder.eager = true
	game:run(1)
	local tank = game:add(1, TANK, 1000, 1000, EAST)
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	local move = driver(tank, PATH)
	local truth = runAndKeep(game, tank, 100, move)
	view:seek(60)
	for frame = 101, 900 do
		truth[frame] = nil
		game:run(1, function() move() truth[frame] = { x = tank.x, z = tank.z } end)
		local shown = frame - 16 -- one sample interval and a frame behind the game
		eq(view:advance(shown), true, 'advance to ' .. shown)
		local x, z = stage:pose(1, shown)
		local off = math.sqrt((x - truth[shown].x) ^ 2 + (z - truth[shown].z) ^ 2)
		eq(off <= 8, true, 'error ' .. off .. ' at frame ' .. shown)
	end
	eq(stage.clears, 1, 'no seek')
end)

test('a new unit with the ID of a dead one does not take its last move', function()
	local game = newGame()
	game:run(1)
	local old = game:add(5, TANK, 1000, 1000, EAST)
	game:run(100, function() old.x = old.x + 2 end)
	game:remove(5, true)
	game:add(5, TANK, 3000, 3000, 0)
	game:run(200)
	game.recorder:flush()
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	for _, frame in ipairs({ 102, 150, 250 }) do
		view:seek(frame)
		local x, z = stage:pose(5, frame)
		near(x, 3000, 1, 'x after a seek to ' .. frame)
		near(z, 3000, 1, 'z after a seek to ' .. frame)
	end
	view:seek(50)
	near(stage:pose(5, 50), 1000 + 2 * 49, 4, 'the old unit before it died')
	for frame = 51, 250, 4 do
		view:advance(frame)
	end
	local x, z = stage:pose(5, 250)
	near(x, 3000, 1, 'x after playing over the death')
	near(z, 3000, 1, 'z after playing over the death')
end)

test('a unit that died is gone from the view, one that left sight too', function()
	local game = newGame()
	game:run(1)
	game:add(1, TANK, 1000, 1000)
	game:add(2, TURRET, 2000, 1000)
	game:run(50)
	game:remove(1, true)
	game:run(50)
	game:remove(2, false)
	game:run(500)
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	view:seek(40)
	eq(stage.units[1] ~= nil and stage.units[2] ~= nil, true, 'both at frame 40')
	view:advance(60)
	eq(stage.units[1], nil, 'the dead one at frame 60')
	eq(stage.units[2] ~= nil, true, 'the other one at frame 60')
	view:seek(470)
	eq(next(stage.units), nil, 'none in the next chunk')
end)

test('health and build progress in the view follow the game', function()
	local game = newGame()
	game:run(1)
	local turret = game:add(2, TURRET, 2000, 1000)
	turret.build, turret.health = 0.2, 0.2
	game.recorder:unitAdded(2, TURRET, 3)
	game:run(100, function(frame)
		turret.build = math.min(1, 0.2 + frame / 100)
		turret.health = turret.build
	end)
	game.recorder:finished(2)
	turret.health = 0.4
	game.recorder:damaged(2)
	game:run(400)
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	view:seek(3)
	eq(stage.units[2].team, 3, 'team')
	near(stage.units[2].build, 0.2, 0.05, 'build at the start')
	view:advance(50)
	near(stage.units[2].build, 0.7, 0.2, 'build half way')
	view:seek(480)
	near(stage.units[2].build, 1, 0.001, 'built, from the keyframe')
	near(stage.units[2].hp, 0.4, 0.01, 'health, from the keyframe')
end)

test('a unit leans in the view as it leaned in the game: on a slope, and when the slope changes under it', function()
	local game = newGame()
	game:run(1)
	local tank = game:add(1, TANK, 1000, 1000, EAST)
	tank.lean = 0.3 -- it comes in sight on a slope
	game.recorder:unitAdded(1, TANK, 0)
	local parked = game:add(2, TANK, 3000, 1000, EAST)
	parked.lean = -0.2
	game.recorder:unitAdded(2, TANK, 0)
	local leans = {}
	game:run(700, function(frame)
		tank.x = tank.x + 2
		-- The ground gets steeper under the tank from frame 200 to 260, on its straight way.
		tank.lean = 0.3 + 0.4 * math.max(0, math.min(1, (frame - 200) / 60))
		leans[frame] = tank.lean
	end)
	game.recorder:flush()

	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	for _, frame in ipairs({ 5, 150, 230, 300, 520, 650 }) do
		view:seek(frame)
		near(stage:lean(1, frame), leans[frame], 0.13, 'the lean of the tank at frame ' .. frame .. ', by a seek')
		near(stage:lean(2, frame), -0.2, 0.005, 'the lean of the parked tank at frame ' .. frame)
	end
	view:seek(100)
	for frame = 101, 640 do
		view:advance(frame)
		near(stage:lean(1, frame), leans[frame], 0.13, 'the lean of the tank at frame ' .. frame .. ', by playing forward')
	end
end)

test('how far a unit has walked is the same by a seek, by playing forward and after a new chunk: its steps do not jump', function()
	local game = newGame()
	game:run(1)
	local tank = game:add(1, TANK, 1000, 1000, EAST)
	local truth = runAndKeep(game, tank, PATH_FRAMES, driver(tank, PATH))
	game.recorder:flush()
	local way, walked = 0, {}
	for frame = 2, PATH_FRAMES do
		local before = truth[frame - 1] or { x = 1000, z = 1000 }
		way = way + math.sqrt((truth[frame].x - before.x) ^ 2 + (truth[frame].z - before.z) ^ 2)
		walked[frame] = way
	end

	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	for _, frame in ipairs({ 100, 440, 460, 700, 1000, 1300 }) do
		view:seek(frame)
		near(stage:walked(1, frame), walked[frame], 12, 'elmos walked at frame ' .. frame .. ', by a seek')
	end
	view:seek(100)
	local last = stage:walked(1, 100)
	for frame = 101, 1300 do
		view:advance(frame)
		local now = stage:walked(1, frame)
		eq(now >= last - 0.01 and now - last < 4, true, 'a step of ' .. (now - last) .. ' elmos at frame ' .. frame .. ' while playing forward')
		last = now
	end
	-- Playing backward is a seek per frame: a step back is as small as a step forward.
	for frame = 1299, 900, -1 do
		view:seek(frame)
		local now = stage:walked(1, frame)
		eq(last - now >= -0.5 and last - now < 4, true, 'a step of ' .. (last - now) .. ' elmos back at frame ' .. frame)
		last = now
	end
end)

test('a factory is shown at work while it worked and idle after it stopped', function()
	local game = newGame()
	game:run(1)
	local factory = game:add(2, TURRET, 2000, 1000)
	factory.build, factory.working = 0.5, false
	game.recorder:unitAdded(2, TURRET, 0)
	game:add(3, TURRET, 3000, 1000) -- a wall: it has one pose, at work or not
	game:run(100)
	factory.build = 1
	game.recorder:finished(2)
	game:run(100)
	factory.working = true -- frame 201
	game:run(300)
	factory.working = false -- frame 501
	game:run(300)

	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	view:seek(50)
	near(stage.units[2].build, 0.5, 0.01, 'under construction')
	eq(stage.units[2].idle, false, 'a unit under construction is not a built unit that waits')
	view:seek(190)
	near(stage.units[2].build, 1, 0.001, 'built')
	eq(stage.units[2].idle, true, 'built, before its first work')
	view:advance(400)
	eq(stage.units[2].idle, false, 'at work')
	eq(stage.units[3].idle, false, 'the wall')
	view:advance(700)
	eq(stage.units[2].idle, true, 'after its work, by playing forward')
	view:seek(700)
	eq(stage.units[2].idle, true, 'after its work, from a keyframe')
	view:seek(400)
	eq(stage.units[2].idle, false, 'at work, by a seek')
end)

test('a unit that is made complete in one frame shows as built', function()
	local game = newGame()
	game:run(5)
	local turret = game:add(2, TURRET, 2000, 1000)
	turret.build = 0
	game.recorder:unitAdded(2, TURRET, 0)
	turret.build = 1
	game.recorder:finished(2)
	game:run(40)
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	view:seek(30)
	near(stage.units[2].build, 1, 0.001, 'build progress a second later')
end)

test('a frame the history does not hold cannot be shown', function()
	local game = newGame(nil, 200)
	game:run(1)
	local tank = game:add(1, TANK, 1000, 1000, EAST)
	game:run(3000, function() tank.x = tank.x + 1 end)
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	local first = game.history:range()
	eq(first > 1, true, 'old chunks were dropped')
	eq(view:seek(first - 10), false, 'before the history')
	eq(view:seek(game.frame + 10), false, 'after the history')
	eq(view:seek(first + 5), true, 'inside the history')
	near(stage:pose(1, first + 5), 1000 + first + 4, 6, 'x in a kept chunk')
end)

--------------------------------------------------------------------------------
print('timeline')
--------------------------------------------------------------------------------

local Timeline = dofile(ROOT .. 'timeline.lua')

test('playing moves the playhead by speed times thirty frames per second', function()
	local timeline = Timeline.new()
	timeline:enter(1000)
	eq(timeline.playing, false, 'a rewind starts paused')
	timeline:update(1, 0, 5000)
	eq(timeline.playhead, 1000, 'paused')
	timeline:toggle()
	timeline:faster()
	eq(timeline:speed(), 2, 'one step faster than 1x')
	timeline:update(1, 0, 5000)
	eq(timeline.playhead, 1060, 'one second at 2x')
	timeline:reverse()
	timeline:update(0.5, 0, 5000)
	eq(timeline.playhead, 1030, 'half a second back at 2x')
end)

test('a speed picked from the menu is set, one that is not on it is not', function()
	local timeline = Timeline.new()
	timeline:enter(1000)
	timeline:setSpeed(4)
	eq(timeline:speed(), 4, 'a speed of the list')
	timeline:setSpeed(3)
	eq(timeline:speed(), 4, 'a speed that is not on the list')
end)

test('the playhead stays inside the history', function()
	local timeline = Timeline.new()
	timeline:enter(1000)
	timeline:seek(-50, 200, 5000)
	eq(timeline.playhead, 200, 'a seek before the oldest frame')
	timeline:seek(99999, 200, 5000)
	eq(timeline.playhead, 5000, 'a seek after the newest frame')
	timeline:step(-10, 4900, 5000)
	eq(timeline.playhead, 4900, 'a step back past the oldest frame')
	timeline:update(0, 4950, 5000)
	eq(timeline.playhead, 4950, 'the oldest chunk was dropped under the playhead')
end)

test('playing forward into the newest frame ends the rewind', function()
	local timeline = Timeline.new()
	timeline:enter(1000)
	timeline:seek(900, 0, 1000)
	timeline:toggle()
	eq(timeline:update(1, 0, 1000), nil, 'not there yet')
	eq(timeline:update(3, 0, 1090), nil, 'at 1x the live game stays as far ahead')
	timeline:faster()
	eq(timeline:update(3, 0, 1180), 'live', 'caught up at 2x')
	eq(timeline.playhead, 1180, 'at the newest frame')
end)

test('playing backward into the oldest frame pauses', function()
	local timeline = Timeline.new()
	timeline:enter(1000)
	timeline:toggle()
	timeline:reverse()
	timeline:update(60, 400, 2000)
	eq(timeline.playhead, 400, 'at the oldest frame')
	eq(timeline.playing, false, 'paused')
	eq(timeline.rewinding, true, 'still in the rewind')
end)

--------------------------------------------------------------------------------
print('shots and orders')
--------------------------------------------------------------------------------

local GRAVITY = 0.13 -- elmos per frame per frame
local SHELL = Ballistics.profile({ type = 'Cannon', projectilespeed = 10, damageAreaOfEffect = 48, visuals = { colorR = 1, colorG = 0.5, colorB = 0 } }, GRAVITY)
local BEAM = Ballistics.profile({ type = 'BeamLaser', projectilespeed = 30, damageAreaOfEffect = 8 }, GRAVITY)
local MISSILE = Ballistics.profile({ type = 'MissileLauncher', projectilespeed = 12, damageAreaOfEffect = 30 }, GRAVITY)
local BOMB = Ballistics.profile({ type = 'AircraftBomb', projectilespeed = 5, myGravity = 0.2, damageAreaOfEffect = 100 }, GRAVITY)

test('a beam arrives at once, a missile after distance over speed', function()
	eq(Ballistics.flight(BEAM, 500, 0), 0, 'beam frames')
	eq(Ballistics.flight(MISSILE, 600, 0), 50, 'missile frames')
	eq(select(2, Ballistics.flight(MISSILE, 600, 0)), 0, 'a missile flies straight')
end)

test('a shell flies as long as a throw over that distance, on an arc', function()
	local frames, arc = Ballistics.flight(SHELL, 10 * 10 / GRAVITY, 0)
	near(frames, 2 * 10 * math.sin(math.pi / 4) / GRAVITY, 6, 'frames at the longest range')
	near(arc, GRAVITY * frames * frames / 8, 0.01, 'height of the arc')
	near(Ballistics.flight(SHELL, 100, 0), 10, 1, 'frames of a flat shot')
end)

test('a bomb falls from its plane', function()
	local frames, arc = Ballistics.flight(BOMB, 80, 250)
	near(frames, math.sqrt(2 * 250 / 0.2), 1, 'frames')
	near(arc, 250 / 4, 2, 'the arc of a fall is a quarter of the drop')
end)

test('a weapon that is not a shot has no profile', function()
	eq(Ballistics.profile({ type = 'Shield', projectilespeed = 0 }, GRAVITY), nil, 'shield')
	eq(Ballistics.profile({ type = 'Melee', projectilespeed = 0 }, GRAVITY), nil, 'melee')
	eq(SHELL.r, 1, 'the colour of the weapon')
	eq(SHELL.radius, 48, 'the radius of the blast')
end)

test('an explosion becomes a shot from where its owner stood to the impact', function()
	local game = newGame()
	game.weapons = { [7] = SHELL, [8] = BEAM }
	game:run(1)
	game:add(1, TURRET, 1000, 1000, 0, 3)
	game:run(200)
	game.recorder:explosions({ 1500, 10, 1000, 7, 1 }, 5)
	game:run(1)
	game.recorder:explosions({ 1600, 10, 1000, 8, 999 }, 5)
	game:run(100)
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	view:seek(180)
	eq(stage.shotCount, 2 * History.STRIDE.shot, 'both shots are in the window before they land')
	local list = stage.shotList
	eq(list[1], 201, 'frame of the impact')
	near(list[2], 500 / (10 * math.cos(0.5 * math.asin(GRAVITY * 500 / 100))), 1.5, 'flight frames')
	eq(list[3], 7, 'weapon')
	eq(list[4], 3, 'team of the owner')
	near(list[5], 1000, 0.5, 'from x: the owner')
	near(list[6], 10 + 0.6 * 20, 0.5, 'from y: above its base')
	near(list[8], 1500, 0.5, 'to x')
	eq(list[12], 0, 'a shot of an owner that is not in sight has no flight')
	near(list[15], 1600, 0.5, 'and starts at its impact')
	view:seek(280)
	eq(stage.shotCount, 0, 'long after the impact the shots are gone')
end)

test('a weapon that fires every frame gives a shot per 8 frames, and a frame holds 40 shots at most', function()
	local game = newGame()
	game.weapons = { [8] = BEAM }
	game:run(1)
	game:add(1, TURRET, 1000, 1000)
	for _ = 1, 40 do
		game.recorder:explosions({ 1500, 10, 1000, 8, 1 }, 5)
		game:run(1)
	end
	eq(records(game.history, 'shot'), 5, 'one beam for 40 frames')
	local many = {}
	for i = 1, 100 do
		many[#many + 1], many[#many + 2], many[#many + 3], many[#many + 4], many[#many + 5] = 1500, 10, 1000, 8, 5000 + i
	end
	game.recorder:explosions(many, #many)
	eq(records(game.history, 'shot'), 5 + 40, 'a hundred explosions in one frame')
end)

test('an order is a line from the unit to its target, shown for five seconds', function()
	local game = newGame()
	game:run(1)
	game:add(1, TANK, 1000, 1000)
	game:run(50)
	game.recorder:order(1, 3, true, 2000, 20, 2500)
	game.recorder:order(77, 1, false, 5, 5, 5)
	game:run(400)
	eq(records(game.history, 'order'), 1, 'an order to a unit out of sight is not kept')
	local stage = newStage()
	local view = View.new(game.history, game.codec, stage)
	view:seek(60)
	eq(stage.orderCount, History.STRIDE.order, 'the order shows after it was given')
	local list = stage.orderList
	eq(list[1], 51, 'frame')
	eq(list[2], 3 + 256, 'kind, queued')
	near(list[3], 1000, 0.5, 'from x: the unit')
	near(list[6], 2000, 0.5, 'to x')
	near(list[8], 2500, 0.5, 'to z')
	view:seek(40)
	eq(stage.orderCount, History.STRIDE.order, 'and is in the window a little before, for a rewind that plays')
	view:seek(51 + View.ORDER_FRAMES + 5)
	eq(stage.orderCount, 0, 'not after five seconds')
end)

--------------------------------------------------------------------------------
print('panel')
--------------------------------------------------------------------------------

local Panel = dofile(ROOT .. 'panel.lua')
local SPEEDS = { 0.25, 0.5, 1, 2, 4, 8 }

local function middle(rect)
	return (rect[1] + rect[3]) / 2, (rect[2] + rect[4]) / 2
end

test('a place on the track is a frame of the history', function()
	local layout = Panel.layout({ viewX = 2560, viewY = 1440, scale = 1, rewinding = true, speeds = SPEEDS })
	local track = layout.track
	local quarter = track[1] + 0.25 * (track[3] - track[1])
	eq(Panel.frameAt(layout, quarter, 1000, 5000), 2000, 'a quarter along')
	eq(Panel.frameAt(layout, track[1] - 50, 1000, 5000), 1000, 'left of the track')
	eq(Panel.frameAt(layout, track[3] + 50, 1000, 5000), 5000, 'right of the track')
end)

test('a click finds the control under it and nothing beside the bar', function()
	local layout = Panel.layout({ viewX = 2560, viewY = 1440, scale = 1, rewinding = true, speeds = SPEEDS })
	for _, name in ipairs({ 'play', 'speed', 'track', 'live' }) do
		eq(Panel.hit(layout, middle(layout[name])), name, name)
	end
	eq(Panel.hit(layout, layout.bar[1] - 2, layout.bar[2] + 2), nil, 'left of the bar')
	eq(Panel.hit(layout, layout.bar[1] + 2, layout.bar[4] + 2), nil, 'over the bar, with the menu shut')
	eq(Panel.hit(layout, middle(layout.chip)) ~= 'chip', true, 'the chip is not there during a rewind')
end)

test('the open speed menu has a row per speed and one to turn the direction', function()
	local layout = Panel.layout({ viewX = 2560, viewY = 1440, scale = 1, rewinding = true, menu = true, speeds = SPEEDS })
	eq(#layout.menu, #SPEEDS + 1, 'rows')
	local seen = {}
	for _, row in ipairs(layout.menu) do
		local name, value = Panel.hit(layout, middle(row.rect))
		eq(name, 'menu', 'a row of the menu')
		seen[tostring(value)] = true
	end
	for _, speed in ipairs(SPEEDS) do
		eq(seen[tostring(speed)], true, 'speed ' .. speed)
	end
	eq(seen.reverse, true, 'direction')
	eq(layout.menu[1].rect[2] >= layout.bar[4], true, 'the menu sits on the bar, with no gap to cross')
	eq(layout.menu[1].rect[2], layout.bar[4], 'no gap')
end)

test('while live only the small chip is there', function()
	local layout = Panel.layout({ viewX = 2560, viewY = 1440, scale = 1, rewinding = false, speeds = SPEEDS })
	eq(Panel.hit(layout, middle(layout.chip)), 'chip', 'the chip')
	eq(Panel.hit(layout, layout.track[1] + 2, layout.track[2] + 2), nil, 'the bar is not there')
	eq(Panel.hit(layout, middle(layout.live)), nil, 'nor its live button')
end)

test('the bar fits a narrow view', function()
	local layout = Panel.layout({ viewX = 800, viewY = 600, scale = 0.6, rewinding = true, speeds = SPEEDS })
	eq(layout.bar[1] >= 0 and layout.bar[3] <= 800, true, 'inside the view')
	eq(layout.track[3] - layout.track[1] > 100, true, 'with a track to click on')
end)

test('the bar draws in every state of the cursor', function()
	local strictGl = {
		Color = function(r, g, b, a) assert(type(r) == 'number' and type(g) == 'number' and type(b) == 'number' and type(a) == 'number', 'Color takes numbers') end,
		Rect = function(x1, y1, x2, y2) assert(type(x1) == 'number' and type(y1) == 'number' and type(x2) == 'number' and type(y2) == 'number', 'Rect takes numbers') end,
	}
	local font = { Begin = function() end, End = function() end, SetTextColor = function() end, Print = function(_, text) assert(type(text) == 'string', 'Print takes a text') end }
	for _, menu in ipairs({ false, true }) do
		local layout = Panel.layout({ viewX = 2560, viewY = 1440, scale = 1, rewinding = true, menu = menu, speeds = SPEEDS })
		for _, hover in ipairs({ 'none', 'play', 'speed', 'track', 'live', 'bar', 'menu' }) do
			local state = { playing = hover == 'play', speed = 2, direction = -1, first = 100, head = 5000, playhead = 2000, framesPerSecond = 30, hover = hover ~= 'none' and hover or nil, hoverValue = 4, hoverX = 1300 }
			Panel.draw(strictGl, font, layout, state)
		end
	end
	local live = Panel.layout({ viewX = 2560, viewY = 1440, scale = 1, rewinding = false, speeds = SPEEDS })
	Panel.drawChip(strictGl, font, live)
	Panel.drawFrame(strictGl, 2560, 1440, 3)
end)

test('time reads as minutes and seconds', function()
	eq(Panel.time(83), '1:23', '83 seconds')
	eq(Panel.time(5.4), '0:05', 'under a minute')
end)

--------------------------------------------------------------------------------
print('stage')
--------------------------------------------------------------------------------

GL = {} -- the stage reads its constants when it loads; nothing is drawn here
local Stage = dofile(ROOT .. 'stage_gl4.lua')

test('icons have the size the game gives them', function()
	-- The game log of a 2560 x 1440 view with the icon slider at 1.15 says 1.5335; the engine draws an
	-- icon 0.005 of the view's long side wide, times that.
	near(Stage.iconPixels(1.15, 2560, 1440), 2560 * 0.005 * 1.5335 / 2, 0.01, 'half an icon in pixels')
end)

test('a unit\'s icon grows with the unit when its icon says so', function()
	eq(Stage.iconSize({ name = 'tank', size = 1.4, radiusAdjust = false }, 90), 1.4 * 0.75 + 0.25, 'a fixed size')
	eq(Stage.iconSize({ name = 'fort', size = 1, radiusAdjust = true }, 90), 3 * 0.75 + 0.25, 'three times the radius of 30')
	eq(Stage.iconSize({ name = 'default', size = 1, radiusAdjust = true }, 90), 1, 'the default icon never grows')
end)

--------------------------------------------------------------------------------
print('poses')
--------------------------------------------------------------------------------

local Poses = dofile(ROOT .. 'poses.lua')
local PLANE, SOLAR = 3, 4
local HIGH = 100 -- elmos over the ground

-- Units of two pieces, a body and a wing. The wing is folded, or turned a quarter when it is `out`.
local function newHangar()
	local hangar = { units = {}, reads = 0 }
	hangar.poses = Poses.new({
		active = function(id)
			return hangar.units[id] and hangar.units[id].active
		end,
		pieceCount = function() return 2 end,
		matrix = function(id, piece)
			hangar.reads = hangar.reads + 1
			-- As the engine gives it: the x, the y and the z axis of the piece, then its place.
			if piece == 2 and hangar.units[id].out then
				return 0, 0, -1, 0, 0, 1, 0, 0, 1, 0, 0, 0, 10, 20, 30, 1
			end
			return 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 10, 20, 30, 1
		end,
	})
	function hangar:run(from, to)
		for frame = from, to, 30 do
			self.poses:check(frame)
		end
	end
	return hangar
end

-- Where a point of a piece ends up in the model, by the rows the vertex shader reads.
local function placed(poses, pose, piece, x, y, z)
	local rows, at = poses.rows, (pose - 1 + piece - 1) * 12
	local function row(i)
		return rows[at + i * 4 + 1] * x + rows[at + i * 4 + 2] * y + rows[at + i * 4 + 3] * z + rows[at + i * 4 + 4]
	end
	return row(0), row(1), row(2)
end

test('a plane in the air has its wings where the game had them in flight', function()
	local hangar = newHangar()
	hangar.units[5] = { active = false, out = false }
	hangar.poses:add(5, PLANE)
	hangar:run(0, 600)
	eq(hangar.poses:pick(PLANE, 1, HIGH), 0, 'never seen in flight: the pose of the model file')
	hangar.units[5].active = true
	hangar:run(630, 660)
	eq(hangar.poses:pick(PLANE, 1, HIGH), 0, 'just took off: the wings still move')
	hangar.units[5].out = true
	hangar:run(690, 960)
	local pose = hangar.poses:pick(PLANE, 1, HIGH)
	eq(pose > 0, true, 'after a while in flight')
	local x, y, z = placed(hangar.poses, pose, 2, 1, 0, 0)
	eq(x == 10 and y == 20 and z == 29, true, 'the wing points along -z')
	x, y, z = placed(hangar.poses, pose, 2, 0, 0, 2)
	eq(x == 12 and y == 20 and z == 30, true, 'and lies along x')
	x, y, z = placed(hangar.poses, pose, 1, 1, 2, 3)
	eq(x == 11 and y == 22 and z == 33, true, 'the body did not turn')
end)

test('a plane on the ground and a unit under construction keep the pose of the model file', function()
	local hangar = newHangar()
	hangar.units[5], hangar.units[6] = { active = true, out = true }, { active = true, out = true }
	hangar.poses:add(5, PLANE)
	hangar.poses:add(6, SOLAR)
	hangar:run(0, 300)
	eq(hangar.poses:pick(PLANE, 1, HIGH) > 0, true, 'in the air')
	eq(hangar.poses:pick(PLANE, 1, 2), 0, 'landed')
	eq(hangar.poses:pick(PLANE, 0.5, HIGH), 0, 'under construction in a factory')
	eq(hangar.poses:pick(SOLAR, 1, nil) > 0, true, 'a building at work')
	eq(hangar.poses:pick(SOLAR, 0.5, nil), 0, 'the same building, not finished')
	eq(hangar.poses:pick(PLANE, 1, HIGH) ~= hangar.poses:pick(SOLAR, 1, nil), true, 'each type has its own')
end)

test('a type is read once, from the first unit that is at work without a break', function()
	local hangar = newHangar()
	hangar.units[5] = { active = true, out = true }
	hangar.poses:add(5, PLANE)
	hangar:run(0, 180)
	hangar.units[5].active = false
	hangar:run(210, 210)
	hangar.units[5].active = true
	hangar:run(240, 420)
	eq(hangar.reads, 0, 'it landed in between: the wait starts again')
	hangar:run(450, 510)
	eq(hangar.reads, 2, 'its two pieces')
	hangar.units[7] = { active = true, out = true }
	hangar.poses:add(7, PLANE)
	hangar:run(540, 1200)
	eq(hangar.reads, 2, 'a second plane of the type is not read')
end)

test('a unit that is gone gives no pose, also when its ID belongs to another unit now', function()
	local hangar = newHangar()
	hangar.units[5], hangar.units[6] = { active = true, out = true }, { active = true, out = true }
	hangar.poses:add(5, PLANE)
	hangar.poses:add(6, SOLAR)
	hangar:run(0, 180)
	hangar.poses:remove(5) -- died; unit 5 is a tank from here on
	hangar.units[6] = nil -- left sight
	hangar:run(210, 1200)
	eq(hangar.reads, 0, 'nothing is read')
end)

local BOT, ROLLER = 5, 6

-- Bots of three pieces: a body that bobs and two legs that swing, once per `period` frames of
-- walking. A roller drives and no piece of it moves.
local function newParade(period)
	local parade = { units = {}, frame = 0 }
	parade.poses = Poses.new({
		active = function() end,
		pieceCount = function() return 3 end,
		matrix = function(id, piece)
			local unit = parade.units[id]
			local phase = unit.def == BOT and 2 * math.pi * unit.steps / period or 0
			if piece == 1 then
				return 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 20 + math.sin(2 * phase), 0, 1
			end
			local swing = (piece == 2 and 0.5 or -0.5) * math.sin(phase) + (unit.aiming and 1 or 0)
			local c, s = math.cos(swing), math.sin(swing)
			return 1, 0, 0, 0, 0, c, s, 0, 0, -s, c, 0, piece == 2 and 5 or -5, 10, 0, 1
		end,
		speed = function(id)
			return parade.units[id] and parade.units[id].speed
		end,
		calm = function(id)
			return not parade.units[id].aiming
		end,
		walks = function() return 2 end, -- the top speed of both types, in elmos per frame
	})
	function parade:add(id, def, speed)
		self.units[id] = { def = def, speed = speed, steps = 0 }
		self.poses:addWalker(id, def)
		return self.units[id]
	end
	function parade:run(frames)
		for _ = 1, frames do
			self.frame = self.frame + 1
			for _, unit in pairs(self.units) do
				unit.steps = unit.steps + unit.speed / 2 -- a bot at half speed takes half steps
			end
			self.poses:frame()
			if self.frame % 30 == 0 then
				self.poses:check(self.frame)
			end
		end
	end
	return parade
end

-- The height of the toe of a leg in a frame of a recorded walk.
local function toe(poses, walk, frame, piece)
	local _, y = placed(poses, walk.first + frame * walk.pieces, piece, 0, 0, 1)
	return y
end

test('the walk of a type is read from a unit that walks: a cycle of steps and how far it carries', function()
	local parade = newParade(24)
	parade:add(1, BOT, 2)
	eq(select(2, parade.poses:pick(BOT, 1)), 0, 'no walk before one was seen')
	parade:run(200)
	local walk = parade.poses.walk[BOT]
	eq(walk and walk.frames, 12, 'frames kept of a cycle of 24: every second one')
	eq(walk.pieces, 3, 'pieces')
	near(walk.stride, 48, 0.01, 'elmos per cycle')
	-- What the vertex shader reads in the piece before the first frame.
	local head = (walk.first - 2) * 12
	eq(parade.poses.rows[head + 1], 12, 'the head of the walk: frames')
	eq(parade.poses.rows[head + 2], 3, 'the head of the walk: pieces')
	near(parade.poses.rows[head + 3], 48, 0.01, 'the head of the walk: elmos per cycle')
	eq(parade.poses.count, walk.first - 1 + 12 * 3, 'pieces kept: the head and twelve frames of three')
	local pose, kind = parade.poses:pick(BOT, 1)
	eq(pose, walk.first, 'the pose of a built bot is its walk')
	eq(kind, 1, 'and it is a cycle, not one pose')
	eq(parade.poses:pick(BOT, 0.5), 0, 'a bot under construction stands as its model file has it')
	for frame = 0, 5 do
		-- Half a cycle later the legs have changed places.
		near(toe(parade.poses, walk, frame, 2), toe(parade.poses, walk, frame + 6, 3), 1e-3, 'the left toe at frame ' .. frame .. ' and the right toe half a cycle later')
	end
	eq(math.abs(toe(parade.poses, walk, 0, 2) - toe(parade.poses, walk, 3, 2)) > 0.1, true, 'the leg moves within the cycle')
	eq(next(parade.poses.walkers), nil, 'units that wait for their type to be read')
end)

test('a cycle with an odd number of frames closes without a jump, at any steady speed', function()
	local parade = newParade(25)
	parade:add(1, BOT, 1.4)
	parade:run(260)
	local walk = parade.poses.walk[BOT]
	-- At 1.4 of 2 elmos per frame the bot takes 0.7 steps per frame: a cycle lasts 25 / 0.7 frames.
	near(walk.stride, 50, 1.5, 'elmos per cycle: the same at a lower speed')
	local first, last, second = toe(parade.poses, walk, 0, 2), toe(parade.poses, walk, walk.frames - 1, 2), toe(parade.poses, walk, 1, 2)
	near(math.abs(first - last), math.abs(second - first), 0.5 * math.abs(second - first) + 1e-3, 'the step from the last frame to the first is like the step after it')
end)

test('a type without a walk of its own is looked at once', function()
	local parade = newParade(24)
	parade:add(1, ROLLER, 2)
	parade:add(2, ROLLER, 2)
	parade:run(200)
	eq(parade.poses.walk[ROLLER], false, 'no piece moved')
	eq(parade.poses:pick(ROLLER, 1), 0, 'the pose of the model file')
	eq(next(parade.poses.walkers), nil, 'units that wait')
	eq(parade.poses.take, nil, 'no second look')
end)

test('a walk is read only from a steady walk without a fight', function()
	local parade = newParade(24)
	local bot = parade:add(1, BOT, 0.5)
	parade:run(200)
	eq(parade.poses.walk[BOT], nil, 'too slow to read')
	bot.speed = 2
	parade:run(60)
	bot.speed = 0.2 -- it stops in the middle of the reading
	parade:run(120)
	eq(parade.poses.walk[BOT], nil, 'it stopped while it was read')
	bot.speed, bot.aiming = 2, true
	parade:run(200)
	eq(parade.poses.walk[BOT], nil, 'it walks with its gun turned')
	bot.aiming = false
	parade:run(200)
	eq(parade.poses.walk[BOT] and parade.poses.walk[BOT].frames, 12, 'a steady walk at last')

	parade = newParade(24)
	parade:add(7, BOT, 2)
	parade:run(45)
	parade.poses:remove(7) -- it died while it was read
	parade.units[7] = nil
	parade:run(200)
	eq(parade.poses.walk[BOT], nil, 'nothing kept of a unit that is gone')
end)

--------------------------------------------------------------------------------
print('trees, rocks and wrecks over time')
--------------------------------------------------------------------------------

local Features = dofile(ROOT .. 'features.lua')

-- A map with features the test makes and removes, and the picture a rewind would draw.
local function newForest()
	local forest = { live = {}, picture = {} }
	forest.features = Features.new({
		read = function(id)
			local found = forest.live[id]
			if found then
				return found.def, found.x, found.y, 0, 0, 0, found.lean, 1, 0
			end
		end,
		-- A feature on its way under the ground does not lie anywhere.
		settled = function(_, y)
			return y >= 0
		end,
		put = function(id, def, x, y, _, _, _, lean)
			assert(not forest.picture[id], 'feature ' .. id .. ' is put into the picture twice')
			forest.picture[id] = def .. ' at ' .. x .. ' ' .. y .. ((lean or 0) ~= 0 and ' leaning ' .. lean or '')
		end,
		take = function(id)
			assert(forest.picture[id], 'feature ' .. id .. ' is taken out of the picture and was not in it')
			forest.picture[id] = nil
		end,
	})
	function forest:make(frame, id, def, x, y)
		self.live[id] = { def = def, x = x, y = y or 0 }
		self.features:created(frame, id)
	end
	function forest:remove(frame, id)
		self.features:destroyed(frame, id)
		self.live[id] = nil
	end
	function forest:rewind()
		local ids = {}
		for id in pairs(self.live) do
			ids[#ids + 1] = id
		end
		self.features:start(ids)
	end
	return forest
end

test('a wreck made after the rewound moment is not in the picture, a tree felled since is', function()
	local forest = newForest()
	forest.live[1] = { def = 'pine', x = 10, y = 0 } -- stood there before the recording began
	forest.live[2] = { def = 'pine', x = 20, y = 0 }
	forest:make(100, 3, 'wreck', 30)
	forest:remove(200, 1)
	forest:rewind()
	eq(forest.picture[1], nil, 'the felled tree, at the live game')
	eq(forest.picture[3], 'wreck at 30 0', 'the wreck, at the live game')

	forest.features:show(150)
	eq(forest.picture[1], 'pine at 10 0', 'the tree before it was felled')
	eq(forest.picture[3], 'wreck at 30 0', 'the wreck after it was made')
	forest.features:show(99)
	eq(forest.picture[3], nil, 'the wreck before it was made')
	eq(forest.picture[2], 'pine at 20 0', 'a tree nothing happened to')
	forest.features:show(100)
	eq(forest.picture[3], 'wreck at 30 0', 'the wreck in the frame it was made')
	forest.features:show(200)
	eq(forest.picture[1], nil, 'the tree in the frame it was felled')
end)

test('a feature ID that the game used again shows the feature of the moment', function()
	local forest = newForest()
	forest.live[7] = { def = 'pine', x = 10, y = 0 }
	forest:remove(100, 7)
	forest:make(150, 7, 'wreck', 500)
	forest:remove(180, 7)
	forest:make(180, 7, 'heap', 500)
	forest:rewind()
	eq(forest.picture[7], 'heap at 500 0', 'now')
	forest.features:show(170)
	eq(forest.picture[7], 'wreck at 500 0', 'the wreck that became the heap')
	forest.features:show(120)
	eq(forest.picture[7], nil, 'between the tree and the wreck')
	forest.features:show(50)
	eq(forest.picture[7], 'pine at 10 0', 'the tree that had the ID first')
	forest.features:show(185)
	eq(forest.picture[7], 'heap at 500 0', 'forward again')
end)

test('a wreck that fell from the sky is shown where it came to rest', function()
	local forest = newForest()
	forest:make(100, 4, 'plane wreck', 60, 300)
	forest:make(110, 5, 'plane wreck', 80, 300)
	forest.live[4].y, forest.live[5].y = 0, 0 -- both fell to the ground,
	forest.live[4].lean, forest.live[5].lean = 0.3, 0.4 -- on a slope
	forest:remove(400, 4)
	forest:rewind()
	forest.features:show(50)
	forest.features:show(250)
	eq(forest.picture[4], 'plane wreck at 60 0 leaning 0.3', 'the wreck that is gone now')
	eq(forest.picture[5], 'plane wreck at 80 0 leaning 0.4', 'the wreck that still lies there')
end)

test('a felled tree that sank into the ground is shown where it fell, not under the ground', function()
	local forest = newForest()
	forest:make(100, 8, 'felled pine', 40, 0)
	forest.live[8].y = -30 -- the game lets it sink before it takes it away
	forest:remove(160, 8)
	forest:rewind()
	forest.features:show(130)
	eq(forest.picture[8], 'felled pine at 40 0', 'the tree while it fell')
end)

test('what happens in the live game during a rewind waits for the next rewind', function()
	local forest = newForest()
	forest.live[1] = { def = 'pine', x = 10, y = 0 }
	forest:make(100, 2, 'wreck', 20)
	forest:rewind()
	forest.features:show(250)
	forest:remove(310, 1)
	forest:make(320, 3, 'wreck', 30)
	forest.features:show(260)
	eq(forest.picture[1], 'pine at 10 0', 'the tree stood at the rewound moment')
	eq(forest.picture[3], nil, 'the new wreck is of the future')

	forest.features:stop()
	forest.picture = {}
	forest:rewind()
	eq(forest.picture[1], nil, 'the next rewind starts without the tree')
	eq(forest.picture[3], 'wreck at 30 0', 'and with the new wreck')
	forest.features:show(305)
	eq(forest.picture[1], 'pine at 10 0', 'and can go back to before it fell')
end)

test('what is older than the history is forgotten, what is newer stays right', function()
	local forest = newForest()
	for id = 1, 3000 do
		forest:make(id, id, 'wreck', id)
		forest:remove(id + 1, id)
	end
	forest:make(5000, 1, 'wreck', 77)
	forest:remove(5100, 1)
	local before = forest.features:size()
	forest.features:trim(4000)
	eq(forest.features:size() < before / 100, true, 'the old events are gone')
	forest:rewind()
	forest.features:show(5050)
	eq(forest.picture[1], 'wreck at 77 0', 'the wreck of frame 5000')
	forest.features:show(4000)
	eq(next(forest.picture), nil, 'nothing lay there at the oldest frame')
end)

--------------------------------------------------------------------------------
print('stage on a graphics card')
--------------------------------------------------------------------------------

local TRUCK, JEEP, BOAT = 1, 2, 3 -- unit types; the first two share their textures, so they share a buffer
local PINE, ROCK, OAK = 1, 2, 4 -- features; the card keeps their types as negative numbers

-- A graphics card that refuses what the engine refuses (LuaVAOImpl::DrawCheck, LuaVBOImpl::Upload)
-- and keeps what a draw of the models would put on the screen.
--- @param game table|nil { look = true: the game's own shader came along, broken = the name of a
---   shader that does not compile }
local function newCard(game)
	game = game or {}
	-- deferred: the game draws its models a first time for their surfaces, so the widget is called
	-- between the ground and the units
	local card = { models = {}, shadersOn = 0, quads = {}, quadsAt = {}, copiesAt = {}, copies = 0, echoes = {}, barSize = 1, deferred = true, wipes = {} }

	local function delete(object)
		for name, value in pairs(object) do
			if type(value) == 'function' then
				object[name] = function() error(name .. ' on a deleted buffer', 2) end
			end
		end
	end

	local function newBuffer(kind)
		local buffer = { room = 0, width = 0, values = {}, defs = {} }
		function buffer:Define(count, layout)
			self.room, self.width, self.slots = count, 0, {}
			for i = 1, #layout do
				self.slots[layout[i].id] = true
				-- A field of a storage buffer is that many vec4.
				self.width = self.width + layout[i].size * (kind == 'SHADER_STORAGE_BUFFER' and 4 or 1)
			end
		end
		function buffer:Upload(data, _, offset, from, to)
			offset, from, to = offset or 0, from or 1, to or #data
			local count = (to - from + 1) / self.width
			assert(count == math.floor(count) and to <= #data, 'an upload of a part of an element')
			if offset + count > self.room then
				error(string.format('[LuaVBOImpl::Upload]: %d elements at %d exceed buffer size %d', count, offset, self.room))
			end
			for i = 0, to - from do
				self.values[offset * self.width + 1 + i] = data[from + i]
			end
			for element = offset + 1, offset + count do
				self.defs[element] = nil -- an upload of whole elements wipes what the engine filled in
			end
		end
		local function fill(sign)
			return function(self, defs, _, _, offset)
				defs = type(defs) == 'table' and defs or { defs }
				assert(offset + #defs <= self.room, 'instance data past the end of the buffer')
				for i = 1, #defs do
					self.defs[offset + i] = sign * defs[i]
				end
			end
		end
		buffer.InstanceDataFromUnitDefIDs, buffer.InstanceDataFromFeatureDefIDs = fill(1), fill(-1)
		-- The engine's buffer of all models has the attribute slots 0 to 5, and 15.
		function buffer:ModelsVBO()
			self.slots = { [0] = true, true, true, true, true, true, [15] = true }
		end
		buffer.BindBufferRange = function() end
		buffer.Delete = delete
		return buffer
	end

	local function newArray()
		local array = { commands = {} }
		local function check(self, count)
			if count > self.instances.room then
				error(string.format('[LuaVAOImpl::DrawCheck]: Requested number of instances %d with offset 0 exceeds buffer size %d', count, self.instances.room))
			end
		end
		array.AttachIndexBuffer = function() end
		function array:AttachVertexBuffer(buffer)
			self.vertices = buffer
		end
		function array:AttachInstanceBuffer(buffer)
			for slot in pairs(buffer.slots) do
				if self.vertices.slots[slot] then
					error(string.format('[LuaVAOImpl::AttachBufferImpl] Vertex and Instance LuaVBO have defined a duplicate attribute [%d]', slot))
				end
			end
			self.instances = buffer
		end
		local function add(sign)
			return function(self, defs)
				defs = type(defs) == 'table' and defs or { defs }
				check(self, #self.commands + #defs)
				for i = 1, #defs do
					self.commands[#self.commands + 1] = sign * defs[i]
				end
			end
		end
		array.AddUnitDefsToSubmission, array.AddFeatureDefsToSubmission = add(1), add(-1)
		function array:RemoveFromSubmission(index)
			local commands = self.commands
			assert(index >= 0 and index < #commands, 'wrong submitCmds index')
			commands[index + 1] = commands[#commands]
			commands[#commands] = nil
		end
		function array:ClearSubmission()
			self.commands = {}
		end
		-- x of an up direction, from the number that holds x and z.
		local function lean(both)
			return math.floor((math.floor(both / 4096) / 4095 * 2 - 1) * 100 + 0.5) / 100
		end
		-- Command i draws its model with instance i.
		function array:Submit()
			local buffer = self.instances
			for i = 1, #self.commands do
				assert(buffer.defs[i] == self.commands[i], 'instance ' .. i .. ' has the piece data of another model')
				local at = (i - 1) * buffer.width
				card.models[#card.models + 1] = {
					def = self.commands[i], x = buffer.values[at + 1], size = buffer.values[at + 12], plate = buffer.values[at + 29], shader = card.shader,
					pose = buffer.values[at + 34], walked = buffer.values[at + 35], top = buffer.values[at + 16] % 1 * 2048,
					leanA = lean(buffer.values[at + 33]), leanB = lean(buffer.values[at + 36]),
				}
			end
		end
		-- Flat quads: how many of them each shader drew in the frame, and what the screen was then.
		function array:DrawArrays(_, _, _, instances)
			check(self, instances or 0)
			card.quads[card.shader] = (card.quads[card.shader] or 0) + (instances or 0)
			card.copiesAt[card.shader] = card.copies
			-- Where the quads of this draw are: the first value of each instance.
			local places, buffer = {}, self.instances
			for i = 1, instances or 0 do
				places[i] = buffer.values[(i - 1) * buffer.width + 1]
			end
			table.sort(places)
			card.quadsAt[card.shader] = table.concat(places, ' ')
		end
		array.Delete = delete
		return array
	end

	-- A shader of the game's helper. One is on at a time, and what is switched on is switched off.
	local function shader(_, _, name)
		local made = {}
		function made.Initialize()
			return name ~= game.broken
		end
		function made.Activate()
			assert(card.shadersOn == 0, 'a shader is switched on while another is on')
			card.shadersOn, card.shader = 1, name
		end
		function made.Deactivate()
			card.shadersOn = card.shadersOn - 1
		end
		return setmetatable(made, { __index = function() return function() return true end end })
	end
	GL = setmetatable({}, { __index = function(_, name) return name end })
	gl = setmetatable({
		GetVBO = newBuffer,
		GetVAO = newArray,
		CreateShader = function() return 1 end,
		CreateTexture = function() return 1 end,
		CopyToTexture = function()
			card.copies = card.copies + 1
		end,
		-- A wipe: a copy of the screen is put back, on the whole screen or only where the game drew
		-- the shape of a planned building.
		StencilTest = function(on)
			card.masked = on
		end,
		TexRect = function()
			card.wipes[#card.wipes + 1] = (card.masked and 'shapes' or 'all') .. ' after ' .. card.copies .. ' copies'
		end,
		Texture = function() return true end,
		Clear = function(bits)
			if bits == 'DEPTH_BUFFER_BIT' then
				card.wipedAt = #card.models -- models drawn before the depth was wiped
			end
		end,
		LuaShader = setmetatable({ GetEngineUniformBufferDefs = function() return '' end, GetQuaternionDefs = function() return '' end }, { __call = shader }),
	}, { __index = function() return function() end end })
	Spring = {
		Echo = function(line)
			card.echoes[#card.echoes + 1] = line
		end,
		GetViewGeometry = function() return 1280, 720, 0, 0 end,
		GetIconData = function() end,
		HaveShadows = function() return true end,
		GetGroundHeight = function() return 0 end,
		GetCameraPosition = function() return 0, 1000, 0 end,
		TraceScreenRay = function() return 'ground', { 0, 0, 0 } end,
		GetConfigInt = function(name, default) return name == 'AllowDeferredModelRendering' and 1 or default end,
		GetConfigFloat = function(_, default) return default end,
	}
	Engine = {}
	local textures = { tex1 = 'arm_color.dds', tex2 = 'arm_other.dds' }
	UnitDefs = {
		[TRUCK] = { height = 20, radius = 20, customParams = {}, model = { textures = textures } },
		[JEEP] = { height = 10, radius = 10, customParams = {}, model = { textures = textures, maxy = 12 } },
		[BOAT] = {
			height = 15, radius = 30, model = { textures = { tex1 = 'ship_color.dds', tex2 = 'ship_other.dds' } },
			customParams = { buildinggrounddecaltype = 'decals/Boat_aoplane.dds', buildinggrounddecalsizex = '5', buildinggrounddecalsizey = '4', usebuildinggrounddecal = 'true' },
		},
	}
	local leaves = { tex1 = 'trees_color.dds', tex2 = 'trees_other.dds' }
	FeatureDefs = {
		[PINE] = { name = 'pine', customParams = { treeshader = 'yes' }, model = { textures = leaves } },
		[ROCK] = { name = 'rock', customParams = {}, model = { textures = textures } }, -- the textures of the trucks: features still get a buffer of their own
		[3] = { name = 'metal spot', customParams = {} }, -- a mark on the ground, without a model
		[OAK] = { name = 'old_oak', customParams = {}, model = { textures = leaves } }, -- a tree the game knows by its name
	}

	card.stage = Stage.new({
		weapon = function() end, arc = function() return 0 end, plateTexture = 'plates.dds', featurePlateTexture = 'wreck plates.dds',
		-- A boat has a plate: 80 by 64 elmos, at a place of its own in the game's plate picture.
		plate = function(def)
			if def == BOAT then
				return { 80, 64, 1, 0.25, 0.5, 0.375, 0.625 }
			end
		end,
		featurePlate = function(def)
			if def == ROCK then
				return { 48, 32, 0.66, 0.1, 0.2, 0.3, 0.4 }
			end
		end,
		bars = game.look and { geometry = 'bars', fragment = 'bars', defines = '', texture = 'bars.tga', scale = function() return 1.2 end } or nil,
		look = game.look and {
			fragment = { unit = 'units', feature = 'features', tree = 'trees' },
			material = function() return { key = 'metal', options = 1179, displacement = 0, 'normal', 'wreck', 'wreck', 'wreck' } end,
			featureMaterial = function(def)
				local tree = def == PINE or def == OAK
				return { key = tree and 'tree' or 'rock', options = 1027, tree = tree or nil, 'normal' }
			end,
		} or nil,
		poses = Poses.new({ active = function() end, pieceCount = function() return 0 end, matrix = function() end }),
	})

	--- A unit that stands at x = 10 * id.
	function card:unit(id, def)
		self.stage.unit(id, def or (id % 2 == 0 and JEEP or TRUCK), 0, 1, 1, 10 * id, 0, 0, 0, 100, 10 * id, 0, 0, 0, 100)
	end

	-- The type of the model drawn at each x, and the size a feature is drawn at.
	local function places(models)
		local at, sizes = {}, {}
		for i = 1, #models do
			assert(not at[models[i].x], 'two models at x = ' .. tostring(models[i].x))
			at[models[i].x], sizes[models[i].x] = models[i].def, models[i].size
		end
		return at, sizes
	end

	--- One screen frame of a rewind, in the order the game calls the widget.
	--- @return table, table the type of the model drawn at each x: in the picture, in the shadow map
	function card:frame()
		local stage = self.stage
		self.models, self.wipedAt, self.quads, self.copiesAt, self.copies, self.wipes = {}, nil, {}, {}, 0, {}
		stage:drawShadows(100)
		local shadows, sizes = places(self.models)
		assert(self.shadersOn == 0, 'a shader is left on after the shadow pass')
		self.models, self.sizes = {}, sizes
		stage:beforeDecals()
		stage:copyWorld()
		if self.deferred then
			stage:copyWorldLate()
		end
		-- The engine calls twice per frame where the stage draws: under the water and over it.
		for _ = 1, 2 do
			if stage:restoreWorld() then
				stage:drawUnits(100)
			end
		end
		stage:copyScene()
		stage:restoreScene()
		stage:drawEffects(100, self.barSize, true)
		assert(self.shadersOn == 0, 'a shader is left on after the frame')
		return places(self.models), shadows
	end

	return card
end

test('a unit can leave while more units wait than the buffer has room for', function()
	local card = newCard()
	for id = 1, 256 do
		card:unit(id)
	end
	card:frame()
	card:unit(257)
	card:unit(258)
	card.stage.unitGone(3)
	local at = card:frame()
	eq(#card.models, 257, 'models drawn')
	eq(at[30], nil, 'the unit that left')
	for id = 1, 258 do
		if id ~= 3 then
			eq(at[10 * id], id % 2 == 0 and JEEP or TRUCK, 'the model at the place of unit ' .. id)
		end
	end
end)

test('whatever the view does between two frames, every unit is drawn once, as its type, at its place', function()
	local card = newCard()
	local seed = 7
	local function random(n)
		seed = seed * 16807 % 2147483647
		return seed % n + 1
	end
	local types = { TRUCK, JEEP, BOAT }
	local shown, count = {}, 0
	for step = 1, 6000 do
		local id, action = random(700), random(20)
		if action <= 12 then
			-- New, or the same ID as another type: a unit died and its ID went to a new one.
			count = count + (shown[id] and 0 or 1)
			shown[id] = types[random(3)]
			card:unit(id, shown[id])
		elseif action <= 19 then
			count = count - (shown[id] and 1 or 0)
			shown[id] = nil
			card.stage.unitGone(id)
		elseif random(30) == 1 then
			shown, count = {}, 0
			card.stage.clear() -- a seek
		end
		if step % 40 == 0 then
			local at = card:frame()
			eq(#card.models, count, 'models drawn at step ' .. step)
			for unit, def in pairs(shown) do
				eq(at[10 * unit], def, 'the model at the place of unit ' .. unit .. ' at step ' .. step)
			end
		end
	end
	card.stage:delete()
end)

test('the shadow map and the picture hold the recorded units and features', function()
	local card = newCard()
	card:unit(1)
	card:unit(2)
	card.stage:feature(0, PINE, 500, 0, 0, 0, 0.93)
	card.stage:feature(7, ROCK, 510, 0, 0, 0, 1)
	card.stage:feature(8, 3, 520, 0, 0, 0, 1)
	local picture, shadows = card:frame()
	near(card.sizes[500], 0.93, 1e-9, 'the size the game draws this tree at')
	eq(card.wipedAt, 0, 'the shadows of the live game are wiped before a model is drawn')
	eq(shadows[10], TRUCK, 'the shadow of unit 1')
	eq(shadows[20], JEEP, 'the shadow of unit 2')
	eq(shadows[500], -PINE, 'the shadow of the tree')
	eq(shadows[510], -ROCK, 'the shadow of the rock')
	eq(shadows[520], nil, 'a feature without a model')
	eq(picture[10], TRUCK, 'unit 1 in the picture')
	eq(picture[500], -PINE, 'the tree in the picture')
	eq(picture[510], -ROCK, 'the rock in the picture')
	eq(card.stage:count(), 2, 'units on the stage')
end)

-- The shader each model of the picture was drawn with, by the place of the model.
local function looks(card)
	card:frame()
	local found = {}
	for i = 1, #card.models do
		found[card.models[i].x] = card.models[i].shader
	end
	return found
end

test('units, trees and other features are drawn with the game\'s own shader for each', function()
	local card = newCard({ look = true })
	card:unit(1)
	card.stage:feature(0, PINE, 500, 0, 0, 0, 1)
	card.stage:feature(7, ROCK, 510, 0, 0, 0, 1)
	local shader = looks(card)
	eq(shader[10], 'Game Rewind units as the game', 'a unit')
	eq(shader[500], 'Game Rewind trees as the game', 'a tree')
	eq(shader[510], 'Game Rewind features as the game', 'a rock')
	eq(#card.echoes, 0, 'lines for the player')
end)

test('a kind the game\'s shader does not compile for gets the plain look, the other kinds keep the game\'s', function()
	local card = newCard({ look = true, broken = 'Game Rewind trees as the game' })
	card:unit(1)
	card.stage:feature(0, PINE, 500, 0, 0, 0, 1)
	card.stage:feature(7, ROCK, 510, 0, 0, 0, 1)
	local shader = looks(card)
	eq(shader[10], 'Game Rewind units as the game', 'a unit')
	eq(shader[500], 'Game Rewind features', 'a tree')
	eq(shader[510], 'Game Rewind features as the game', 'a rock')
	eq(#card.echoes, 1, 'lines for the player')
end)

test('with nothing recorded the shadows of the live game are wiped all the same', function()
	local card = newCard()
	card:frame()
	eq(card.wipedAt, 0, 'wiped')
end)

test('a seek keeps the features, the end of the rewind takes them away', function()
	local card = newCard()
	card:unit(1)
	card.stage:feature(4, PINE, 500, 0, 0, 0, 1)
	card.stage:feature(5, PINE, 510, 0, 0, 0, 1)
	card.stage.clear()
	card:unit(2)
	card.stage:featureGone(4) -- reclaimed in the live game
	local picture, shadows = card:frame()
	eq(shadows[500], nil, 'the tree that is gone')
	eq(shadows[510], -PINE, 'the tree that stands')
	eq(shadows[20], JEEP, 'the unit after the seek')
	eq(shadows[10], nil, 'the unit of before the seek')
	eq(picture[20], JEEP, 'the unit in the picture')
	card.stage:clearFeatures()
	shadows = select(2, card:frame())
	eq(shadows[510], nil, 'no tree after the rewind')
	eq(shadows[20], JEEP, 'the unit stays until the stage is cleared')
end)

test('the bars over the units are the game\'s own, and are there only when the game shows bars', function()
	local card = newCard({ look = true })
	card:unit(1)
	card:unit(2)
	card:unit(3, BOAT)
	card.stage.unit(32768 + 5, BOAT, 0, 1, 1, 400, 0, 0, 0, 100, 400, 0, 0, 0, 100) -- a plan has no bar
	card:frame()
	eq(card.quads['Game Rewind bars as the game'], 6, 'a bar for the health and one for the construction of each unit')
	eq(card.quads['Game Rewind bars'], nil, 'none of the plain bars')

	card.barSize = nil -- the player has the game's bars off
	card:frame()
	eq(card.quads['Game Rewind bars as the game'], nil, 'no bars')

	card = newCard({ look = true, broken = 'Game Rewind bars as the game' })
	card:unit(1)
	card:frame()
	eq(card.quads['Game Rewind bars'], 1, 'the plain bar when the game\'s bar shader does not fit')
	eq(#card.echoes, 1, 'lines for the player')

	card = newCard()
	card:unit(1)
	card:frame()
	eq(card.quads['Game Rewind bars'], 1, 'the plain bar in a game without a bar shader')
end)

test('a unit whose type has a walk goes on with its steps from one move to the next', function()
	local card = newCard()
	card.stage.poses.walk[TRUCK] = { first = 2, frames = 4, pieces = 1, stride = 10 }
	local function drawn()
		card:frame()
		return card.models[1]
	end
	card.stage.unit(1, TRUCK, 0, 1, 1, 0, 0, 0, 0, 100, 30, 0, 40, 0, 130, false, 0, 0, 0, 0, 75)
	eq(drawn().pose, -2, 'the pose is the first frame of the walk, told as a walk')
	eq(drawn().walked, 75, 'elmos walked before this move, as the view tells them')

	card.stage.unit(2, JEEP, 0, 1, 1, 500, 0, 0, 0, 100, 530, 0, 40, 0, 130)
	card:frame()
	for i = 1, #card.models do
		if card.models[i].def == JEEP then
			eq(card.models[i].pose, 0, 'a type without a walk keeps the pose of its model file')
			eq(card.models[i].top, 12, 'the build look goes by the height of the model, not by the height the type claims')
		end
	end
end)

test('a planned building is drawn see-through, without a shadow, a plate or an icon', function()
	local card = newCard()
	local PLAN = 32768 + 5 -- an ID no unit has
	card:unit(1, BOAT)
	card.stage.unit(PLAN, BOAT, 0, 1, 1, 400, 0, 0, 0, 100, 400, 0, 0, 0, 100)
	local picture, shadows = card:frame()
	eq(picture[400], BOAT, 'the plan is in the picture')
	eq(shadows[400], nil, 'a plan casts no shadow')
	for i = 1, #card.models do
		local model = card.models[i]
		eq(model.shader, model.x == 400 and 'Game Rewind plans' or 'Game Rewind units', 'the look of the model at x = ' .. model.x)
	end
	eq(card.quads['Game Rewind plates'], 1, 'plates under units only')
	eq(card.stage:count(), 1, 'units on the stage')

	card.stage.unit(PLAN, TRUCK, 0, 1, 1, 400, 0, 0, 0, 100, 400, 0, 0, 0, 100) -- the plan ID went to another plan
	picture = card:frame()
	eq(picture[400], TRUCK, 'the plan that has the ID now')
	card.stage.clear()
	picture = card:frame()
	eq(picture[400], nil, 'a seek takes the plans away with the units')
end)

test('the plates of live buildings go out of the ground, the recorded buildings get theirs', function()
	local card = newCard()
	card:unit(1, BOAT)
	card:unit(2, TRUCK)
	card.stage:livePlate(70, 900, 0, 0, 0, 80, 64)
	card.stage:livePlate(71, 950, 0, 0, 0, 80, 64)
	card:frame()
	eq(card.quads['Game Rewind ground'], 2, 'plates of the live game painted over with the bare ground')
	eq(card.copiesAt['Game Rewind ground'], 1, 'that is done on the ground as it was before the game drew on it, and before the picture is kept')
	eq(card.models[1].def == BOAT and card.models[1].plate or card.models[2].plate, 80, 'the width of the recorded boat\'s plate')
	eq(card.models[1].def == TRUCK and card.models[1].plate or card.models[2].plate, 0, 'a truck has no plate')

	card.stage:livePlateGone(70) -- it died in the live game
	card.stage:livePlate(72, 990, 0, 0, 0, 80, 64)
	card.stage:feature(9, ROCK, 700, 0, 0, 0, 1, 0, 0.6, 0.8, 0) -- it lies on a slope
	card.stage:feature(10, PINE, 710, 0, 0, 0, 1)
	card.stage.unit(4, TRUCK, 0, 1, 1, 800, 0, 0, 0, 100, 800, 0, 0, 0, 100, false, 0.25, 0, 0.5, 0) -- a truck that drives onto a ramp
	card:frame()
	eq(card.quadsAt['Game Rewind ground'], '950 990', 'where the plates of the live game are painted over')
	for i = 1, #card.models do
		local model = card.models[i]
		if model.def < 0 then
			eq(model.plate, model.def == -ROCK and 48 or 0, 'the width of the plate under the feature at x = ' .. model.x)
			eq(model.leanA, model.def == -ROCK and 0.6 or 0, 'how far the feature at x = ' .. model.x .. ' leans, by the up direction the game gave')
		elseif model.x == 800 then
			eq(model.leanA .. ' to ' .. model.leanB, '0.25 to 0.5', 'the lean of the truck at the start and at the end of its move')
		end
	end
	card.stage:featureGone(9)
	card.stage:featureGone(10)
	card.stage.unitGone(4)
	card.stage:livePlateGone(72)
	card:frame()
	eq(card.quadsAt['Game Rewind ground'], '950', 'the plate that is left')

	card.stage:clearLivePlates()
	card:frame()
	eq(card.quads['Game Rewind ground'], nil, 'nothing to paint over')
	eq(card.copies, 6, 'no copy of the bare ground without a plate to paint over')
end)

test('the live world is wiped with the latest picture of the ground, and the shapes the game drew on it with an earlier one', function()
	local card = newCard()
	card:unit(1)
	card:frame()
	eq(#card.models, 1, 'the unit is drawn once in a frame')
	-- Copies: ground before the other widgets (2), ground after them, with the grass (2), the scene (2).
	eq(table.concat(card.wipes, ', '), 'all after 4 copies, shapes after 4 copies, all after 6 copies', 'what is put back, and when')

	card.deferred = false -- a game that draws its models once: there is no later call before the units
	card:frame()
	eq(#card.models, 1, 'the unit is drawn')
	eq(table.concat(card.wipes, ', '), 'all after 2 copies, all after 4 copies', 'the early picture of the ground has to do')
end)

--------------------------------------------------------------------------------
print('the widget in a scripted game')
--------------------------------------------------------------------------------

-- The widget file with the modules it includes, in a game small enough to script: units and
-- features are tables, the graphics card is the strict one from above.
local function newEngine()
	local card = newCard()
	local engine = { card = card, frame = 0, units = {}, features = {}, echoes = {}, actions = {}, selected = {} }
	local function feature(read)
		return function(id)
			local found = engine.features[id]
			if found then
				return read(found)
			end
		end
	end
	local function ids(of)
		local list = {}
		for id in pairs(of) do
			list[#list + 1] = id
		end
		return list
	end
	local function unit(read)
		return function(id)
			local found = engine.units[id]
			if found then
				return read(found)
			end
		end
	end
	Spring.Echo = function(...)
		engine.echoes[#engine.echoes + 1] = tostring((...))
	end
	Spring.GetGameFrame = function() return engine.frame end
	Spring.GetSpectatingState = function() return true, true end
	Spring.GetLocalAllyTeamID = function() return 0 end
	Spring.GetAllUnits = function() return ids(engine.units) end
	Spring.GetUnitDefID = unit(function(found) return found.def end)
	Spring.GetUnitTeam = unit(function() return 0 end)
	Spring.GetUnitIsDead = unit(function() return false end)
	Spring.GetUnitLosState = function() return 15 end
	Spring.GetUnitNoDraw = function() return false end
	Spring.GetUnitHealth = unit(function() return 100, 100, 0, 0, 1 end)
	Spring.GetUnitPosition = unit(function(found) return found.x, 0, found.z end)
	Spring.GetUnitHeading = unit(function() return EAST end)
	Spring.GetUnitDirection = unit(function() return 1, 0, 0, 0, 0, -1, 0, 1, 0 end)
	Spring.GetUnitIsActive = function() return false end
	Spring.GetSelectedUnits = function() return engine.selected end
	Spring.SelectUnitArray = function(list)
		engine.selected = list
	end
	Spring.GetGroundExtremes = function() return 0, 500 end
	Spring.GetTeamList = function() return { 0 } end
	Spring.GetTeamInfo = function() return 0, 0, false, false end
	Spring.GetGaiaTeamID = function() return 1 end
	Spring.GetTeamLuaAI = function() return '' end
	Spring.GetAllFeatures = function() return ids(engine.features) end
	Spring.GetFeatureDefID = feature(function(found) return found.def end)
	Spring.GetFeaturePosition = feature(function(found) return found.x, 0, 0 end)
	Spring.GetFeatureHeading = function() return 0 end
	Spring.GetFeatureTeam = function() return 0 end
	Spring.GetFeatureDirection = function() return 0, 0, 1, 1, 0, 0, 0, 1, 0 end
	Game = { maxUnits = 32000, gameSpeed = 30, gravity = 100, mapSizeX = 8192, mapSizeZ = 8192 }
	WeaponDefs, WG = {}, {}
	-- The game's interface to the builders' queues: the test plans and cancels buildings through it.
	local listeners = {}
	local function listen(event)
		return function(callback)
			listeners[event] = callback
			return { eventName = event, callback = callback }
		end
	end
	engine.queue = { active = {} }
	WG.BuilderQueueApi = {
		OnBuildCommandAdded = listen('added'), OnBuildCommandRemoved = listen('removed'),
		OnUnitCreated = listen('created'), OnUnitFinished = listen('finished'),
		UnregisterCallback = function(event)
			listeners[event] = nil
		end,
		ForEachActiveBuildCommand = function(callback)
			for command, entry in pairs(engine.queue.active) do
				callback(command, entry)
			end
		end,
	}
	function engine.queue:plan(command, def, x)
		self.active[command] = { unitDefId = def, teamId = 0, positionX = x, positionZ = 40, rotation = 1 }
		listeners.added(command, self.active[command])
	end
	function engine.queue:cancel(command)
		self.active[command] = nil
		listeners.removed(command)
	end
	function engine.queue:start(command, unitID)
		self.active[command] = nil
		listeners.created(unitID, BOAT, command)
	end
	VFS = {
		PackU16 = function(array) return pack(array, #array) end,
		UnpackU16 = unpack16,
		Include = function(path)
			if path == 'unittextures/decals/unitaoplates_atlas.lua' then
				return { atlasimage = 'unittextures/decals/unitaoplates_atlas.dds', ['unittextures/decals/boat_aoplane.dds'] = { 0.25, 0.375, 0.5, 0.625, 128, 128 } }
			elseif path == 'unittextures/decals_features/featureaoplates_atlas.lua' then
				return { atlasimage = 'unittextures/decals_features/featureaoplates_atlas.dds' }
			elseif path == 'LuaUI/Include/GroundAOAtlas.lua' then
				-- The game's lookup of the plates: a rock has one of 48 by 32 elmos.
				return { Create = function()
					return { plates = { [ROCK] = { sizeX = 48, sizeZ = 32, alpha = 1, atlasIndex = 0, uv = { 0.1, 0.2, 0.3, 0.4 } } } }
				end }
			end
			assert(path == 'modelmaterials_gl4/known_feature_trees.lua', 'no such file: ' .. path)
			return { old_oak = 'treeOak' }
		end,
		LoadFile = function(path)
			assert(path == 'modelmaterials_gl4/templates/cus_gl4.frag.glsl', 'no such file: ' .. path)
			return 'void main() {}'
		end,
		FileExists = function() return false end,
	}
	widgetHandler = {
		AddAction = function(_, name, action)
			engine.actions[name] = action
		end,
		RemoveAction = function() end,
	}
	widget = {}
	dofile('Widgets/gui_game_rewind/gui_game_rewind.lua')
	engine.widget = widget

	--- The game runs on; every unit drives east.
	function engine:run(frames)
		for _ = 1, frames do
			self.frame = self.frame + 1
			for _, found in pairs(self.units) do
				found.x = found.x + 1
			end
			self.widget:GameFrame(self.frame)
		end
	end

	--- The game makes a feature, or removes one.
	function engine:make(id, def, x)
		self.features[id] = { def = def, x = x }
		self.widget:FeatureCreated(id)
	end
	function engine:remove(id)
		self.widget:FeatureDestroyed(id)
		self.features[id] = nil
	end

	--- One screen frame, in the order the engine calls a widget.
	--- @return integer, integer models drawn into the shadow map and into the picture
	function engine:draw()
		local called = self.widget
		card.models, card.wipedAt, card.quads = {}, nil, {}
		called:Update(1 / 60)
		called:DrawShadowUnitsLua()
		local shadows = #card.models
		self.sizes = {}
		for i = 1, shadows do
			self.sizes[card.models[i].x] = card.models[i].size
		end
		called:DrawPreDecals()
		called:DrawWorldPreUnit()
		called:DrawUnitsPostDeferred()
		called:DrawAlphaUnitsLua(false, false) -- under the water
		called:DrawAlphaUnitsLua(true, false) -- the mirror picture in the water
		called:DrawAlphaUnitsLua(false, false) -- over the water
		called:DrawWorldPreParticles(true, false, false, false)
		called:DrawScreenEffects()
		assert(card.shadersOn == 0, 'a shader is left on after the frame')
		return shadows, #card.models - shadows
	end

	return engine
end

-- A game of three units and two trees, ten seconds old.
local function startedGame()
	local engine = newEngine()
	engine.units = { [11] = { def = TRUCK, x = 100, z = 100 }, [12] = { def = JEEP, x = 100, z = 200 }, [13] = { def = BOAT, x = 100, z = 300 } }
	engine.features = { [0] = { def = PINE, x = 2000 }, [5] = { def = PINE, x = 2100 } }
	engine.widget:Initialize()
	engine:run(300)
	return engine
end

test('a rewind draws the recorded units and the trees, with their shadows, the live game is left alone', function()
	local engine = startedGame()
	local shadows, picture = engine:draw()
	eq(shadows + picture, 0, 'models drawn while the game is live')
	eq(engine.card.wipedAt, nil, 'the shadow map of the live game is not touched')

	engine.actions.game_rewind()
	shadows, picture = engine:draw()
	eq(engine.card.wipedAt, 0, 'the shadows of the live units are wiped')
	eq(shadows, 5, 'three units and two trees cast a shadow')
	eq(picture, 5, 'three units and two trees in the picture')
	near(engine.sizes[2100], 0.9 + 0.2 * 0.05, 1e-9, 'tree 5 has the size the game gives it by its ID')
	eq(engine.card.quads['Game Rewind bars'], nil, 'no bars over the units while the game shows none')
	WG.healthbars = { getScale = function() return 1 end, getVariableSizes = function() return true end }
	engine:draw()
	eq(engine.card.quads['Game Rewind bars'], 3, 'a bar per unit when the game shows bars')

	eq(engine.widget:KeyPress(27, {}, false), true, 'escape is taken')
	shadows, picture = engine:draw()
	eq(shadows + picture, 0, 'models drawn after the rewind')
	eq(engine.card.wipedAt, nil, 'the shadow map is left alone again')
	engine.widget:Shutdown()
end)

-- The features of the picture: their types, by where they stand.
local function featuresDrawn(engine)
	local shadows = engine:draw()
	local found = {}
	for i = shadows + 1, #engine.card.models do
		local model = engine.card.models[i]
		if model.def < 0 then
			found[#found + 1] = model.x .. ':' .. -model.def
		end
	end
	table.sort(found)
	return table.concat(found, ' ')
end

test('a rewind shows the trees and wrecks of the rewound moment, not those of the live game', function()
	local engine = startedGame()
	engine:remove(5) -- a tree burns at second 10
	engine:make(6, ROCK, 2200) -- and a wreck comes
	engine:run(300)
	engine.actions.game_rewind()
	eq(featuresDrawn(engine), '2000:' .. PINE .. ' 2200:' .. ROCK, 'at the live game')
	eq(engine.card.quads['Game Rewind ground'], 2, 'the plates of the live boat and of the live wreck are painted over')

	engine:remove(0) -- the game runs on under the rewind
	engine:make(250, OAK, 2300)
	engine:run(30)
	eq(featuresDrawn(engine), '2000:' .. PINE .. ' 2200:' .. ROCK, 'what happens in the live game does not come into the rewind')
	near(engine.sizes[2200], 1, 1e-9, 'a wreck has its own size')

	engine.actions.game_rewind_back()
	engine.actions.game_rewind_back()
	engine.actions.game_rewind_back() -- 15 seconds: to before the fire
	eq(featuresDrawn(engine), '2000:' .. PINE .. ' 2100:' .. PINE, 'before the tree burned and the wreck came')
	eq(engine.card.quads['Game Rewind ground'], 2, 'the plate of the live wreck is still painted over')

	engine.widget:KeyPress(27, {}, false)
	engine.actions.game_rewind()
	eq(featuresDrawn(engine), '2200:' .. ROCK .. ' 2300:' .. OAK, 'the next rewind starts from the features of its own start')
	near(engine.sizes[2300], 0.9 + 0.2 * 0.5, 1e-9, 'a tree the game knows by its name')
	engine.widget:Shutdown()
end)

test('a building that was planned at the rewound moment is shown as a plan', function()
	local engine = startedGame()
	engine.queue:plan('boat here', BOAT, 3000)
	engine.queue:plan('truck there', TRUCK, 3100)
	engine:run(200)
	engine.queue:cancel('truck there')
	engine:run(60)
	engine.queue:start('boat here', 15) -- a builder began the boat
	engine:run(120)

	local function plans()
		engine:draw()
		local found = {}
		for i = 1, #engine.card.models do
			local model = engine.card.models[i]
			if model.shader == 'Game Rewind plans' then
				found[#found + 1] = math.floor(model.x + 0.5) -- a recorded place is exact to an eighth of an elmo
			end
		end
		table.sort(found)
		return table.concat(found, ' ')
	end
	engine.actions.game_rewind()
	eq(plans(), '', 'nothing is planned now')
	engine.actions.game_rewind_back() -- five seconds
	eq(plans(), '3000', 'the boat was planned, the truck was cancelled')
	engine.actions.game_rewind_back()
	eq(plans(), '3000 3100', 'both were planned')
	engine.widget:Shutdown()
end)

test('a building made after the rewound moment leaves no plate on the ground', function()
	local engine = startedGame()
	engine.actions.game_rewind()
	engine:draw()
	eq(engine.card.quads['Game Rewind ground'], 1, 'the plate of the live boat is painted over')
	for i = 1, #engine.card.models do
		local model = engine.card.models[i]
		eq(model.plate, model.def == BOAT and 80 or 0, 'the width of the plate under a recorded unit of type ' .. model.def)
	end

	engine.units[14] = { def = BOAT, x = 500, z = 500 } -- built while the rewind is on
	engine.widget:UnitCreated(14, BOAT, 0)
	engine:draw()
	eq(engine.card.quads['Game Rewind ground'], 2, 'the plate of the new boat too')
	engine.units[13] = nil
	engine.widget:UnitDestroyed(13)
	engine:draw()
	eq(engine.card.quads['Game Rewind ground'], 1, 'a boat sank in the live game')

	engine.widget:KeyPress(27, {}, false)
	engine.actions.game_rewind()
	engine:draw()
	eq(engine.card.quads['Game Rewind ground'], 1, 'the next rewind starts from the live boats of its own start')
end)

test('an error while the rewind is drawn ends the rewind, the widget records on', function()
	local engine = startedGame()
	engine.actions.game_rewind()
	engine:draw()
	local clear = gl.Clear
	gl.Clear = function()
		error('the card says no')
	end
	engine:draw()
	gl.Clear = clear
	eq(#engine.echoes, 1, 'lines for the player')
	eq(engine.echoes[1]:find('the card says no', 1, true) ~= nil, true, 'the line names the error')
	local shadows, picture = engine:draw()
	eq(shadows + picture, 0, 'models drawn after the error')

	engine:run(300)
	engine.actions.game_rewind()
	shadows, picture = engine:draw()
	eq(shadows, 5, 'shadows of the next rewind')
	eq(picture, 5, 'units and trees of the next rewind')
end)

test('an error at a feature of the rewound moment ends the rewind, the widget records on', function()
	local engine = startedGame()
	engine:make(6, ROCK, 2200)
	engine:run(150)
	engine:remove(6)
	engine:run(150)
	engine.actions.game_rewind()
	engine:draw()
	local makeArray = gl.GetVAO
	gl.GetVAO = function()
		error('the card says no')
	end
	engine.actions.game_rewind_back() -- to when the rock lay there: the first rock needs a buffer of its own
	engine:draw()
	gl.GetVAO = makeArray
	eq(#engine.echoes, 1, 'lines for the player')
	local shadows, picture = engine:draw()
	eq(shadows + picture, 0, 'models drawn after the error')
end)

print(failures == 0 and 'All Game Rewind tests passed.' or (failures .. ' test(s) failed.'))
os.exit(failures == 0 and 0 or 1)
