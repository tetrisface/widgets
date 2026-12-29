-- luacheck: globals setmetatable
-- The recorded game: chunks of game frames, each with a keyframe (every unit in sight at its first
-- frame) and streams of records, all whole numbers from 0 to 65535.
--
--   chunk 1 (sealed: strings)   chunk 2 (open)        chunk 3 (open, newest)
--   |---------------------------|----------------------|------------->
--                                        a segment that starts here ^ and ends in chunk 3
--                                        is in both, so a seek needs one chunk only
--
-- The two newest chunks are open: a record of a move is written when the move ends, into the chunk
-- the move started in. An older chunk is sealed: each stream becomes one string, which costs the
-- garbage collector and the game's memory guard almost nothing to keep.

local History = {}
History.__index = History

-- Values per record. Every stream but `key` starts with the frame, counted from the chunk's first
-- frame plus BIAS, so a move that started before the chunk has a start below BIAS.
--   key:   id, def, team, x, y, z, heading, health + build * 256
--   life:  frame, id, kind, def, team, x, y, z, heading, health + build * 256
--   seg:   frame, id, duration, x, y, z, heading          (move to this pose in `duration` frames)
--   hp:    frame, id, health + build * 256
--   shot:  frame of impact, flight frames, weapon def, team, from x y z, to x y z
--   order: frame, kind + queued * 256, from x y z, to x y z
History.STRIDE = { key = 10, life = 11, seg = 8, hp = 3, shot = 10, order = 8 }
History.STREAMS = { 'key', 'life', 'seg', 'hp', 'shot', 'order' }
History.BIAS = 1024

local STREAMS, BIAS = History.STREAMS, History.BIAS
local VALUE_BYTES = 16 -- a number in a Lua array
local KEPT_UNPACKED = 3 -- sealed chunks a reader has open at once

local floor, max = math.floor, math.max

--- @param options table { chunkFrames, maxBytes, pack(array, count) -> string, unpack(string) -> array }
function History.new(options)
	local spare = {}
	for i = 1, #STREAMS do
		spare[STREAMS[i]] = {}
	end
	return setmetatable({
		chunkFrames = options.chunkFrames or 450,
		maxBytes = options.maxBytes,
		pack = options.pack,
		unpack = options.unpack,
		chunks = {},
		head = 1, -- the oldest chunk kept
		tail = 0, -- the newest
		now = -1, -- the newest frame recorded
		bytes = 0, -- of the sealed chunks
		sealQueue = {},
		sealStream = 1,
		spare = spare,
		unpacked = {},
	}, History)
end

