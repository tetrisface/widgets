function widget:GetInfo()
	return {
		desc = '',
		author = 'tetrisface',
		version = '',
		date = 'May, 2024',
		name = 'Auto Unit Settings',
		license = '',
		layer = -99990,
		enabled = true
	}
end

VFS.Include('LuaUI/Widgets/helpers.lua')
VFS.Include('luaui/Headers/keysym.h.lua')

local antis = {
	[UnitDefNames['armamd'].id] = true,
	[UnitDefNames['armscab'].id] = true,
	[UnitDefNames['corfmd'].id] = true,
	[UnitDefNames['cormabm'].id] = true
}
if UnitDefNames['legabm'] then
	antis[UnitDefNames['legabm'].id] = true
end
local lraa = {
	[UnitDefNames['corscreamer'].id] = true,
	[UnitDefNames['armmercury'].id] = true
}
local assistDrones = {
	[UnitDefNames['armassistdrone'].id] = true,
	[UnitDefNames['corassistdrone'].id] = true,
	[UnitDefNames['legassistdrone'].id] = true
}

local cmdFly = 145

local myTeamId = Spring.GetMyTeamID()
local isFactoryDefIds = {}
local reclaimerDefIds = {}
local resurrectorDefIds = {}
local areaReclaimParams = {}
local waitReclaimUnits = {}

-- Area watches: every idle unit of a type works on an area, also the units made later.
local WATCH_FRAMES = 15
local MAX_ENEMIES = 5 -- queued at once; the order of the rest may have changed by then
local watchByDef = {} -- unitDefID -> {kind = 'repair' or 'reclaim_enemies', area = {x, y, z, radius}}
local newUnits = {} -- of a watched type: these start at once, whatever their factory ordered

-- Command recording feature
local CMD_TYPE_RECORD = 28344
local CMD_TYPE_RECORD_DESCRIPTION = {
	id = CMD_TYPE_RECORD,
	type = (CMDTYPE or {ICON_MODE = 5}).ICON_MODE,
	name = 'Type Record',
	cursor = nil,
	action = 'type_record',
	params = {0, 'type_record_off', 'type_record_on'}
}

local RECORDING_ENABLED = {} -- [unitDefID] = true/false
local RECORDED_COMMANDS = {} -- [unitDefID] = {sequence of commands}
local PENDING_APPLICATIONS = {} -- [unitID] = {frame, unitDefID} for delayed application

-- Apply recorded commands to a unit
local function applyRecordedCommands(unitID, unitDefID)
	if not Spring.ValidUnitID(unitID) then
		return
	end
	
	local recorded = RECORDED_COMMANDS[unitDefID]
	if not recorded or #recorded == 0 then
		return
	end
	
	-- Build command array: STOP first, then recorded commands
	local cmdArray = {{CMD.STOP, {}, {}}}
	for i = 1, #recorded do
		local cmd = recorded[i]
		-- Convert options table to options array format
		local options = {}
		if cmd.options then
			if cmd.options.alt then
				table.insert(options, 'alt')
			end
			if cmd.options.ctrl then
				table.insert(options, 'ctrl')
			end
			if cmd.options.shift then
				table.insert(options, 'shift')
			end
			if cmd.options.right then
				table.insert(options, 'right')
			end
		end
		table.insert(cmdArray, {cmd.id, cmd.params or {}, options})
	end
	
	Spring.GiveOrderArrayToUnit(unitID, cmdArray)
end

local function isFriendlyFiringDef(def)
	return not (def.name == 'armthor' or def.name == 'armassimilator' or def.name:find 'corkarganeth' or
		def.name:find 'legpede' or
		def.name:find 'legkeres')
end

local function isT3AirAide(def)
	return def.name:find 't3airaide'
end

local explicitReclaimerUnitNames = {
	overcom = true,
	overcom_scav = true
}

