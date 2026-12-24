-- Which turrets are compared, against what, and the rows of the table. Pure: works on UnitDefs
-- handed in, never on unit names, as tweak mods add and change units.

local Catalog = {}

local DEFAULT_ENERGY_PER_METAL = 70 -- a tech 1 converter without tweaks
local MIN_DPS = 1 -- less is a weapon with another purpose, such as the Juno

--- Every unit the roots can build: through factories, constructors and evolving commanders.
--- @param unitDefs table UnitDefs
--- @param unitDefNames table UnitDefNames
--- @param roots number[] Def ids
--- @return table<number, boolean> Set of def ids
function Catalog.reachable(unitDefs, unitDefNames, roots)
	local reached, queue = {}, {}
	local function visit(defID)
		if defID and unitDefs[defID] and not reached[defID] then
			reached[defID] = true
			queue[#queue + 1] = defID
		end
	end
	for _, defID in ipairs(roots) do
		visit(defID)
	end
	local at = 1
	while queue[at] do
		local unitDef = unitDefs[queue[at]]
		at = at + 1
		for _, defID in pairs(unitDef.buildOptions) do
			visit(defID)
		end
		local evolved = unitDefNames[unitDef.customParams.evolution_target]
		visit(evolved and evolved.id)
	end
	return reached
end

function Catalog.isTurret(unitDef, hasWater)
	return unitDef.isImmobile
		and not unitDef.isFactory
		and not unitDef.canKamikaze
		and #unitDef.weapons > 0
		and (hasWater or unitDef.minWaterDepth <= 0)
end

local ENEMY_PARAM = { raptors = 'israptor', scavengers = 'isscavenger' }
local BOSS_ARMOR = { raptors = 'raptorqueen', scavengers = 'scavboss' }

-- A target like most of the units that match: the armour type they share most, with the
-- categories of the first of them.
local function commonTarget(unitDefs, matches)
	local counts, first, best = {}, {}, nil
	for defID = 1, #unitDefs do
		local unitDef = unitDefs[defID]
		if matches(unitDef) then
			local armor = unitDef.armorType
			counts[armor] = (counts[armor] or 0) + 1
			first[armor] = first[armor] or unitDef
			if not best or counts[armor] > counts[best] then
				best = armor
			end
		end
	end
	return best and { armor = best, categories = first[best].modCategories }
end

--- What the turrets are measured against.
--- @param armorTypes table Game.armorTypes
--- @param enemy string|nil 'raptors', 'scavengers' or nil in other games
--- @return table { swarm, air, boss (nil without one) }
function Catalog.targets(unitDefs, armorTypes, enemy)
	local param = ENEMY_PARAM[enemy]
	local bossArmor = armorTypes[BOSS_ARMOR[enemy]]
	local function isEnemy(unitDef)
		return not unitDef.isImmobile and (not param or unitDef.customParams[param] ~= nil)
	end
	local boss = bossArmor and commonTarget(unitDefs, function(unitDef)
		return not unitDef.isImmobile and unitDef.armorType == bossArmor
	end) or nil
	if boss then
		boss.single = true
	end
	return {
		swarm = commonTarget(unitDefs, function(unitDef)
			return isEnemy(unitDef) and not unitDef.canFly and unitDef.armorType ~= bossArmor
		end) or { armor = armorTypes.default or 0, categories = {} },
		air = commonTarget(unitDefs, function(unitDef)
			return isEnemy(unitDef) and unitDef.canFly
		end) or { armor = armorTypes.vtol or 0, categories = { vtol = true } },
		boss = boss,
	}
end

--- The energy that makes one metal: in the team's running converters, else in the cheapest
--- converter it can build.
--- @param teamEfficiency number|nil Metal per energy (team rules param mmAvgEffi)
function Catalog.energyPerMetal(teamEfficiency, unitDefs, reachable)
	if teamEfficiency and teamEfficiency > 0 then
		return 1 / teamEfficiency
	end
	local cheapest, efficiency = math.huge, nil
	for defID in pairs(reachable) do
		local unitDef = unitDefs[defID]
		local metalPerEnergy = tonumber(unitDef.customParams.energyconv_efficiency) or 0
		if metalPerEnergy > 0 and unitDef.metalCost < cheapest then
			cheapest, efficiency = unitDef.metalCost, metalPerEnergy
		end
	end
	return efficiency and 1 / efficiency or DEFAULT_ENERGY_PER_METAL
end

--- One row per turret that hurts the target.
--- @param input table { unitDefs, reachable, hasWater, measure(unitDef), costPerDps, energyPerMetal, seconds }
function Catalog.rows(input)
	local rows = {}
	for defID in pairs(input.reachable) do
		local unitDef = input.unitDefs[defID]
		local measured = Catalog.isTurret(unitDef, input.hasWater) and input.measure(unitDef)
		if measured and measured.dps >= MIN_DPS then
			local upfront, total = input.costPerDps(measured, input.energyPerMetal, input.seconds)
			rows[#rows + 1] = {
				defID = defID,
				name = unitDef.translatedHumanName or unitDef.name,
				metal = measured.metal,
				energy = measured.energy,
				dps = measured.dps,
				range = measured.range,
				firing = measured.metalPerSecond + measured.energyPerSecond / input.energyPerMetal,
				metalPerSecond = measured.metalPerSecond,
				energyPerSecond = measured.energyPerSecond,
				upfront = upfront,
				total = total,
				parts = measured.parts,
			}
		end
	end
	return rows
end

--- Sort in place by a row field; equal rows by def id, so the order never flickers.
function Catalog.sort(rows, key, descending)
	table.sort(rows, function(a, b)
		if a[key] == b[key] then
			return a.defID < b.defID
		end
		if descending then
			return a[key] > b[key]
		end
		return a[key] < b[key]
	end)
end

return Catalog
