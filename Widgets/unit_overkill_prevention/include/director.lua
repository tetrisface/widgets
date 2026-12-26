-- luacheck: globals setmetatable
-- Shot by shot, finds the units about to fire at a target that the damage already on its way
-- kills, and gives them another target. A target that outlives the shots sent at it is a target
-- again once they have landed. Pure Lua: the engine is a table of functions.
--
-- A shooter declares its next shot leadFrames before it fires (a reservation in the ledger), so
-- shooters that fire together see each other.

local Director = {}
Director.__index = Director

local sqrt, ceil, min, huge = math.sqrt, math.ceil, math.min, math.huge

local GAME_SPEED = 30
-- Alternatives tried against the engine's own hit test before a shooter is left as it is.
local MAX_TRIES = 3
-- Enemies ranked per search: a horde in range must not make one decision expensive.
local MAX_CANDIDATES = 32

--- @param engine table The engine port:
---   reloadFrame(unitID, weaponNum) -> frame the weapon is ready again, nil when the unit is gone
---   weaponTarget(unitID, weaponNum) -> the unit the weapon aims at, or nil
---   playerAttack(unitID) -> true while an order from the player decides what the unit fires at
---   hasTarget(unitID) -> true while the unit has a set target
---   seeking(unitID) -> true while the unit has no target and attacks the first enemy it finds
---   position(unitID) -> x, z, or nil
---   health(unitID, shooterID) -> health, or nil when dead or unknown to that shooter
---   traits(unitID, shooterID) -> armorType, power, or nil when the unit's type is unknown
---   enemiesIn(x, z, radius, shooterID) -> unitID[] of the enemies that shooter may look at, free to change
---   canHit(unitID, weaponNum, targetID) -> boolean
---   setTarget(unitID, targetID), cancelTarget(unitID)
--- @param ledger table A Ledger
--- @param config table
---   leadFrames: how long before a shot its target is decided
---   pollFrames: every shooter is looked at once in this many frames
---   idleFrames: rest after a round in which no shooter was in a fight
---   settleFrames: how long an order needs to reach the weapon
---   stuckFrames: a shooter ready this long without firing stops holding its target
---   graceFrames: a shot counts this long after its expected landing
---   searchRadius: another target is looked for this near the old one first, so the turret turns little
---   ordersPerSecond: the most orders given per second, over all shooters
function Director.new(engine, ledger, config)
	return setmetatable({
		engine = engine,
		ledger = ledger,
		config = config,
		list = {},
		index = {},
		cursor = 1,
		busy = false,
		wakeFrame = 0,
		-- Frames of order budget saved up, a second's worth at most; one order costs orderCost.
		credit = GAME_SPEED,
		orderCost = GAME_SPEED / config.ordersPerSecond,
	}, Director)
end

