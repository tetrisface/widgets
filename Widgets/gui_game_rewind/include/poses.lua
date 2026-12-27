-- luacheck: globals setmetatable
-- The pose each type of unit has at work: a plane with its wings out, a solar collector opened.
--
-- A model file holds another pose, with the wings folded back, and only the unit's script in the
-- game moves the pieces from there. So the pieces of one live unit per type are read, once, when it
-- has been at work for a while, and every recorded unit of the type is drawn like that.

local Poses = {}
Poses.__index = Poses

local SETTLE_FRAMES = 240 -- at work this long, a unit has finished unfolding: the slowest wing takes 5 s
local READS_PER_CHECK = 4 -- types read in one call, so a player who joins a big game notices nothing
local LANDED = 10 -- elmos over the ground: a plane lower than this stands on it, with its wings folded

--- @param port table { active(unitID) -> boolean, nil for a unit out of sight; pieceCount(unitID);
---   matrix(unitID, piece) -> the 16 numbers of the piece's place in the model, column by column }
function Poses.new(port)
	return setmetatable({
		port = port,
		first = {}, -- per unit def: the number of its first piece in `rows`
		rows = {}, -- per piece 12 numbers, the matrix without its last row, row by row
		count = 0, -- pieces in `rows`
		waiting = {}, -- units in sight whose type is not read yet: unit ID -> unit def ID
		since = {}, -- per waiting unit: the frame since which it is at work
	}, Poses)
end

--- A unit came in sight.
function Poses:add(unitID, defID)
	self.waiting[unitID], self.since[unitID] = not self.first[defID] and defID or nil, nil
end

--- A unit died or left sight.
function Poses:remove(unitID)
	self.waiting[unitID], self.since[unitID] = nil, nil
end

local function read(self, unitID, defID)
	local rows, matrix, pieces = self.rows, self.port.matrix, self.port.pieceCount(unitID)
	for piece = 1, pieces do
		local at = (self.count + piece - 1) * 12
		local xx, xy, xz, _, yx, yy, yz, _, zx, zy, zz, _, x, y, z = matrix(unitID, piece)
		rows[at + 1], rows[at + 2], rows[at + 3], rows[at + 4] = xx, yx, zx, x
		rows[at + 5], rows[at + 6], rows[at + 7], rows[at + 8] = xy, yy, zy, y
		rows[at + 9], rows[at + 10], rows[at + 11], rows[at + 12] = xz, yz, zz, z
	end
	self.first[defID] = self.count + 1
	self.count = self.count + pieces
end

--- Call about once per second.
function Poses:check(frame)
	local since, reads = self.since, 0
	for unitID, defID in pairs(self.waiting) do
		local active = self.port.active(unitID)
		if active == nil or self.first[defID] then
			self:remove(unitID)
		elseif not active then
			since[unitID] = nil
		elseif not since[unitID] then
			since[unitID] = frame
		elseif frame - since[unitID] >= SETTLE_FRAMES and reads < READS_PER_CHECK then
			read(self, unitID, defID)
			reads = reads + 1
		end
	end
end

--- The pose to draw a unit in, as the number of its first piece in `rows`.
--- @param build number progress of its construction, 0 to 1
--- @param altitude number|nil over the ground or the water, for a unit that can fly
--- @return integer 0 for the pose of the model file
function Poses:pick(defID, build, altitude)
	if build < 1 or (altitude and altitude < LANDED) then
		return 0
	end
	return self.first[defID] or 0
end

return Poses
