-- Reads the team's economy from the game as the state a plan starts from: stock, the units that
-- count, what is being built, and the metal spots and vents the team can take. The game is handed
-- in, so a test can stand in for it.
-- luacheck: globals type

local World = {}

local GAME_SPEED = 30
local WAKE_SECONDS = 3 -- the commander stands paralyzed this long after the start
local SITE_REACH = 60 -- elmos from a site's middle within which a building stands on it
local MAX_SITES = 40 -- the nearest ones; more only slow the search
local NO_LAVA = -90000 -- the game publishes a lava level far below this in games without lava
-- Quick start (game_quick_start.lua): it builds what the start unit has been told to build, a
-- little after this frame, and takes this much energy from the stock for it.
local QUICK_START_FRAMES = 61
local QUICK_START_ENERGY = 400
local PAD_FRAMES = 150 -- the start unit's turret stands by this frame (game_commander_builder.lua)
local MIN_CELL, MAX_CELLS = 64, 128 -- the ground is walked in squares this small, at most this many a side

-- The mod options a setup is told apart by: with other values the same build order gives another economy.
local SETUP_OPTIONS = { 'startmetal', 'startenergy', 'multiplier_resourceincome', 'multiplier_buildpower', 'quick_start' }

local function plain(value)
	if type(value) == 'boolean' then
		return value and '1' or '0'
	end
	return tonumber(value) and string.format('%.6g', value) or tostring(value or '')
end

