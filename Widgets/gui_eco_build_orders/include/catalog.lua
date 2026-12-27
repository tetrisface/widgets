-- What an economy is built from: every unit and building the start units lead to that gives metal,
-- energy, storage or build power, with what it costs and what it gives. Pure: reads the UnitDefs
-- handed in and never a unit name, as tweak mods add and change units.

local Catalog = {}

local function number(value)
	return tonumber(value) or 0
end

-- Energy per second net of the def's own upkeep: wind at the map's average, tide at its strength.
-- BAR's solar collectors make their energy as a negative upkeep.
local function energyIncome(unitDef, customParams, world)
	local multiplier = tonumber(customParams.energymultiplier) or 1
	local income = number(unitDef.energyMake) - number(unitDef.energyUpkeep)
	if number(unitDef.windGenerator) > 0 then
		income = income + math.min(world.wind, unitDef.windGenerator) * multiplier
	end
	if number(unitDef.tidalGenerator) > 0 then
		income = income + world.tidal * multiplier
	end
	return income
end

-- The def as an option of the economy, before it is known what it builds.
local function describe(defID, unitDef, world)
	local customParams = unitDef.customParams or {}
	local capacity, efficiency = tonumber(customParams.energyconv_capacity), tonumber(customParams.energyconv_efficiency)
	local extracts = number(unitDef.extractsMetal)
	local needsGeo = unitDef.needGeo or customParams.geothermal ~= nil
	local canBuild = number(unitDef.buildSpeed) > 0 and (unitDef.isFactory or unitDef.isBuilder)
	local option = {
		id = defID,
		name = unitDef.name,
		label = unitDef.translatedHumanName or unitDef.name,
		metal = number(unitDef.metalCost),
		energy = number(unitDef.energyCost),
		buildTime = math.max(1, number(unitDef.buildTime)),
		metalIncome = number(unitDef.metalMake) - number(unitDef.metalUpkeep),
		energyIncome = energyIncome(unitDef, customParams, world),
		metalStorage = number(unitDef.metalStorage),
		energyStorage = number(unitDef.energyStorage),
		-- An extractor gives this share of its spot's worth per second.
		extracts = extracts > 0 and extracts or nil,
		site = extracts > 0 and 'metal' or needsGeo and 'geo' or nil,
		converts = capacity and efficiency and capacity > 0 and { capacity = capacity, efficiency = efficiency } or nil,
		buildPower = canBuild and unitDef.buildSpeed or 0,
		buildRange = number(unitDef.buildDistance),
		-- Elmos per second; nil for what stays where it is built.
		speed = unitDef.canMove and number(unitDef.speed) > 0 and unitDef.speed or nil,
		flies = unitDef.canFly or false,
		factory = unitDef.isFactory or false,
		-- The team's first factory of this kind is nearly free in a game with quick start.
		discountable = unitDef.isFactory and customParams.quickstart_discountable ~= nil or false,
		assists = canBuild and not unitDef.isFactory and unitDef.canAssist ~= false,
		builds = {},
	}
	-- What a site holds is replaced by an option of a higher level: a tech 2 extractor on a tech 1.
	option.siteLevel = option.site == 'metal' and extracts or option.site == 'geo' and option.energyIncome or nil
	return option
end

local function isAllowed(unitDef, world)
	local customParams = unitDef.customParams or {}
	return unitDef.maxThisUnit ~= 0
		and tonumber(customParams.maxthisunit) ~= 0
		and (world.hasWater or number(unitDef.minWaterDepth) <= 0)
end

-- Gives something by itself, apart from what it builds. Units that move and factories count only
-- through their build power: the little they make or store is no reason to build them.
local function gives(option)
	if option.speed or option.factory then
		return false
	end
	return option.metalIncome > 0 or option.energyIncome > 0 or option.extracts or option.converts
		or option.metalStorage > 0 or option.energyStorage > 0
end

local function contains(list, value)
	for i = 1, #list do
		if list[i] == value then
			return true
		end
	end
	return false
end

