-- luacheck: globals Test SyncedRun Spring VFS Game CMD widgetHandler UnitDefNames
-- luacheck: no unused (SyncedRun hands the locals of the function that calls it to the synced side)
-- What happens to a commander wreck inside the real engine, for the Commander Wreck Guard widget.
-- BAR's test runner runs this file: tests/engine/run_commander_wreck_guard.ps1 puts it in
-- LuaUI/Tests and starts the engine without graphics, with the widget or without it. One line per
-- scene goes to the log, marked WRECK_GUARD.

local SYNCED_FRAMES = 900
local SCENE_FRAMES = 1800
local WRECK = Game.maxUnits

local function skip()
	return Spring.GetGameFrame() <= 0
end

local function clearMap()
	SyncedRun(function()
		for _, unitID in ipairs(Spring.GetAllUnits()) do Spring.DestroyUnit(unitID, false, true, nil, false) end
		for _, featureID in ipairs(Spring.GetAllFeatures()) do Spring.DestroyFeature(featureID) end
		Spring.SetTeamResource(0, 'ms', 1000000)
		Spring.SetTeamResource(0, 'es', 1000000)
		Spring.SetTeamResource(0, 'm', 100000)
		Spring.SetTeamResource(0, 'e', 1000000)
	end, SYNCED_FRAMES)
	Test.waitFrames(30)
end

--- Puts units and wrecks around the middle of the map: { name, dx, dz } each.
--- Returns the unit IDs and the feature IDs in the same order.
local function place(units, wrecks)
	local made = SyncedRun(function(locals)
		local made = { units = {}, wrecks = {} }
		local centerX, centerZ = Game.mapSizeX / 2, Game.mapSizeZ / 2
		for i, item in ipairs(locals.wrecks) do
			local x, z = centerX + item[2], centerZ + item[3]
			local featureID = Spring.CreateFeature(item[1] .. '_dead', x, Spring.GetGroundHeight(x, z), z, 0, 0)
			Spring.SetFeatureResurrect(featureID, item[1], 0)
			made.wrecks[i] = featureID
		end
		for i, item in ipairs(locals.units) do
			local x, z = centerX + item[2], centerZ + item[3]
			made.units[i] = Spring.CreateUnit(item[1], x, Spring.GetGroundHeight(x, z), z, 0, 0, item[4] or false)
		end
		return made
	end, SYNCED_FRAMES)
	return made.units, made.wrecks
end

--- The share of a wreck that is left: 0 when it is gone.
local function left(featureID)
	return Spring.ValidFeatureID(featureID) and select(5, Spring.GetFeatureResources(featureID)) or 0
end

local function report(scene, text)
	Spring.Echo(string.format('WRECK_GUARD scene=%s guard=%d %s', scene, widgetHandler:FindWidget('Commander Wreck Guard') and 1 or 0, text))
end

local function ring(name, count, radius)
	local units = {}
	for i = 1, count do
		local angle = i / count * 2 * math.pi
		units[i] = { name, math.cos(angle) * radius, math.sin(angle) * radius }
	end
	return units
end

local function area(radius)
	local x, z = Game.mapSizeX / 2, Game.mapSizeZ / 2
	return { x, Spring.GetGroundHeight(x, z), z, radius }
end

local scenes = {}

--- Turrets with nothing to do but the game's standing FIGHT order.
function scenes.turrets()
	local _, wrecks = place(ring('armnanotc', 10, 250), { { 'armcom', 0, 0 }, { 'armstump', 100, 0 }, { 'armstump', -100, 0 } })
	Test.waitFrames(SCENE_FRAMES)
	report('turrets', string.format('commander=%.3f others=%.3f', left(wrecks[1]), left(wrecks[2]) + left(wrecks[3])))
end

--- The commander dies next to turrets that stand there already.
function scenes.fresh_wreck()
	place(ring('armnanotc', 10, 250), {})
	Test.waitFrames(120)
	local _, wrecks = place({}, { { 'armcom', 0, 0 } })
	Test.waitFrames(SCENE_FRAMES)
	report('fresh_wreck', string.format('commander=%.3f', left(wrecks[1])))
end

