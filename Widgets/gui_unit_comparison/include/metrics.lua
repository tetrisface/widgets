-- What a turret deals and costs, read from the live defs, so tweak mods count. Pure: the defs and
-- BAR's firing cycle come in through env:
--   weaponDefs, weaponDefNames, unitDefNames
--   firingCycle(weaponDef) -> shots per cycle, seconds per cycle (common/weapons.lua)
--   hasWater: the map has water
-- A target is { armor = armour type index, categories = set, single = one unit on its own,
-- bodyRadius, and for a crowd: healths = one of each kind of unit, density = units per square elmo,
-- reach = the range that always has somebody to shoot at }.
-- Every weapon has two figures. `dps` is the best case of BAR's Unit Stats: every shot, bomblet and
-- spark hits one unit that never dies. `effective` is what is left of it in a crowd: spread misses,
-- beams fade with distance, damage beyond the health of a unit is lost, and blasts, fire and piercing
-- shots reach its neighbours.

-- luacheck: globals next
local Metrics = {}

local GAME_SPEED = 30

-- Burning ground (unit_area_timed_damage.lua) hits every 22 frames. Overlapping patches share a
-- soft cap a second; strong patches partly bypass it.
local BURN_CAP = 120
local BURN_OVER_CAP = 0.2
local BURN_TICKS_PER_SECOND = 30 / 22

local MIN_BOMBLETS, MAX_BOMBLETS = 3, 24 -- unit_custom_weapons_cluster.lua

-- Measured in two raptor games of 24 and 52 minutes (.memory/2026-12-23_unit_comparison_facts.md).
local FIRING_DISTANCE = 0.75 -- of the range, where most targets are shot at
local REACH_EXPONENT = 4
local BLAST_RINGS = 6 -- steps from the middle of a blast to its edge

local function number(value)
	return tonumber(value) or 0
end