local function isReclaimerUnit(def)
	if explicitReclaimerUnitNames[def.name] then
		return true
	end

	local hasReclaimerCapability = def.canResurrect or def.canReclaim
	if not hasReclaimerCapability then
		return false
	end

	local isReclaimer =
		not (
			def.name:match '^armcom.*' 
			or def.name:match '^corcom.*' 
			or def.name:match '^legcom.*' 
			or def.translatedHumanName:match 'Construction.*'
			or def.translatedHumanName:find 'Construction Turret'
			or def.name == 'armthor' 
			or (def.customParams and def.customParams.iscommander)) 
		and not (
			def.buildOptions and def.buildOptions[1] ~= nil
		)

	-- if isReclaimer then
	--   log(
	--     def.translatedHumanName,
	--     'reclaimer',
	--     isReclaimer,
	--     not (def.buildOptions and #def.buildOptions > 0),
	--     def.buildOptions
	--   )
	-- end
	return isReclaimer
end

local function isIdle(commands, unitId)
	return #commands == 0 or
		(#commands == 1 and commands[1].id == CMD.MOVE and select(4, Spring.GetUnitVelocity(unitId)) < 0.02)
end

-- The last area order of this kind that one of the units has in its queue.
local function queuedArea(unitIds, cmdId)
	local area
	for i = 1, #unitIds do
		for _, command in ipairs(Spring.GetUnitCommands(unitIds[i], 20)) do
			if command.id == cmdId and #command.params == 4 then
				area = command.params
			end
		end
		if area then
			return area
		end
	end
end

-- Takes the repair of this area out of the queues of a type, with the engine's pick from it.
local function dropAreaRepair(unitDefID, area)
	for _, unitId in ipairs(Spring.GetTeamUnitsByDefs(myTeamId, unitDefID)) do
		local tags, hasArea = {}, false
		for _, command in ipairs(Spring.GetUnitCommands(unitId, 20)) do
			local params = command.params
			local isArea = #params == 4 and params[1] == area[1] and params[3] == area[3]
			local isPick = #params == 5 and params[2] == area[1] and params[4] == area[3]
			if command.id == CMD.REPAIR and (isArea or isPick) then
				table.insert(tags, 1, command.tag)
				hasArea = hasArea or isArea
			end
		end
		if hasArea then
			Spring.GiveOrderToUnit(unitId, CMD.REMOVE, tags, 0)
		end
	end
end

-- Turns the area repair of the selection into a watch for its unit types; nothing selected ends all of this kind.
local function startWatch(kind)
	local selected = Spring.GetSelectedUnits()
	if #selected == 0 then
		for unitDefID, watch in pairs(watchByDef) do
			if watch.kind == kind then
				watchByDef[unitDefID] = nil
			end
		end
		return false
	end

	local area = queuedArea(selected, CMD.REPAIR)
	if not area then
		return false
	end
	local isDone = {}
	for _, unitId in ipairs(selected) do
		local unitDefID = Spring.GetUnitDefID(unitId)
		local def = UnitDefs[unitDefID]
		local canWork = kind == 'repair' and def.canRepair or kind == 'reclaim_enemies' and def.canReclaim
		if canWork and not def.isFactory and not isDone[unitDefID] then
			isDone[unitDefID] = true
			local old = watchByDef[unitDefID]
			watchByDef[unitDefID] = {kind = kind, area = area}
			if old and (old.area[1] ~= area[1] or old.area[3] ~= area[3]) then
				dropAreaRepair(unitDefID, old.area)
			end
			if kind == 'reclaim_enemies' then
				dropAreaRepair(unitDefID, area)
			end
		end
	end
	return next(isDone) ~= nil
end

-- The enemy units in an area that can be reclaimed, those that take the least build power first.
local function enemiesByReclaimTime(area)
	local enemies = {}
	for _, unitId in ipairs(Spring.GetUnitsInCylinder(area[1], area[3], area[4], Spring.ENEMY_UNITS)) do
		local def = UnitDefs[Spring.GetUnitDefID(unitId)]
		if def and def.reclaimable and not def.canFly and not Spring.GetUnitNeutral(unitId) then
			local x, _, z = Spring.GetUnitPosition(unitId)
			local health, maxHealth = Spring.GetUnitHealth(unitId) -- nil for a unit that is only on radar
			local work = def.buildTime * (health and health / maxHealth or 1)
			table.insert(enemies, {id = unitId, x = x, z = z, radius = Spring.GetUnitRadius(unitId) or 0, work = work})
		end
	end
	table.sort(enemies, function(a, b)
		if a.work ~= b.work then
			return a.work < b.work
		end
		return a.id < b.id
	end)
	return enemies
end

local function reclaimEnemies(unitId, def, area, enemies)
	local unitX, _, unitZ = Spring.GetUnitPosition(unitId)
	local orders = {{CMD.REPEAT, {0}, 0}}
	for _, enemy in ipairs(enemies) do
		local isInReach = (enemy.x - unitX) ^ 2 + (enemy.z - unitZ) ^ 2 <= (def.buildDistance + enemy.radius) ^ 2
		if def.canMove or isInReach then
			-- with the area behind the target, the engine gives up a unit that leaves it
			table.insert(orders, {CMD.RECLAIM, {enemy.id, area[1], area[2], area[3], area[4]}, #orders > 1 and {'shift'} or 0})
		end
		if #orders > MAX_ENEMIES then
			break
		end
	end
	if #orders > 1 then
		Spring.GiveOrderArrayToUnit(unitId, orders)
	end
end

local function runWatches()
	for unitDefID, watch in pairs(watchByDef) do
		local def = UnitDefs[unitDefID]
		local enemies
		for _, unitId in ipairs(Spring.GetTeamUnitsByDefs(myTeamId, unitDefID)) do
			local commands = Spring.GetUnitCommands(unitId, 2)
			-- a turret with nothing to do has the standing FIGHT order of the game
			local isFree = newUnits[unitId] or isIdle(commands, unitId) or (not def.canMove and commands[1].id == CMD.FIGHT)
			if isFree and watch.kind == 'repair' then
				Spring.GiveOrderToUnit(unitId, CMD.REPEAT, {1}, 0)
				Spring.GiveOrderToUnit(unitId, CMD.REPAIR, watch.area, 0)
			elseif isFree then
				enemies = enemies or enemiesByReclaimTime(watch.area)
				reclaimEnemies(unitId, def, watch.area, enemies)
			end
		end
	end
	newUnits = {}
end

-- The Alt+E area for one unit. Commander Wreck Guard leaves commander wrecks out of it; an area with
-- nothing else gives no orders.
local function orderAreaReclaim(unitId, hasQueue)
	local guard = WG['commander_wreck_guard']
	local orders = guard and guard.areaOrders(unitId, areaReclaimParams)
	if not orders then
		Spring.GiveOrderToUnit(unitId, CMD.RECLAIM, areaReclaimParams, 0)
	elseif #orders > 0 then
		if hasQueue then
			Spring.GiveOrderToUnit(unitId, CMD.STOP, {}, 0)
		end
		Spring.GiveOrderArrayToUnit(unitId, orders)
	end
end

function widget:Initialize()
	myTeamId = Spring.GetMyTeamID()
	isFactoryDefIds = {}
	reclaimerDefIds = {}
	resurrectorDefIds = {}
	areaReclaimParams = {}
	waitReclaimUnits = {}
	watchByDef = {}
	newUnits = {}
	RECORDING_ENABLED = {}
	RECORDED_COMMANDS = {}
	PENDING_APPLICATIONS = {}

	if Spring.GetSpectatingState() or Spring.IsReplay() then
		widgetHandler:RemoveWidget()
	end

	for unitDefID, unitDef in pairs(UnitDefs) do
		if
			unitDef.isFactory and
				not (unitDef.name:match '^armcom.*' or unitDef.name:match '^corcom.*' or unitDef.name:match '^legcom.*')
		 then
			isFactoryDefIds[unitDefID] = true
		-- log('add factory: ', unitDef.translatedHumanName)
		end

		if isReclaimerUnit(unitDef) then
			reclaimerDefIds[unitDefID] = true
			table.insert(resurrectorDefIds, unitDefID)
		-- log('add ressurector: ', unitDef.translatedHumanName)
		end
	end
end

function widget:UnitFromFactory(unitID, unitDefID, unitTeam)
	widget:UnitFinished(unitID, unitDefID, unitTeam)
end

function widget:UnitCreated(unitID, unitDefID, unitTeam, builderID)
	if unitTeam ~= myTeamId then
		return
	end
	
	-- Apply recorded commands if available
	applyRecordedCommands(unitID, unitDefID)
end

-- function widget:UnitFinished(unitID, unitDefID, unitTeam)
--   if unitTeam ~= myTeamId then
--     return
--   end

--   local def = UnitDefs[unitDefID]

--   if not isFriendlyFiringDef(def) then
--     Spring.GiveOrderToUnit(unitID, CMD.FIRE_STATE, { 2 }, 0)
--     Spring.GiveOrderToUnit(unitID, CMD.REPEAT, { 0 }, 0)
--   end
-- end

function widget:UnitFinished(unitID, unitDefID, unitTeam)
	if unitTeam ~= myTeamId then
		return
	end

	-- Apply recorded commands if available
	applyRecordedCommands(unitID, unitDefID)
	
	-- Schedule delayed application (+2 frames)
	local currentFrame = Spring.GetGameFrame()
	PENDING_APPLICATIONS[unitID] = {frame = currentFrame + 2, unitDefID = unitDefID}

	if watchByDef[unitDefID] then
		newUnits[unitID] = true
	end

	-- log('created', UnitIdUnitDef(unitID).translatedHumanName, unitID)

	local def = UnitDefs[unitDefID]

	-- evocom + thor fix
	if def.name == 'armthor' or def.name:find '^armcom.*' or def.name:find '^corcom.*' or def.name:find '^legcom.*' then
		Spring.GiveOrderToUnit(unitID, CMD.REPEAT, {0}, 0)
		return
	end
	if not isFriendlyFiringDef(def) then
		Spring.GiveOrderToUnit(unitID, CMD.FIRE_STATE, {2}, 0)
	end

	if isT3AirAide(def) or assistDrones[unitDefID] then
		Spring.GiveOrderToUnit(unitID, cmdFly, {0}, 0)
		if assistDrones[unitDefID] then
			Spring.GiveOrderToUnit(unitID, CMD.REPEAT, {1}, 0)
		end
		return
	end

	if isFactoryDefIds[unitDefID] then
		local cmdTable = {
			{CMD.MOVE_STATE, {0}, {}},
			{CMD.REPEAT, {0}, {}}
		}

		if
			(def.translatedHumanName:lower():find('aircraft', 1, true) or def.translatedHumanName:lower():find('gantry', 1, true) or
				def.translatedHumanName:lower():find('experimental', 1, true)) and
				not def.name == 'corapt3'
		 then
			table.insert(cmdTable, {CMD.FIRE_STATE, {0}, {}})
		-- log('adding aircraft factory: ', def.translatedHumanName)
		end
		-- log('Repeating 1', def.translatedHumanName)
		Spring.GiveOrderArrayToUnitArray({unitID}, cmdTable)
	elseif reclaimerDefIds[unitDefID] and #areaReclaimParams > 0 and not watchByDef[unitDefID] and isReclaimerUnit(def) then
		-- log('setting repeat', def.translatedHumanName)
		-- log('Repeating 2', def.translatedHumanName)
		Spring.GiveOrderToUnit(unitID, CMD.REPEAT, {1}, 0)
		waitReclaimUnits[unitID] = 1
	-- elseif vehicleCons[unitDefID] then
	--   Spring.GiveOrderToUnit(unitID, CMD.REPEAT, { 1 }, 0)
	end

	-- Spring.Echo('UnitFinished: ' .. def.translatedHumanName .. ' (' .. unitID .. ')')
	if def.canStockpile and not lraa[unitDefID] and def.isBuilding and unitID ~= nil and type(unitID) == 'number'
	and not (def.name:find 'Launcher' or def.translatedHumanName:find 'Launcher')
	 then
		Spring.GiveOrderToUnit(unitID, CMD.REPEAT, {1}, 0)
		Spring.GiveOrderToUnit(unitID, CMD.STOCKPILE, {}, {'ctrl', 'shift', 'right'})
		Spring.GiveOrderToUnit(unitID, CMD.STOCKPILE, {}, 0)
		if (def.customparams and def.customparams.unitgroup == 'antinuke') or antis[unitDefID] then
			Spring.GiveOrderToUnit(unitID, CMD.STOCKPILE, {}, CMD.OPT_SHIFT)
			Spring.GiveOrderToUnit(unitID, CMD.STOCKPILE, {}, 0)
		end
	end
end

function widget:UnitGiven(unitID, unitDefID, unitTeam, oldTeam)
	widget:UnitFinished(unitID, unitDefID, unitTeam)
end

function widget:UnitTaken(unitID, unitDefID, unitTeam, oldTeam)
	widget:UnitFinished(unitID, unitDefID, unitTeam)
end

function widget:UnitDestroyed(unitID, unitDefID, unitTeam)
	PENDING_APPLICATIONS[unitID] = nil
end

function widget:GameFrame(gameFrame)
	-- if gameFrame >= 100 and not isCommanderRepeatChecked then
	-- set commander repeat on
	-- local units = Spring.GetTeamUnits(myTeamId)
	-- for i = 1, #units do
	-- local unitID = units[i]
	-- if unitID and UnitIdDef(unitID).customParams and UnitIdDef(unitID).customParams.iscommander then
	-- Spring.GiveOrderToUnit(unitID, CMD.REPEAT, { 1 }, 0)
	-- end
	-- end
	-- isCommanderRepeatChecked = true
	-- end

	-- Handle delayed command application (+2 frames after UnitFinished)
	for unitID, pending in pairs(PENDING_APPLICATIONS) do
		if gameFrame >= pending.frame then
			-- Check if unit still exists
			if Spring.ValidUnitID(unitID) then
				applyRecordedCommands(unitID, pending.unitDefID)
			end
			PENDING_APPLICATIONS[unitID] = nil
		end
	end

	if gameFrame % WATCH_FRAMES == 0 and next(watchByDef) then
		runWatches()
	end

	if gameFrame % 30 == 0 then
		if #areaReclaimParams > 1 then
			for unitId, _ in pairs(waitReclaimUnits) do
				if waitReclaimUnits[unitId] ~= 1 then
					-- log('waiting', unitId)
					waitReclaimUnits[unitId] = 2
				else
					if select(5, Spring.GetUnitHealth(unitId)) == 1 then
						Spring.GiveOrderToUnit(unitId, CMD.STOP, {}, 0)
						orderAreaReclaim(unitId, false)
						waitReclaimUnits[unitId] = nil
					-- log('Repeating 3', UnitIdUnitDef(unitId).translatedHumanName)
					end
				end
			end

			local idleResurrectors = Spring.GetTeamUnitsByDefs(myTeamId, resurrectorDefIds)
			for i = 1, #idleResurrectors do
				local unitId = idleResurrectors[i]
				local commands = Spring.GetUnitCommands(unitId, 2)
				local unitDefID = Spring.GetUnitDefID(unitId)
				if not watchByDef[unitDefID] and isReclaimerUnit(UnitDefs[unitDefID]) and isIdle(commands, unitId) then
					-- log('Repeating 4', UnitIdUnitDef(unitId).translatedHumanName)
					Spring.GiveOrderToUnit(unitId, CMD.REPEAT, {1}, 0)
					orderAreaReclaim(unitId, #commands > 0)
				-- log('ordering reclaim idle', unitId, areaReclaimParams[1], areaReclaimParams[2], areaReclaimParams[3], areaReclaimParams[4])
				end
			end
		end
	end
end

function widget:CommandsChanged()
	local selectedUnits = Spring.GetSelectedUnits()
	if #selectedUnits == 0 then
		return
	end
	
	-- Check if any selected unit has recording enabled
	local found_mode = 0
	for _, unitID in ipairs(selectedUnits) do
		local unitDefID = Spring.GetUnitDefID(unitID)
		if RECORDING_ENABLED[unitDefID] then
			found_mode = 1
			break
		end
	end
	CMD_TYPE_RECORD_DESCRIPTION.params[1] = found_mode
	
	-- Show command if we have selected units
	if widgetHandler.customCommands then
		widgetHandler.customCommands[#widgetHandler.customCommands + 1] = CMD_TYPE_RECORD_DESCRIPTION
	end
end

function widget:CommandNotify(cmdID, cmdParams, cmdOptions)
	-- Handle Type Record toggle
	if cmdID == CMD_TYPE_RECORD then
		local mode = CMD_TYPE_RECORD_DESCRIPTION.params[1]
		local newMode = (mode + 1) % 2
		CMD_TYPE_RECORD_DESCRIPTION.params[1] = newMode
		
		-- Enable/disable recording for all selected unitdefids
		local selectedUnits = Spring.GetSelectedUnits()
		local unitDefIDs = {}
		for _, unitID in ipairs(selectedUnits) do
			local unitDefID = Spring.GetUnitDefID(unitID)
			if not unitDefIDs[unitDefID] then
				unitDefIDs[unitDefID] = true
				if newMode == 1 then
					RECORDING_ENABLED[unitDefID] = true
					-- Clear old recording when starting new one
					RECORDED_COMMANDS[unitDefID] = {}
				else
					RECORDING_ENABLED[unitDefID] = false
				end
			end
		end
		
		return true
	end
	
	-- Capture commands when recording is active
	local selectedUnits = Spring.GetSelectedUnits()
	if #selectedUnits == 0 then
		return false
	end
	
	-- Check if any selected unit's unitdefid has recording enabled
	local recordingUnitDefIDs = {}
	for _, unitID in ipairs(selectedUnits) do
		local unitDefID = Spring.GetUnitDefID(unitID)
		if RECORDING_ENABLED[unitDefID] then
			recordingUnitDefIDs[unitDefID] = true
		end
	end
	
	if next(recordingUnitDefIDs) then
		-- Record command for all enabled unitdefids
		-- Create a separate copy for each unitdefid to avoid reference issues
		for unitDefID, _ in pairs(recordingUnitDefIDs) do
			if not RECORDED_COMMANDS[unitDefID] then
				RECORDED_COMMANDS[unitDefID] = {}
			end
			local cmdToRecord = {
				id = cmdID,
				params = cmdParams and {unpack(cmdParams)} or {},
				options = cmdOptions and {
					alt = cmdOptions.alt or false,
					ctrl = cmdOptions.ctrl or false,
					shift = cmdOptions.shift or false,
					right = cmdOptions.right or false
				} or {}
			}
			table.insert(RECORDED_COMMANDS[unitDefID], cmdToRecord)
		end
	end
	
	return false -- Don't block the command
end

function widget:KeyPress(key, mods, isRepeat)
	if key == KEYSYMS.E and mods['alt'] and not mods['shift'] and not mods['ctrl'] then
		local selectedUnitIds = Spring.GetSelectedUnits()
		if not selectedUnitIds or #selectedUnitIds == 0 then
			areaReclaimParams = {}
			return
		end

		local unitId = selectedUnitIds[1]
		local commands = Spring.GetUnitCommands(unitId, 20)
		for i = 1, #commands do
			local cmd = commands[i]
			if cmd.id == CMD.RECLAIM and #cmd.params == 4 then
				areaReclaimParams = cmd.params
				for _, selectedId in ipairs(selectedUnitIds) do
					watchByDef[Spring.GetUnitDefID(selectedId)] = nil
				end
			end
		end
	elseif (key == KEYSYMS.R or key == KEYSYMS.W) and mods['alt'] and not mods['shift'] and not mods['ctrl'] and not isRepeat then
		-- a used key is consumed, or the grid menu would act on it too
		return startWatch(key == KEYSYMS.R and 'repair' or 'reclaim_enemies')
	end
end
