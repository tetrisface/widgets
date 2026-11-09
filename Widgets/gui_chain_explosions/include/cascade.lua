-- luacheck: globals dofile type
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

-- A cascade state: the dead set and the per-victim damage accumulators. An
-- extension reads through to a base state and writes only to its own tables,
-- so a memoised base is never mutated.
local function newState(mode, tier)
	return { mode = mode, tier = tier, dead = {}, taken = {}, sumMax = {}, bestLoss = {} }
end

local function isDead(acc, base, key)
	return acc.dead[key] or (base ~= nil and base.dead[key]) or false
end

-- Applies one hit and returns the victim's damage bound so far in this tier.
local function applyHit(acc, base, victimKey, victim, sourceKey, w)
	local damage = w * victim.armorMultiple
	if acc.tier == 'certain' then
		local total = (acc.taken[victimKey] or (base and base.taken[victimKey]) or 0) + damage * victim.flank.min
		acc.taken[victimKey] = total
		return total
	end
	local sumMax = (acc.sumMax[victimKey] or (base and base.sumMax[victimKey]) or 0) + damage * victim.flank.max
	acc.sumMax[victimKey] = sumMax
	local loss = (victim.flank.max - firstBound(victim, sourceKey)) * damage
	local best = acc.bestLoss[victimKey]
	if best == nil and base then
		best = base.bestLoss[victimKey]
	end
	if best == nil or loss < best then
		best = loss
	end
	acc.bestLoss[victimKey] = best
	return sumMax - best
end

local function propagate(graph, acc, base, queue, result)
	local nodes, mode = graph.nodes, acc.mode
	local head = 1
	while head <= #queue do
		local sourceKey = queue[head]
		head = head + 1
		local source = nodes[sourceKey]
		for victimKey, w in pairs(source.out) do
			local victim = nodes[victimKey]
			if victim and not isDead(acc, base, victimKey) and Cascade.isPresent(victim, mode) then
				local total = applyHit(acc, base, victimKey, victim, sourceKey, w)
				if total >= Cascade.health(victim, mode) then
					acc.dead[victimKey] = true
					result[victimKey] = true
					if Cascade.isSource(victim, mode) then
						queue[#queue + 1] = victimKey
					end
				end
			end
		end
	end
end

-- Returns the set of victims (seeds excluded) and the state to extend from.
function Cascade.run(graph, seeds, mode, tier)
	local nodes = graph.nodes
	local acc = newState(mode, tier)
	local queue, result = {}, {}
	for key in pairs(seeds) do
		local node = nodes[key]
		if node and Cascade.isPresent(node, mode) then
			acc.dead[key] = true
			if Cascade.isSource(node, mode) then
				queue[#queue + 1] = key
			end
		end
	end
	propagate(graph, acc, nil, queue, result)
	return result, acc
end

-- Continues a base cascade after attaching one more node: until that node
-- dies the cascade is unchanged, and it can only die from sources already
-- dead in the base. Returns the newly dead set (subject excluded) and
-- whether the subject died. Cost is proportional to the difference, not to
-- the whole chain.
function Cascade.extend(graph, base, subjectKey)
	local nodes = graph.nodes
	local subject = nodes[subjectKey]
	if not subject or base.dead[subjectKey] then
		return {}, base.dead[subjectKey] == true
	end
	local acc = newState(base.mode, base.tier)
	local total = 0
	for sourceKey, w in pairs(subject.inn) do
		local source = nodes[sourceKey]
		if source and base.dead[sourceKey] and Cascade.isSource(source, base.mode) then
			total = applyHit(acc, nil, subjectKey, subject, sourceKey, w)
		end
	end
	if total < Cascade.health(subject, base.mode) then
		return {}, false
	end
	acc.dead[subjectKey] = true
	local result = {}
	if Cascade.isSource(subject, base.mode) then
		propagate(graph, acc, base, { subjectKey }, result)
	end
	return result, true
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

-- Deterministic key order without string conversions: unit ids ascending,
-- then queued-order keys.
function Cascade.keyLess(a, b)
	local aNumber, bNumber = type(a) == 'number', type(b) == 'number'
	if aNumber ~= bNumber then
		return aNumber
	end
	return a < b
end

local function sortedKeys(set)
	local keys = {}
	for key in pairs(set) do
		keys[#keys + 1] = key
	end
	table.sort(keys, Cascade.keyLess)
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
