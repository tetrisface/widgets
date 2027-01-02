-- Places buildings and moves queued ones once the game runs. source_pregame.lua has the same interface.

local Placement = include('Widgets/cmd_grid_snap/include/placement.lua')
local QueueSlice = include('Widgets/cmd_grid_snap/include/queue_slice.lua')

local END_OF_QUEUE = -1
-- The engine drops a packet of more than 8192 bytes, and an inserted command takes up to 39.
local ORDERS_PER_PACKET = 150

local Source = { isFree = Placement.isFree }

-- The engine ends a building command with the release of Shift, but only after a placement of its own.
local endWithShift = false
-- The builder that gets the last order of a move. Orders arrive in the order they were given.
local lastMoved

function Source.activeBuild()
	local _, commandID = Spring.GetActiveCommand()
	return commandID and commandID < 0 and -commandID or nil
end

function Source.spacing()
	return Spring.GetBuildSpacing()
end

--- Over the world the cursor of the building command shows, over a panel the normal one.
function Source.isOverPanel(shownCursor)
	return Spring.GetMouseCursor() == 'cursornormal' or shownCursor == 'cursornormal'
end

--- Takes the building off the cursor, and with it the preview the engine draws there.
function Source.suspend()
	Spring.SetActiveCommand(0)
end

function Source.resume(defID)
	local index = Spring.GetCmdDescIndex(-defID)
	if index then
		Spring.SetActiveCommand(index)
	end
end

local function optionsOf(keys)
	local coded = 0
	for _, name in ipairs({ 'alt', 'ctrl', 'meta', 'shift' }) do
		coded = coded + (keys[name] and CMD['OPT_' .. name:upper()] or 0)
	end
	return {
		coded = coded, alt = keys.alt, ctrl = keys.ctrl, meta = keys.meta, shift = keys.shift,
		right = false, internal = false,
	}
end

local function isReplacement(defID, params, options)
	return WG.PhoenixEngine ~= nil and WG.PhoenixEngine.TakeBuild(-defID, params, options)
end

local function splitOverBuilders(defID, orders)
	local buildings = {}
	for i, params in ipairs(orders) do
		buildings[i] = { unitDefID = defID, position = { params[1], params[2], params[3] }, facing = params[4] }
	end
	WG.build_split.splitBuildings(Spring.GetSelectedUnits(), buildings, { 'shift' })
end

local function insert(defID, params, options)
	return WG.CommandInsert ~= nil
		and WG.CommandInsert.GiveOrders(-defID, params, options, { { orders = { params } } })
end

--- Other widgets see only the orders of the engine's own placement (CommandNotify), and a user widget
--- cannot send them any. So those that change build orders are asked through WG.
function Source.place(defID, facing, positions, keys)
	local options, orders = optionsOf(keys), {}
	for _, position in ipairs(positions) do
		local params = { position.x, position.y, position.z, facing }
		if not isReplacement(defID, params, options) and position.ok then
			orders[#orders + 1] = params
		end
	end
	local isSplit = keys.shift and WG.build_split and WG.build_split.isActive() and Spring.GetSelectedUnitsCount() > 1
	if isSplit and #orders > 0 then
		splitOverBuilders(defID, orders)
	else
		for _, params in ipairs(orders) do
			if not insert(defID, params, options) then
				Spring.GiveOrder(-defID, params, options.coded)
			end
		end
	end
	endWithShift = keys.shift
	Placement.closeMenu(keys.shift)
end

function Source.shiftReleased()
	if endWithShift then
		endWithShift = false
		Spring.SetActiveCommand(0)
	end
end

local function queuesOf(units)
	local queues = {}
	for _, unitID in ipairs(units) do
		queues[#queues + 1] = Spring.GetUnitCommands(unitID, -1) or {}
	end
	return queues
end

local function isStarted(build)
	for _, unitID in ipairs(Spring.GetUnitsInRectangle(build.x - 8, build.z - 8, build.x + 8, build.z + 8)) do
		if Spring.GetUnitDefID(unitID) == build.defID then
			return true
		end
	end
	return false
end

--- The builds in the queues of the selected builders that no builder has started yet.
---@return table[] builds
---@return UnitID[] units the builders, for the move
function Source.builds()
	local units = Spring.GetSelectedUnits()
	local builds = {}
	for _, build in ipairs(QueueSlice.merge(queuesOf(units))) do
		if not isStarted(build) then
			builds[#builds + 1] = build
		end
	end
	return builds, units
end

--- Adds the rest of each queue again with the new places, then removes the old commands. In this
--- order no builder runs out of work. INSERT also leaves out the engine's rule that a build order
--- for a place that is in the queue already cancels the queued one.
function Source.move(moves, units)
	local rewrites, oldTags = {}, {}
	local queues = queuesOf(units)
	for i, unitID in ipairs(units) do
		local commands, tags = QueueSlice.rewrite(queues[i], moves)
		if commands then
			rewrites[#rewrites + 1] = { unitID = unitID, commands = commands }
			oldTags[unitID] = tags
		end
	end
	for _, group in ipairs(QueueSlice.group(rewrites)) do
		for first = 1, #group.commands, ORDERS_PER_PACKET do
			local orders = {}
			for i = first, math.min(first + ORDERS_PER_PACKET - 1, #group.commands) do
				local command = group.commands[i]
				orders[#orders + 1] = { CMD.INSERT, { END_OF_QUEUE, command.id, command.options, unpack(command.params) }, CMD.OPT_ALT }
			end
			Spring.GiveOrderArrayToUnitArray(group.units, orders)
		end
	end
	lastMoved = nil
	for _, rewrite in ipairs(rewrites) do
		lastMoved = rewrite.unitID
		Spring.GiveOrderToUnit(lastMoved, CMD.REMOVE, oldTags[lastMoved], 0)
	end
end

--- Whether the queues show a move: orders take some frames to arrive. A place that one build left
--- and another one took says nothing.
function Source.hasLanded(moves)
	local taken = {}
	for _, move in pairs(moves) do
		taken[move.key] = true
	end
	for _, command in ipairs(lastMoved and Spring.GetUnitCommands(lastMoved, -1) or {}) do
		local build = QueueSlice.buildOf(command)
		if build and moves[build.key] and not taken[build.key] then
			return false
		end
	end
	return true
end

return Source
