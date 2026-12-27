-- luacheck: globals Test SyncedRun Spring VFS Game CMD widgetHandler
-- luacheck: no unused (SyncedRun hands the locals of the function that calls it to the synced side)
-- Fighter battles inside the real engine, for the Overkill Prevention widget. BAR's test runner
-- runs this file: tests/engine/run_overkill_air.ps1 puts it in LuaUI/Tests and starts the engine
-- without graphics. Two groups of fighters get a Fight order at each other, one battle after
-- another. Team 0 is the player's, so the widget directs its planes when it is loaded; team 1
-- has no player. One line per battle goes to the log, marked OVERKILL_AIR.

local config = VFS.Include('LuaUI/overkill_air_config.lua', nil, VFS.RAW)

local POLL_FRAMES = 6
local MIN_RELOAD_FRAMES = 12
-- Frames a call into synced code may take. The game runs many times faster than real time.
local SYNCED_FRAMES = 900

local function skip()
	return Spring.GetGameFrame() <= 0
end

local function clearMap()
	SyncedRun(function()
		for _, unitID in ipairs(Spring.GetAllUnits()) do
			Spring.DestroyUnit(unitID, false, true, nil, false)
		end
		for _, featureID in ipairs(Spring.GetAllFeatures()) do
			Spring.DestroyFeature(featureID)
		end
	end, SYNCED_FRAMES)
end

--- Puts both groups on the map, each in a disc, and sends them at each other. The teams take
--- turns in being created first and in starting in the west: unit ids set the engine's timing.
--- With config.radar each team has a radar tower near the middle, which covers the whole field.
local function deploy(battle)
	local counts, spread, apart, radar = { [0] = config.count, [1] = config.enemyCount }, config.spread, config.apart, config.radar
	local names = { [0] = config.unit, [1] = config.enemy }
	local seed = config.seed + battle
	-- No tail call: SyncedRun hands the locals of the function that calls it to the synced side.
	local westTeam = SyncedRun(function(locals)
		local state = locals.seed * 7919 % 2147483646 + 1
		local function random()
			state = state * 16807 % 2147483647
			return state / 2147483647
		end
		local centerX, centerZ = Game.mapSizeX / 2, Game.mapSizeZ / 2
		local westTeam = locals.battle % 2
		-- Lava burns a plane below its level, and the groups may start over sea.
		local floor = (Spring.GetGameRulesParam('lavaLevel') or -math.huge) + 100
		local created = { [0] = {}, [1] = {} }
		for i = 1, math.max(locals.counts[0], locals.counts[1]) do
			for turn = 0, 1 do
				local team = (i + turn + math.floor(locals.battle / 2)) % 2
				if i <= locals.counts[team] then
					local side = team == westTeam and -1 or 1
					local angle, away = random() * 2 * math.pi, math.sqrt(random() * locals.counts[team]) * locals.spread
					local x, z = centerX + side * locals.apart / 2 + math.cos(angle) * away, centerZ + math.sin(angle) * away
					local unitID = Spring.CreateUnit(locals.names[team], x, math.max(Spring.GetGroundHeight(x, z), floor), z, side == -1 and 'e' or 'w', team)
					created[team][#created[team] + 1] = unitID
				end
			end
		end
		for team = 0, 1 do
			local side = team == westTeam and -1 or 1
			if locals.radar then
				local x = centerX + side * 300
				Spring.CreateUnit(locals.radar, x, Spring.GetGroundHeight(x, centerZ), centerZ, 's', team)
			end
			local goalX = math.max(200, math.min(Game.mapSizeX - 200, centerX - side * locals.apart * 1.5))
			Spring.GiveOrderToUnitArray(created[team], CMD.FIGHT, { goalX, Spring.GetGroundHeight(goalX, centerZ), centerZ }, 0)
		end
		return westTeam
	end, SYNCED_FRAMES)
	return westTeam
end

--- Every plane on the map: { unitID, team, health as a share, the frame its weapon is ready
--- again }. A plane that was shot down has no health left while it falls: its share is 0.
local function census()
	local planes = SyncedRun(function()
		local planes = {}
		for team = 0, 1 do
			for _, unitID in ipairs(Spring.GetTeamUnits(team)) do
				local ready = Spring.GetUnitWeaponState(unitID, 1, 'reloadFrame')
				if ready then
					local now, full = Spring.GetUnitHealth(unitID)
					planes[#planes + 1] = { unitID, team, now > 0 and now / full or 0, ready }
				end
			end
		end
		return planes
	end, SYNCED_FRAMES)
	return planes
end

--- One battle. `planes` and `health` are of the planes still flying, health as a number of
--- whole planes. A shot moves the frame a weapon is ready again on by its reload time, which
--- is how shots are counted: a look has to come more often than a weapon reloads.
local function fight(battle, directed)
	clearMap()
	local westTeam = deploy(battle)
	local start = Spring.GetGameFrame()
	local timeline, readyFrame, shots = {}, {}, { [0] = 0, [1] = 0 }
	local planes, health
	repeat
		Test.waitFrames(POLL_FRAMES)
		planes, health = { [0] = 0, [1] = 0 }, { [0] = 0, [1] = 0 }
		for _, plane in ipairs(census()) do
			local unitID, team, share, ready = plane[1], plane[2], plane[3], plane[4]
			if share > 0 then
				planes[team], health[team] = planes[team] + 1, health[team] + share
				if readyFrame[unitID] and ready - readyFrame[unitID] >= MIN_RELOAD_FRAMES then
					shots[team] = shots[team] + 1
				end
				readyFrame[unitID] = ready
			end
		end
		timeline[#timeline + 1] = planes[0] .. ':' .. planes[1]
	until planes[0] == 0 or planes[1] == 0 or Spring.GetGameFrame() - start > config.maxFrames
	Spring.Echo(string.format('OVERKILL_AIR battle=%d directed=%d unit=%s x%d enemy=%s x%d west=%d planes0=%d planes1=%d health0=%.2f health1=%.2f shots0=%d shots1=%d frames=%d timeline=%s',
		battle, directed and 1 or 0, config.unit, config.count, config.enemy, config.enemyCount, westTeam, planes[0], planes[1], health[0], health[1],
		shots[0], shots[1], Spring.GetGameFrame() - start, table.concat(timeline, ' ')))
end

--- Frames an order of the player needs to reach its unit. An order takes a fixed real time, so
--- this grows with the game speed: the speed sets how late the widget's orders are.
local function orderLatency()
	clearMap()
	local name = config.unit
	local unitID = SyncedRun(function(locals)
		local x, z = Game.mapSizeX / 2, Game.mapSizeZ / 2
		return Spring.CreateUnit(locals.name, x, Spring.GetGroundHeight(x, z), z, 's', 0)
	end, SYNCED_FRAMES)
	Test.waitFrames(30)
	local sent = Spring.GetGameFrame()
	Spring.GiveOrderToUnit(unitID, CMD.MOVE, { 500, 0, 500 }, 0)
	Test.waitUntil(function() return Spring.GetUnitCommandCount(unitID) > 0 end, SYNCED_FRAMES)
	return Spring.GetGameFrame() - sent
end

local function test()
	local directed = widgetHandler:FindWidget('Overkill Prevention') ~= nil
	Spring.SendCommands('setminspeed ' .. config.speed, 'setmaxspeed ' .. config.speed)
	Test.waitFrames(60)
	Spring.Echo(string.format('OVERKILL_AIR speed=%s orderLatencyFrames=%d', config.speed, orderLatency()))
	for battle = 1, config.battles do
		fight(battle, directed)
	end
end

return { skip = skip, test = test, cleanup = clearMap }