function Director:add(unitID, profile)
	if self.index[unitID] then
		return
	end
	local list = self.list
	list[#list + 1] = { id = unitID, profile = profile, reload = self.engine.reloadFrame(unitID, profile.weaponNum) }
	self.index[unitID] = #list
end

function Director:remove(unitID)
	local at = self.index[unitID]
	if not at then
		return
	end
	local list = self.list
	local last = list[#list]
	list[at] = last
	self.index[last.id] = at
	list[#list] = nil
	self.index[unitID] = nil
	self.ledger:release(unitID)
end

--- The player set a target for the unit (at `frame`) or ended it (nil). Either way a target the
--- widget set is gone. The unit is left alone while the player's target stands.
function Director:playerTarget(unitID, frame)
	local at = self.index[unitID]
	if not at then
		return
	end
	local shooter = self.list[at]
	shooter.playerTarget, shooter.override = frame, nil
end

--- Damage of the shooter's next volley on the target, and the frames it flies.
function Director:expect(shooter, target)
	local engine, profile = self.engine, shooter.profile
	local armorType = engine.traits(target, shooter.id)
	local x, z = engine.position(shooter.id)
	local targetX, targetZ = engine.position(target)
	if not armorType or not x or not targetX then
		return 0, 0
	end
	local dx, dz = targetX - x, targetZ - z
	return profile:damageTo(armorType), profile:flightFrames(sqrt(dx * dx + dz * dz))
end

--- True when the damage on its way kills the target without the shooter's own next shot.
function Director:covered(shooter, target)
	local health = self.engine.health(target, shooter.id)
	return health ~= nil and self.ledger:pending(target, shooter.id) >= health
end

--- How the engine would rank the target for this shooter (CGameHelper::GenerateWeaponTargets),
--- lower is better, with the health that the pending damage leaves. Nil when the target is no
--- alternative: unknown, immune, covered or out of range.
function Director:rank(shooter, target, x, z)
	local engine, profile = self.engine, shooter.profile
	local health = engine.health(target, shooter.id)
	local armorType, power = engine.traits(target, shooter.id)
	local targetX, targetZ = engine.position(target)
	if not health or not armorType or not targetX then
		return nil
	end
	local dx, dz = targetX - x, targetZ - z
	local away = sqrt(dx * dx + dz * dz)
	local damage = profile:damageTo(armorType)
	local left = health - self.ledger:pending(target, shooter.id)
	if away > profile.reach or damage <= 0 or left <= 0 then
		return nil
	end
	return (away * profile.proximityPriority + profile.range * 0.4 + 100) * (profile.secDamage + left) / (damage * power)
end

--- The best of `ids` that still needs damage and that the weapon can hit.
function Director:best(shooter, current, x, z, ids)
	local engine, profile = self.engine, shooter.profile
	local count = min(#ids, MAX_CANDIDATES)
	for _ = 1, MAX_TRIES do
		local best, bestAt, bestRank = nil, nil, huge
		for i = 1, count do
			local id = ids[i]
			if id and id ~= current and id ~= shooter.refused then
				local rank = self:rank(shooter, id, x, z)
				if rank and rank < bestRank then
					best, bestAt, bestRank = id, i, rank
				end
			end
		end
		if not best then
			return nil
		end
		if engine.canHit(shooter.id, profile.weaponNum, best) then
			return best
		end
		ids[bestAt] = false
	end
	return nil
end

--- Another target for a shooter whose target is covered: near the old one when there is one,
--- else anywhere in range.
function Director:alternative(shooter, current)
	local engine = self.engine
	local x, z = engine.position(shooter.id)
	local targetX, targetZ = engine.position(current)
	if not x or not targetX then
		return nil
	end
	return self:best(shooter, current, x, z, engine.enemiesIn(targetX, targetZ, self.config.searchRadius, shooter.id))
		or self:best(shooter, current, x, z, engine.enemiesIn(x, z, shooter.profile.reach, shooter.id))
end

--- Ends a target the widget set, so that the engine chooses again.
function Director:handBack(shooter)
	if shooter.override then
		self.engine.cancelTarget(shooter.id)
	end
	shooter.override = nil
end

function Director:playerDirected(shooter, frame)
	local since = shooter.playerTarget
	if since then
		if frame - since <= self.config.settleFrames or self.engine.hasTarget(shooter.id) then
			return true
		end
		shooter.playerTarget = nil
	end
	if self.engine.playerAttack(shooter.id) then
		self:handBack(shooter)
		return true
	end
	return false
end

--- False while an order is on its way to the weapon. An order the weapon did not take in time
--- is withdrawn, and its target is not tried again before the next shot.
function Director:settled(shooter, current, frame)
	local override = shooter.override
	if not override or override == current then
		return true
	end
	if frame - shooter.orderFrame <= self.config.settleFrames then
		return false
	end
	if self.engine.health(override) then
		self.engine.cancelTarget(shooter.id)
		shooter.refused = override
	end
	shooter.override = nil
	return true
end

--- Reserves the shooter's next shot for the target. A shooter that stays ready without firing
--- (out of range, no line of fire) does not hold the target for good.
function Director:aim(shooter, target, frame)
	if shooter.aim ~= target then
		shooter.aim = target
		shooter.aimDamage = self:expect(shooter, target)
	end
	if shooter.reload <= frame then
		shooter.readySince = shooter.readySince or frame
	end
	if shooter.readySince and frame - shooter.readySince > self.config.stuckFrames then
		self.ledger:release(shooter.id)
		return
	end
	self.ledger:reserve(shooter.id, target, shooter.aimDamage)
end

--- The weapon has fired since the last look: its shot is in the air. It went to the target the
--- weapon was last seen aiming at, which is not the reserved one when an order came too late.
function Director:fired(shooter, frame)
	local target = shooter.seen or self.engine.weaponTarget(shooter.id, shooter.profile.weaponNum)
	local damage, flight = 0, 0
	if target then
		damage, flight = self:expect(shooter, target)
	end
	if damage > 0 then
		self.ledger:launch(shooter.id, target, damage, frame + flight + self.config.graceFrames)
	else
		self.ledger:release(shooter.id)
	end
	shooter.seen, shooter.aim, shooter.readySince, shooter.refused = nil, nil, nil, nil
end

--- Gives the shooter the target and counts the order against the budget.
function Director:order(shooter, target, frame)
	self.credit = self.credit - self.orderCost
	self.engine.setTarget(shooter.id, target)
	shooter.override, shooter.orderFrame = target, frame
end

--- A shooter that attacks the first enemy it finds (a plane on a Fight order) gets a target of
--- its own before that: all the planes around it would find the same enemy. Returns true when
--- it has one, also while the order is on its way.
function Director:scout(shooter, frame)
	local engine = self.engine
	if not engine.seeking(shooter.id) then
		return false
	end
	local want = shooter.override
	if not (want and frame - shooter.orderFrame <= self.config.settleFrames and engine.health(want, shooter.id)) then
		shooter.override = nil
		if self.credit < self.orderCost then
			return false
		end
		local x, z = engine.position(shooter.id)
		want = x and self:best(shooter, nil, x, z, engine.enemiesIn(x, z, shooter.profile.reach, shooter.id))
		if not want then
			return false
		end
		self:order(shooter, want, frame)
	end
	self:aim(shooter, want, frame)
	return true
end

--- One look at one shooter. Returns true when the shooter is in a fight.
function Director:evaluate(shooter, frame)
	local engine, weaponNum = self.engine, shooter.profile.weaponNum
	local reload = engine.reloadFrame(shooter.id, weaponNum)
	if not reload then
		return false
	end
	-- A shot moves the reload frame on by the reload time. Smaller moves are no shot: the engine
	-- adds a frame per slow update while the unit is stunned.
	local moved = reload - (shooter.reload or reload)
	shooter.reload = reload
	if moved * 2 >= shooter.profile.reloadFrames then
		self:fired(shooter, frame)
	end
	if reload - frame > self.config.leadFrames then
		return true
	end

	local current = engine.weaponTarget(shooter.id, weaponNum)
	shooter.seen = current
	if not current then
		if self:scout(shooter, frame) then
			return true
		end
		shooter.aim, shooter.readySince = nil, nil
		self.ledger:release(shooter.id)
		return reload > frame
	end
	if self:playerDirected(shooter, frame) then
		self:aim(shooter, current, frame)
		return true
	end
	if not self:settled(shooter, current, frame) then
		return true
	end

	-- Without budget for an order the shooter keeps its target.
	local want = current
	if self.credit >= self.orderCost and self:covered(shooter, current) then
		want = self:alternative(shooter, current)
	end
	if not want then
		-- Every target in reach is dead on paper: the shot is lost whatever it is aimed at.
		shooter.aim = nil
		self.ledger:release(shooter.id)
		return true
	end
	if want ~= current then
		self:order(shooter, want, frame)
	end
	self:aim(shooter, want, frame)
	return true
end

--- Call once per game frame. Looks at a share of the shooters, so that each gets its turn
--- within pollFrames, and rests for idleFrames after a round in which none was in a fight.
function Director:tick(frame)
	self.ledger:expire(frame)
	self.credit = min(GAME_SPEED, self.credit + 1)
	local list = self.list
	local count = #list
	if count == 0 or frame < self.wakeFrame then
		return
	end
	local cursor = self.cursor
	if cursor > count then
		cursor = 1
	end
	for _ = 1, ceil(count / self.config.pollFrames) do
		if self:evaluate(list[cursor], frame) then
			self.busy = true
		end
		cursor = cursor + 1
		if cursor > count then
			cursor = 1
			local busy = self.busy
			self.busy = false
			if not busy then
				self.wakeFrame = frame + self.config.idleFrames
				break
			end
		end
	end
	self.cursor = cursor
end

return Director
