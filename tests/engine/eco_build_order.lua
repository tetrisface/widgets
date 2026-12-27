-- luacheck: globals Test Spring VFS Game CMD UnitDefs UnitDefNames WG debug type
-- The real engine as the judge of an Eco Build Orders plan. BAR's test runner runs this file:
-- tests/engine/run_eco_build_order.ps1 puts it in LuaUI/Tests and starts the engine without
-- graphics. The plan is searched in the game itself, from the real unit defs, metal spots and
-- stock; then team 0 follows it like a player would, order by order. Every 15 seconds one line
-- goes to the log, marked ECO_ORDER, with what the engine has and what the model said it would.

local config = VFS.Include('LuaUI/eco_build_order_config.lua', nil, VFS.RAW)

local GAME_SPEED = 30
local POLL_FRAMES = 15
local SAMPLE_SECONDS = 15
local ORDER_FRAMES = 45 -- an order takes a few frames to arrive; a builder is not asked again before
local SPOT_CLEARANCE = 120 -- elmos a base building keeps from a metal spot
local LANE = 48 -- elmos between two base buildings: a builder passes
local BASE_CLEAR = 96 -- elmos around the builder without a building
local BASE_RADIUS = 1000 -- elmos from the start within which a builder builds where it stands
local LAVA_MARGIN = 20 -- elmos a base building stands above the lava
local QUICK_START_FRAMES = 61 -- the game spends the quick start budget a little after this frame

-- The modules get an environment with what they use. The runner's own has no setmetatable, and
-- the debug library's returns no table.
local env = {
	math = math, table = table, string = string, pairs = pairs, ipairs = ipairs, select = select, type = type,
	tonumber = tonumber, tostring = tostring,
	setmetatable = function(object, metatable)
		debug.setmetatable(object, metatable)
		return object
	end,
}
env.include = function(path)
	return VFS.Include('LuaUI/' .. path, env, VFS.RAW)
end
local INCLUDE = 'Widgets/gui_eco_build_orders/include/'
local Catalog = env.include(INCLUDE .. 'catalog.lua')
local Economy = env.include(INCLUDE .. 'economy.lua')
local Planner = env.include(INCLUDE .. 'planner.lua')
local World = env.include(INCLUDE .. 'world.lua')

local TEAM = 0

local function skip()
	return Spring.GetGameFrame() <= 0
end

local function metalSpots()
	local finder = WG and WG['resource_spot_finder']
	if finder and finder.metalSpotsList then
		return finder.metalSpotsList
	end
	local spots = {}
	for i = 1, Spring.GetGameRulesParam('mex_count') or 0 do
		spots[i] = { x = Spring.GetGameRulesParam('mex_x' .. i), z = Spring.GetGameRulesParam('mex_z' .. i), worth = Spring.GetGameRulesParam('mex_metal' .. i) }
	end
	return spots
end

local function averageWind()
	return VFS.Include('common/wind_functions.lua').getAverageWind()
end

local function isFree(placed, x, z, half)
	for _, other in ipairs(placed) do
		if math.abs(other.x - x) < other.half + half + LANE and math.abs(other.z - z) < other.half + half + LANE then
			return false
		end
	end
	return true
end

