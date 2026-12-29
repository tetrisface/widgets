-- luacheck: globals setmetatable
-- What the game does, written into the history. The widget tells it which units are in sight and
-- what happened to them; it reads their state through the `engine` port, a few units per frame.
--
-- A unit's move is kept as straight segments. Per unit the recorder holds the last pose written
-- (K), the newest sample (P) and the speed the unit had when it left K:
--
--   K ----------------- P        S = the next sample
--    \__ predicted line __\___ S on the line: P = S, nothing is written
--                              S off the line: the segment K -> P is written, K = P
--
-- So a unit that stands costs nothing, and a unit on a straight course costs one record per
-- `maxMoveFrames`. The view draws the segments, never a prediction, so a unit never jumps.

local Recorder = {}
Recorder.__index = Recorder

local floor, ceil, min, max, abs, sqrt = math.floor, math.ceil, math.min, math.max, math.abs, math.sqrt

Recorder.DEFAULTS = {
	sampleFrames = 15, -- between two samples of a mobile unit
	samplesPerFrame = 150, -- more mobile units than this serves make the interval longer
	maxSampleFrames = 120,
	tolerance = 3, -- elmos off the predicted line before a segment is written
	turnTolerance = 1250, -- the same for the heading, in engine units (0.12 rad)
	leanTolerance = 0.12, -- the same for the up direction: a unit on a new slope, a plane that banks
	maxMoveFrames = 150, -- a longer segment is cut, so a seek needs no record from far back
	healthPerFrame = 60, -- units read after a hit
	buildFrames = 15, -- between two reads of a unit under construction
	sweepFrames = 90, -- between two reads of any unit, for repairs
	sweepPerFrame = 30, -- more units than this serves make that interval longer
	shotsPerFrame = 40,
	shotGapFrames = 8, -- between two shots kept of one weapon of one unit: a beam explodes every frame
	ordersPerFrame = 60,
	muzzle = 0.6, -- where a shot starts, as a share of its owner's height
}

Recorder.SPAWN, Recorder.DIED, Recorder.LEFT = 1, 2, 3

local SPAWN, DIED, LEFT = Recorder.SPAWN, Recorder.DIED, Recorder.LEFT
local STILL = 0.5 -- elmos: a unit that moved less stands
local STILL_TURN = 180 -- engine heading units, 1 degree
local STILL_LEAN = 0.03 -- of the up direction, 2 degrees
local FULL = 255
-- Construction is 0 to 253 while it lasts. A built unit is 255, or 254 while it is not at work
-- and has another pose for its work.
local BUILDING, IDLE = 253, 254

-- The turn from heading `from` to heading `to`, the short way round.
local function turn(to, from)
	return (to - from + 32768) % 65536 - 32768
end

-- Health and build progress as 0 to 255. A unit that lives is at least 1.
local function level(fraction)
	if fraction <= 0 then
		return 0
	end
	return max(1, min(FULL, floor(fraction * FULL + 0.5)))
end

local function built(progress, active)
	if progress >= 1 then
		return active == false and IDLE or FULL
	end
	return max(0, min(BUILDING, floor(progress * BUILDING + 0.5)))
end

local function add(list, index, id)
	local n = #list + 1
	list[n], index[id] = id, n
end

local function remove(list, index, id)
	local at = index[id]
	if not at then
		return
	end
	local n = #list
	local last = list[n]
	list[at], index[last] = last, at
	list[n], index[id] = nil, nil
end

