-- luacheck: globals setmetatable
-- The damage that is on its way to each target: shots in the air, and the next shot each shooter
-- has reserved. A target whose pending damage reaches its health is dead on paper. Pure Lua.

local Ledger = {}
Ledger.__index = Ledger

local EPSILON = 1e-6

function Ledger.new()
	return setmetatable({
		total = {}, -- target -> pending damage
		reservedTarget = {}, -- shooter -> target
		reservedDamage = {}, -- shooter -> damage
		landing = {}, -- frame -> { target, damage, target, damage, ... }
		expired = nil, -- last frame expire() has handled
	}, Ledger)
end

local function add(total, target, damage)
	local sum = (total[target] or 0) + damage
	total[target] = sum > EPSILON and sum or nil
end

--- The shooter's next shot goes to `target`. A shooter holds one reservation.
function Ledger:reserve(shooter, target, damage)
	if self.reservedTarget[shooter] == target and self.reservedDamage[shooter] == damage then
		return
	end
	self:release(shooter)
	self.reservedTarget[shooter], self.reservedDamage[shooter] = target, damage
	add(self.total, target, damage)
end

function Ledger:release(shooter)
	local target = self.reservedTarget[shooter]
	if not target then
		return
	end
	add(self.total, target, -self.reservedDamage[shooter])
	self.reservedTarget[shooter], self.reservedDamage[shooter] = nil, nil
end

--- The shooter has fired: its reservation ends and the shot counts until `untilFrame`.
function Ledger:launch(shooter, target, damage, untilFrame)
	self:release(shooter)
	add(self.total, target, damage)
	local frame = math.ceil(untilFrame)
	local bucket = self.landing[frame]
	if not bucket then
		bucket = {}
		self.landing[frame] = bucket
	end
	bucket[#bucket + 1] = target
	bucket[#bucket + 1] = damage
end

--- Drops the shots that have landed by `frame`. Call it once per frame.
function Ledger:expire(frame)
	local landing, total = self.landing, self.total
	for landed = (self.expired or frame - 1) + 1, frame do
		local bucket = landing[landed]
		if bucket then
			for i = 1, #bucket, 2 do
				add(total, bucket[i], -bucket[i + 1])
			end
			landing[landed] = nil
		end
	end
	self.expired = frame
end

--- Damage on its way to `target`, without the reservation of `shooter` itself.
function Ledger:pending(target, shooter)
	local pending = self.total[target] or 0
	if shooter and self.reservedTarget[shooter] == target then
		return pending - self.reservedDamage[shooter]
	end
	return pending
end

return Ledger