--- A construction bot starts one building after another next to the wreck. Alone it needs about
--- 3000 frames for each. The share of the wreck that is left is read before the first and after each.
function scenes.construction()
	local builders = ring('armnanotc', 10, 250)
	builders[11] = { 'armck', 0, 200 }
	local units, wrecks = place(builders, { { 'armcom', 0, 0 } })
	Test.waitFrames(120)
	local frames, shares = {}, { string.format('%.3f', left(wrecks[1])) }
	for i, dx in ipairs({ -100, 0, 100 }) do
		local x, z = Game.mapSizeX / 2 + dx, Game.mapSizeZ / 2 + 130
		Spring.GiveOrderToUnit(units[11], -UnitDefNames.armadvsol.id, { x, Spring.GetGroundHeight(x, z), z, 0 }, 0)
		local start, site = Spring.GetGameFrame(), nil
		repeat
			Test.waitFrames(10)
			site = Spring.GetUnitsInCylinder(x, z, 20, 0)[1]
		until site and not Spring.GetUnitIsBeingBuilt(site) or Spring.GetGameFrame() - start > 3600
		frames[i] = Spring.GetGameFrame() - start
		Test.waitFrames(150)
		shares[i + 1] = string.format('%.3f', left(wrecks[1]))
	end
	report('construction', string.format('frames=%s commander=%s', table.concat(frames, ','), table.concat(shares, ',')))
end

--- Resurrection bots with an area reclaim order, as another widget gives it.
function scenes.area()
	local units, wrecks = place(ring('armrectr', 5, 300), { { 'armcom', 0, 0 }, { 'armstump', 120, 0 }, { 'armstump', -120, 0 }, { 'armstump', 0, 120 } })
	Test.waitFrames(30)
	Spring.GiveOrderToUnitArray(units, CMD.REPEAT, { 1 }, 0)
	Spring.GiveOrderToUnitArray(units, CMD.RECLAIM, area(500), 0)
	Test.waitFrames(SCENE_FRAMES)
	local queued = 0
	for _, unitID in ipairs(units) do queued = queued + Spring.GetUnitCommandCount(unitID) end
	report('area', string.format('commander=%.3f others=%.3f queued=%d', left(wrecks[1]), left(wrecks[2]) + left(wrecks[3]) + left(wrecks[4]), queued))
end

--- Construction bots that patrol past the wreck.
function scenes.patrol()
	local units, wrecks = place({ { 'armck', -500, 0 }, { 'armck', -500, 60 } }, { { 'armcom', 0, 0 } })
	local x, z = Game.mapSizeX / 2 + 500, Game.mapSizeZ / 2
	Test.waitFrames(30)
	Spring.GiveOrderToUnitArray(units, CMD.PATROL, { x, Spring.GetGroundHeight(x, z), z }, 0)
	local farthest = -math.huge
	for _ = 1, SCENE_FRAMES / 30 do
		Test.waitFrames(30)
		farthest = math.max(farthest, (Spring.GetUnitPosition(units[1])) - Game.mapSizeX / 2)
	end
	report('patrol', string.format('commander=%.3f farthest=%d', left(wrecks[1]), farthest))
end

--- The player reclaims the wreck on purpose, with Space: the click, then the order it makes.
local function onPurpose(scene, builders)
	local units, wrecks = place(builders, { { 'armcom', 0, 0 } })
	Test.waitFrames(60)
	Spring.SelectUnitArray(units)
	Test.waitFrames(5)
	local target = { WRECK + wrecks[1] }
	local guard = widgetHandler:FindWidget('Commander Wreck Guard')
	if guard then guard:CommandNotify(CMD.RECLAIM, target, { meta = true }) end
	Spring.GiveOrderToUnitArray(units, CMD.INSERT, { 0, CMD.RECLAIM, 0, target[1] }, { 'alt' })
	Test.waitFrames(2 * SCENE_FRAMES)
	report(scene, string.format('commander=%.3f', left(wrecks[1])))
end

function scenes.on_purpose_bots()
	onPurpose('on_purpose_bots', ring('armrectr', 10, 150))
end

function scenes.on_purpose_turrets()
	onPurpose('on_purpose_turrets', ring('armnanotc', 30, 250))
end

