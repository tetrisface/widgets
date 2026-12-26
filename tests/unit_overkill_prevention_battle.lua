-- luacheck: globals setmetatable dofile
-- A model of a Recoil battle for the overkill prevention director: two armies that advance, pick
-- targets the way the engine does, turn their turrets, fire shots that take time to land, and
-- obey set target orders that arrive late. The director runs unchanged against it.
--
-- Taken from the engine (RecoilEngine 0f6b0131e7) and BAR (1d0dc3b):
-- - Target choice: the ranking of CGameHelper::GenerateWeaponTargets, lowest first, without its
--   angle term. A weapon looks for a target every slow update while it has none, and every 65
--   frames for a better one while its target is not a user target (CWeapon::AutoTarget).
-- - A dead target is dropped at once, one the weapon cannot hit at the next slow update
--   (CWeapon::HoldIfTargetInvalid).
-- - Can hit (CWeapon::TryTarget): in range, and neither the ground nor a unit of its own army in
--   the way. A cannon is tested along its arc, without the last 1/16 for the ground; a starburst
--   rocket is never blocked; every other weapon along a straight line. A cannon reaches further
--   downhill and less far uphill (CCannon::GetStaticRange2D); other weapons count 0.2 of the
--   height difference.
-- - Turret: a weapon fires within 20 degrees (firetolerance) of its last aim. A wider turn has to
--   finish first, at the speed in the unit's script (CWeapon::CanFire, CallAimingScript).
-- - Set target: the gadget makes its target a user target while the weapon can hit it.
-- - Aim: at the target's place plus its velocity times the flight time (CWeapon::GetLeadVec).
-- - Damage: falloff by distance to the target's surface (CGameHelper::Explosion).
-- - Movement: a unit with a target in range stops (CMobileCAI::ExecuteObjectAttack); it needs its
--   braking distance to do so. Units of one army do not walk through each other.
-- Left out: slopes that slow or stop a unit, turret pitch and firing arcs, shots that hit the
-- ground or a friend on their way, armour classes, sight (every unit sees every enemy). Unit
-- numbers are from BAR's unit files and scripts.

local ROOT = 'Widgets/unit_overkill_prevention/include/'
local Profile = dofile(ROOT .. 'profile.lua')
local Ledger = dofile(ROOT .. 'ledger.lua')
local Director = dofile(ROOT .. 'director.lua')

local Battle = {}
Battle.__index = Battle

local sqrt, floor, max, min, abs, sin, cos, pi = math.sqrt, math.floor, math.max, math.min, math.abs, math.sin, math.cos, math.pi
local atan2 = math.atan2 or math.atan

local GAME_SPEED = 30
local SLOW_UPDATE = 15
local RETARGET_FRAMES = 65
local TARGET_POLL = 5
-- A unit script sees a finished turn about this many frames late.
local SCRIPT_FRAMES = 3
local FIRE_TOLERANCE = 20 * pi / 180
local HEIGHT_MOD, CANNON_HEIGHT_MOD = 0.2, 0.8
-- The ground is tested this often along a line of fire.
local GROUND_STEP = 16
local FLIGHT_NOISE = 0.06
local MAP_GRAVITY = 120 / (GAME_SPEED * GAME_SPEED)
local ROW_SPACING, FILE_SPACING, JITTER = 70, 60, 8

--- The rules the widget uses to pick the weapons it directs.
Battle.RULES = { minReloadFrames = 45, minRange = 600, minFlightFrames = 20, gravity = MAP_GRAVITY }
local ANY_WEAPON = { minReloadFrames = 0, minRange = 0, minFlightFrames = 0, gravity = MAP_GRAVITY }

--- The director settings the widget ships with.
Battle.DIRECTOR = { leadFrames = 30, pollFrames = 8, idleFrames = 30, settleFrames = 20, stuckFrames = 90, graceFrames = 10, searchRadius = 300, ordersPerSecond = 20 }

