-- luacheck: globals setmetatable next
-- How each type of unit looks in the game: a plane with its wings out, a solar collector opened, a
-- bot that takes steps.
--
-- A model file holds one pose, with the wings folded back, and only the unit's script in the game
-- moves the pieces from there. So the pieces of one live unit per type are read: once when it has
-- been at work for a while, and over some seconds of a steady walk. Every recorded unit of the type
-- is drawn like that.

local Poses = {}
Poses.__index = Poses

local abs, floor, ceil, huge = math.abs, math.floor, math.ceil, math.huge

local SETTLE_FRAMES = 240 -- at work this long, a unit has finished unfolding: the slowest wing takes 5 s
local READS_PER_CHECK = 4 -- types read in one call, so a player who joins a big game notices nothing
local LANDED = 10 -- elmos over the ground: a plane lower than this stands on it, with its wings folded
local TAKE_FRAMES = 96 -- frames of a walk that are read; a cycle can be half as long
local MIN_CYCLE = 6 -- frames
local LOOKS_PER_CHECK = 30 -- units looked at in one call, for one that walks
local FAST = 0.6 -- a walk is read at this share of the type's top speed or more,
local STEADY = 0.2 -- while its speed stays within this share of the speed it began at
local TRIES = 3 -- walks of a type in which no cycle was found, before the type is left alone

--- @param port table { active(unitID) -> boolean, nil for a unit out of sight; pieceCount(unitID);
---   matrix(unitID, piece) -> the 16 numbers of the piece's place in the model, column by column;
---   speed(unitID) -> elmos per frame, nil for a unit out of sight; calm(unitID) -> whether it aims
---   at nothing; walks(unitDefID) -> the top speed of the type, in elmos per frame }
function Poses.new(port)
	return setmetatable({
		port = port,
		first = {}, -- per unit def: the number of its first piece in `rows`
		rows = {}, -- per piece 12 numbers, the matrix without its last row, row by row
		count = 0, -- pieces in `rows`
		waiting = {}, -- units in sight whose type is not read yet: unit ID -> unit def ID
		since = {}, -- per waiting unit: the frame since which it is at work
		-- per unit def: { first = the number of the first piece of its first frame, frames, pieces,
		-- stride = elmos per cycle }, false for a type that has no walk of its own
		walk = {},
		walkers = {}, -- units in sight whose type has no walk yet: unit ID -> unit def ID
		missed = {}, -- per unit def: walks read without a cycle in them
		take = nil, -- the walk that is read now: { unit, def, speed, pieces, count, total }
		taken = {}, -- its frames, piece by piece
	}, Poses)
end

--- A unit came in sight whose type has another pose at work.
function Poses:add(unitID, defID)
	self.waiting[unitID], self.since[unitID] = not self.first[defID] and defID or nil, nil
end

--- A unit came in sight whose type moves on the ground.
function Poses:addWalker(unitID, defID)
	self.walkers[unitID] = self.walk[defID] == nil and defID or nil
end

--- A unit died or left sight.
function Poses:remove(unitID)
	self.waiting[unitID], self.since[unitID], self.walkers[unitID] = nil, nil, nil
	if self.take and self.take.unit == unitID then
		self.take = nil
	end
end

-- The pieces of a unit as they are now, from piece number `from` of `rows` on.
local function read(port, unitID, pieces, rows, from)
	local matrix = port.matrix
	for piece = 1, pieces do
		local at = (from + piece - 2) * 12
		local xx, xy, xz, _, yx, yy, yz, _, zx, zy, zz, _, x, y, z = matrix(unitID, piece)
		rows[at + 1], rows[at + 2], rows[at + 3], rows[at + 4] = xx, yx, zx, x
		rows[at + 5], rows[at + 6], rows[at + 7], rows[at + 8] = xy, yy, zy, y
		rows[at + 9], rows[at + 10], rows[at + 11], rows[at + 12] = xz, yz, zz, z
	end
end

-- How far two frames of a read walk are apart.
local function apart(taken, width, a, b)
	local sum, i, j = 0, a * width, b * width
	for k = 1, width do
		local d = taken[i + k] - taken[j + k]
		sum = sum + d * d
	end
	return sum
end