--- @param options table { history, codec, engine, defs, config, frame }
---   engine: position(id) -> x, y, z; heading(id) -> engine heading; health(id) -> fraction, build;
---     active(id, defID) -> whether a unit with another pose for its work is at work, nil for any other unit;
---     lean(id) -> x and z of the unit's up direction: 0, 0 for a unit that stands upright
---   defs: mobile(defID) -> boolean; height(defID) -> elmos; weapon(weaponDefID) -> Ballistics profile;
---     flight(profile, distance, drop) -> frames
---   frame: the game frame now
function Recorder.new(options)
	local config = {}
	for key, value in pairs(Recorder.DEFAULTS) do
		config[key] = value
	end
	for key, value in pairs(options.config or {}) do
		config[key] = value
	end
	return setmetatable({
		history = options.history,
		codec = options.codec,
		engine = options.engine,
		defs = options.defs,
		config = config,
		now = options.frame or 0,
		slot = nil, -- the chunk the newest frame is in
		eager = false, -- write a segment at every sample: the history then trails the game by one sample only
		interval = config.sampleFrames,
		-- per unit ID
		def = {}, team = {}, hp = {}, build = {},
		kx = {}, ky = {}, kz = {}, kh = {}, kf = {}, klx = {}, klz = {},
		walked = {}, -- elmos walked up to K: the steps of a walking unit go by it
		px = {}, py = {}, pz = {}, ph = {}, pf = {}, plx = {}, plz = {},
		vx = {}, vy = {}, vz = {}, vh = {},
		-- units in sight, those that can move, those under construction
		all = {}, allIndex = {},
		mobile = {}, mobileIndex = {},
		nano = {}, nanoIndex = {},
		cursor = 0, credit = 0,
		nanoCursor = 0, nanoCredit = 0,
		sweepCursor = 0, sweepCredit = 0,
		dirty = {}, queue = {}, queueHead = 1, queueTail = 0,
		-- per unit ID: its last shot kept, and the target of its last order
		shotFrame = {}, shotWeapon = {},
		orderX = {}, orderY = {}, orderZ = {},
		shotsLeft = config.shotsPerFrame, ordersLeft = config.ordersPerFrame,
		counts = { seg = 0, life = 0, hp = 0, shot = 0, order = 0, sample = 0 },
	}, Recorder)
end

-- Writes the segment from K to this pose and makes the pose the new K.
local function move(self, id, x, y, z, heading, frame, leanX, leanZ)
	local from = self.kf[id]
	if frame > from then
		local codec = self.codec
		self.history:seg(from, id, frame - from, codec.x(x), codec.y(y), codec.z(z), codec.heading(heading), codec.lean(leanX, leanZ))
		self.counts.seg = self.counts.seg + 1
		local dx, dz = x - self.kx[id], z - self.kz[id]
		self.walked[id] = self.walked[id] + sqrt(dx * dx + dz * dz)
	end
	self.kx[id], self.ky[id], self.kz[id], self.kh[id], self.kf[id] = x, y, z, heading, frame
	self.klx[id], self.klz[id] = leanX, leanZ
end

-- Ends the open move of a unit at its newest sample.
local function commit(self, id)
	if self.pf[id] > self.kf[id] then
		move(self, id, self.px[id], self.py[id], self.pz[id], self.ph[id], self.pf[id], self.plx[id], self.plz[id])
	end
end

local function sample(self, id, n)
	local x, y, z = self.engine.position(id)
	if not x then
		return
	end
	local heading = self.engine.heading(id) or self.ph[id]
	local leanX, leanZ = self.engine.lean(id)
	local config = self.config
	self.counts.sample = self.counts.sample + 1
	local open = self.pf[id] > self.kf[id]
	if open and not self.eager then
		local dt = n - self.kf[id]
		local ex = x - (self.kx[id] + self.vx[id] * dt)
		local ey = y - (self.ky[id] + self.vy[id] * dt)
		local ez = z - (self.kz[id] + self.vz[id] * dt)
		local eh = turn(heading, self.kh[id] + self.vh[id] * dt)
		local leaned = abs(leanX - self.klx[id]) + abs(leanZ - self.klz[id])
		local onLine = ex * ex + ey * ey + ez * ez <= config.tolerance * config.tolerance and abs(eh) <= config.turnTolerance and leaned <= config.leanTolerance
		if onLine and dt < config.maxMoveFrames then
			self.px[id], self.py[id], self.pz[id], self.ph[id], self.pf[id] = x, y, z, heading, n
			self.plx[id], self.plz[id] = leanX, leanZ
			return
		end
		commit(self, id)
		open = false
	end
	if not open then
		-- The unit stands at K, or this sample starts a move from K.
		local dt = n - self.kf[id]
		if dt <= 0 then
			return
		end
		local dx, dy, dz = x - self.kx[id], y - self.ky[id], z - self.kz[id]
		local dh = turn(heading, self.kh[id])
		local leaned = abs(leanX - self.klx[id]) + abs(leanZ - self.klz[id])
		if dx * dx + dy * dy + dz * dz < STILL * STILL and abs(dh) < STILL_TURN and leaned < STILL_LEAN then
			self.kf[id], self.pf[id] = n, n
			self.vx[id], self.vy[id], self.vz[id], self.vh[id] = 0, 0, 0, 0
			return
		end
		self.vx[id], self.vy[id], self.vz[id], self.vh[id] = dx / dt, dy / dt, dz / dt, dh / dt
	end
	self.px[id], self.py[id], self.pz[id], self.ph[id], self.pf[id] = x, y, z, heading, n
	self.plx[id], self.plz[id] = leanX, leanZ
	if self.eager then
		-- The move ends at this sample, so the history is one sample behind the game at most.
		commit(self, id)
	end