--- Starts the chunk whose first frame is `frame`. The chunk two back gets sealed by `step`.
function History:roll(frame)
	local previous = self.chunks[self.tail]
	if previous then
		previous.last = frame - 1
	end
	local data, n = {}, {}
	for i = 1, #STREAMS do
		local stream = STREAMS[i]
		local spare = self.spare[stream]
		data[stream] = spare[#spare] or {}
		spare[#spare] = nil
		n[stream] = 0
	end
	self.tail = self.tail + 1
	self.chunks[self.tail] = { first = frame, n = n, data = data, sealed = false, bytes = 0 }
	if frame > self.now then
		self.now = frame
	end
	if self.tail - 2 >= self.head then
		self.sealQueue[#self.sealQueue + 1] = self.tail - 2
	end
	self:trim()
end

--- Bytes held: the strings of the sealed chunks and the arrays of the others.
function History:size()
	local total = self.bytes
	for index = max(self.head, self.tail - 2), self.tail do
		local chunk = self.chunks[index]
		if chunk and not chunk.sealed then
			for i = 1, #STREAMS do
				total = total + chunk.n[STREAMS[i]] * VALUE_BYTES
			end
		end
	end
	return total
end

--- Drops the oldest chunks while the history is over its size. The open chunks stay.
function History:trim()
	while self.head < self.tail - 1 and self:size() > self.maxBytes do
		local chunk = self.chunks[self.head]
		if chunk.sealed then
			self.bytes = self.bytes - chunk.bytes
		end
		self.chunks[self.head] = nil
		self.head = self.head + 1
	end
end

--- Packs one stream of the chunk that waits to be sealed: a little work per game frame.
--- @return boolean false when nothing waits
function History:step()
	local index = self.sealQueue[1]
	if not index then
		return false
	end
	local chunk = self.chunks[index]
	if chunk then
		local stream = STREAMS[self.sealStream]
		chunk.packed = chunk.packed or {}
		chunk.packed[stream] = self.pack(chunk.data[stream], chunk.n[stream])
		chunk.bytes = chunk.bytes + #chunk.packed[stream]
		if self.sealStream < #STREAMS then
			self.sealStream = self.sealStream + 1
			return true
		end
		for i = 1, #STREAMS do
			local spare = self.spare[STREAMS[i]]
			spare[#spare + 1] = chunk.data[STREAMS[i]]
		end
		chunk.data = nil
		chunk.sealed = true
		self.bytes = self.bytes + chunk.bytes
	end
	table.remove(self.sealQueue, 1)
	self.sealStream = 1
	return true
end

-- The open chunk that holds `frame`: the newest, or the one before it.
local function open(self, frame)
	if frame > self.now then
		self.now = frame
	end
	local chunk = self.chunks[self.tail]
	if not chunk then
		return nil
	end
	if frame >= chunk.first then
		return chunk
	end
	chunk = self.chunks[self.tail - 1]
	if chunk and frame >= chunk.first then
		return chunk
	end
	return nil
end

--- A unit in sight at the first frame of the newest chunk.
function History:key(id, def, team, x, y, z, heading, hp, lean, walked)
	local chunk = self.chunks[self.tail]
	local data, n = chunk.data.key, chunk.n.key
	data[n + 1], data[n + 2], data[n + 3], data[n + 4] = id, def, team, x
	data[n + 5], data[n + 6], data[n + 7], data[n + 8], data[n + 9], data[n + 10] = y, z, heading, hp, lean, walked
	chunk.n.key = n + 10
end

--- @param kind integer 1 came in sight, 2 died, 3 left sight
function History:life(frame, id, kind, def, team, x, y, z, heading, hp, lean)
	local chunk = open(self, frame)
	if not chunk then
		return false
	end
	local data, n = chunk.data.life, chunk.n.life
	data[n + 1], data[n + 2], data[n + 3], data[n + 4], data[n + 5] = frame - chunk.first + BIAS, id, kind, def, team
	data[n + 6], data[n + 7], data[n + 8], data[n + 9], data[n + 10], data[n + 11] = x, y, z, heading, hp, lean
	chunk.n.life = n + 11
	return true
end

local function putSeg(chunk, start, id, duration, x, y, z, heading, lean)
	local data, n = chunk.data.seg, chunk.n.seg
	data[n + 1], data[n + 2], data[n + 3] = start - chunk.first + BIAS, id, duration
	data[n + 4], data[n + 5], data[n + 6], data[n + 7], data[n + 8] = x, y, z, heading, lean
	chunk.n.seg = n + 8
end

--- A move from the unit's pose at `start` to this pose, `duration` frames later. A move that started
--- before the newest chunk ends in it (the recorder ends every open move when a chunk starts), so it
--- is written to both.
function History:seg(start, id, duration, x, y, z, heading, lean)
	local chunk = open(self, start)
	if not chunk then
		return false
	end
	putSeg(chunk, start, id, duration, x, y, z, heading, lean)
	local newest = self.chunks[self.tail]
	if chunk ~= newest then
		putSeg(newest, start, id, duration, x, y, z, heading, lean)
	end
	return true
end

function History:hp(frame, id, hp)
	local chunk = open(self, frame)
	if not chunk then
		return false
	end
	local data, n = chunk.data.hp, chunk.n.hp
	data[n + 1], data[n + 2], data[n + 3] = frame - chunk.first + BIAS, id, hp
	chunk.n.hp = n + 3
	return true
end

--- @param frame integer the frame of the impact
function History:shot(frame, flight, weapon, team, fromX, fromY, fromZ, toX, toY, toZ)
	local chunk = open(self, frame)
	if not chunk then
		return false
	end
	local data, n = chunk.data.shot, chunk.n.shot
	data[n + 1], data[n + 2], data[n + 3], data[n + 4] = frame - chunk.first + BIAS, flight, weapon, team
	data[n + 5], data[n + 6], data[n + 7] = fromX, fromY, fromZ
	data[n + 8], data[n + 9], data[n + 10] = toX, toY, toZ
	chunk.n.shot = n + 10
	return true
end

function History:order(frame, kind, fromX, fromY, fromZ, toX, toY, toZ)
	local chunk = open(self, frame)
	if not chunk then
		return false
	end
	local data, n = chunk.data.order, chunk.n.order
	data[n + 1], data[n + 2] = frame - chunk.first + BIAS, kind
	data[n + 3], data[n + 4], data[n + 5] = fromX, fromY, fromZ
	data[n + 6], data[n + 7], data[n + 8] = toX, toY, toZ
	chunk.n.order = n + 8
	return true
end

--- @return integer|nil first frame kept, nil when nothing is recorded
--- @return integer|nil newest frame
function History:range()
	if self.tail < self.head then
		return nil
	end
	return self.chunks[self.head].first, self.now
end

--- @return integer|nil index of the chunk that holds `frame`
function History:find(frame)
	local low, high = self.head, self.tail
	if high < low or frame > self.now or frame < self.chunks[low].first then
		return nil
	end
	while low < high do
		local middle = floor((low + high + 1) / 2)
		if self.chunks[middle].first <= frame then
			low = middle
		else
			high = middle - 1
		end
	end
	return low
end

--- The chunk with its streams as arrays: { first, n = { stream = values }, data = { stream = array } }.
--- A sealed chunk is unpacked for this, and stays so while it is one of the last few read.
function History:read(index)
	local chunk = self.chunks[index]
	if not chunk or not chunk.sealed then
		return chunk
	end
	local unpacked = self.unpacked
	if chunk.data then
		-- The chunk read last is the last to lose its arrays.
		if unpacked[#unpacked] ~= index then
			for i = 1, #unpacked do
				if unpacked[i] == index then
					table.remove(unpacked, i)
					break
				end
			end
			unpacked[#unpacked + 1] = index
		end
		return chunk
	end
	local data = {}
	for i = 1, #STREAMS do
		local packed = chunk.packed[STREAMS[i]]
		data[STREAMS[i]] = #packed > 0 and self.unpack(packed) or {}
	end
	chunk.data = data
	unpacked[#unpacked + 1] = index
	if #unpacked > KEPT_UNPACKED then
		local old = self.chunks[table.remove(unpacked, 1)]
		if old and old.sealed then
			old.data = nil
		end
	end
	return chunk
end

return History