local function words(text)
	local list = {}
	for word in tostring(text or ''):gmatch('%S+') do
		list[#list + 1] = word
	end
	return list
end

local function canAim(mount, target)
	if not mount.onlyTargets or not next(target.categories) then
		return true
	end
	for category in pairs(target.categories) do
		if mount.onlyTargets[category] then
			return true
		end
	end
	return false
end

local function dealsDamage(env, weaponDef)
	local custom = weaponDef.customParams
	return not (weaponDef.paralyzer
		or weaponDef.type == 'Shield'
		or number(weaponDef.interceptor) ~= 0
		or custom.bogus
		or custom.smart_backup
		or custom.smart_trajectory_checker
		or number(custom.weapons_group) < 0
		or (weaponDef.type == 'TorpedoLauncher' and not env.hasWater))
end

local function damageTo(weaponDef, target)
	return number(weaponDef.damages[target.armor] or weaponDef.damages[0])
end

local function bombletCount(custom)
	return math.max(MIN_BOMBLETS, math.min(MAX_BOMBLETS, number(custom.cluster_number)))
end

-- What a hit of `damage` takes from a unit on average: the last hit deals more than the unit has left.
-- The numbers of each kind of unit fall with the square root of its health.
local function useful(damage, target)
	if not target.healths or damage <= 0 then
		return damage
	end
	local taken, hits = 0, 0
	for _, health in ipairs(target.healths) do
		taken = taken + health ^ 0.5
		hits = hits + math.ceil(health / damage) * health ^ -0.5
	end
	return taken / hits
end

-- Units of the crowd in a strip as wide as a body.
local function unitsAlong(length, target)
	return (target.density or 0) * 2 * target.bodyRadius * length
end

-- What a blast takes from the units around the one it hits, with the engine's falloff
-- (CGameHelper::DoExplosionDamage).
local function blast(weaponDef, damage, target)
	if not target.density or weaponDef.impactOnly then
		return 0
	end
	local radius, edge = weaponDef.damageAreaOfEffect, weaponDef.edgeEffectiveness
	local step = (radius + target.bodyRadius) / BLAST_RINGS
	local total = 0
	for ring = 1, BLAST_RINGS do
		local distance = (ring - 0.5) * step
		local gap = math.max(0, distance - target.bodyRadius)
		local share = (radius - gap) / (radius - gap * edge)
		if distance > target.bodyRadius then -- closer in stands the unit that is hit
			total = total + target.density * 2 * math.pi * distance * step * useful(damage * share, target)
		end
	end
	return total
end

-- The part of the shots that hit the unit they aim at, spread evenly through a ball around it.
local function aimedShare(weaponDef, target)
	local spread = math.sqrt(weaponDef.sprayAngle ^ 2 + weaponDef.accuracy ^ 2) * weaponDef.range * FIRING_DISTANCE
	local reach = target.bodyRadius + weaponDef.damageAreaOfEffect / 2
	return reach >= spread and 1 or 1 - (1 - (reach / spread) ^ 2) ^ 1.5
end

-- A beam fades with distance (CBeamLaser::FireInternal) and deals its damage in equal parts, one a frame.
local function beam(weaponDef)
	if weaponDef.type ~= 'BeamLaser' then
		return 1, 1
	end
	local frames = weaponDef.beamburst and 1 or math.max(1, math.floor(weaponDef.beamtime * GAME_SPEED))
	return math.max(weaponDef.minIntensity, 1 - FIRING_DISTANCE / 2), frames
end

-- What one projectile takes from a crowd. `aimed`: the share that hits its target; bomblets fall anywhere.
local function effectiveHit(weaponDef, target, aimed)
	local strength, frames = beam(weaponDef)
	local damage = damageTo(weaponDef, target) * strength
	local together = damage * math.max(1, weaponDef.projectiles * aimed) / frames
	local kept = damage > 0 and useful(together, target) / together or 0
	if weaponDef.customParams.overpenetrate and weaponDef.impactOnly and weaponDef.noExplode then
		kept = math.min(1, kept * (1 + unitsAlong(weaponDef.range * (1 - FIRING_DISTANCE), target)))
	end
	return damage * kept * aimed + blast(weaponDef, damage, target)
end

local function effectiveShot(env, weaponDef, target)
	local custom = weaponDef.customParams
	local child = custom.speceffect == 'split' and env.weaponDefNames[custom.speceffect_def]
	if child then
		return effectiveHit(child, target, aimedShare(child, target)) * number(custom.number)
	end
	local taken = effectiveHit(weaponDef, target, aimedShare(weaponDef, target))
	local bomblet = custom.cluster_def and env.weaponDefNames[custom.cluster_def]
	if bomblet then
		taken = taken + effectiveHit(bomblet, target, target.single and 1 or 0) * bombletCount(custom)
	end
	if custom.spark_forkdamage and not target.single then
		taken = taken + useful(number(weaponDef.damages[0]) * number(custom.spark_forkdamage), target) * number(custom.spark_maxunits)
	end
	return taken
end

-- The damage of one projectile together with what it spawns.
local function shotDamage(env, weaponDef, target)
	local custom = weaponDef.customParams
	local child = custom.speceffect == 'split' and env.weaponDefNames[custom.speceffect_def]
	if child then
		return damageTo(child, target) * number(custom.number)
	end
	local damage = damageTo(weaponDef, target)
	local bomblet = custom.cluster_def and env.weaponDefNames[custom.cluster_def]
	if bomblet then
		damage = damage + damageTo(bomblet, target) * bombletCount(custom)
	end
	-- Sparks jump to the units around the target and never back to it.
	if custom.spark_forkdamage and not target.single then
		damage = damage + number(weaponDef.damages[0]) * number(custom.spark_forkdamage) * number(custom.spark_maxunits)
	end
	return damage
end

-- Damage per second to a unit that stays in the fire, with `patches` of them burning at a time.
local function burnDps(patchDps, patches)
	local tick = patchDps / BURN_TICKS_PER_SECOND
	local bypass = math.min(tick, math.max(0, tick * BURN_TICKS_PER_SECOND ^ 2 - BURN_CAP)) * BURN_TICKS_PER_SECOND
	local capped = patches * (patchDps - bypass)
	return patches * bypass + math.min(capped, BURN_CAP) + math.max(0, capped - BURN_CAP) * BURN_OVER_CAP
end

-- The part of a fight in which a weapon has somebody to shoot at: a wave dies on its way in, so the
-- weapons that reach further out take most of it.
local function timeInReach(range, target)
	return target.reach and math.min(1, (range / target.reach) ^ REACH_EXPONENT) or 1
end

-- One weapon mount: damage and firing cost per second. The effective damage and the cost are those of
-- the same fight: a weapon with nobody in reach does not pay either.
local function gun(env, weaponDef, target, droneRadius)
	local custom = weaponDef.customParams
	local shots, period = env.firingCycle(weaponDef)
	if weaponDef.stockpile then
		period = math.max(period, number(weaponDef.stockpileTime) / GAME_SPEED)
	end
	-- The engine charges a shot once per salvo (CWeapon::UpdateFire); the script of a sweeping beam
	-- fires it again and again within one cycle.
	local payments = custom.sweepfire_firetime and shots / weaponDef.projectiles or 1
	local burn = burnDps(number(custom.area_onhit_damage), shots * number(custom.area_onhit_time) / period)
	local dps = shotDamage(env, weaponDef, target) * shots / period + burn
	local effective, busy = dps, timeInReach(droneRadius or weaponDef.range, target)
	if target.bodyRadius then
		local burning = 1 + (target.density or 0) * math.pi * (number(custom.area_onhit_range) + target.bodyRadius) ^ 2
		effective = (effectiveShot(env, weaponDef, target) * shots / period + burn * burning) * busy
	end
	return {
		name = weaponDef.description,
		dps = dps,
		effective = effective,
		range = weaponDef.range,
		metalPerSecond = weaponDef.metalCost * payments / period * busy,
		energyPerSecond = weaponDef.energyCost * payments / period * busy,
		metal = 0,
		energy = 0,
	}
end

-- A drone carrier's weapon: the drones fire, and their first build is part of the upfront cost.
-- Replacing lost drones is not counted.
local function drones(env, weaponDef, target)
	local custom = weaponDef.customParams
	local counts, metals, energies = words(custom.maxunits), words(custom.buildcostmetal or custom.metalcost), words(custom.buildcostenergy or custom.energycost)
	local part = { name = 'Drones', dps = 0, effective = 0, range = number(custom.controlradius), metalPerSecond = 0, energyPerSecond = 0, metal = 0, energy = 0 }
	for i, name in ipairs(words(custom.carried_unit)) do
		local droneDef = env.unitDefNames[name]
		if droneDef then
			local count = tonumber(counts[i]) or 1
			local drone = Metrics.measure(env, droneDef, target, number(custom.controlradius))
			part.name = droneDef.translatedHumanName or droneDef.name
			part.dps = part.dps + drone.dps * count
			part.effective = part.effective + drone.effective * count
			part.metalPerSecond = part.metalPerSecond + drone.metalPerSecond * count
			part.energyPerSecond = part.energyPerSecond + drone.energyPerSecond * count
			part.metal = part.metal + (tonumber(metals[i]) or droneDef.metalCost) * count
			part.energy = part.energy + (tonumber(energies[i]) or droneDef.energyCost) * count
		end
	end
	return part
end

local SUMMED = { 'dps', 'effective', 'metalPerSecond', 'energyPerSecond', 'metal', 'energy' }

local function addTo(totals, part)
	for _, key in ipairs(SUMMED) do
		totals[key] = totals[key] + part[key]
	end
	totals.range = math.max(totals.range, part.range)
end

local function emptySet()
	return { dps = 0, effective = 0, range = 0, metalPerSecond = 0, energyPerSecond = 0, metal = 0, energy = 0, parts = {}, byWeapon = {} }
end

-- The weapons that hurt the target, by weapon set: set 0 always fires, the others exclude each other.
local function weaponSets(env, unitDef, target, droneRadius)
	local sets = { [0] = emptySet() }
	for _, mount in ipairs(unitDef.weapons) do
		local weaponDef = env.weaponDefs[mount.weaponDef]
		if weaponDef and dealsDamage(env, weaponDef) and canAim(mount, target) then
			local isCarrier = weaponDef.customParams.carried_unit and not droneRadius
			local part = (isCarrier and drones or gun)(env, weaponDef, target, droneRadius)
			if part.dps > 0 then
				local group = number(weaponDef.customParams.weapons_group)
				local set = sets[group] or emptySet()
				sets[group] = set
				addTo(set, part)
				local known = set.byWeapon[mount.weaponDef]
				if known then
					known.count = known.count + 1
				else
					part.count = 1
					set.byWeapon[mount.weaponDef] = part
					set.parts[#set.parts + 1] = part
				end
			end
		end
	end
	return sets
end

--- What a unit deals to a target and what that costs.
--- @param droneRadius number|nil For the drone of a carrier: how far it flies out
--- @return table { dps, effective, range, metal, energy (upfront), metalPerSecond, energyPerSecond (firing
--- in a fight, plus upkeep), parts = the weapons behind it, each with its count and own numbers }
function Metrics.measure(env, unitDef, target, droneRadius)
	local sets = weaponSets(env, unitDef, target, droneRadius)
	local best
	for group, set in pairs(sets) do
		if group ~= 0 and (not best or set.effective > best.effective) then
			best = set
		end
	end
	local total = sets[0]
	if best then
		addTo(total, best)
		for _, part in ipairs(best.parts) do
			total.parts[#total.parts + 1] = part
		end
	end
	total.byWeapon = nil
	total.metal = total.metal + unitDef.metalCost
	total.energy = total.energy + unitDef.energyCost
	if total.dps > 0 then
		total.metalPerSecond = total.metalPerSecond + math.max(0, number(unitDef.metalUpkeep))
		total.energyPerSecond = total.energyPerSecond + math.max(0, number(unitDef.energyUpkeep))
	end
	return total
end

--- Metal per point of effective DPS, with energy priced in metal.
--- @return number upfront Build cost only
--- @return number total Build cost plus `seconds` of fighting
function Metrics.costPerDps(measured, energyPerMetal, seconds)
	local upfront = measured.metal + measured.energy / energyPerMetal
	local firing = (measured.metalPerSecond + measured.energyPerSecond / energyPerMetal) * seconds
	return upfront / measured.effective, (upfront + firing) / measured.effective
end

return Metrics
