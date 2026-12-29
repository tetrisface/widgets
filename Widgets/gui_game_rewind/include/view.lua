-- luacheck: globals setmetatable
-- The recorded world at one frame, told to a stage that draws it.
--
-- seek(frame) reads one chunk: its keyframe, then every record up to the frame. advance(frame)
-- applies only the records between the last frame and the new one, so playing forward costs what
-- changed. Per unit the view holds one segment, pose A at frame af to pose B at frame bf; where
-- the unit is between them is for the stage to work out (the vertex shader does it).
--
-- The stage port:
--   clear()
--   unit(id, def, team, health, build, ax, ay, az, ah, af, bx, by, bz, bh, bf, idle, alx, alz, blx, blz, walked)   new or changed
--   unitGone(id)
--   shots(array, count)    runs of History.STRIDE.shot values, frames absolute, positions in elmos
--   orders(array, count)   runs of History.STRIDE.order values, likewise
-- Positions are in elmos, headings in radians, health and build from 0 to 1. `idle` is true for a
-- built unit that has another pose for its work and is not at work. alx, alz and blx, blz are x and
-- z of the unit's up direction at pose A and at pose B: how it leans on a slope or in a turn.
-- `walked` is the elmos the unit has walked before pose A: its steps go by it, so they are the same
-- from whichever side the playhead comes.

local View = {}
View.__index = View

local floor = math.floor

local SPAWN = 1
local FLASH_FRAMES = 30 -- a shot stays in the window this long after its impact
local LEAD_FRAMES = 300 -- and comes into it this long before: the longest flight shown
local ORDER_FRAMES = 150 -- an order is shown this long
local SLACK_FRAMES = 60 -- a window is good for this many frames of play

View.FLASH_FRAMES, View.LEAD_FRAMES, View.ORDER_FRAMES = FLASH_FRAMES, LEAD_FRAMES, ORDER_FRAMES

local PER_UNIT = { 'def', 'team', 'hp', 'build', 'idle', 'born', 'ax', 'ay', 'az', 'ah', 'af', 'bx', 'by', 'bz', 'bh', 'bf', 'alx', 'alz', 'blx', 'blz', 'walked' }
local KEY, LIFE, SEG = 10, 11, 8 -- values per record, as History.STRIDE has them

-- A recorded level: health in its low byte; in the high byte construction as 0 to 253, 254 for a
-- built unit that is not at work, 255 for any other built unit.
local function levels(value)
	local state = floor(value / 256)
	return (value % 256) / 255, state >= 254 and 1 or state / 253, state == 254
end

function View.new(history, codec, stage)
	local self = setmetatable({ history = history, codec = codec, stage = stage, bias = history.BIAS }, View)
	self.shotList, self.orderList = {}, {}
	for i = 1, #PER_UNIT do
		self[PER_UNIT[i]] = {} -- per unit ID
	end
	self:forgetAll()
	return self
end

--- Shows nothing. The tables are emptied, not replaced: a seek then makes no garbage, and a rewind
--- that plays backward is one seek per screen frame.
function View:forgetAll()
	self.frame, self.index = nil, nil
	self.lifeAt, self.hpAt, self.segSeen = 1, 1, 0
	self.windowFrom, self.windowTo = nil, nil
	for i = 1, #PER_UNIT do
		local values = self[PER_UNIT[i]]
		for id in pairs(values) do
			values[id] = nil
		end
	end
end

local function show(self, id)
	self.stage.unit(id, self.def[id], self.team[id], self.hp[id], self.build[id],
		self.ax[id], self.ay[id], self.az[id], self.ah[id], self.af[id],
		self.bx[id], self.by[id], self.bz[id], self.bh[id], self.bf[id], self.idle[id],
		self.alx[id], self.alz[id], self.blx[id], self.blz[id], self.walked[id])
end

-- A unit that stands at a pose since `frame`. Records of before `born` are of another unit that
-- had the ID.
local function place(self, id, def, team, x, y, z, heading, health, lean, walked, frame, born)
	local codec = self.codec
	x, y, z, heading = codec.unX(x), codec.unY(y), codec.unZ(z), codec.unHeading(heading)
	local leanX, leanZ = codec.unLean(lean)
	self.alx[id], self.alz[id], self.blx[id], self.blz[id], self.walked[id] = leanX, leanZ, leanX, leanZ, walked
	self.def[id], self.team[id], self.born[id] = def, team, born
	self.hp[id], self.build[id], self.idle[id] = levels(health)
	self.ax[id], self.ay[id], self.az[id], self.ah[id], self.af[id] = x, y, z, heading, frame
	self.bx[id], self.by[id], self.bz[id], self.bh[id], self.bf[id] = x, y, z, heading, frame