-- Finds the cycle in a read walk and keeps it: after a head of its frames, its pieces and its
-- stride, every second frame of one cycle.
local function keep(self, take)
	local taken, pieces, def = self.taken, take.pieces, take.def
	local width = pieces * 12
	local moves = 0
	for frame = 1, take.count - 1, 4 do
		moves = moves + apart(taken, width, 0, frame)
	end
	if moves < 1e-6 * take.count then
		self.walk[def] = false -- it rolls, floats or hovers
		return
	end
	-- A cycle is as long as it takes for four frames in a row to come again.
	local off, length, least = {}, nil, huge
	for frames = MIN_CYCLE, floor(take.count / 2) do
		local sum = 0
		for frame = 0, 3 do
			sum = sum + apart(taken, width, frame, frame + frames)
		end
		off[frames] = sum
		if sum < least then
			length, least = frames, sum
		end
	end
	local step = 0
	for frame = 0, 3 do
		step = step + apart(taken, width, frame, frame + 1)
	end
	if least > step then
		-- Nothing came again: the unit did something else than walk.
		self.missed[def] = (self.missed[def] or 0) + 1
		if self.missed[def] >= TRIES then
			self.walk[def] = false
		end
		return
	end
	for frames = MIN_CYCLE, length do
		if off[frames] <= 2 * least + 1e-9 then
			length = frames -- the cycle itself, not two of it
			break
		end
	end

	local rows, kept = self.rows, ceil(length / 2)
	local head = self.count * 12
	rows[head + 1], rows[head + 2], rows[head + 3] = kept, pieces, take.total / take.count * length
	for i = 4, 12 do
		rows[head + i] = 0
	end
	for frame = 0, kept - 1 do
		local at = frame * length / kept
		local from = floor(at)
		local share = at - from
		local a, b, to = from * width, (from + 1) * width, head + 12 + frame * width
		for i = 1, width do
			rows[to + i] = taken[a + i] + (taken[b + i] - taken[a + i]) * share
		end
	end
	self.walk[def] = { first = self.count + 2, frames = kept, pieces = pieces, stride = rows[head + 3] }
	self.count = self.count + 1 + kept * pieces
end

--- Call once per game frame: reads on at the walk that is being read.
function Poses:frame()
	local take = self.take
	if not take then
		return
	end
	local port = self.port
	local speed = port.speed(take.unit)
	if not speed or abs(speed - take.speed) > STEADY * take.speed or not port.calm(take.unit) then
		self.take = nil
		return
	end
	read(port, take.unit, take.pieces, self.taken, take.count * take.pieces + 1)
	take.count, take.total = take.count + 1, take.total + speed
	if take.count == TAKE_FRAMES then
		self.take = nil
		keep(self, take)
	end
end

-- Looks at some of the units whose type has no walk yet, for one that walks steadily now.
local function findWalker(self)
	local walkers, walk, port = self.walkers, self.walk, self.port
	local unitID = self.lookedAt
	if unitID and walkers[unitID] == nil then
		unitID = nil
	end
	for _ = 1, LOOKS_PER_CHECK do
		local defID
		unitID, defID = next(walkers, unitID)
		if not unitID then
			break
		end
		local speed = walk[defID] == nil and port.speed(unitID)
		if not speed then
			walkers[unitID] = nil -- its type is read by now, or it is out of sight
		elseif speed >= FAST * port.walks(defID) and port.calm(unitID) then
			self.take = { unit = unitID, def = defID, speed = speed, pieces = port.pieceCount(unitID), count = 0, total = 0 }
			break
		end
	end
	self.lookedAt = unitID
end

--- Call about once per second.
function Poses:check(frame)
	local since, reads = self.since, 0
	for unitID, defID in pairs(self.waiting) do
		local active = self.port.active(unitID)
		if active == nil or self.first[defID] then
			self.waiting[unitID], since[unitID] = nil, nil
		elseif not active then
			since[unitID] = nil
		elseif not since[unitID] then
			since[unitID] = frame
		elseif frame - since[unitID] >= SETTLE_FRAMES and reads < READS_PER_CHECK then
			local pieces = self.port.pieceCount(unitID)
			read(self.port, unitID, pieces, self.rows, self.count + 1)
			self.first[defID] = self.count + 1
			self.count = self.count + pieces
			reads = reads + 1
		end
	end
	if not self.take then
		findWalker(self)
	end
end

--- The pose to draw a unit in, as the number of its first piece in `rows`.
--- @param build number progress of its construction, 0 to 1
--- @param altitude number|nil over the ground or the water, for a unit that can fly
--- @param idle boolean|nil a built unit that is not at work
--- @return integer, integer 0 for the pose of the model file; then 1 when the pose is the first
---   frame of a walk, which the unit goes through as it moves
function Poses:pick(defID, build, altitude, idle)
	if build < 1 then
		return 0, 0
	end
	local walk = self.walk[defID]
	if walk then
		return walk.first, 1
	end
	if idle or (altitude and altitude < LANDED) then
		return 0, 0
	end
	return self.first[defID] or 0, 0
end

return Poses
