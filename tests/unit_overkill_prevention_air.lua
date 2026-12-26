-- luacheck: globals setmetatable dofile
-- luacheck: no self
-- A model of a Recoil air battle for the overkill prevention director: two groups of fighters on
-- a Fight order fly at each other, attack the nearest enemy plane the way the engine's command AI
-- does, fire homing missiles from the nose, pass, and come round again. The director runs
-- unchanged against it.
--
-- Taken from the engine (RecoilEngine 0f6b0131e7) and BAR (452d1d6):
-- - Attack target (CAirCAI::ExecuteFight): the enemy plane nearest to the point the plane reaches
--   in 10 frames, within 1000 elmos. The plane keeps it until it goes down, which it sees at its
--   next slow update. An Attack order put in front of it starts at once.
-- - Flight (CStrafeAirMoveType): the plane steers at its attack target plus 8 frames of the
--   target's movement while the target is in front of it, and at the target itself within the
--   safety distance. With the target behind it and nearer than turnRadius * speed it flies
--   straight on, at most until 90 frames after its last shot.
-- - Weapon (CWeapon): it takes the attack target when it can hit it. Else it takes the best ranked
--   enemy that it can hit (CGameHelper::GenerateWeaponTargets), chosen at a slow update. Can hit
--   (TryTarget) is tested on the lead position, the target's place plus its velocity times
--   distance / projectile speed: within range, and within `tolerance` of the nose.
-- - Missile (CMissileLauncher, CMissileProjectile): it leaves along the nose with the start
--   velocity plus the plane's velocity, speeds up, turns at `turnrate` at its target plus 0.7 of
--   the lead, and blows up when its flight time ends.
-- - Down (BAR's crashing aircraft gadget): a plane with no health left crashes. Nothing targets
--   it, and a missile on its way follows it down.
-- - Sight: a side knows the health of an enemy plane within the air sight of one of its planes.
-- - A missile hits the first enemy plane in its way, its target or not.
-- Estimated: the turn. The nose turns (maxRudder + maxElevator) / 2 * speed radians per frame at
-- most and the velocity follows it (frontToSpeed, speedToFront); the engine banks and pitches in
-- 3D. Left out: height, throttle (a plane slows down behind its target), the random error of the
-- lead, radar (a plane is attacked as soon as it is within 1000 elmos, seen or not), and every
-- unit that is not a fighter. Unit numbers are from BAR's unit files.
--
-- Checked against the engine (tests/engine, 30 against 30 armfig without the widget). The model
-- has the engine's course of a battle: every plane of a side fires its first missile at the same
-- front plane, most planes go down while the groups pass through each other, then both sides fly
-- out and come round. Its first pass downs about 60 % of the planes the engine's does, and its
-- battles last longer. With the director its side wins every battle; in the engine it wins 16 to
-- 20 of 20. Use the model to compare rules and settings. The engine is the judge of a gain.

local ROOT = 'Widgets/unit_overkill_prevention/include/'
local Profile = dofile(ROOT .. 'profile.lua')
local Ledger = dofile(ROOT .. 'ledger.lua')
local Director = dofile(ROOT .. 'director.lua')
local generator = dofile('tests/unit_overkill_prevention_battle.lua').generator

local Air = {}
Air.__index = Air

local sqrt, floor, min, max, sin, cos, pi, huge = math.sqrt, math.floor, math.min, math.max, math.sin, math.cos, math.pi, math.huge
local atan2 = math.atan2 or math.atan

local GAME_SPEED = 30
local SLOW_UPDATE = 15
local RETARGET_FRAMES = 65
local SEARCH_RADIUS, SEARCH_LEAD = 1000, 10
local ATTACK_LEAD = 8
local SAFETY_DISTANCE = 300
local MANEUVER_BLOCK = 90
local FRONT_TO_SPEED, SPEED_TO_FRONT = 0.1, 0.1
local MISSILE_LEAD = 0.7
local HIT_RADIUS = 20
local START_DISTANCE = 1600
local ARMOR_PLANE = 1

--- The rules the widget uses to pick the weapons it directs.
Air.RULES = { minReloadFrames = 45, minRange = 600, minFlightFrames = 20, gravity = 0.13, minPlaneReloadFrames = 15, planeReach = 2 }

--- The director settings the widget ships with.
Air.DIRECTOR = { leadFrames = 30, pollFrames = 8, idleFrames = 30, settleFrames = 20, stuckFrames = 90, graceFrames = 10, searchRadius = 300, ordersPerSecond = 20 }

-- Values as in the unit files: speeds per second, accelerations per second squared, angles in
-- the engine's units (32768 = 180 degrees).
local function fighter(health, speed, rudder, elevator, turnRadius, sight, metal, energy, weapon)
	local weaponDef = {
		type = 'MissileLauncher',
		range = weapon.range,
		reload = weapon.reloadtime,
		projectilespeed = weapon.weaponvelocity / GAME_SPEED,
		startvelocity = weapon.startvelocity / GAME_SPEED,
		weaponAcceleration = weapon.weaponacceleration / (GAME_SPEED * GAME_SPEED),
		myGravity = 0,
		highTrajectory = 0,
		uptime = 0,
		salvoSize = 1,
		projectiles = 1,
		proximityPriority = 1,
		paralyzer = false,
		stockpile = false,
		manualFire = false,
		interceptor = 0,
		damages = { [0] = weapon.default, [ARMOR_PLANE] = weapon.vtol },
	}
	local unitDef = { canFly = true, isFighterAirUnit = true, weapons = { { weaponDef = 1, slavedTo = 0, onlyTargets = { vtol = true } } } }
	local frameSpeed = speed / GAME_SPEED
	return {
		health = health,
		speed = frameSpeed,
		yaw = (rudder + elevator) * 0.5 * frameSpeed,
		flyOut = min(1000, turnRadius * frameSpeed),
		sight = sight,
		power = metal + energy / 60,
		range = weapon.range,
		damage = weapon.vtol,
		reloadFrames = floor(weapon.reloadtime * GAME_SPEED),
		secDamage = weapon.default / weapon.reloadtime,
		cone = cos(weapon.tolerance * pi / 32768),
		shotSpeed = weaponDef.projectilespeed,
		shotStart = weaponDef.startvelocity,
		shotBoost = weaponDef.weaponAcceleration,
		shotTurn = weapon.turnrate * pi / 32768 / GAME_SPEED,
		shotFrames = floor(weapon.flighttime * GAME_SPEED),
		directed = Profile.fromDefs(unitDef, { weaponDef }, Air.RULES),
	}
end

Air.UNITS = {
	-- T1 fighters: two missiles for a kill
	armfig = fighter(167, 289.2, 0.00615, 0.01065, 64, 950, 73, 2900, { range = 680, reloadtime = 0.9, weaponvelocity = 850, startvelocity = 450, weaponacceleration = 400, flighttime = 1.2, turnrate = 20000, tolerance = 12000, default = 12, vtol = 125 }),
	corveng = fighter(156, 297.6, 0.00615, 0.01065, 64, 950, 73, 2800, { range = 680, reloadtime = 0.9, weaponvelocity = 850, startvelocity = 450, weaponacceleration = 400, flighttime = 1.2, turnrate = 20000, tolerance = 12000, default = 12, vtol = 125 }),
	-- T2 fighters: one missile for a kill
	armhawk = fighter(370, 358, 0.00633, 0.01083, 64, 1100, 150, 6100, { range = 740, reloadtime = 1.4, weaponvelocity = 970, startvelocity = 515, weaponacceleration = 450, flighttime = 1.5, turnrate = 28000, tolerance = 8000, default = 24, vtol = 750 }),
	corvamp = fighter(290, 379, 0.00663, 0.01113, 64, 1100, 145, 5100, { range = 690, reloadtime = 1, weaponvelocity = 935, startvelocity = 515, weaponacceleration = 450, flighttime = 1.4, turnrate = 28000, tolerance = 8000, default = 24, vtol = 500 }),
}

local function turnTo(angle)
	return (angle + pi) % (2 * pi) - pi
end

--- @param options table seed, latency (frames an order needs), armies { [1] = army, [2] = army },
--- each { units = { { name, count }, ... }, director = config or nil }, spread (elmos between
--- planes of a group, default 25), agility (factor on the turn speed, default 1)
function Air.new(options)
	local self = setmetatable({
		frame = 0,
		latency = options.latency,
		random = generator(options.seed),
		agility = options.agility or 1,
		units = {},
		living = { {}, {} },
		missiles = {},
		orders = {},
		directors = {},
		stats = {},
		seen = {},
		falling = {},
	}, Air)
	for side = 1, 2 do
		self.stats[side] = { fired = 0, used = 0, over = 0, missed = 0, shots = 0, orders = 0, worth = 0 }
		self:deploy(side, options.armies[side], options.spread or 25)
	end
	return self
end

--- Puts the army in a disc, flying at the other army.
function Air:deploy(side, army, spread)
	local forward = side == 1 and 1 or -1
	local director = army.director and Director.new(self:port(side), Ledger.new(), army.director)
	self.directors[side] = director
	local count = 0
	for _, entry in ipairs(army.units) do
		count = count + entry[2]
	end
	local radius = sqrt(count) * spread
	for _, entry in ipairs(army.units) do
		local def = Air.UNITS[entry[1]]
		for _ = 1, entry[2] do
			local id = #self.units + 1
			local angle, away = self.random() * 2 * pi, sqrt(self.random()) * radius
			local nose = side == 1 and 0 or pi
			local one = {
				id = id,
				side = side,
				def = def,
				alive = true,
				health = def.health,
				x = -forward * START_DISTANCE + cos(angle) * away,
				z = sin(angle) * away,
				nose = nose,
				vx = cos(nose) * def.speed,
				vz = 0,
				goalX = forward * START_DISTANCE * 4,
				-- The engine times a unit's slow update by its id.
				phase = floor(self.random() * SLOW_UPDATE),
				queue = {},
				reload = 0,
				lastFire = -MANEUVER_BLOCK,
				lastRetry = -RETARGET_FRAMES,
			}
			self.units[id] = one
			local living = self.living[side]
			living[#living + 1] = one
			self.stats[side].worth = self.stats[side].worth + def.power
			if director and def.directed then
				director:add(id, def.directed)
			end
		end
	end
end

local function distance(a, b)
	local dx, dz = a.x - b.x, a.z - b.z
	return sqrt(dx * dx + dz * dz)
end

--- True when a plane of `side` has the enemy within its air sight.
function Air:sees(side, enemy)
	local seen = self.seen
	if seen[enemy] ~= self.frame then
		seen[enemy] = nil
		local living = self.living[side]
		for i = 1, #living do
			if distance(living[i], enemy) <= living[i].def.sight then
				seen[enemy] = self.frame
				break
			end
		end
	end
	return seen[enemy] ~= nil
end

--- The director's view of the battle for one side, as the widget gives it for a plane: the weapon
--- target is the plane the weapon aims at, or else the plane it flies at. An enemy that no plane
--- of the side sees is taken for whole.
function Air:port(side)
	local units, enemies = self.units, self.living[3 - side]
	return {
		reloadFrame = function(id) return units[id].alive and units[id].reload or nil end,
		weaponTarget = function(id) return units[id].target or units[id].attack end,
		playerAttack = function() return false end,
		hasTarget = function() return false end,
		seeking = function(id) return #units[id].queue == 0 end,
		position = function(id)
			local one = units[id]
			if one.alive then
				return one.x, one.z
			end
		end,
		health = function(id)
			local one = units[id]
			if one.alive then
				return self:sees(side, one) and one.health or one.def.health
			end
		end,
		traits = function(id) return ARMOR_PLANE, units[id].def.power end,
		enemiesIn = function(x, z, radius)
			local ids = {}
			for i = 1, #enemies do
				local enemy = enemies[i]
				if (enemy.x - x) ^ 2 + (enemy.z - z) ^ 2 <= radius * radius then
					ids[#ids + 1] = enemy.id
				end
			end
			return ids
		end,
		-- A plane whose weapon aims at nothing flies to its other target.
		canHit = function(id, _, target)
			local one = units[id]
			if one.target then
				return self:canHit(one, units[target])
			end
			return units[target].alive
		end,
		setTarget = function(id, target) self:order(side, id, target) end,
		cancelTarget = function(id) self:order(side, id, false) end,
	}
end

function Air:order(side, id, target)
	self.stats[side].orders = self.stats[side].orders + 1
	self.orders[#self.orders + 1] = { due = self.frame + self.latency, id = id, target = target }
end

--- An order arrives: an Attack command in front of the plane's queue, or the end of the one the
--- director gave before.
function Air:deliver(frame)
	local orders, kept = self.orders, 0
	for i = 1, #orders do
		local order = orders[i]
		if order.due > frame then
			kept = kept + 1
			orders[kept] = order
		else
			local one = self.units[order.id]
			if one.alive then
				local queue = one.queue
				for at = #queue, 1, -1 do
					if queue[at] == one.ordered then
						table.remove(queue, at)
					end
				end
				one.ordered = order.target or nil
				queue[#queue + 1] = one.ordered
				one.started = false
				self:command(one)
			end
		end
	end
	for i = kept + 1, #orders do
		orders[i] = nil
	end
end

--- True when the plane's weapon can hit the target now (CWeapon::TryTarget).
function Air:canHit(one, target)
	if not target.alive then
		return false
	end
	local def = one.def
	local dx, dz = target.x - one.x, target.z - one.z
	local lead = sqrt(dx * dx + dz * dz) / def.shotSpeed
	dx, dz = dx + target.vx * lead, dz + target.vz * lead
	local away = sqrt(dx * dx + dz * dz)
	if away > def.range then
		return false
	end
	return away < 1 or (dx * cos(one.nose) + dz * sin(one.nose)) / away >= def.cone
end

--- The enemy plane nearest to where the plane is in a moment (CGameHelper::GetClosestEnemyAircraft).
function Air:closestEnemy(one)
	local x, z = one.x + one.vx * SEARCH_LEAD, one.z + one.vz * SEARCH_LEAD
	local best, bestAway = nil, SEARCH_RADIUS * SEARCH_RADIUS
	local enemies = self.living[3 - one.side]
	for i = 1, #enemies do
		local enemy = enemies[i]
		local away = (enemy.x - x) ^ 2 + (enemy.z - z) ^ 2
		if away < bestAway then
			best, bestAway = enemy, away
		end
	end
	return best
end

--- The command AI: ends an attack on a plane that is down, starts the next command, and asks
--- for the nearest enemy when the Fight order is the next one.
function Air:command(one)
	local units, queue = self.units, one.queue
	while true do
		local target = units[queue[#queue]]
		if not target then
			local enemy = self:closestEnemy(one)
			if not enemy then
				one.attack = nil
				return
			end
			queue[#queue + 1] = enemy.id
			one.started = false
		elseif not target.alive then
			queue[#queue] = nil
			one.started = false
		elseif one.started then
			return
		else
			one.started, one.attack = true, target.id
			if self:canHit(one, target) then
				one.target, one.userTarget = target.id, true
			end
			return
		end
	end
end

--- The engine's choice: the best ranked enemy that the weapon can hit.
function Air:autoTarget(one)
	local def = one.def
	local best, bestRank = nil, huge
	local enemies = self.living[3 - one.side]
	for i = 1, #enemies do
		local enemy = enemies[i]
		local rank = (distance(one, enemy) + def.range * 0.4 + 100) * (def.secDamage + enemy.health) / (def.damage * enemy.def.power)
		if rank < bestRank and self:canHit(one, enemy) then
			best, bestRank = enemy, rank
		end
	end
	return best
end

function Air:think(one, frame)
	local units = self.units
	local slow = (frame + one.phase) % SLOW_UPDATE == 0
	if slow then
		self:command(one)
		if one.target and not self:canHit(one, units[one.target]) then
			one.target, one.userTarget = nil, false
		end
	end
	local attack = units[one.attack]
	if attack and one.target ~= attack.id and (slow or not one.target) and self:canHit(one, attack) then
		one.target, one.userTarget = attack.id, true
	end
	if slow and (not one.target or (not one.userTarget and frame > one.lastRetry + RETARGET_FRAMES)) then
		one.lastRetry = frame
		local best = self:autoTarget(one)
		if best then
			one.target, one.userTarget = best.id, false
		end
	end
end

--- Turns the nose at the heading `wanted` (nil: straight on) and moves the plane.
function Air:fly(one, wanted)
	local def = one.def
	local limit = def.yaw * self.agility
	local turn = wanted and max(-limit, min(limit, turnTo(wanted - one.nose))) or 0
	local course = atan2(one.vz, one.vx)
	local nose = one.nose + turn
	nose = nose + turnTo(course - nose) * FRONT_TO_SPEED
	course = course + turnTo(nose - course) * SPEED_TO_FRONT
	one.nose = turnTo(nose)
	one.vx, one.vz = cos(course) * def.speed, sin(course) * def.speed
	one.x, one.z = one.x + one.vx, one.z + one.vz
end

--- The heading the plane wants to turn to, or nil to fly straight on.
function Air:heading(one, frame)
	local target = self.units[one.attack]
	if not target or self.units[one.queue[#one.queue]] ~= target then
		return atan2(-one.z, one.goalX - one.x)
	end
	local dx, dz = target.x - one.x, target.z - one.z
	local away = sqrt(dx * dx + dz * dz)
	local inFront = dx * cos(one.nose) + dz * sin(one.nose) > 0
	if inFront and away >= SAFETY_DISTANCE and away < one.def.range * 4 then
		dx, dz = dx + target.vx * ATTACK_LEAD, dz + target.vz * ATTACK_LEAD
	elseif not inFront and away < one.def.flyOut and frame - one.lastFire < MANEUVER_BLOCK then
		return nil
	end
	return atan2(dz, dx)
end

function Air:shoot(one, frame)
	local target = self.units[one.target]
	if not target or frame < one.reload or not self:canHit(one, target) then
		return
	end
	local def = one.def
	one.reload, one.lastFire = frame + def.reloadFrames, frame
	local dirX, dirZ = cos(one.nose), sin(one.nose)
	local vx, vz = dirX * def.shotStart + one.vx, dirZ * def.shotStart + one.vz
	self.missiles[#self.missiles + 1] = {
		side = one.side,
		def = def,
		target = target,
		x = one.x,
		z = one.z,
		dirX = dirX,
		dirZ = dirZ,
		speed = sqrt(vx * vx + vz * vz),
		ends = frame + def.shotFrames,
	}
	local stats = self.stats[one.side]
	stats.fired, stats.shots = stats.fired + def.damage, stats.shots + 1
end

function Air:kill(one)
	one.alive = false
	self.falling[#self.falling + 1] = one
	local living = self.living[one.side]
	for i = 1, #living do
		if living[i] == one then
			living[i] = living[#living]
			living[#living] = nil
			break
		end
	end
	if self.directors[one.side] then
		self.directors[one.side]:remove(one.id)
	end
end

--- Moves a missile a frame on. It hits the first enemy plane on its way, its target or not. It
--- follows a target that went down, and blows up when its flight time ends. Returns false when
--- the missile is gone.
function Air:guide(missile, frame)
	local def, target, stats = missile.def, missile.target, self.stats[missile.side]
	if frame >= missile.ends then
		if target.alive then
			stats.missed = stats.missed + def.damage
		else
			stats.over = stats.over + def.damage
		end
		return false
	end
	if missile.speed < def.shotSpeed then
		missile.speed = missile.speed + def.shotBoost
	end
	local dx, dz = target.x - missile.x, target.z - missile.z
	local away = sqrt(dx * dx + dz * dz)
	local lead = away / def.shotSpeed * MISSILE_LEAD
	dx, dz = dx + target.vx * lead, dz + target.vz * lead
	local aim = max(1e-6, sqrt(dx * dx + dz * dz))
	local offX, offZ = dx / aim - missile.dirX, dz / aim - missile.dirZ
	if offX * offX + offZ * offZ < def.shotTurn * def.shotTurn then
		missile.dirX, missile.dirZ = dx / aim, dz / aim
	else
		local dirX, dirZ = missile.dirX + offX * def.shotTurn, missile.dirZ + offZ * def.shotTurn
		local length = sqrt(dirX * dirX + dirZ * dirZ)
		missile.dirX, missile.dirZ = dirX / length, dirZ / length
	end
	-- The first enemy plane within reach of this frame's step.
	local hit, hitAlong = nil, missile.speed
	local enemies = self.living[3 - missile.side]
	for i = 1, #enemies do
		local enemy = enemies[i]
		local offsetX, offsetZ = enemy.x - missile.x, enemy.z - missile.z
		local along = offsetX * missile.dirX + offsetZ * missile.dirZ
		if along > -HIT_RADIUS and along <= hitAlong and (offsetX * missile.dirZ - offsetZ * missile.dirX) ^ 2 <= HIT_RADIUS * HIT_RADIUS then
			hit, hitAlong = enemy, along
		end
	end
	if hit then
		stats.used = stats.used + min(def.damage, hit.health)
		stats.over = stats.over + max(0, def.damage - hit.health)
		hit.health = hit.health - def.damage
		if hit.health <= 0 then
			self:kill(hit)
		end
		return false
	end
	missile.x, missile.z = missile.x + missile.dirX * missile.speed, missile.z + missile.dirZ * missile.speed
	return target.alive or away > missile.speed
end

function Air:step()
	local frame = self.frame + 1
	self.frame = frame
	local missiles, kept = self.missiles, 0
	for i = 1, #missiles do
		if self:guide(missiles[i], frame) then
			kept = kept + 1
			missiles[kept] = missiles[i]
		end
	end
	for i = kept + 1, #missiles do
		missiles[i] = nil
	end
	-- A plane that is down falls on along its course.
	for _, one in ipairs(self.falling) do
		one.x, one.z = one.x + one.vx, one.z + one.vz
	end
	self:deliver(frame)
	-- Both armies think, then both choose their heading, then both move, then both shoot: neither
	-- sees the other a frame ahead.
	local living = self.living
	for side = 1, 2 do
		for i = 1, #living[side] do
			self:think(living[side][i], frame)
		end
	end
	for side = 1, 2 do
		for i = 1, #living[side] do
			local one = living[side][i]
			one.wanted = self:heading(one, frame)
		end
	end
	for side = 1, 2 do
		for i = 1, #living[side] do
			self:fly(living[side][i], living[side][i].wanted)
		end
	end
	for side = 1, 2 do
		for i = 1, #living[side] do
			self:shoot(living[side][i], frame)
		end
	end
	for side = 1, 2 do
		if self.directors[side] then
			self.directors[side]:tick(frame)
		end
	end
end

--- The share of an army's worth that is still alive, by health.
function Air:worthLeft(side)
	local worth = 0
	for _, one in ipairs(self.living[side]) do
		worth = worth + one.def.power * one.health / one.def.health
	end
	return worth / self.stats[side].worth
end

--- Fights until one army is gone or `maxFrames` have passed. The result is that of the ground
--- model's Battle:run.
function Air:run(maxFrames)
	while self.frame < maxFrames and #self.living[1] > 0 and #self.living[2] > 0 do
		self:step()
	end
	local result = { frames = self.frame }
	for side = 1, 2 do
		local stats = self.stats[side]
		result[side] = { worthLeft = self:worthLeft(side), fired = stats.fired, used = stats.used, over = stats.over, missed = stats.missed, shots = stats.shots, orders = stats.orders }
	end
	local a, b = result[1].worthLeft, result[2].worthLeft
	result.winner = a > b and 1 or b > a and 2 or 0
	return result
end

return Air