-- Values as in the unit files: speeds per second, maxdec per frame squared, areaofeffect a
-- diameter. `height` is the collision volume's, `yaw` the turret's turn speed in degrees per
-- second from the unit's script. A burst counts as one shot of its whole damage.
local function unit(health, speed, maxdec, footprint, height, yaw, metal, energy, weapon)
	local shots = weapon.burst or 1
	local weaponDef = {
		type = weapon.weapontype,
		range = weapon.range,
		reload = weapon.reloadtime,
		projectilespeed = weapon.weaponvelocity / GAME_SPEED,
		startvelocity = (weapon.startvelocity or 0) / GAME_SPEED,
		weaponAcceleration = (weapon.weaponacceleration or 0) / (GAME_SPEED * GAME_SPEED),
		myGravity = weapon.mygravity or 0,
		highTrajectory = weapon.hightrajectory or 0,
		uptime = weapon.weapontimer or 0,
		damageAreaOfEffect = weapon.areaofeffect * 0.5,
		edgeEffectiveness = weapon.edgeeffectiveness,
		salvoSize = shots,
		projectiles = 1,
		proximityPriority = 1,
		paralyzer = false,
		stockpile = false,
		manualFire = false,
		interceptor = 0,
		damages = { [0] = weapon.default },
	}
	local unitDef, weaponDefs = { weapons = { { weaponDef = 1, slavedTo = 0 } } }, { weaponDef }
	local frameSpeed = speed / GAME_SPEED
	return {
		health = health,
		speed = frameSpeed,
		brake = frameSpeed * frameSpeed / (2 * maxdec),
		radius = footprint * 7,
		height = height,
		muzzle = height * 0.8,
		yaw = yaw * pi / 180 / GAME_SPEED,
		tolerance = weapon.tolerance and weapon.tolerance * pi / 180 or FIRE_TOLERANCE,
		cannon = weapon.weapontype == 'Cannon',
		starburst = weapon.weapontype == 'StarburstLauncher',
		power = metal + energy / 60,
		range = weapon.range,
		damage = weapon.default * shots,
		reloadFrames = floor(weapon.reloadtime * GAME_SPEED),
		secDamage = weapon.default * shots / weapon.reloadtime,
		splash = weapon.areaofeffect * 0.5,
		edge = weapon.edgeeffectiveness,
		-- The engine's inaccuracy: the tag is an angle in units of pi / 0xafff.
		spread = sin((weapon.accuracy or 0) * pi / 0xafff),
		flight = Profile.fromDefs(unitDef, weaponDefs, ANY_WEAPON),
		directed = Profile.fromDefs(unitDef, weaponDefs, Battle.RULES),
	}
end

