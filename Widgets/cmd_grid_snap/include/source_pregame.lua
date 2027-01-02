-- Places buildings and moves queued ones before the game starts, in the queue that the game's
-- Pregame Build widget keeps. source_in_game.lua has the same interface.

local Placement = include('Widgets/cmd_grid_snap/include/placement.lua')
local QueueSlice = include('Widgets/cmd_grid_snap/include/queue_slice.lua')

local Source = {}

-- Pregame Build keeps its spacing to itself, so this counts the same key presses.
local spacing = 0

local function api()
	return WG['pregame-build']
end

-- An entry of the queue is { defID, x, y, z, facing }, or a move order with a negative first field.
local function buildOf(entry)
	if entry[1] <= 0 then
		return nil
	end
	local defID, x, y, z, facing = entry[1], entry[2], entry[3], entry[4], entry[5] or 0
	return { key = QueueSlice.key(defID, x, z, facing), defID = defID, x = x, y = y, z = z, facing = facing }
end

local function startUnit()
	local team = Spring.GetMyTeamID()
	local defID = Spring.GetTeamRulesParam(team, 'startUnit')
	local x, y, z = Spring.GetTeamStartPosition(team)
	if not defID or not x or x < 0 or (x == 0 and z == 0) then
		return nil
	end
	local buildX, _, buildZ = Spring.Pos2BuildPos(defID, x, y, z)
	return { defID = defID, x = buildX, z = buildZ, facing = 1 }
end

function Source.isFree(defID, x, z, facing)
	local start = startUnit()
	if start and Placement.overlap(start, { defID = defID, x = x, z = z, facing = facing }) then
		return false
	end
	return Placement.isFree(defID, x, z, facing)
end

function Source.activeBuild()
	return api() and api().getPreGameDefID() or nil
end

function Source.spacing()
	return spacing
end

-- There is no command, so its cursor cannot tell either.
function Source.isOverPanel()
	return false
end

function Source.changeSpacing(isIncrease)
	if Source.activeBuild() then
		spacing = math.max(0, spacing + (isIncrease and 1 or -1))
	end
end

function Source.suspend()
	api().setPreGamestartDefID(nil)
end

function Source.resume(defID)
	api().setPreGamestartDefID(defID)
end

--- Adds the free positions by the rules of Pregame Build: a building placed on a queued one takes
--- that one out of the queue, Space puts it first, and without Shift it replaces the queue.
function Source.place(defID, facing, positions, keys)
	local queue = {}
	for i, entry in ipairs(api().getBuildQueue()) do
		queue[i] = entry
	end
	local added = {}
	for _, position in ipairs(positions) do
		local new = { defID = defID, x = position.x, z = position.z, facing = facing }
		local clashes = false
		for i = #queue, 1, -1 do
			local queued = buildOf(queue[i])
			if queued and Placement.overlap(queued, new) then
				table.remove(queue, i)
				clashes = true
			end
		end
		if position.ok and not clashes then
			added[#added + 1] = { defID, position.x, position.y, position.z, facing }
		end
	end
	if #added > 0 and not keys.shift and not keys.meta then
		queue = {}
	end
	for i, entry in ipairs(added) do
		table.insert(queue, keys.meta and i or #queue + 1, entry)
	end
	api().setBuildQueue(queue)
	api().forceRefresh()
	Placement.closeMenu(keys.shift)
end

-- Pregame Build drops the building itself when Shift goes up.
function Source.shiftReleased() end

function Source.builds()
	local builds = {}
	for _, entry in ipairs(api() and api().getBuildQueue() or {}) do
		builds[#builds + 1] = buildOf(entry)
	end
	return builds, {}
end

function Source.move(moves)
	local queue = {}
	for i, entry in ipairs(api().getBuildQueue()) do
		local build = buildOf(entry)
		local move = build and moves[build.key]
		queue[i] = move and { build.defID, move.x, move.y, move.z, build.facing } or entry
	end
	api().setBuildQueue(queue)
	api().forceRefresh()
end

function Source.hasLanded()
	return true
end

return Source