-- A free place for a building: the nearest on rings around the builder, as a player puts it, or
-- around the base when the builder is far out. The middle of the rings, where the builder stands,
-- a lane around every building and the ground in front of a factory stay free, or the builders
-- wall themselves in. Away from the metal spots.
local function basePlace(option, base, spots, placed, unitID)
	local ux, _, uz = Spring.GetUnitPosition(unitID)
	if (ux - base.x) ^ 2 + (uz - base.z) ^ 2 <= BASE_RADIUS ^ 2 then
		base = { x = ux, z = uz }
	end
	local defID = option.id
	local unitDef = UnitDefs[defID]
	local half = math.max(unitDef.xsize, unitDef.zsize) * 4
	local step = 2 * half + LANE
	for ring = 0, 40 do
		local radius = BASE_CLEAR + half + ring * step
		local count = math.floor(2 * math.pi * radius / step)
		for i = 0, count - 1 do
			local angle = 2 * math.pi * i / count
			local x, z = base.x + math.cos(angle) * radius, base.z + math.sin(angle) * radius
			local bx, by, bz = Spring.Pos2BuildPos(defID, x, Spring.GetGroundHeight(x, z), z)
			local clear = isFree(placed, bx, bz, half)
			for _, spot in ipairs(clear and spots or {}) do
				clear = clear and (math.abs(spot.x - bx) > SPOT_CLEARANCE or math.abs(spot.z - bz) > SPOT_CLEARANCE)
			end
			-- 2 is free ground, also with a tree or rock on it that the builder reclaims first, as
			-- for a player. The engine knows no lava: ground near its level is left out by height.
			local blocking = Spring.TestBuildOrder(defID, bx, by, bz, 0)
			if clear and blocking == 2 and by > (Spring.GetGameRulesParam('lavaLevel') or 0) + LAVA_MARGIN then
				placed[#placed + 1] = { x = bx, z = bz, half = half }
				if option.factory then -- it faces south: what it makes leaves that way
					placed[#placed + 1] = { x = bx, z = bz + 2 * half + LANE, half = half }
				end
				return bx, by, bz
			end
		end
	end
end

-- The free site nearest to the builder.
local function sitePlace(sites, taken, kind, unitID)
	local ux, _, uz = Spring.GetUnitPosition(unitID)
	local best, bestAway
	for i, site in ipairs(sites) do
		local away = (site.x - ux) ^ 2 + (site.z - uz) ^ 2
		if site.kind == kind and not taken[i] and (not bestAway or away < bestAway) then
			best, bestAway = i, away
		end
	end
	if best then
		taken[best] = true
		return sites[best].x, Spring.GetGroundHeight(sites[best].x, sites[best].z), sites[best].z
	end
end

-- The unit under construction that has most left to do.
local function jobToHelp()
	local best, bestLeft
	for _, unitID in ipairs(Spring.GetTeamUnits(TEAM)) do
		local _, _, _, _, progress = Spring.GetUnitHealth(unitID)
		if progress and progress < 1 then
			local left = (1 - progress) * UnitDefs[Spring.GetUnitDefID(unitID)].buildTime
			if not bestLeft or left > bestLeft then
				best, bestLeft = unitID, left
			end
		end
	end
	return best
end

-- Ready for its next order: none of the orders this test gives is left. The game's widgets give
-- an idle builder a guard order on its factory at once, so its queue is never empty.
local function isIdle(unitID, option)
	if option.factory then
		return #(Spring.GetFactoryCommands(unitID, 1) or {}) == 0
	end
	for _, command in ipairs(Spring.GetUnitCommands(unitID, 8) or {}) do
		if (command.id < 0 or command.id == CMD.REPAIR) and not command.options.internal then
			return false
		end
	end
	return true
end

local function statistics()
	local count = Spring.GetTeamStatsHistory(TEAM)
	return Spring.GetTeamStatsHistory(TEAM, count)[1]
end

local function test()
	-- With a quick start budget the plan is made in the first two seconds of the game, before the
	-- game spends the budget. Else it is made once the start unit, paralyzed for three seconds, can
	-- act. The game stands still while the plan is searched: the server counts frames on while a
	-- client is busy, and orders given after a long search would come seconds late.
	local hasBudget = (Spring.GetGameRulesParam('quickStartBudgetBase') or 0) > 0 and Spring.GetGameFrame() < QUICK_START_FRAMES - 20
	Spring.SendCommands('setmaxspeed ' .. config.speed, 'setspeed ' .. (hasBudget and 1 or config.speed))
	if not hasBudget then
		Test.waitFrames(4 * GAME_SPEED)
	end
	Spring.SendCommands('pause 1')

	local world = { wind = averageWind(), tidal = Game.tidal, hasWater = false }
	local start = World.start({
		spring = Spring, unitDefs = UnitDefs, unitDefNames = UnitDefNames, metalSpots = metalSpots(),
		modOptions = Spring.GetModOptions(), mapSize = { x = Game.mapSizeX, z = Game.mapSizeZ }, horizon = config.horizon,
		cache = {},
	}, function(roots)
		return Catalog.new(UnitDefs, world, roots)
	end)
	local catalog = start.catalog
	local economy = Economy.new(catalog, start)
	-- What the game's setup made of the start: quick start builds, the commander's turret, the stock.
	local owned = {}
	for _, builder in ipairs(economy.builders) do
		owned[#owned + 1] = builder.key .. ' with ' .. #economy:choices(builder) .. ' choices'
	end
	Spring.Echo(string.format('ECO_ORDER setup map=%s lava=%s stock=%.0f/%.0f storage=%.0f/%.0f income=%.1f/%.0f options=%d builders=%s',
		Game.mapName, tostring(Spring.GetGameRulesParam('lavaLevel')), economy.metal, economy.energy, economy.metalStorage, economy.energyStorage,
		economy.metalIncome, economy.energyIncome, #catalog.ids, table.concat(owned, ', ')))
	local counted = {}
	for defID, count in pairs(economy.counts) do
		counted[#counted + 1] = catalog.options[defID].name .. ' x' .. count
	end
	table.sort(counted)
	Spring.Echo('ECO_ORDER setup owned ' .. table.concat(counted, ', '))
	-- Searched as far as the widget searches before the start, so the plan judged is one it shows.
	-- In one call: a paused engine does not wake a test that waits. The engine collects Lua's
	-- garbage between calls only, so the plays must stay few enough for its 1.6 GB (a play makes
	-- some 15 KB); its watchdog only warns about a call that takes a minute.
	local searchStart = Spring.GetTimer()
	local plan = Planner.search(economy, { horizon = config.horizon, plays = config.plays, walks = config.walks })
	local searchSeconds = Spring.DiffTimers(Spring.GetTimer(), searchStart)
	local untilTime = start.time + config.horizon
	Spring.Echo(string.format('ECO_ORDER plan start=%.1f horizon=%d wind=%.1f sites=%d plays=%d search_seconds=%.0f model_income=%.2f model_produced=%.0f',
		start.time, config.horizon, world.wind, #start.sites, plan.plays, searchSeconds, plan.income, plan.economy.produced))
	for _, step in ipairs(Planner.steps(plan)) do
		if step.def then
			Spring.Echo(string.format('ECO_ORDER step t=%d %s %s%s done=%s', step.time, step.builder, step.assists and 'help ' or '', catalog.options[step.def].name, step.finished and math.floor(step.finished) or '-'))
		end
	end

	local keys, born, at, busyUntil = {}, {}, {}, {} -- per unit id: its key; per key: next order, frame
	local taken, placed = {}, {}
	local producedAtStart = statistics().metalProduced
	local nextSample = start.time

	--- @param queued boolean Behind the orders the unit has, as with the shift key
	local function order(unitID, key, option, frame, queued)
		local queue = plan.queues[key] or {}
		local token = queue[(at[key] or 0) + 1]
		if token == nil then
			return
		end
		local options = queued and { 'shift' } or 0
		at[key] = (at[key] or 0) + 1
		busyUntil[key] = frame + ORDER_FRAMES
		if token == Economy.WAIT then
			busyUntil[key] = frame + economy.rules.waitSeconds * GAME_SPEED
		elseif token == Economy.ASSIST then
			local target = jobToHelp()
			if target then
				Spring.GiveOrderToUnit(unitID, CMD.REPAIR, { target }, 0)
			end
		elseif option.factory then
			Spring.GiveOrderToUnit(unitID, -token, {}, 0)
		else
			local built = catalog.options[token]
			local x, y, z
			if built.site then
				x, y, z = sitePlace(start.sites, taken, built.site, unitID)
			else
				x, y, z = basePlace(built, start.base, start.sites, placed, unitID)
			end
			if x then
				Spring.GiveOrderToUnit(unitID, -token, { x, y, z, 0 }, options)
				if config.trace then
					local ux, _, uz = Spring.GetUnitPosition(unitID)
					Spring.Echo(string.format('ECO_ORDER order t=%d %s %s at %d,%d from %d,%d', frame / GAME_SPEED, key, built.name, x, z, ux, uz))
				end
			else
				Spring.Echo('ECO_ORDER no place for ' .. built.name)
			end
		end
	end

	-- Quick start builds what the start unit has in its queue a little after frame 61: it gets all
	-- the orders the plan has quick start pay for, one behind the other.
	if hasBudget then
		local given = 0
		for _, entry in ipairs(plan.log) do
			local unitID = start.unitIDs[entry.builder]
			if entry.quick and unitID then
				order(unitID, entry.builder, catalog.options[Spring.GetUnitDefID(unitID)], Spring.GetGameFrame(), given > 0)
				keys[unitID] = entry.builder
				born[Spring.GetUnitDefID(unitID)] = 1
				given = given + 1
			end
		end
		Spring.Echo(string.format('ECO_ORDER quick start: %d orders given at frame %d', given, Spring.GetGameFrame()))
		Spring.SendCommands('pause 0')
		Test.waitFrames(QUICK_START_FRAMES + 3 * GAME_SPEED - Spring.GetGameFrame())
		-- What quick start made of the orders: the units that stand, and what is left in the queues.
		local stands, left = {}, {}
		for _, unitID in ipairs(Spring.GetTeamUnits(TEAM)) do
			local name = UnitDefs[Spring.GetUnitDefID(unitID)].name
			local _, _, _, _, progress = Spring.GetUnitHealth(unitID)
			stands[#stands + 1] = progress < 1 and string.format('%s:%.2f', name, progress) or name
			for _, command in ipairs(keys[unitID] and Spring.GetUnitCommands(unitID, 30) or {}) do
				left[#left + 1] = command.id < 0 and UnitDefs[-command.id].name or tostring(command.id)
			end
		end
		table.sort(stands)
		Spring.Echo(string.format('ECO_ORDER quick start: at frame %d stock %.0f/%.0f, stands: %s; left in the queue: %s', Spring.GetGameFrame(),
			Spring.GetTeamResources(TEAM, 'metal'), Spring.GetTeamResources(TEAM, 'energy'), table.concat(stands, ' '), table.concat(left, ' ')))
		Spring.SendCommands('setspeed ' .. config.speed)
	else
		Spring.SendCommands('pause 0')
	end

	while Spring.GetGameFrame() / GAME_SPEED < untilTime do
		local frame = Spring.GetGameFrame()
		local unitIDs = Spring.GetTeamUnits(TEAM)
		table.sort(unitIDs)
		for _, unitID in ipairs(unitIDs) do
			local option = catalog.options[Spring.GetUnitDefID(unitID)]
			local _, _, _, _, progress = Spring.GetUnitHealth(unitID)
			if option and option.buildPower > 0 and progress == 1 then
				if not keys[unitID] then
					born[option.id] = (born[option.id] or 0) + 1
					keys[unitID] = option.name .. '#' .. born[option.id]
					-- A construction turret helps with all in its reach once it has an order to.
					if not option.speed and not option.factory then
						local x, y, z = Spring.GetUnitPosition(unitID)
						Spring.GiveOrderToUnit(unitID, CMD.FIGHT, { x + 32, y, z }, 0)
					end
				end
				local key = keys[unitID]
				if (option.speed or option.factory) and frame >= (busyUntil[key] or 0) and isIdle(unitID, option) then
					order(unitID, key, option, frame)
				end
			end
		end
		local time = frame / GAME_SPEED
		if time >= nextSample then
			nextSample = nextSample + SAMPLE_SECONDS
			local model = Planner.play(economy, plan.queues, math.max(time, start.time))
			local metal, _, _, metalIncome = Spring.GetTeamResources(TEAM, 'metal')
			local energy, _, _, energyIncome = Spring.GetTeamResources(TEAM, 'energy')
			Spring.Echo(string.format('ECO_ORDER t=%d engine_m=%.1f model_m=%.1f engine_e=%.0f model_e=%.0f engine_stock=%.0f/%.0f model_stock=%.0f/%.0f engine_produced=%.0f model_produced=%.0f',
				time, metalIncome, model.metalIncome, energyIncome, model.energyIncome, metal, energy, model.metal, model.energy,
				statistics().metalProduced - producedAtStart, model.produced))
			if config.trace then
				local frames, builders = {}, {}
				for _, unitID in ipairs(unitIDs) do
					local name = UnitDefs[Spring.GetUnitDefID(unitID)].name
					local _, _, _, _, progress = Spring.GetUnitHealth(unitID)
					if progress < 1 then
						frames[#frames + 1] = string.format('%s:%.2f', name, progress)
					elseif keys[unitID] then
						local target = Spring.GetUnitIsBuilding(unitID)
						builders[#builders + 1] = string.format('%s cmds=%d %s', keys[unitID], Spring.GetUnitCommandCount(unitID), target and UnitDefs[Spring.GetUnitDefID(target)].name or '-')
					end
				end
				Spring.Echo('ECO_ORDER   frames ' .. table.concat(frames, ' ') .. ' | ' .. table.concat(builders, ', '))
			end
		end
		Test.waitFrames(POLL_FRAMES)
	end

	local counts = {}
	for _, unitID in ipairs(Spring.GetTeamUnits(TEAM)) do
		local option = catalog.options[Spring.GetUnitDefID(unitID)]
		local _, _, _, _, progress = Spring.GetUnitHealth(unitID)
		if option and progress == 1 then
			counts[option.name] = (counts[option.name] or 0) + 1
		end
	end
	local names = {}
	for name in pairs(counts) do
		names[#names + 1] = name
	end
	table.sort(names)
	for _, name in ipairs(names) do
		Spring.Echo(string.format('ECO_ORDER built %s engine=%d model=%d', name, counts[name], plan.economy.counts[catalog.names[name]] or 0))
	end
	Spring.Echo(string.format('ECO_ORDER SUMMARY horizon=%d engine_produced=%.0f model_produced=%.0f', config.horizon, statistics().metalProduced - producedAtStart, plan.economy.produced))
end

return { skip = skip, test = test }
