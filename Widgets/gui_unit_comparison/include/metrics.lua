-- What a turret deals and costs, read from the live defs, so tweak mods count. Pure: the defs and
-- BAR's firing cycle come in through env:
--   weaponDefs, weaponDefNames, unitDefNames
--   firingCycle(weaponDef) -> shots per cycle, seconds per cycle (common/weapons.lua)
--   hasWater: the map has water
-- A target is { armor = armour type index, categories = set, single = one unit on its own }.
-- Damage is a best case, as in BAR's Unit Stats: every shot, bomblet and spark hits. Splash on the
-- units around the target is left out, as it depends on how tight they stand.

-- luacheck: globals next
local Metrics = {}

local GAME_SPEED = 30

-- Burning ground (unit_area_timed_damage.lua) hits every 22 frames. Overlapping patches share a
-- soft cap a second; strong patches partly bypass it.
local BURN_CAP = 120
local BURN_OVER_CAP = 0.2
local BURN_TICKS_PER_SECOND = 30 / 22

local MIN_BOMBLETS, MAX_BOMBLETS = 3, 24 -- unit_custom_weapons_cluster.lua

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
		local count = math.max(MIN_BOMBLETS, math.min(MAX_BOMBLETS, number(custom.cluster_number)))
		damage = damage + damageTo(bomblet, target) * count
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

-- One weapon mount: damage and firing cost per second.
local function gun(env, weaponDef, target)
	local custom = weaponDef.customParams
	local shots, period = env.firingCycle(weaponDef)
	if weaponDef.stockpile then
		period = math.max(period, number(weaponDef.stockpileTime) / GAME_SPEED)
	end
	-- The engine charges a shot once per salvo (CWeapon::UpdateFire); the script of a sweeping beam
	-- fires it again and again within one cycle.
	local payments = custom.sweepfire_firetime and shots / weaponDef.projectiles or 1
	local burn = burnDps(number(custom.area_onhit_damage), shots * number(custom.area_onhit_time) / period)
	return {
		name = weaponDef.description,
		dps = shotDamage(env, weaponDef, target) * shots / period + burn,
		range = weaponDef.range,
		metalPerSecond = weaponDef.metalCost * payments / period,
		energyPerSecond = weaponDef.energyCost * payments / period,
		metal = 0,
		energy = 0,
	}
end

-- A drone carrier's weapon: the drones fire, and their first build is part of the upfront cost.
-- Replacing lost drones is not counted.
local function drones(env, weaponDef, target)
	local custom = weaponDef.customParams
	local counts, metals, energies = words(custom.maxunits), words(custom.buildcostmetal or custom.metalcost), words(custom.buildcostenergy or custom.energycost)
	local part = { name = 'Drones', dps = 0, range = number(custom.controlradius), metalPerSecond = 0, energyPerSecond = 0, metal = 0, energy = 0 }
	for i, name in ipairs(words(custom.carried_unit)) do
		local droneDef = env.unitDefNames[name]
		if droneDef then
			local count = tonumber(counts[i]) or 1
			local drone = Metrics.measure(env, droneDef, target, true)
			part.name = droneDef.translatedHumanName or droneDef.name
			part.dps = part.dps + drone.dps * count
			part.metalPerSecond = part.metalPerSecond + drone.metalPerSecond * count
			part.energyPerSecond = part.energyPerSecond + drone.energyPerSecond * count
			part.metal = part.metal + (tonumber(metals[i]) or droneDef.metalCost) * count
			part.energy = part.energy + (tonumber(energies[i]) or droneDef.energyCost) * count
		end
	end
	return part
end

local SUMMED = { 'dps', 'metalPerSecond', 'energyPerSecond', 'metal', 'energy' }

local function addTo(totals, part)
	for _, key in ipairs(SUMMED) do
		totals[key] = totals[key] + part[key]
	end
	totals.range = math.max(totals.range, part.range)
end

local function emptySet()
	return { dps = 0, range = 0, metalPerSecond = 0, energyPerSecond = 0, metal = 0, energy = 0, parts = {}, byWeapon = {} }
end

-- The weapons that hurt the target, by weapon set: set 0 always fires, the others exclude each other.
local function weaponSets(env, unitDef, target, isDrone)
	local sets = { [0] = emptySet() }
	for _, mount in ipairs(unitDef.weapons) do
		local weaponDef = env.weaponDefs[mount.weaponDef]
		if weaponDef and dealsDamage(env, weaponDef) and canAim(mount, target) then
			local isCarrier = weaponDef.customParams.carried_unit and not isDrone
			local part = (isCarrier and drones or gun)(env, weaponDef, target)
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
--- @return table { dps, range, metal, energy (upfront), metalPerSecond, energyPerSecond (firing
--- without a pause, plus upkeep), parts = the weapons behind it, each with its count and own numbers }
function Metrics.measure(env, unitDef, target, isDrone)
	local sets = weaponSets(env, unitDef, target, isDrone)
	local best
	for group, set in pairs(sets) do
		if group ~= 0 and (not best or set.dps > best.dps) then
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

--- Metal per point of DPS, with energy priced in metal.
--- @return number upfront Build cost only
--- @return number total Build cost plus `seconds` of firing
function Metrics.costPerDps(measured, energyPerMetal, seconds)
	local upfront = measured.metal + measured.energy / energyPerMetal
	local firing = (measured.metalPerSecond + measured.energyPerSecond / energyPerMetal) * seconds
	return upfront / measured.dps, (upfront + firing) / measured.dps
end

return Metrics
