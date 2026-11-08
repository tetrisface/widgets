-- luacheck: globals dofile
-- Death-explosion cascade: the least fixed point of "a building dies when the
-- damage accumulated from dead sources reaches its health". Damage only grows,
-- so the result is independent of explosion order. Two tiers: certain applies
-- the minimum flanking factor to every hit; possible is a strict upper bound
-- (maximum factor, except that one hit per victim, the one that loses least by
-- it, is taken at the first-hit bound of the victim's live armour direction).

local function sibling(name)
	local path = 'LuaUI/Widgets/gui_chain_explosions/include/' .. name .. '.lua'
	if VFS and VFS.Include then
		return VFS.Include(path)
	end
	return dofile((path:gsub('^LuaUI/', '')))
end

local Damage = sibling('damage')

local Cascade = {}

function Cascade.isPresent(node, mode)
	return mode == 'planned' or node.state ~= 'queued'
end

function Cascade.isSource(node, mode)
	return node.explosion ~= nil and (node.state == 'finished' or mode == 'planned')
end

function Cascade.health(node, mode)
	if node.state ~= 'finished' and mode == 'planned' then
		return node.maxHealth
	end
	return node.health
end

local function firstBound(victim, sourceKey)
	if victim.fresh then
		return Damage.freshBound(victim.flank)
	end
	local d = victim.dir[sourceKey]
	if not d then
		return victim.flank.max
	end
	return Damage.flankFactor(victim.flank, d.x, d.y, d.z, victim.fx, victim.fy, victim.fz)
end

function Cascade.run(graph, seeds, mode, tier)
	local nodes = graph.nodes
	local certain = tier == 'certain'
	local dead, queue, result = {}, {}, {}
	for key in pairs(seeds) do
		local node = nodes[key]
		if node and Cascade.isPresent(node, mode) then
			dead[key] = true
			if Cascade.isSource(node, mode) then
				queue[#queue + 1] = key
			end
		end
	end
	local taken, sumMax, bestLoss = {}, {}, {}
	local head = 1
	while head <= #queue do
		local sourceKey = queue[head]
		head = head + 1
		local source = nodes[sourceKey]
		for victimKey, w in pairs(source.out) do
			local victim = nodes[victimKey]
			if not dead[victimKey] and victim and Cascade.isPresent(victim, mode) then
				local base = w * victim.armorMultiple
				local total
				if certain then
					total = (taken[victimKey] or 0) + base * victim.flank.min
					taken[victimKey] = total
				else
					sumMax[victimKey] = (sumMax[victimKey] or 0) + base * victim.flank.max
					local loss = (victim.flank.max - firstBound(victim, sourceKey)) * base
					if bestLoss[victimKey] == nil or loss < bestLoss[victimKey] then
						bestLoss[victimKey] = loss
					end
					total = sumMax[victimKey] - bestLoss[victimKey]
				end
				if total >= Cascade.health(victim, mode) then
					dead[victimKey] = true
					result[victimKey] = true
					if Cascade.isSource(victim, mode) then
						queue[#queue + 1] = victimKey
					end
				end
			end
		end
	end
	return result
end

-- v alone certainly kills u.
local function kills(source, victim, mode)
	local w = source.out[victim.key]
	return w ~= nil and w * victim.armorMultiple * victim.flank.min >= Cascade.health(victim, mode)
end

local function isTrigger(node, mode)
	return node ~= nil and Cascade.isPresent(node, mode) and Cascade.isSource(node, mode)
end

-- Sources that can set off any of startKeys through a chain of certain kills.
local function reverseReach(nodes, startKeys, mode)
	local members, queue = {}, {}
	for key in pairs(startKeys) do
		if isTrigger(nodes[key], mode) and not members[key] then
			members[key] = true
			queue[#queue + 1] = key
		end
	end
	local head = 1
	while head <= #queue do
		local victim = nodes[queue[head]]
		head = head + 1
		for sourceKey in pairs(victim.inn) do
			local source = nodes[sourceKey]
			if not members[sourceKey] and isTrigger(source, mode) and kills(source, victim, mode) then
				members[sourceKey] = true
				queue[#queue + 1] = sourceKey
			end
		end
	end
	return members
end

local function sortedKeys(set)
	local keys = {}
	for key in pairs(set) do
		keys[#keys + 1] = key
	end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	return keys
end

-- Tarjan's strongly connected components over the kill graph restricted to members.
function Cascade.components(graph, startKeys, mode)
	local nodes = graph.nodes
	local members = reverseReach(nodes, startKeys, mode)
	local index, stack, onStack, idx, low = 0, {}, {}, {}, {}
	local comps, compOf = {}, {}

	local function strong(key)
		idx[key], low[key] = index, index
		index = index + 1
		stack[#stack + 1] = key
		onStack[key] = true
		local node = nodes[key]
		for victimKey in pairs(node.out) do
			if members[victimKey] and kills(node, nodes[victimKey], mode) then
				if idx[victimKey] == nil then
					strong(victimKey)
					if low[victimKey] < low[key] then
						low[key] = low[victimKey]
					end
				elseif onStack[victimKey] and idx[victimKey] < low[key] then
					low[key] = idx[victimKey]
				end
			end
		end
		if low[key] == idx[key] then
			local comp = { rep = key, members = {} }
			local compIndex = #comps + 1
			repeat
				local popped = table.remove(stack)
				onStack[popped] = false
				comp.members[#comp.members + 1] = popped
				compOf[popped] = compIndex
			until popped == key
			comps[compIndex] = comp
		end
	end

	for _, key in ipairs(sortedKeys(members)) do
		if idx[key] == nil then
			strong(key)
		end
	end
	return comps, compOf
end

return Cascade
