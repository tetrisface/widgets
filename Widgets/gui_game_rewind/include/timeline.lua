-- luacheck: globals setmetatable
-- The clock of the rewind: whether it is on, which frame it shows (the playhead), and how fast and
-- in which direction it plays. It counts in real seconds, so playback does not follow the speed of
-- the live game.

local Timeline = {}
Timeline.__index = Timeline

local DEFAULT_SPEEDS = { 0.25, 0.5, 1, 2, 4, 8 }

--- @param options table|nil { framesPerSecond = 30, speeds = { ... } }
function Timeline.new(options)
	options = options or {}
	local speeds = options.speeds or DEFAULT_SPEEDS
	local normal = 1
	for i = 1, #speeds do
		if speeds[i] == 1 then
			normal = i
		end
	end
	return setmetatable({
		framesPerSecond = options.framesPerSecond or 30,
		speeds = speeds,
		normal = normal,
		speedIndex = normal,
		direction = 1,
		rewinding = false,
		playing = false,
		playhead = 0,
	}, Timeline)
end

local function clamp(frame, first, head)
	if frame > head then
		return head
	end
	return frame < first and first or frame
end

--- Starts a rewind, paused at `frame`.
function Timeline:enter(frame)
	self.rewinding, self.playing, self.playhead = true, false, frame
	self.direction, self.speedIndex = 1, self.normal
end

function Timeline:exit()
	self.rewinding, self.playing = false, false
end

function Timeline:speed()
	return self.speeds[self.speedIndex]
end

--- @param first number the oldest frame of the history
--- @param head number the newest frame that can be shown
--- @return string|nil 'live' when playing forward reached the head
function Timeline:update(seconds, first, head)
	if not self.rewinding then
		return nil
	end
	if self.playing then
		self.playhead = self.playhead + self.direction * self:speed() * self.framesPerSecond * seconds
		if self.direction > 0 and self.playhead >= head then
			self.playhead = head
			return 'live'
		end
		if self.direction < 0 and self.playhead <= first then
			self.playing = false
		end
	end
	self.playhead = clamp(self.playhead, first, head)
	return nil
end

function Timeline:seek(frame, first, head)
	self.playhead = clamp(frame, first, head)
end

function Timeline:step(seconds, first, head)
	self:seek(self.playhead + seconds * self.framesPerSecond, first, head)
end

function Timeline:toggle()
	self.playing = not self.playing
end

function Timeline:faster()
	self.speedIndex = math.min(#self.speeds, self.speedIndex + 1)
end

function Timeline:slower()
	self.speedIndex = math.max(1, self.speedIndex - 1)
end

--- @param speed number one of the speeds of the list
function Timeline:setSpeed(speed)
	for i = 1, #self.speeds do
		if self.speeds[i] == speed then
			self.speedIndex = i
		end
	end
end

function Timeline:reverse()
	self.direction = -self.direction
end

return Timeline