end

local function readHealth(self, id)
	local fraction, build = self.engine.health(id)
	if not fraction then
		return
	end
	local hp, state = level(fraction), built(build or 1, self.engine.active(id, self.def[id]))
	if hp == self.hp[id] and state == self.build[id] then
		return
	end
	self.hp[id], self.build[id] = hp, state
	self.history:hp(self.now, id, hp + state * 256)
	self.counts.hp = self.counts.hp + 1
	if state >= IDLE then
		remove(self.nano, self.nanoIndex, id)
	end
end

-- Reads `count / frames` units of a list per frame, in turn. Returns the new cursor and credit.
local function inTurn(self, list, cursor, credit, frames, limit)
	local count = #list
	if count == 0 then
		return 0, 0
	end
	credit = credit + min(limit, count / frames)
	while credit >= 1 do
		credit = credit - 1
		cursor = cursor % count + 1
		readHealth(self, list[cursor])
		count = #list -- a finished unit leaves the list of units under construction
		if count == 0 then
			return 0, 0
		end
	end
	return cursor, credit
end

local function health(self)
	local config = self.config
	local queue, dirty = self.queue, self.dirty
	local head, tail = self.queueHead, self.queueTail
	local stop = min(tail, head + config.healthPerFrame - 1)
	for i = head, stop do
		local id = queue[i]
		queue[i] = nil
		if dirty[id] then
			dirty[id] = nil
			readHealth(self, id)
		end
	end
	if stop >= tail then
		self.queueHead, self.queueTail = 1, 0
	else
		self.queueHead = stop + 1
	end
	self.nanoCursor, self.nanoCredit = inTurn(self, self.nano, self.nanoCursor, self.nanoCredit, config.buildFrames, 1e9)
	self.sweepCursor, self.sweepCredit = inTurn(self, self.all, self.sweepCursor, self.sweepCredit, config.sweepFrames, config.sweepPerFrame)
end

--- Ends every open move at its newest sample. After it the history is as new as the last samples.
function Recorder:flush()
	local list = self.mobile
	for i = 1, #list do
		commit(self, list[i])
	end
end

-- A new chunk. Every open move ends first, so each pose in the keyframe is the start of the unit's
-- next segment, and that segment is in the new chunk.
local function roll(self, n)
	self:flush()
	local history, codec = self.history, self.codec
	history:roll(n)
	local all = self.all
	for i = 1, #all do
		local id = all[i]
		history:key(id, self.def[id], self.team[id], codec.x(self.kx[id]), codec.y(self.ky[id]), codec.z(self.kz[id]), codec.heading(self.kh[id]), self.hp[id] + self.build[id] * 256, codec.lean(self.klx[id], self.klz[id]), codec.walked(self.walked[id]))
	end
	self.slot = floor(n / history.chunkFrames)
end

