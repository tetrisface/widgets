-- luacheck: globals setmetatable
-- The trees, rocks and wrecks of the map over time.
--
-- A feature stands still, so its whole story is the frame it was made and the frame it went. Those
-- two events are kept in the order they happened. A rewind starts from the features of the live game
-- and takes the events back one by one to the frame it shows, and applies them again on the way
-- forward: a move of the playhead costs only what happened in between.

local Features = {}
Features.__index = Features

local STEP = 9 -- values per event: frame, id, kind, def, x, y, z, heading, team
local MADE, GONE = 1, 2
local TRIM_AT = 1024 -- old events are dropped in runs of at least this many

--- @param port table { read(id) -> def, x, y, z, heading, team of a feature of the live game, nil
---   when it is gone; put(id, def, x, y, z, heading, team) and take(id) change the picture of the rewind }
function Features.new(port)
	return setmetatable({
		port = port,
		events = {}, count = 0, -- `count` events of STEP values
		madeAt = {}, -- per live feature that was made during the recording: the number of that event
		applied = nil, -- during a rewind: events up to this one are in the picture
	}, Features)
end

local function add(self, frame, id, kind, def, x, y, z, heading, team)
	local events, at = self.events, self.count * STEP
	events[at + 1], events[at + 2], events[at + 3], events[at + 4] = frame, id, kind, def
	events[at + 5], events[at + 6], events[at + 7], events[at + 8], events[at + 9] = x, y, z, heading, team or 0
	self.count = self.count + 1
end

--- The game made a feature.
function Features:created(frame, id)
	local def, x, y, z, heading, team = self.port.read(id)
	if def then
		add(self, frame, id, MADE, def, x, y, z, heading, team)
		self.madeAt[id] = self.count
	end
end

--- The game is about to remove a feature. A wreck can fall or slide after it was made, so its
--- last place is what both of its events keep.
function Features:destroyed(frame, id)
	local def, x, y, z, heading, team = self.port.read(id)
	if not def then
		return
	end
	add(self, frame, id, GONE, def, x, y, z, heading, team)
	local made = self.madeAt[id]
	if made then
		local events, at = self.events, (made - 1) * STEP
		events[at + 5], events[at + 6], events[at + 7], events[at + 8] = x, y, z, heading
		self.madeAt[id] = nil
	end
end

local function put(self, event)
	local events, at, port = self.events, (event - 1) * STEP, self.port
	local id = events[at + 2]
	-- A feature that still lies there is shown where it lies now.
	if self.madeAt[id] == event then
		local def, x, y, z, heading, team = port.read(id)
		if def then
			port.put(id, def, x, y, z, heading, team)
			return
		end
	end
	port.put(id, events[at + 4], events[at + 5], events[at + 6], events[at + 7], events[at + 8], events[at + 9])
end

--- A rewind starts at the live game: its features go into the picture.
--- @param ids table the features of the live game
function Features:start(ids)
	local port = self.port
	for i = 1, #ids do
		local def, x, y, z, heading, team = port.read(ids[i])
		if def then
			port.put(ids[i], def, x, y, z, heading, team)
		end
	end
	self.applied = self.count
end

--- The picture gets the features as they were at the end of `frame`.
function Features:show(frame)
	local events, port, applied = self.events, self.port, self.applied
	if not applied then
		return
	end
	while applied > 0 and events[(applied - 1) * STEP + 1] > frame do
		if events[(applied - 1) * STEP + 3] == MADE then
			port.take(events[(applied - 1) * STEP + 2])
		else
			put(self, applied)
		end
		applied = applied - 1
	end
	while applied < self.count and events[applied * STEP + 1] <= frame do
		applied = applied + 1
		if events[(applied - 1) * STEP + 3] == MADE then
			put(self, applied)
		else
			port.take(events[(applied - 1) * STEP + 2])
		end
	end
	self.applied = applied
end

--- The rewind is over.
function Features:stop()
	self.applied = nil
end

--- Forgets what happened before `first`: no rewind goes back that far. Not during a rewind.
function Features:trim(first)
	local events, count = self.events, self.count
	local old = 0
	while old < count and events[old * STEP + 1] < first do
		old = old + 1
	end
	if old < TRIM_AT or self.applied then
		return
	end
	local kept = (count - old) * STEP
	for i = 1, kept do
		events[i] = events[i + old * STEP]
	end
	for i = kept + 1, count * STEP do
		events[i] = nil
	end
	self.count = count - old
	for id, made in pairs(self.madeAt) do
		self.madeAt[id] = made > old and made - old or nil
	end
end

--- @return integer events held
function Features:size()
	return self.count
end

return Features
