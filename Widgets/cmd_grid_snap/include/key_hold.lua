-- Tells a tap of the key from a hold that did something.

local KeyHold = {}
KeyHold.__index = KeyHold

local TAP_SECONDS = 0.2 -- a press this short is a tap, also when the mouse was on its way somewhere
local MOVE_PIXELS = 6

function KeyHold.new()
	return setmetatable({ isDown = false }, KeyHold)
end

function KeyHold:press(time, x, y)
	self.isDown, self.time, self.x, self.y = true, time, x, y
	self.moved, self.used = false, false
end

function KeyHold:move(x, y)
	if self.isDown and math.max(math.abs(x - self.x), math.abs(y - self.y)) > MOVE_PIXELS then
		self.moved = true
	end
end

--- The hold moved or sliced something, so its release is not a tap.
function KeyHold:use()
	self.used = true
end

---@return boolean whether the press was a tap
function KeyHold:release(time)
	if not self.isDown then
		return false
	end
	self.isDown = false
	return not self.used and (not self.moved or time - self.time < TAP_SECONDS)
end

return KeyHold
