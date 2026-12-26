-- Which turrets are compared, against what, and the rows of the table. Pure: works on UnitDefs
-- handed in, never on unit names, as tweak mods add and change units.
-- luacheck: globals next

local Catalog = {}

local DEFAULT_ENERGY_PER_METAL = 70 -- a tech 1 converter without tweaks
local MIN_DPS = 1 -- less is a weapon with another purpose, such as the Juno

--- What every unit builds and evolves into. Read once per game: the engine makes a new table each
--- time buildOptions or customParams of a unit def is read.
--- @param unitDefs table UnitDefs
--- @param unitDefNames table UnitDefNames
--- @return table<number, table> By def id: { name, metal, builds = def ids, evolved = def id or nil, buildable }
function Catalog.techTree(unitDefs, unitDefNames, hasWater)
	local tree = {}
	for defID = 1, #unitDefs do
		local unitDef = unitDefs[defID]
		local customParams = unitDef.customParams
		local evolved = unitDefNames[customParams.evolution_target]
		tree[defID] = {
			name = unitDef.translatedHumanName or unitDef.name,
			metal = unitDef.metalCost,
			builds = unitDef.buildOptions,
			evolved = evolved and evolved.id,
			-- not the units a game disables, nor ships on a dry map
			buildable = unitDef.maxThisUnit ~= 0 and tonumber(customParams.maxthisunit) ~= 0 and (hasWater or unitDef.minWaterDepth <= 0),
		}
	end
	return tree
end

--- The shortest way from the roots to every unit they lead to, through build menus and evolving
--- commanders: the fewest steps, then the least metal for the units on the way.
--- @param tree table Catalog.techTree result
--- @param roots number[] Def ids
--- @return table<number, table> By def id: { defID, name, metal = spent to get there, from = def id of the step before, evolves }
function Catalog.routes(tree, roots)
	local routes, level, nextLevel = {}, {}, {}
	local function reach(defID, from, evolves)
		local unit, known = tree[defID], routes[defID]
		if not unit.buildable or known and not nextLevel[defID] then
			return -- known from an earlier level: fewer steps
		end
		local metal = from.metal + (evolves and 0 or unit.metal)
		if not known or metal < known.metal then
			routes[defID] = { defID = defID, name = unit.name, metal = metal, from = from.defID, evolves = evolves }
			nextLevel[defID] = true
		end
	end
	for _, defID in ipairs(roots) do
		if tree[defID] then
			routes[defID] = { defID = defID, name = tree[defID].name, metal = 0 }
			level[defID] = true
		end
	end
	while next(level) do
		for defID in pairs(level) do
			for _, builtID in ipairs(tree[defID].builds) do
				reach(builtID, routes[defID], false)
			end
			if tree[defID].evolved then
				reach(tree[defID].evolved, routes[defID], true)
			end
		end
		level, nextLevel = nextLevel, {}
	end
	return routes
end

--- The routes' steps from a root to the unit, in build order; nil when no root leads to it.
function Catalog.path(routes, defID)
	local path, step = {}, routes[defID]
	while step do
		table.insert(path, 1, step)
		step = routes[step.from]
	end
	return path[1] and path or nil
end

--- The path to a unit from the cheapest unit that builds it, for when no root leads there.
function Catalog.lastStep(tree, defID)
	local cheapest
	for builderID, unit in ipairs(tree) do
		for _, builtID in ipairs(unit.builds) do
			if builtID == defID and (not cheapest or unit.metal < tree[cheapest].metal) then
				cheapest = builderID
			end
		end
	end
	local last = { defID = defID, name = tree[defID].name }
	return cheapest and { { defID = cheapest, name = tree[cheapest].name }, last } or { last }
end

function Catalog.isTurret(unitDef)
	return unitDef.isImmobile
		and not unitDef.isFactory
		and not unitDef.canKamikaze
		and #unitDef.weapons > 0
end

local ENEMY_PARAM = { raptors = 'israptor', scavengers = 'isscavenger' }
local BOSS_ARMOR = { raptors = 'raptorqueen', scavengers = 'scavboss' }
local CROWD_DENSITY = 2e-5 -- enemies per square elmo around the unit that is shot at, measured in raptor games

-- Half the width of the body that shots hit. Units without a volume of their own show no size.
local function bodyRadius(unitDef)
	local volume = unitDef.collisionVolume
	return math.max((volume.scaleX + volume.scaleZ) / 4, unitDef.xsize * 4)
end

-- A target like most of the units that match: the armour type they share most, with the
-- categories of the first of them, the health of each and their mean size.
local function commonTarget(unitDefs, matches)
	local counts, first, best = {}, {}, nil
	local healths, radii = {}, 0
	for defID = 1, #unitDefs do
		local unitDef = unitDefs[defID]
		if matches(unitDef) then
			local armor = unitDef.armorType
			counts[armor] = (counts[armor] or 0) + 1
			first[armor] = first[armor] or unitDef
			healths[#healths + 1] = unitDef.health
			radii = radii + bodyRadius(unitDef)
			if not best or counts[armor] > counts[best] then
				best = armor
			end
		end
	end
	return best and { armor = best, categories = first[best].modCategories, bodyRadius = radii / #healths, healths = healths, density = CROWD_DENSITY }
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
		boss.single, boss.healths, boss.density = true, nil, nil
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

--- The range that half of the turrets reach: a wave that comes closer has met their fire already.
--- @param measure function(unitDef) -> Metrics.measure result
function Catalog.medianRange(unitDefs, tree, measure)
	local ranges = {}
	for defID = 1, #unitDefs do
		local measured = tree[defID].buildable and Catalog.isTurret(unitDefs[defID]) and measure(unitDefs[defID])
		if measured and measured.dps >= MIN_DPS then
			ranges[#ranges + 1] = measured.range
		end
	end
	table.sort(ranges)
	return ranges[math.ceil(#ranges / 2)]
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
--- @param input table { unitDefs, reachable = Catalog.routes result, measure(unitDef), costPerDps, energyPerMetal, seconds }
function Catalog.rows(input)
	local rows = {}
	for defID, route in pairs(input.reachable) do
		local unitDef = input.unitDefs[defID]
		local measured = Catalog.isTurret(unitDef) and input.measure(unitDef)
		if measured and measured.dps >= MIN_DPS then
			local upfront, total = input.costPerDps(measured, input.energyPerMetal, input.seconds)
			rows[#rows + 1] = {
				defID = defID,
				name = route.name,
				metal = measured.metal,
				energy = measured.energy,
				dps = measured.dps,
				effective = measured.effective,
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