Battle.UNITS = {
	-- T1 raider bot and tank: fast guns, never directed
	armpw = unit(370, 87, 0.69, 2, 30, 300, 54, 900, { weapontype = 'Cannon', range = 180, reloadtime = 0.3, weaponvelocity = 600, burst = 3, areaofeffect = 8, edgeeffectiveness = 0.15, default = 9 }),
	armflash = unit(730, 101, 0.13575, 2, 26, 250, 110, 900, { weapontype = 'Cannon', range = 180, reloadtime = 0.3, weaponvelocity = 600, burst = 3, areaofeffect = 8, edgeeffectiveness = 0.15, default = 9 }),
	-- T1 light tank: reloads too fast to be directed
	armstump = unit(1800, 75, 0.1, 2, 18, 90, 225, 2100, { weapontype = 'Cannon', range = 350, reloadtime = 1.2, weaponvelocity = 225, areaofeffect = 48, edgeeffectiveness = 0.15, default = 97 }),
	-- T1 plasma bot
	armham = unit(1000, 46.2, 0.77625, 2, 30, 140, 130, 1300, { weapontype = 'Cannon', range = 380, reloadtime = 1.73333, weaponvelocity = 286, areaofeffect = 36, edgeeffectiveness = 0.15, default = 104 }),
	-- T1 rocket bot
	armrock = unit(720, 50.7, 0.6486, 2, 28, 130, 120, 1000, { weapontype = 'MissileLauncher', range = 475, reloadtime = 3.8, weaponvelocity = 190, startvelocity = 190, weaponacceleration = 120, areaofeffect = 48, edgeeffectiveness = 0.15, default = 157 }),
	-- T1 artillery vehicle, high trajectory
	armart = unit(620, 54, 0.1, 3, 24, 110, 135, 2200, { weapontype = 'Cannon', range = 710, reloadtime = 4.3, weaponvelocity = 600, mygravity = 0.276, hightrajectory = 1, areaofeffect = 75, edgeeffectiveness = 0.15, accuracy = 175, default = 182 }),
	-- T2 artillery bot
	armfido = unit(1200, 69, 1.2, 2, 32, 150, 300, 6500, { weapontype = 'Cannon', range = 650, reloadtime = 3.4, weaponvelocity = 340, areaofeffect = 72, edgeeffectiveness = 0.15, default = 250 }),
	-- T2 mobile artillery
	armmart = unit(1200, 48, 0.1, 3, 16, 35, 260, 4900, { weapontype = 'Cannon', range = 820, reloadtime = 3, weaponvelocity = 355, areaofeffect = 120, edgeeffectiveness = 0.15, default = 270 }),
	-- T2 starburst rocket vehicle: no turret, the unit turns (turnrate 520) to within its tolerance
	armmerl = unit(1300, 33, 0.1, 3, 30, 86, 920, 10000, { weapontype = 'StarburstLauncher', range = 1300, reloadtime = 18, weaponvelocity = 550, weaponacceleration = 80, weapontimer = 4.2, areaofeffect = 160, edgeeffectiveness = 0.5, tolerance = 22, default = 2000 }),
	-- T2 sniper bot
	armsnipe = unit(580, 33, 0.6486, 2, 44, 210, 680, 20000, { weapontype = 'LaserCannon', range = 900, reloadtime = 10, weaponvelocity = 3000, startvelocity = 3000, areaofeffect = 16, edgeeffectiveness = 0.15, default = 2500 }),
}

local MODULUS = 2147483647

--- a * b % MODULUS, in steps that a double holds exactly.
local function mulmod(a, b)
	return ((a * floor(b / 65536) % MODULUS) * 65536 + a * (b % 65536)) % MODULUS
end

-- Park-Miller generator: the same battle for a seed on every Lua version. The seed is squared a
-- few times first. Without that the numbers of neighbouring seeds differ by a constant, and
-- their battles come out alike.
local function generator(seed)
	local state = seed % (MODULUS - 1) + 1
	for _ = 1, 4 do
		state = (mulmod(state, state) + 12345) % (MODULUS - 1) + 1
	end
	return function()
		state = state * 16807 % MODULUS
		return state / MODULUS
	end
end
Battle.generator = generator

local function falloff(distance, radius, edge)
	if distance > radius then
		return 0
	end
	if edge == 1 or distance < 1 then
		return 1
	end
	return (radius + 0.001 - distance) / (radius + 0.001 - distance * edge)
end

--- Height maps, gentle enough that units move as on flat ground. The armies meet at x = 0.
local TERRAIN = {}

function TERRAIN.flat()
	return function() return 0 end
end

function TERRAIN.hills(random)
	local waves = {}
	for i = 1, 3 do
		local angle, length = random() * 2 * pi, 700 + random() * 600
		waves[i] = { cos(angle) * 2 * pi / length, sin(angle) * 2 * pi / length, random() * 2 * pi }
	end
	return function(x, z)
		local height = 0
		for i = 1, 3 do
			local wave = waves[i]
			height = height + sin(x * wave[1] + z * wave[2] + wave[3])
		end
		return height * 25
	end
end

function TERRAIN.ridge()
	return function(x) return 70 * math.exp(-(x / 150) ^ 2) end
end

