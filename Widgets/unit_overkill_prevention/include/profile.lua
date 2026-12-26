-- luacheck: globals setmetatable
-- Which weapon of a unit the widget directs, and what the decisions need to know about it: how
-- long a shot flies and what it does to an armour class. Pure Lua: the defs come in as tables in
-- the shape of the engine's UnitDefs and WeaponDefs.

local Profile = {}
Profile.__index = Profile

local sqrt, asin, sin, floor, huge = math.sqrt, math.asin, math.sin, math.floor, math.huge

local GAME_SPEED = 30
local INSTANT = { BeamLaser = true, LightningCannon = true }

--- Frames a shot needs to cover `length` along its path: it starts at startSpeed and speeds up
--- to speed.
local function framesFor(profile, length)
	local speed, start, acceleration = profile.speed, profile.startSpeed, profile.acceleration
	if acceleration <= 0 or start >= speed then
		return length / speed
	end
	local rampFrames = (speed - start) / acceleration
	local rampLength = (start + speed) * 0.5 * rampFrames
	if length >= rampLength then
		return rampFrames + (length - rampLength) / speed
	end
	return (sqrt(start * start + 2 * acceleration * length) - start) / acceleration
end

--- Path length a shot has covered after `frames`.
local function lengthAfter(profile, frames)
	local speed, start, acceleration = profile.speed, profile.startSpeed, profile.acceleration
	if acceleration <= 0 or start >= speed then
		return speed * frames
	end
	local rampFrames = (speed - start) / acceleration
	if frames <= rampFrames then
		return start * frames + 0.5 * acceleration * frames * frames
	end
	return (start + speed) * 0.5 * rampFrames + speed * (frames - rampFrames)
end

--- Frames a shot flies to a target `distance` away on the ground.
function Profile:flightFrames(distance)
	if self.instant then
		return 0
	end
	local gravity = self.gravity
	if gravity then
		-- A shell: sin(2a) = d g / v^2. Out of reach it is fired at 45 degrees, which lands short.
		local speed = self.speed
		local reach = distance * gravity / (speed * speed)
		local angle = reach < 1 and 0.5 * asin(reach) or 0.25 * math.pi
		if self.high then
			angle = 0.5 * math.pi - angle
		end
		return 2 * speed * sin(angle) / gravity
	end
	-- A starburst rocket climbs straight up for climbFrames, then turns to the target.
	local climb = self.climbFrames > 0 and lengthAfter(self, self.climbFrames) or 0
	return framesFor(self, climb + sqrt(distance * distance + climb * climb))
end

--- Damage of one volley to a unit of that armour class.
function Profile:damageTo(armorType)
	return (self.damages[armorType] or self.damages[0]) * self.shots
end

local function fromWeapon(weaponNum, def, rules, plane)
	-- interceptor is a number in the engine's defs.
	if def.type == 'Shield' or def.paralyzer or def.stockpile or def.manualFire or def.interceptor ~= 0 then
		return nil
	end
	local reloadFrames = floor(def.reload * GAME_SPEED)
	local shots = def.salvoSize * def.projectiles
	local volley = (def.damages[0] or 0) * shots
	if volley <= 0 or reloadFrames < (plane and rules.minPlaneReloadFrames or rules.minReloadFrames) then
		return nil
	end
	local cannon = def.type == 'Cannon'
	local profile = setmetatable({
		weaponNum = weaponNum,
		plane = plane,
		range = def.range,
		-- How far away another target may be: a plane flies to it.
		reach = def.range * (plane and rules.planeReach or 1),
		reloadFrames = reloadFrames,
		shots = shots,
		volley = volley,
		damages = def.damages,
		-- Both as the engine's target ranking uses them (CGameHelper::GenerateWeaponTargets).
		proximityPriority = def.proximityPriority,
		secDamage = volley / def.reload,
		instant = INSTANT[def.type] or false,
		speed = def.projectilespeed,
		startSpeed = cannon and def.projectilespeed or def.startvelocity,
		acceleration = cannon and 0 or def.weaponAcceleration,
		gravity = cannon and (def.myGravity > 0 and def.myGravity or rules.gravity) or nil,
		high = def.highTrajectory == 1,
		climbFrames = def.type == 'StarburstLauncher' and def.uptime * GAME_SPEED or 0,
	}, Profile)
	if def.range < rules.minRange and profile:flightFrames(def.range) < rules.minFlightFrames then
		return nil
	end
	return profile
end

--- The profile of the weapon to direct, or nil when the unit has none. A weapon qualifies when
--- an order can arrive between two of its shots and it has a long range or a slow shot; of
--- several, the one with the biggest volley is taken. Of the aircraft only fighters qualify, with
--- a weapon that targets nothing but aircraft: a fighter knows its target before it is in range,
--- so its reload may be shorter (minPlaneReloadFrames).
--- @param rules table minReloadFrames, minPlaneReloadFrames, minRange, minFlightFrames, planeReach
--- (a plane's reach in weapon ranges), gravity (the map's, per frame squared)
function Profile.fromDefs(unitDef, weaponDefs, rules)
	local plane = unitDef.canFly or false
	if plane and not unitDef.isFighterAirUnit then
		return nil
	end
	local best, bestVolley = nil, -huge
	for weaponNum, mount in ipairs(unitDef.weapons) do
		local directed = mount.slavedTo == 0 and (not plane or mount.onlyTargets.vtol)
		local profile = directed and fromWeapon(weaponNum, weaponDefs[mount.weaponDef], rules, plane) or nil
		if profile and profile.volley > bestVolley then
			best, bestVolley = profile, profile.volley
		end
	end
	return best
end

return Profile