end

local function applyLife(self, data, at, first, quiet)
	local id = data[at + 1]
	if data[at + 2] == SPAWN then
		local frame = data[at] - self.bias + first
		place(self, id, data[at + 3], data[at + 4], data[at + 5], data[at + 6], data[at + 7], data[at + 8], data[at + 9], data[at + 10], 0, frame, frame)
		if not quiet then
			show(self, id)
		end
	elseif self.def[id] then
		self.def[id], self.team[id], self.born[id], self.hp[id], self.build[id], self.idle[id] = nil, nil, nil, nil, nil, nil
		self.ax[id], self.ay[id], self.az[id], self.ah[id], self.af[id] = nil, nil, nil, nil, nil
		self.bx[id], self.by[id], self.bz[id], self.bh[id], self.bf[id] = nil, nil, nil, nil, nil
		self.alx[id], self.alz[id], self.blx[id], self.blz[id], self.walked[id] = nil, nil, nil, nil, nil
		if not quiet then
			self.stage.unitGone(id)
		end
	end
end

-- The unit's next segment: it starts where the one before ended.
local function applySeg(self, data, at, first, quiet)
	local id = data[at + 1]
	local start = data[at] - self.bias + first
	if not self.def[id] or start < self.born[id] then
		return
	end
	local codec = self.codec
	-- The move before this one is walked.
	local dx, dz = self.bx[id] - self.ax[id], self.bz[id] - self.az[id]
	self.walked[id] = self.walked[id] + (dx * dx + dz * dz) ^ 0.5
	self.ax[id], self.ay[id], self.az[id], self.ah[id], self.af[id] = self.bx[id], self.by[id], self.bz[id], self.bh[id], start
	self.alx[id], self.alz[id] = self.blx[id], self.blz[id]
	self.bx[id], self.by[id], self.bz[id] = codec.unX(data[at + 3]), codec.unY(data[at + 4]), codec.unZ(data[at + 5])
	self.bh[id], self.bf[id] = codec.unHeading(data[at + 6]), start + data[at + 2]
	self.blx[id], self.blz[id] = codec.unLean(data[at + 7])
	if not quiet then
		show(self, id)
	end
end

local function applyHp(self, data, at, first, quiet)
	local id = data[at + 1]
	if not self.def[id] or data[at] - self.bias + first <= self.born[id] then
		return
	end
	self.hp[id], self.build[id], self.idle[id] = levels(data[at + 2])
	if not quiet then
		show(self, id)
	end
end

-- Segments are written when they end, so their stream is not in the order of their starts. The
-- index lists them per start frame. It grows with the chunk, and it goes with the chunk's unpacked
-- arrays when the history drops those, so it is made again when missing.
-- How many segments this view has dealt with is the view's own count (`segSeen`): a segment that
-- came in after the view passed its start (`passed`, an offset) is applied at once, and none twice.
local function extend(self, chunk, passed)
	local data = chunk.data
	local index = data.index
	if not index then
		index = { head = {}, link = {}, n = 0 }
		data.index = index
	end
	local seg, n = data.seg, chunk.n.seg
	local head, link = index.head, index.link
	for at = index.n + 1, n, SEG do
		local offset = seg[at]
		link[(at + SEG - 1) / SEG] = head[offset]
		head[offset] = at
	end
	index.n = n
	if passed then
		for at = self.segSeen + 1, n, SEG do
			if seg[at] <= passed then
				applySeg(self, seg, at, chunk.first, false)
			end
		end
	end
	self.segSeen = n
end

-- Applies the records of a chunk whose frame is after `from`, up to `to`.
local function step(self, chunk, from, to)
	local first, bias = chunk.first, self.bias
	local limit = to - first + bias

	local data, n = chunk.data.life, chunk.n.life
	local at = self.lifeAt
	while at <= n and data[at] <= limit do
		applyLife(self, data, at, first, false)
		at = at + LIFE
	end
	self.lifeAt = at

	extend(self, chunk, from - first + bias)
	local index, seg = chunk.data.index, chunk.data.seg
	local head, link = index.head, index.link
	for offset = from + 1 - first + bias, limit do
		at = head[offset]
		while at do
			applySeg(self, seg, at, first, false)
			at = link[(at + SEG - 1) / SEG]
		end
	end

	data, n = chunk.data.hp, chunk.n.hp
	at = self.hpAt
	while at <= n and data[at] <= limit do
		applyHp(self, data, at, first, false)
		at = at + 3
	end
	self.hpAt = at