--- Call once per game frame, before the events of that frame.
function Recorder:frame(n)
	self.now = n
	local history = self.history
	if floor(n / history.chunkFrames) ~= self.slot then
		roll(self, n)
	end
	history.now = n
	history:step()
	self.shotsLeft, self.ordersLeft = self.config.shotsPerFrame, self.config.ordersPerFrame

	local list = self.mobile
	local count = #list
	if count > 0 then
		local config = self.config
		local interval = min(config.maxSampleFrames, max(config.sampleFrames, ceil(count / config.samplesPerFrame)))
		self.interval = interval
		local cursor, credit = self.cursor, self.credit + count / interval
		while credit >= 1 do
			credit = credit - 1
			cursor = cursor % count + 1
			sample(self, list[cursor], n)
		end
		self.cursor, self.credit = cursor, credit
	end
	health(self)
end

--- A unit came in sight (or was made in sight).
--- @return boolean false when the engine does not give its position
function Recorder:unitAdded(id, defID, team)
	if self.def[id] then
		self:unitRemoved(id, false)
	end
	local x, y, z = self.engine.position(id)
	if not x then
		return false
	end
	local heading = self.engine.heading(id) or 0
	local fraction, build = self.engine.health(id)
	local hp, state = level(fraction or 1), built(build or 1, self.engine.active(id, defID))
	local n = self.now
	local mobile = self.defs.mobile(defID)
	local leanX, leanZ = 0, 0 -- a building stands upright
	if mobile then
		leanX, leanZ = self.engine.lean(id)
	end
	self.def[id], self.team[id], self.hp[id], self.build[id] = defID, team, hp, state
	self.kx[id], self.ky[id], self.kz[id], self.kh[id], self.kf[id] = x, y, z, heading, n
	self.px[id], self.py[id], self.pz[id], self.ph[id], self.pf[id] = x, y, z, heading, n
	self.klx[id], self.klz[id], self.plx[id], self.plz[id], self.walked[id] = leanX, leanZ, leanX, leanZ, 0
	self.vx[id], self.vy[id], self.vz[id], self.vh[id] = 0, 0, 0, 0
	add(self.all, self.allIndex, id)
	if mobile then
		add(self.mobile, self.mobileIndex, id)
	end
	if state < IDLE then
		add(self.nano, self.nanoIndex, id)
	end
	local codec = self.codec
	self.history:life(n, id, SPAWN, defID, team, codec.x(x), codec.y(y), codec.z(z), codec.heading(heading), hp + state * 256, codec.lean(leanX, leanZ))
	self.counts.life = self.counts.life + 1
	return true
end

--- A unit died or left sight. Call while the engine still gives its position, so its last move
--- ends where it ended.
function Recorder:unitRemoved(id, died)
	if not self.def[id] then
		return
	end
	local n = self.now
	if self.mobileIndex[id] then
		commit(self, id)
		local x, y, z = self.engine.position(id)
		if x then
			local heading = self.engine.heading(id) or self.kh[id]
			local dx, dy, dz = x - self.kx[id], y - self.ky[id], z - self.kz[id]
			if dx * dx + dy * dy + dz * dz >= STILL * STILL or abs(turn(heading, self.kh[id])) >= STILL_TURN then
				move(self, id, x, y, z, heading, n, self.engine.lean(id))
			end
		end
	end
	self.history:life(n, id, died and DIED or LEFT, 0, 0, 0, 0, 0, 0, 0, 0)
	self.counts.life = self.counts.life + 1
	remove(self.all, self.allIndex, id)
	remove(self.mobile, self.mobileIndex, id)
	remove(self.nano, self.nanoIndex, id)
	self.def[id], self.team[id], self.hp[id], self.build[id], self.dirty[id] = nil, nil, nil, nil, nil
	self.kx[id], self.ky[id], self.kz[id], self.kh[id], self.kf[id] = nil, nil, nil, nil, nil
	self.px[id], self.py[id], self.pz[id], self.ph[id], self.pf[id] = nil, nil, nil, nil, nil
	self.klx[id], self.klz[id], self.plx[id], self.plz[id], self.walked[id] = nil, nil, nil, nil, nil
	self.vx[id], self.vy[id], self.vz[id], self.vh[id] = nil, nil, nil, nil
	self.shotFrame[id], self.shotWeapon[id] = nil, nil
	self.orderX[id], self.orderY[id], self.orderZ[id] = nil, nil, nil