--- The key under which scripts/eco_replay_stats.py files what players reached in games like this one.
--- @param modOptions table Spring.GetModOptions()
function World.setupKey(mapName, modOptions)
	local parts = { mapName }
	for _, name in ipairs(SETUP_OPTIONS) do
		parts[#parts + 1] = plain(modOptions[name])
	end
	local tweaked = false
	for name, value in pairs(modOptions) do
		tweaked = tweaked or (name:find('^tweakdefs%d*$') or name:find('^tweakunits%d*$')) and value ~= '' and true or false
	end
	parts[#parts + 1] = tweaked and 'tweaks' or 'plain'
	return table.concat(parts, '|')
end

local function distance2(ax, az, bx, bz)
	return (ax - bx) * (ax - bx) + (az - bz) * (az - bz)
end

-- The height below which nothing can stand for as long as the plan looks: the sea, or the lava
-- with its tide. A tide that holds longer than the plan counts as it is now; else the higher of
-- now and what comes next. Before the start the game has not published the lava yet: then the
-- mod options tell.
local function floodLevel(game, frame)
	local spring, options = game.spring, game.modOptions or {}
	local level = spring.GetGameRulesParam('lavaLevel')
	if not level then
		local hasTide = options.map_waterislava and options.map_lavatiderhythm == 'enabled'
		return hasTide and math.max(0, tonumber(options.map_lavahighlevel) or 0, tonumber(options.map_lavalowlevel) or 0) or 0
	end
	if level < NO_LAVA then
		return 0
	end
	local holdEnd = spring.GetGameRulesParam('lavaHoldEnd') or 0
	if holdEnd > 0 and (holdEnd - frame) / GAME_SPEED > (game.horizon or 0) then
		return math.max(0, level)
	end
	return math.max(0, level, spring.GetGameRulesParam('lavaTarget') or level)
end

-- Which ground a builder that walks reaches from the base without going below the flood level.
-- The map is walked square by square, each as high as its middle; cliffs are not seen.
-- Returns a function (x, z) -> true for a place on or next to a reached square.
local function reachFrom(game, base, level)
	local spring, size = game.spring, game.mapSize
	if not size then
		return function()
			return true
		end
	end
	local cell = math.max(MIN_CELL, math.ceil(math.max(size.x, size.z) / MAX_CELLS))
	local columns, rows = math.ceil(size.x / cell), math.ceil(size.z / cell)
	local first = math.floor(base.z / cell) * columns + math.floor(base.x / cell)
	local key = level .. ':' .. first
	local reached = game.cache and game.cache[key]
	if not reached then
		reached = { [first] = true }
		local queue, head = { first }, 1
		local function visit(column, row)
			local at = row * columns + column
			if column >= 0 and column < columns and row >= 0 and row < rows and reached[at] == nil then
				reached[at] = spring.GetGroundHeight((column + 0.5) * cell, (row + 0.5) * cell) > level
				if reached[at] then
					queue[#queue + 1] = at
				end
			end
		end
		while queue[head] do
			local column, row = queue[head] % columns, math.floor(queue[head] / columns)
			head = head + 1
			visit(column + 1, row)
			visit(column - 1, row)
			visit(column, row + 1)
			visit(column, row - 1)
		end
		if game.cache then
			game.cache[key] = reached
		end
	end
	return function(x, z)
		local column, row = math.floor(x / cell), math.floor(z / cell)
		local at = row * columns + column
		return reached[at] or reached[at + 1] or reached[at - 1] or reached[at + columns] or reached[at - columns] or false
	end
end

-- The sites nearer to this team's start than to any teammate's, the nearest first, without those
-- another team has built on, those under the sea or the lava, and those a walking builder cannot
-- get to.
local function sitesOf(game, teamID, base, frame)
	local spring = game.spring
	local level = floodLevel(game, frame)
	local isReached = reachFrom(game, base, level)
	local starts = {}
	for _, allyID in ipairs(spring.GetTeamList(spring.GetMyAllyTeamID())) do
		local x, _, z = spring.GetTeamStartPosition(allyID)
		if allyID ~= teamID and x and x > 0 then
			starts[#starts + 1] = { x = x, z = z }
		end
	end
	local sites = {}
	local function add(spots, kind)
		for _, spot in ipairs(spots or {}) do
			local away = distance2(spot.x, spot.z, base.x, base.z)
			local mine = spring.GetGroundHeight(spot.x, spot.z) > level and isReached(spot.x, spot.z)
			for _, start in ipairs(starts) do
				mine = mine and away <= distance2(spot.x, spot.z, start.x, start.z)
			end
			for _, unitID in ipairs(mine and spring.GetUnitsInCylinder(spot.x, spot.z, SITE_REACH) or {}) do
				local unitDef = game.unitDefs[spring.GetUnitDefID(unitID)]
				local onSite = unitDef and (kind == 'metal' and (unitDef.extractsMetal or 0) > 0 or kind == 'geo' and unitDef.needGeo)
				mine = mine and not (onSite and spring.GetUnitTeam(unitID) ~= teamID)
			end
			if mine then
				sites[#sites + 1] = { kind = kind, x = spot.x, z = spot.z, worth = kind == 'metal' and spot.worth or 1, level = 0, away = away }
			end
		end
	end
	add(game.metalSpots, 'metal')
	add(game.geoSpots, 'geo')
	table.sort(sites, function(a, b)
		return a.away < b.away
	end)
	for i = #sites, MAX_SITES + 1, -1 do
		sites[i] = nil
	end
	return sites
end

local function siteAt(sites, kind, x, z)
	for i, site in ipairs(sites) do
		if site.kind == kind and distance2(site.x, site.z, x, z) <= SITE_REACH * SITE_REACH then
			return i
		end
	end
end

-- The construction turret the game puts next to a start unit, when the game is set up to; nil
-- else. It helps with all that is built in its long reach, like any construction turret: the
-- guard order the game gives it at first is not all it does.
local function padOf(game, startUnit)
	local enabled = (game.modOptions or {}).commanderbuildersenabled
	local pad = (game.unitDefs[startUnit].customParams or {}).spawnpad_unit
	local padDef = (enabled == 'enabled' or enabled == 'pve_only' and game.isPvE) and pad and (game.unitDefNames or {})[pad]
	return padDef and padDef.id or nil
end

-- The game's quick start as it stands: its budget until the game has spent it, and the first
-- factory's discount while no factory has taken it. nil in a game without it.
local function quickStart(game, teamID, frame)
	local spring, mode = game.spring, (game.modOptions or {}).quick_start
	local budget = spring.GetGameRulesParam('quickStartBudgetBase')
	if not budget then
		return nil
	end
	local discount = mode ~= 'enabled' and not spring.GetTeamRulesParam(teamID, 'quickStartFactoryDiscountUsed')
		and spring.GetGameRulesParam('quickStartFactoryDiscountAmount') or 0
	return {
		budget = frame <= QUICK_START_FRAMES and mode ~= 'factory_discount_only' and budget or 0,
		range = game.quickRange or 0,
		discount = discount < math.huge and discount or 0,
	}
end

--- @param game table { spring = Spring, unitDefs = UnitDefs, unitDefNames = UnitDefNames,
---   metalSpots, geoSpots = lists of { x, z, worth }, modOptions = Spring.GetModOptions(), isPvE,
---   mapSize = { x, z } in elmos, horizon = seconds the plan looks ahead,
---   quickRange = elmos from the start within which quick start builds, cache = a table the caller
---   keeps for the game }
--- @param catalogFor function (roots) -> Catalog.new result for these def ids
--- @return table|nil The start of Economy.new, with `catalog` and `unitIDs = { [builder key] = unitID }`;
---   nil while the team has no start position
function World.start(game, catalogFor)
	local spring = game.spring
	local teamID = spring.GetMyTeamID()
	local frame = spring.GetGameFrame()
	local baseX, _, baseZ = spring.GetTeamStartPosition(teamID)
	local startUnit = tonumber(spring.GetTeamRulesParam(teamID, 'startUnit'))
	if not baseX or baseX <= 0 or frame < 1 and not game.unitDefs[startUnit] then
		return nil
	end
	local metal, metalStorage = spring.GetTeamResources(teamID, 'metal')
	local energy, energyStorage = spring.GetTeamResources(teamID, 'energy')
	local start = {
		-- The start unit stands paralyzed through the first seconds.
		time = math.max(frame / GAME_SPEED, WAKE_SECONDS),
		metal = metal, energy = energy, metalStorage = metalStorage, energyStorage = energyStorage,
		base = { x = baseX, z = baseZ },
		units = {}, jobs = {}, unitIDs = {},
		rules = {
			incomeMultiplier = select(7, spring.GetTeamInfo(teamID, false)),
			conversionLevel = spring.GetTeamRulesParam(teamID, 'mmLevel'),
		},
	}
	start.sites = sitesOf(game, teamID, start.base, frame)
	start.quick = quickStart(game, teamID, frame)
	local hasBudget = start.quick ~= nil and start.quick.budget > 0
	if hasBudget then -- the budget is paid for out of the stock when the game spends it
		start.metal = math.max(0, metal - (spring.GetGameRulesParam('quickStartMetalDeduction') or 0))
		start.energy = math.max(0, energy - QUICK_START_ENERGY)
	end

	-- The oldest unit first, so a builder keeps its number from one reading to the next. Before
	-- the start there is none yet: the start unit will stand on the start position.
	local unitIDs = frame >= 1 and spring.GetTeamUnits(teamID) or {}
	table.sort(unitIDs)
	local roots, known, building, jobOf = {}, {}, {}, {}
	for _, unitID in ipairs(unitIDs) do
		local defID = spring.GetUnitDefID(unitID)
		local _, _, _, _, progress = spring.GetUnitHealth(unitID)
		building[unitID] = progress and progress < 1 and progress or nil
		if not building[unitID] and not known[defID] and (game.unitDefs[defID].buildSpeed or 0) > 0 then
			known[defID] = true
			roots[#roots + 1] = defID
		end
	end
	if frame < 1 then
		roots[1] = startUnit
	end
	-- The start unit's turret comes a few seconds into the game.
	local pad = frame <= PAD_FRAMES and game.unitDefs[startUnit] and padOf(game, startUnit)
	pad = pad and not known[pad] and pad or nil
	roots[#roots + 1] = pad
	local catalog = catalogFor(roots)
	start.catalog = catalog
	for _, unitID in ipairs(unitIDs) do
		local option = catalog.options[spring.GetUnitDefID(unitID)]
		if option and building[unitID] then
			local x, _, z = spring.GetUnitPosition(unitID)
			start.jobs[#start.jobs + 1] = { def = option.id, x = x, z = z, progress = building[unitID], site = option.site and siteAt(start.sites, option.site, x, z) }
			jobOf[unitID] = #start.jobs
		end
	end
	local born = {}
	for _, unitID in ipairs(unitIDs) do
		local option = catalog.options[spring.GetUnitDefID(unitID)]
		if option and not building[unitID] then
			local x, _, z = spring.GetUnitPosition(unitID)
			start.units[#start.units + 1] = {
				def = option.id, x = x, z = z,
				site = option.site and siteAt(start.sites, option.site, x, z),
				job = option.buildPower > 0 and jobOf[spring.GetUnitIsBuilding(unitID)] or nil,
				quick = hasBudget and option.id == startUnit or nil,
			}
			if option.buildPower > 0 then
				born[option.id] = (born[option.id] or 0) + 1
				start.unitIDs[option.name .. '#' .. born[option.id]] = unitID
			end
		end
	end
	if frame < 1 then
		start.units[1] = { def = startUnit, x = baseX, z = baseZ, quick = hasBudget or nil }
	end
	start.units[#start.units + 1] = pad and { def = pad, x = baseX, z = baseZ } or nil
	return start
end

return World