end

-- Copies the records of a stream whose frame is in from..to into `list`, with the frame absolute
-- and the positions in elmos. `positions` is the index of the first of the six position values.
local function collect(self, stream, stride, positions, from, to, list)
	local history, codec, bias = self.history, self.codec, self.bias
	local unX, unY, unZ = codec.unX, codec.unY, codec.unZ
	local count = 0
	local low, high = history:find(from < history.chunks[history.head].first and history.chunks[history.head].first or from), history:find(to > history.now and history.now or to)
	if not low or not high then
		return 0
	end
	for index = low, high do
		local chunk = history:read(index)
		local data, first = chunk.data[stream], chunk.first
		for at = 1, chunk.n[stream], stride do
			local frame = data[at] - bias + first
			if frame >= from and frame <= to then
				list[count + 1] = frame
				for i = 1, positions - 2 do
					list[count + 1 + i] = data[at + i]
				end
				local p = count + positions
				list[p], list[p + 1], list[p + 2] = unX(data[at + positions - 1]), unY(data[at + positions]), unZ(data[at + positions + 1])
				list[p + 3], list[p + 4], list[p + 5] = unX(data[at + positions + 2]), unY(data[at + positions + 3]), unZ(data[at + positions + 4])
				count = count + stride
			end
		end
	end
	return count
end

-- Shots and orders are short events. The stage gets all of them around the frame and shows each at
-- its time, so the lists are made again only when the frame leaves the window they were made for.
local function windows(self, frame)
	if self.windowFrom and frame >= self.windowFrom and frame <= self.windowTo then
		return
	end
	-- A window that reaches past the newest frame recorded misses what comes after it was made:
	-- close to the live game it is made again soon.
	local open = frame + SLACK_FRAMES + LEAD_FRAMES > self.history.now
	self.windowFrom, self.windowTo = frame, frame + (open and 10 or SLACK_FRAMES)
	local stride = self.history.STRIDE
	local count = collect(self, 'shot', stride.shot, 5, frame - FLASH_FRAMES, frame + SLACK_FRAMES + LEAD_FRAMES, self.shotList)
	self.stage.shots(self.shotList, count)
	count = collect(self, 'order', stride.order, 3, frame - ORDER_FRAMES, frame + SLACK_FRAMES, self.orderList)
	self.stage.orders(self.orderList, count)
end

--- Shows the world at `frame`.
--- @return boolean false when the history does not hold the frame
function View:seek(frame)
	local history = self.history
	local found = history:find(frame)
	if not found then
		return false
	end
	local chunk = history:read(found)
	local first, bias = chunk.first, self.bias
	local limit = frame - first + bias
	self:forgetAll()

	local data = chunk.data.key
	for at = 1, chunk.n.key, KEY do
		place(self, data[at], data[at + 1], data[at + 2], data[at + 3], data[at + 4], data[at + 5], data[at + 6], data[at + 7], data[at + 8], self.codec.unWalked(data[at + 9]), first, first - bias)
	end

	data = chunk.data.life
	local n, at = chunk.n.life, 1
	while at <= n and data[at] <= limit do
		applyLife(self, data, at, first, true)
		at = at + LIFE
	end
	self.lifeAt = at

	data = chunk.data.seg
	for i = 1, chunk.n.seg, SEG do
		if data[i] <= limit then
			applySeg(self, data, i, first, true)
		end
	end

	data, n, at = chunk.data.hp, chunk.n.hp, 1
	while at <= n and data[at] <= limit do
		applyHp(self, data, at, first, true)
		at = at + 3
	end
	self.hpAt = at

	self.frame, self.index = frame, found
	extend(self, chunk, nil)
	self.stage.clear()
	for id in pairs(self.def) do
		show(self, id)
	end
	windows(self, frame)
	return true
end

--- Shows the world at `frame`, from what is shown now. A frame before the shown one is a seek.
--- @return boolean false when the history does not hold the frame
function View:advance(frame)
	local history = self.history
	local from = self.frame
	if not from or frame < from or frame - from > 2 * history.chunkFrames or not history.chunks[self.index] then
		return self:seek(frame)
	end
	if frame > history.now then
		return false
	end
	local chunk = history:read(self.index)
	while true do
		local last = chunk.last or history.now
		step(self, chunk, from, frame < last and frame or last)
		if frame <= last then
			break
		end
		self.index = self.index + 1
		chunk = history:read(self.index)
		self.lifeAt, self.hpAt = 1, 1
		extend(self, chunk, nil)
		from = chunk.first - 1
	end
	self.frame = frame
	windows(self, frame)
	return true
end

return View