--- Gives the first bot an area order and presses a key of Auto Unit Settings with it selected.
local function watchArea(units, cmdID, key)
	Test.waitFrames(30)
	Spring.GiveOrderToUnit(units[1], cmdID, area(600), 0)
	Spring.SelectUnitArray({ units[1] })
	Test.waitUntil(function() return Spring.GetUnitCommandCount(units[1]) > 0 and #Spring.GetSelectedUnits() == 1 end, 300)
	widgetHandler:FindWidget('Auto Unit Settings'):KeyPress(key, { alt = true, ctrl = false, shift = false }, false)
end

--- Alt+E with the commander wreck among others: idle bots get the area again every second.
function scenes.alt_e()
	local units, wrecks = place(ring('armrectr', 5, 200), { { 'armstump', 120, 0 }, { 'armcom', 0, 0 }, { 'armstump', -120, 0 } })
	watchArea(units, CMD.RECLAIM, string.byte('e'))
	Test.waitFrames(SCENE_FRAMES)
	report('alt_e', string.format('commander=%.3f others=%.3f', left(wrecks[2]), left(wrecks[1]) + left(wrecks[3])))
end

--- Alt+R: the bots that were not selected repair too.
function scenes.alt_r()
	local units = place({ { 'armrectr', 0, 300 }, { 'armrectr', 60, 300 }, { 'armsolar', 0, 0 }, { 'armsolar', 200, 0 } }, {})
	SyncedRun(function(locals)
		for i = 3, 4 do Spring.SetUnitHealth(locals.units[i], 50) end
	end, SYNCED_FRAMES)
	watchArea(units, CMD.REPAIR, string.byte('r'))
	local function health(unitID)
		local now, full = Spring.GetUnitHealth(unitID)
		return now / full
	end
	local start, looks, otherWorks = Spring.GetGameFrame(), 0, 0
	repeat
		Test.waitFrames(10)
		looks = looks + 1
		if Spring.GetUnitWorkerTask(units[2]) == CMD.REPAIR then otherWorks = otherWorks + 1 end
	until health(units[3]) + health(units[4]) >= 2 or Spring.GetGameFrame() - start > SCENE_FRAMES
	report('alt_r', string.format('health=%.2f,%.2f frames=%d other_bot_repairs=%d/%d', health(units[3]), health(units[4]), Spring.GetGameFrame() - start, otherWorks, looks))
end

--- Alt+W: the enemy units go in the order of their reclaim time. The radar tower keeps them known.
function scenes.alt_w()
	local builders = ring('armrectr', 5, 200)
	builders[6] = { 'armrad', 0, 400 }
	local units = place(builders, {})
	local names = { 'coradvsol', 'corrad', 'corsolar', 'corwin' }
	local enemies = SyncedRun(function(locals)
		local enemies = {}
		for i, name in ipairs(locals.names) do
			local x, z = Game.mapSizeX / 2 + (i - 2.5) * 150, Game.mapSizeZ / 2
			enemies[i] = Spring.CreateUnit(name, x, Spring.GetGroundHeight(x, z), z, 0, 1)
		end
		return enemies
	end, SYNCED_FRAMES)
	watchArea(units, CMD.REPAIR, string.byte('w'))
	local gone, start = {}, Spring.GetGameFrame()
	repeat
		Test.waitFrames(5)
		for i = 1, #enemies do
			if enemies[i] and not Spring.ValidUnitID(enemies[i]) then
				gone[#gone + 1] = string.format('%s(%d)', names[i], UnitDefNames[names[i]].buildTime)
				enemies[i] = false
			end
		end
	until #gone == #names or Spring.GetGameFrame() - start > SCENE_FRAMES
	report('alt_w', string.format('frames=%d gone=%s', Spring.GetGameFrame() - start, table.concat(gone, ',')))
end

local function test()
	local config = VFS.Include('LuaUI/commander_wreck_guard_config.lua', nil, VFS.RAW)
	Spring.SendCommands('setminspeed ' .. config.speed, 'setmaxspeed ' .. config.speed)
	Test.waitFrames(60)
	for scene in config.scenes:gmatch('[%w_]+') do
		clearMap()
		scenes[scene]()
	end
end

return { skip = skip, test = test, cleanup = clearMap }