--- The arc of a cannon shot to a point `away` on the ground and `rise` above the muzzle.
--- @return number|nil climb, drop, frames The height above the muzzle after `s` on the ground
--- is climb * s - drop * s * s. Nil when the shot cannot get there.
local function arc(speed, gravity, away, rise, high)
	local speedSq = speed * speed
	local root = speedSq * speedSq - gravity * (gravity * away * away + 2 * rise * speedSq)
	if root < 0 then
		return nil
	end
	local climb = (speedSq + (high and sqrt(root) or -sqrt(root))) / (gravity * away)
	local flat = 1 / (1 + climb * climb)
	return climb, gravity / (2 * speedSq * flat), away / (speed * sqrt(flat))
end

--- How far on the ground the weapon reaches a point `rise` above its muzzle.
local function groundRange(def, rise)
	if def.starburst then
		return def.range + rise * HEIGHT_MOD
	end
	if not def.cannon then
		return sqrt(max(0, def.range * def.range - (rise * HEIGHT_MOD) ^ 2))
	end
	local speed, gravity = def.flight.speed, def.flight.gravity
	local boost = min(1, def.range * gravity / (speed * speed))
	local downhill = (2 - boost) / sqrt(boost)
	rise = rise * CANNON_HEIGHT_MOD
	if rise < -100 then
		rise = rise * downhill
	elseif rise < 0 then
		rise = rise * (1 + (downhill - 1) * -rise / 100)
	end
	local half = speed * speed * 0.5
	local root = half - 2 * gravity * rise
	if root < 0 then
		return 0
	end
	return boost * (half + sqrt(half * root)) / gravity
end

--- @param options table seed, latency (frames an order needs), armies { [1] = army, [2] = army },
--- each { units = { { name, count }, ... }, director = config or nil }, terrain ('flat', 'hills'
--- or 'ridge', default 'flat')
function Battle.new(options)
	local self = setmetatable({
		frame = 0,
		latency = options.latency,
		random = generator(options.seed),
		ground = TERRAIN[options.terrain or 'flat'](generator(options.seed + 7919)),
		flat = (options.terrain or 'flat') == 'flat',
		units = {},
		living = { {}, {} },
		shots = {},
		orders = {},
		directors = {},
		stats = {},
	}, Battle)
	local reach = 0
	for side = 1, 2 do
		for _, entry in ipairs(options.armies[side].units) do
			reach = max(reach, Battle.UNITS[entry[1]].range)
		end
	end
	for side = 1, 2 do
		self.stats[side] = { fired = 0, used = 0, over = 0, missed = 0, shots = 0, orders = 0, worth = 0 }
		self:deploy(side, options.armies[side], reach * 0.5 + 300)
	end
	return self
end