-- True when `a` gives all that `b` gives for no more than `b` costs: with `a` in the same build
-- menu, no plan is better for building `b`. Games with many tweaks have such pairs by the dozen
-- (the same building of another faction, the scavengers' copy), and every one of them is one more
-- order the planner tries at each step.
local function covers(a, b)
	local aConverts, bConverts = a.converts or { capacity = 0, efficiency = 0 }, b.converts
	if a.site ~= b.site or a.factory ~= b.factory or (a.speed == nil) ~= (b.speed == nil) or a.discountable ~= b.discountable
		or a.metal > b.metal or a.energy > b.energy or a.buildTime > b.buildTime
		or a.metalIncome < b.metalIncome or a.energyIncome < b.energyIncome or (a.extracts or 0) < (b.extracts or 0)
		or a.metalStorage < b.metalStorage or a.energyStorage < b.energyStorage
		or a.buildPower < b.buildPower or a.buildRange < b.buildRange or (a.speed or 0) < (b.speed or 0)
		or bConverts and (aConverts.capacity < bConverts.capacity or aConverts.efficiency < bConverts.efficiency)
		or b.assists and not a.assists then
		return false
	end
	for i = 1, #b.builds do
		if not contains(a.builds, b.builds[i]) then
			return false
		end
	end
	return true
end

-- A build menu without what another entry of it covers. Of two that cover each other the first stays.
local function withoutCovered(builds, options)
	local kept = {}
	for i = 1, #builds do
		local option, covered = options[builds[i]], false
		for j = 1, #builds do
			local other = options[builds[j]]
			covered = covered or i ~= j and covers(other, option) and (j < i or not covers(option, other))
		end
		if not covered then
			kept[#kept + 1] = builds[i]
		end
	end
	return kept
end

--- @param unitDefs table UnitDefs
--- @param world table { wind = average wind, tidal = Game.tidal, hasWater = boolean }
--- @param roots number[] Def ids the economy starts from: the start unit, or the builders owned
--- @return table { options = { [defID] = option }, ids = def ids in order, names = { [def name] = defID },
---   conversion = best metal per energy }
function Catalog.new(unitDefs, world, roots)
	local options, reached, queue = {}, {}, {}
	for _, defID in ipairs(roots) do
		if unitDefs[defID] and not reached[defID] then
			reached[defID] = true
			queue[#queue + 1] = defID
		end
	end
	-- Everything the roots lead to through build menus. buildOptions is read once per def: the
	-- engine makes a new table at each read.
	local menus = {}
	local head = 1
	while queue[head] do
		local defID = queue[head]
		head = head + 1
		options[defID] = describe(defID, unitDefs[defID], world)
		menus[defID] = options[defID].buildPower > 0 and unitDefs[defID].buildOptions or {}
		for _, builtID in ipairs(menus[defID]) do
			if unitDefs[builtID] and not reached[builtID] and isAllowed(unitDefs[builtID], world) then
				reached[builtID] = true
				queue[#queue + 1] = builtID
			end
		end
	end

	-- Useful: gives something, helps to build, or builds something useful. A factory cannot help,
	-- so it counts only through the builders it makes. Repeats until nothing more turns useful.
	local useful = {}
	local changed = true
	while changed do
		changed = false
		for defID, option in pairs(options) do
			if not useful[defID] then
				local leads = false
				for _, builtID in ipairs(menus[defID]) do
					leads = leads or useful[builtID]
				end
				if gives(option) or option.assists or leads then
					useful[defID] = true
					changed = true
				end
			end
		end
	end
	for _, defID in ipairs(roots) do
		useful[defID] = options[defID] ~= nil or nil
	end

	local catalog = { options = {}, ids = {}, names = {}, conversion = 0 }
	for _, defID in ipairs(queue) do
		if useful[defID] then
			local option = options[defID]
			catalog.names[option.name] = defID
			for _, builtID in ipairs(menus[defID]) do
				if useful[builtID] then
					option.builds[#option.builds + 1] = builtID
				end
			end
			catalog.options[defID] = option
			catalog.ids[#catalog.ids + 1] = defID
			if option.converts then
				catalog.conversion = math.max(catalog.conversion, option.converts.efficiency)
			end
		end
	end
	table.sort(catalog.ids)
	-- Menus are compared as they were read, so one that is cut does not change what covers what.
	local menusKept = {}
	for _, defID in ipairs(catalog.ids) do
		menusKept[defID] = withoutCovered(catalog.options[defID].builds, catalog.options)
	end
	for defID, builds in pairs(menusKept) do
		catalog.options[defID].builds = builds
	end
	return catalog
end

return Catalog