end

--- @return boolean whether the unit is in sight
function Recorder:has(id)
	return self.def[id] ~= nil
end

--- The unit was hit: its health is read in one of the next frames.
function Recorder:damaged(id)
	if self.def[id] and not self.dirty[id] then
		self.dirty[id] = true
		local tail = self.queueTail + 1
		self.queue[tail], self.queueTail = id, tail
	end
end

--- Explosions of one frame, as the game hands them to widgets: runs of x, y, z, weaponDefID, ownerID.
--- Each becomes a shot from its owner to the impact. The owner's position is its newest sample,
--- moved along its speed to the frame the shot was fired: a bomb starts where the plane was then.
function Recorder:explosions(events, count)
	local n, config, defs, codec = self.now, self.config, self.defs, self.codec
	for at = 1, count, 5 do
		if self.shotsLeft <= 0 then
			return
		end
		local weapon, owner = events[at + 3], events[at + 4]
		local profile = defs.weapon(weapon)
		local known = self.def[owner] ~= nil
		local fresh = profile and (not known or self.shotWeapon[owner] ~= weapon or n - self.shotFrame[owner] >= config.shotGapFrames)
		if fresh then
			local x, y, z = events[at], events[at + 1], events[at + 2]
			local fromX, fromY, fromZ, frames, team = x, y, z, 0, 0
			if known then
				self.shotFrame[owner], self.shotWeapon[owner] = n, weapon
				local age = n - self.pf[owner]
				local vx, vy, vz = self.vx[owner], self.vy[owner], self.vz[owner]
				fromX, fromZ = self.px[owner], self.pz[owner]
				fromY = self.py[owner] + defs.height(self.def[owner]) * config.muzzle
				local dx, dz = x - (fromX + vx * age), z - (fromZ + vz * age)
				frames = defs.flight(profile, sqrt(dx * dx + dz * dz), fromY + vy * age - y)
				local back = age - frames
				fromX, fromY, fromZ = fromX + vx * back, fromY + vy * back, fromZ + vz * back
				team = self.team[owner]
			end
			self.shotsLeft = self.shotsLeft - 1
			self.history:shot(n, frames, weapon, team, codec.x(fromX), codec.y(fromY), codec.z(fromZ), codec.x(x), codec.y(y), codec.z(z))
			self.counts.shot = self.counts.shot + 1
		end
	end
end

--- A unit in sight got an order with a place as its target.
--- @param kind integer below 256, the widget's number for the kind of order
--- @param queued boolean added to the end of the unit's orders: its line starts where the order before ends
function Recorder:order(id, kind, queued, x, y, z)
	if not self.def[id] or self.ordersLeft <= 0 then
		return
	end
	self.ordersLeft = self.ordersLeft - 1
	local fromX, fromY, fromZ = self.px[id], self.py[id], self.pz[id]
	if queued and self.orderX[id] then
		fromX, fromY, fromZ = self.orderX[id], self.orderY[id], self.orderZ[id]
	end
	self.orderX[id], self.orderY[id], self.orderZ[id] = x, y, z
	local codec = self.codec
	self.history:order(self.now, kind + (queued and 256 or 0), codec.x(fromX), codec.y(fromY), codec.z(fromZ), codec.x(x), codec.y(y), codec.z(z))
	self.counts.order = self.counts.order + 1
end

--- The unit's construction ended. Its progress is read in the next frame: a unit that is made
--- complete has this in the frame it comes in sight, and a record of that frame would be taken for
--- one of the unit that had the ID before.
function Recorder:finished(id)
	if self.nanoIndex[id] then
		self:damaged(id)
	end
end

return Recorder
