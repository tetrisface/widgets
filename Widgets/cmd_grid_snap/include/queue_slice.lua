-- The build queue of the selected builders as one list, the slice of it that moves, and the orders
-- that move it. Plain tables, no engine calls.

local QueueSlice = {}

local SQUARE = 16
local ROW = 4096 -- more build squares than a map has in a row

--------------------------------------------------------------------------------
-- The queue
--------------------------------------------------------------------------------

function QueueSlice.key(defID, x, z, facing)
	return string.format('%d:%d:%d:%d', defID, x, z, facing)
end

--- The build a command asks for, or nil for any other command.
function QueueSlice.buildOf(command)
	local params = command.params
	if command.id >= 0 or not params[3] then
		return nil
	end
	local defID, facing = -command.id, params[4] or 0
	return {
		key = QueueSlice.key(defID, params[1], params[3], facing),
		defID = defID, x = params[1], y = params[2], z = params[3], facing = facing,
	}
end

--- One list of builds for many builders. Builders that share a build give one entry; the order is
--- that of the place in the queues.
---@param queues table[] the commands of each builder
function QueueSlice.merge(queues)
	local builds, seen, longest = {}, {}, 0
	for _, commands in ipairs(queues) do
		longest = math.max(longest, #commands)
	end
	for place = 1, longest do
		for _, commands in ipairs(queues) do
			local build = commands[place] and QueueSlice.buildOf(commands[place])
			if build and not seen[build.key] then
				seen[build.key] = true
				builds[#builds + 1] = build
			end
		end
	end
	return builds
end

--------------------------------------------------------------------------------
-- The slice: how many builds stay out of it, ahead of it and behind it
--------------------------------------------------------------------------------

function QueueSlice.whole()
	return { ahead = 0, behind = 0 }
end

---@return number first, number last
function QueueSlice.range(slice, count)
	return 1 + slice.ahead, count - slice.behind
end

--- One notch of the wheel. Up gives the end of the queue back, then leaves out its front; down
--- does the opposite. So the wheel goes from "the last build" over "all" to "the first build".
function QueueSlice.scroll(slice, count, isUp)
	local ahead, behind = slice.ahead, slice.behind
	local canShrink = ahead + behind < count - 1
	if isUp then
		if behind > 0 then
			behind = behind - 1
		elseif canShrink then
			ahead = ahead + 1
		end
	elseif ahead > 0 then
		ahead = ahead - 1
	elseif canShrink then
		behind = behind + 1
	end
	return { ahead = ahead, behind = behind }
end

--- Moves the slice along the queue and keeps its length.
function QueueSlice.slide(slice, isUp)
	local ahead, behind = slice.ahead, slice.behind
	if isUp and behind > 0 then
		return { ahead = ahead + 1, behind = behind - 1 }
	elseif not isUp and ahead > 0 then
		return { ahead = ahead - 1, behind = behind + 1 }
	end
	return slice
end

local function endsBetweenKinds(builds, slice)
	local first, last = QueueSlice.range(slice, #builds)
	local before, after = builds[first - 1], builds[last + 1]
	return (not before or before.defID ~= builds[first].defID) and (not after or after.defID ~= builds[last].defID)
end

--- Scrolls until both ends of the slice lie between two kinds of building.
function QueueSlice.scrollKind(slice, builds, isUp)
	local current = slice
	repeat
		local following = QueueSlice.scroll(current, #builds, isUp)
		local stuck = following.ahead == current.ahead and following.behind == current.behind
		current = following
	until stuck or endsBetweenKinds(builds, current)
	return current
end

--- Keeps the same builds in the slice when the queue was read again.
function QueueSlice.follow(slice, builds, newBuilds)
	local still = {}
	for _, build in ipairs(newBuilds) do
		still[build.key] = true
	end
	local first, last = QueueSlice.range(slice, #builds)
	local ahead, behind = 0, 0
	for i, build in ipairs(builds) do
		if still[build.key] and i < first then
			ahead = ahead + 1
		elseif still[build.key] and i > last then
			behind = behind + 1
		end
	end
	if ahead + behind >= #newBuilds then
		return QueueSlice.whole()
	end
	return { ahead = ahead, behind = behind }
end

--------------------------------------------------------------------------------
-- The move
--------------------------------------------------------------------------------

-- Calls visit with each build square under a building until it returns true.
local function anySquare(x, z, width, depth, visit)
	local left, top = math.floor((x - width / 2) / SQUARE), math.floor((z - depth / 2) / SQUARE)
	for row = top, top + depth / SQUARE - 1 do
		for column = left, left + width / SQUARE - 1 do
			if visit(row * ROW + column) then
				return true
			end
		end
	end
	return false
end

--- Where each build of the slice goes. A build that cannot go to its new place stays where it is,
--- and then also keeps others off that place. So no build is lost and no two builds overlap.
---@param footprint fun(defID, facing): number, number
---@param canPlace fun(defID, x, z, facing): boolean
---@return table[] targets { build, x, z, ok } in the order of the queue
function QueueSlice.plan(builds, slice, dx, dz, footprint, canPlace)
	local taken = {}
	local function take(build)
		local width, depth = footprint(build.defID, build.facing)
		anySquare(build.x, build.z, width, depth, function(square) taken[square] = true end)
	end
	local function isTaken(target)
		local width, depth = footprint(target.build.defID, target.build.facing)
		return anySquare(target.x, target.z, width, depth, function(square) return taken[square] end)
	end

	local first, last = QueueSlice.range(slice, #builds)
	local targets = {}
	for i, build in ipairs(builds) do
		if i < first or i > last then
			take(build)
		else
			local x, z = build.x + dx, build.z + dz
			targets[#targets + 1] = { build = build, x = x, z = z, ok = canPlace(build.defID, x, z, build.facing) }
		end
	end

	local stays = {}
	repeat
		local changed = false
		for _, target in ipairs(targets) do
			if not stays[target] and (not target.ok or isTaken(target)) then
				target.ok, stays[target], changed = false, true, true
				take(target.build)
			end
		end
	until not changed
	return targets
end

--- The moves of a plan, by the key of the build.
---@param heightAt fun(defID, x, z, facing): number
function QueueSlice.moves(targets, heightAt)
	local moves, count = {}, 0
	for _, target in ipairs(targets) do
		if target.ok then
			local build = target.build
			count = count + 1
			moves[build.key] = {
				x = target.x, y = heightAt(build.defID, target.x, target.z, build.facing), z = target.z,
				key = QueueSlice.key(build.defID, target.x, target.z, build.facing),
			}
		end
	end
	return moves, count
end

--- What one builder needs: its queue from the first moved build on, with the new places, and the
--- tags of the commands this replaces. The tags run from back to front: a builder starts its next
--- order as soon as the first one goes.
---@return table? commands { id, params, options } or nil when nothing of this queue moves
---@return number[]? tags
function QueueSlice.rewrite(queue, moves)
	local commands, tags
	for _, command in ipairs(queue) do
		local build = QueueSlice.buildOf(command)
		local move = build and moves[build.key]
		if move and not commands then
			commands, tags = {}, {}
		end
		if commands then
			commands[#commands + 1] = {
				id = command.id,
				params = move and { move.x, move.y, move.z, command.params[4] or 0 } or command.params,
				options = command.options.coded,
			}
			table.insert(tags, 1, command.tag)
		end
	end
	return commands, tags
end

--- Puts builders with the same commands together, so that one order reaches all of them.
---@param rewrites table[] { unitID, commands }
---@return table[] groups { units, commands }
function QueueSlice.group(rewrites)
	local groups, bySignature = {}, {}
	for _, rewrite in ipairs(rewrites) do
		local words = {}
		for _, command in ipairs(rewrite.commands) do
			words[#words + 1] = command.id .. ' ' .. command.options .. ' ' .. table.concat(command.params, ' ')
		end
		local signature = table.concat(words, ';')
		local group = bySignature[signature]
		if not group then
			group = { units = {}, commands = rewrite.commands }
			bySignature[signature] = group
			groups[#groups + 1] = group
		end
		group.units[#group.units + 1] = rewrite.unitID
	end
	return groups
end

return QueueSlice