function Battle:deploy(side, army, front)
	local rows = {}
	for i, entry in ipairs(army.units) do
		rows[i] = entry
	end
	table.sort(rows, function(a, b) return Battle.UNITS[a[1]].range < Battle.UNITS[b[1]].range end)

	local forward = side == 1 and 1 or -1
	local director = army.director and Director.new(self:port(side), Ledger.new(), army.director)
	self.directors[side] = director
	local row = 0
	for _, entry in ipairs(rows) do
		local def, count = Battle.UNITS[entry[1]], entry[2]
		local files = min(count, 12)
		for i = 0, count - 1 do
			local id = #self.units + 1
			local one = {
				id = id,
				side = side,
				def = def,
				alive = true,
				health = def.health,
				x = -forward * (front + (row + floor(i / files)) * ROW_SPACING) + (self.random() - 0.5) * 2 * JITTER,
				z = (i % files - (files - 1) * 0.5) * FILE_SPACING + (self.random() - 0.5) * 2 * JITTER,
				vx = 0,
				vz = 0,
				heading = side == 1 and 0 or pi,
				-- The engine times a unit's slow update by its id. A random phase keeps one side
				-- from always seeing the other first.
				phase = floor(self.random() * SLOW_UPDATE),
				-- The way a blocked unit steps aside, mirrored between the armies.
				aside = (i % 2 == 0) == (side == 1) and 1 or -1,
				reload = 0,
				aimDone = 0,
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
		row = row + floor((count - 1) / files) + 1
	end
end

local function distance(a, b)
	local dx, dz = a.x - b.x, a.z - b.z
	return sqrt(dx * dx + dz * dz)
end

--- The director's view of the battle for one side.
function Battle:port(side)
	local units, enemies = self.units, self.living[3 - side]
	return {
		reloadFrame = function(id) return units[id].alive and units[id].reload or nil end,
		weaponTarget = function(id) return units[id].target end,
		playerAttack = function() return false end,
		hasTarget = function(id) return units[id].priority ~= nil end,
		seeking = function() return false end,
		position = function(id)
			local one = units[id]
			if one.alive then
				return one.x, one.z
			end
		end,
		health = function(id) return units[id].alive and units[id].health or nil end,
		traits = function(id) return 0, units[id].def.power end,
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
		canHit = function(id, _, target) return self:canHit(units[id], units[target]) end,
		setTarget = function(id, target) self:order(side, id, target) end,
		cancelTarget = function(id) self:order(side, id, false) end,
	}
end

function Battle:order(side, id, target)
	self.stats[side].orders = self.stats[side].orders + 1
	self.orders[#self.orders + 1] = { due = self.frame + self.latency, id = id, target = target }
end

function Battle:deliver(frame)
	local orders, kept = self.orders, 0
	for i = 1, #orders do
		local order = orders[i]
		if order.due > frame then
			kept = kept + 1
			orders[kept] = order
		else
			self.units[order.id].priority = order.target or nil
		end
	end
	for i = kept + 1, #orders do
		orders[i] = nil
	end
end

local function aimAt(one, target, userTarget)
	one.target, one.userTarget = target, userTarget
end

--- Distance on the ground to the target, the height of its middle above the unit's muzzle, and
--- the muzzle's height.
function Battle:span(one, target)
	local muzzle = self.ground(one.x, one.z) + one.def.muzzle
	return distance(one, target), self.ground(target.x, target.z) + target.def.height * 0.5 - muzzle, muzzle
end

--- True when the unit's weapon can hit the target now (CWeapon::TryTarget).
function Battle:canHit(one, target)
	local def = one.def
	local away, rise, muzzle = self:span(one, target)
	if away > groundRange(def, rise) then
		return false
	end
	if def.starburst or away < 1 then
		return true
	end
	local climb, drop, clear = rise / away, 0, away - def.splash
	if def.cannon then
		climb, drop = arc(def.flight.speed, def.flight.gravity, away, rise, def.flight.high)
		if not climb then
			return false
		end
		clear = away * 0.9375
	end
	local dirX, dirZ = (target.x - one.x) / away, (target.z - one.z) / away
	if not self.flat then
		local ground = self.ground
		for s = GROUND_STEP, clear, GROUND_STEP do
			if ground(one.x + dirX * s, one.z + dirZ * s) > muzzle + (climb - drop * s) * s then
				return false
			end
		end
	end
	local cone, base = def.spread * (def.cannon and 0.54 or 1), def.cannon and 0 or 1
	local living = self.living[one.side]
	for i = 1, #living do
		local other = living[i]
		local offX, offZ = other.x - one.x, other.z - one.z
		local along = offX * dirX + offZ * dirZ
		if along > 0 and along < away and other ~= one then
			local room, radius = along * cone + base, other.def.radius
			if abs(offX * dirZ - offZ * dirX) <= radius + room then
				local near, far = max(0, along - radius), min(away, along + radius)
				local low = min((climb - drop * near) * near, (climb - drop * far) * far)
				if muzzle + low <= self.ground(other.x, other.z) + other.def.height + room then
					return false
				end
			end
		end
	end
	return true
end

--- Turns the turret at the target. False while a turn wider than the weapon's tolerance is not
--- finished.
local function aim(one, target, frame)
	local def = one.def
	local off = (atan2(target.z - one.z, target.x - one.x) - one.heading + pi) % (2 * pi) - pi
	if abs(off) <= def.yaw then
		one.heading = one.heading + off
		if one.turning then
			one.turning, one.aimDone = false, frame + SCRIPT_FRAMES
		end
	else
		one.heading = one.heading + (off > 0 and def.yaw or -def.yaw)
		one.turning = one.turning or abs(off) > def.tolerance
	end
	return not one.turning
end

local function dropTarget(one)
	one.target, one.userTarget = nil, false
end

--- The engine's choice: the best ranked enemy that the weapon can hit.
function Battle:autoTarget(one)
	local def, tried = one.def, nil
	local enemies = self.living[3 - one.side]
	while true do
		local best, bestRank = nil, math.huge
		for i = 1, #enemies do
			local enemy = enemies[i]
			local away = distance(one, enemy)
			if away <= def.range * 1.5 and not (tried and tried[enemy]) then
				local rank = (away + def.range * 0.4 + 100) * (def.secDamage + enemy.health) / (def.damage * enemy.def.power)
				if rank < bestRank then
					best, bestRank = enemy, rank
				end
			end
		end
		if not best or self:canHit(one, best) then
			return best
		end
		tried = tried or {}
		tried[best] = true
	end
end

function Battle:nearestEnemy(one)
	local best, bestAway = nil, math.huge
	local enemies = self.living[3 - one.side]
	for i = 1, #enemies do
		local away = distance(one, enemies[i])
		if away < bestAway then
			best, bestAway = enemies[i], away
		end
	end
	return best
end

function Battle:think(one, frame)
	local units = self.units
	if one.target and not units[one.target].alive then
		dropTarget(one)
	end
	if one.priority and not units[one.priority].alive then
		one.priority = nil
	end

	if (frame + one.phase) % TARGET_POLL == 0 then
		local priority = one.priority
		if priority and self:canHit(one, units[priority]) then
			if one.target ~= priority then
				aimAt(one, priority, true)
			end
		elseif one.userTarget then
			dropTarget(one)
		end
	end

	if (frame + one.phase) % SLOW_UPDATE == 0 then
		if one.target and not self:canHit(one, units[one.target]) then
			dropTarget(one)
		end
		if not one.target or (not one.userTarget and frame > one.lastRetry + RETARGET_FRAMES) then
			one.lastRetry = frame
			local best = self:autoTarget(one)
			if best and best.id ~= one.target then
				aimAt(one, best.id, false)
			end
		end
		one.goal = not one.target and self:nearestEnemy(one) or nil
	end
end

--- True when a step to (x, z) brings the unit into another unit of its army.
function Battle:blocked(one, x, z)
	local living = self.living[one.side]
	for i = 1, #living do
		local other = living[i]
		if other ~= one then
			local room = one.def.radius + other.def.radius
			local dx, dz = other.x - x, other.z - z
			local apart = dx * dx + dz * dz
			if apart < room * room and apart < (other.x - one.x) ^ 2 + (other.z - one.z) ^ 2 then
				return true
			end
		end
	end
	return false
end

-- Headings a blocked unit tries, as (cos, sin) of the turn: ahead, then 45 and 90 degrees aside.
local TURNS = { { 1, 0 }, { 0.7071, 0.7071 }, { 0.7071, -0.7071 }, { 0, 1 }, { 0, -1 } }

--- Moves the unit `step` elmos along (dirX, dirZ), around its own army's units.
function Battle:advance(one, dirX, dirZ, step)
	for _, turn in ipairs(TURNS) do
		local side = turn[2] * one.aside
		local stepX, stepZ = (dirX * turn[1] - dirZ * side) * step, (dirZ * turn[1] + dirX * side) * step
		if not self:blocked(one, one.x + stepX, one.z + stepZ) then
			one.vx, one.vz = stepX, stepZ
			one.x, one.z = one.x + stepX, one.z + stepZ
			return
		end
	end
	one.vx, one.vz = 0, 0
end

--- A unit without a target advances on the nearest enemy. With a target it stops, which takes
--- its braking distance.
function Battle:move(one)
	local def = one.def
	if one.target then
		local step = min(def.speed, one.coast or 0)
		if step <= 0 then
			one.vx, one.vz = 0, 0
			return
		end
		one.coast = one.coast - step
		self:advance(one, one.dirX, one.dirZ, step)
		return
	end
	local goal = one.goal
	local away = goal and goal.alive and distance(one, goal) or 0
	if away < 1 then
		one.vx, one.vz = 0, 0
		return
	end
	one.dirX, one.dirZ, one.coast = (goal.x - one.x) / away, (goal.z - one.z) / away, def.brake
	self:advance(one, one.dirX, one.dirZ, def.speed)
end

function Battle:shoot(one, frame)
	if not one.target then
		return
	end
	local def, target = one.def, self.units[one.target]
	if not aim(one, target, frame) or frame < one.reload or frame < one.aimDone or not self:canHit(one, target) then
		return
	end
	one.reload = frame + def.reloadFrames
	local random = self.random
	local away, rise = self:span(one, target)
	local flight
	if def.cannon and away >= 1 then
		local _, _, frames = arc(def.flight.speed, def.flight.gravity, away, rise, def.flight.high)
		flight = frames
	end
	flight = flight or def.flight:flightFrames(sqrt(away * away + rise * rise))
	flight = max(1, floor(flight * (1 + (random() - 0.5) * FLIGHT_NOISE) + 0.5))
	local angle, off = random() * 2 * pi, sqrt(random()) * def.spread * away
	self.shots[#self.shots + 1] = {
		side = one.side,
		def = def,
		target = one.target,
		lands = frame + flight,
		x = target.x + target.vx * flight + cos(angle) * off,
		z = target.z + target.vz * flight + sin(angle) * off,
	}
	local stats = self.stats[one.side]
	stats.fired, stats.shots = stats.fired + def.damage, stats.shots + 1
end

function Battle:kill(one)
	one.alive = false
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

function Battle:land(frame)
	local shots, kept = self.shots, 0
	for i = 1, #shots do
		local shot = shots[i]
		if shot.lands > frame then
			kept = kept + 1
			shots[kept] = shot
		else
			local def, stats = shot.def, self.stats[shot.side]
			local enemies = self.living[3 - shot.side]
			local hit = false
			for j = #enemies, 1, -1 do
				local enemy = enemies[j]
				local damage = def.damage * falloff(max(0, distance(shot, enemy) - enemy.def.radius), def.splash, def.edge)
				if damage > 0 then
					hit = true
					stats.used = stats.used + min(damage, enemy.health)
					stats.over = stats.over + max(0, damage - enemy.health)
					enemy.health = enemy.health - damage
					if enemy.health <= 0 then
						self:kill(enemy)
					end
				end
			end
			if not hit and self.units[shot.target].alive then
				stats.missed = stats.missed + def.damage
			elseif not hit then
				stats.over = stats.over + def.damage
			end
		end
	end
	for i = kept + 1, #shots do
		shots[i] = nil
	end
end

function Battle:step()
	local frame = self.frame + 1
	self.frame = frame
	self:land(frame)
	self:deliver(frame)
	-- Both armies think, then both move, then both shoot: neither sees the other a frame ahead.
	local living = self.living
	for side = 1, 2 do
		for i = 1, #living[side] do
			self:think(living[side][i], frame)
		end
	end
	for side = 1, 2 do
		for i = 1, #living[side] do
			self:move(living[side][i])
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
function Battle:worthLeft(side)
	local worth = 0
	for _, one in ipairs(self.living[side]) do
		worth = worth + one.def.power * one.health / one.def.health
	end
	return worth / self.stats[side].worth
end

--- Fights until one army is gone or `maxFrames` have passed.
--- @return table result winner (1, 2, or 0 for a draw), frames, and per side: worthLeft, shots, orders, and the
--- damage fired, used (health removed), over (beyond the health left, or landed after the target died) and
--- missed (hit nobody though the target lived)
function Battle:run(maxFrames)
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

return Battle
