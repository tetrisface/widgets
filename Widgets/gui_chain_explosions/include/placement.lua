-- luacheck: globals setmetatable
-- Placement verdict: what a planned building newly dooms, and whether an
-- existing chain dooms it. Always evaluated in planned mode. Base cascades
-- (without the ghost) are memoised per graph version and shared across cells.

local Placement = {}
Placement.__index = Placement

local TIERS = { 'certain', 'possible' }

function Placement.new(graph, cascade)
	return setmetatable({
		graph = graph,
		cascade = cascade,
		memo = {},
		memoVersion = nil,
	}, Placement)
end

local function baseCascade(self, rep, tier, useMemo)
	if not useMemo then
		return self.cascade.run(self.graph, { [rep] = true }, 'planned', tier)
	end
	if self.memoVersion ~= self.graph.version then
		self.memo = {}
		self.memoVersion = self.graph.version
	end
	local key = tostring(rep) .. ':' .. tier
	local hit = self.memo[key]
	if not hit then
		hit = self.cascade.run(self.graph, { [rep] = true }, 'planned', tier)
		self.memo[key] = hit
	end
	return hit
end

local function sortedList(set)
	local list = {}
	for key in pairs(set) do
		list[#list + 1] = key
	end
	table.sort(list, function(a, b) return tostring(a) < tostring(b) end)
	return list
end

local function verdictOf(certainCount, possibleCount, doomed)
	if certainCount > 0 then
		return 'red'
	end
	if possibleCount > 0 then
		return 'orange'
	end
	if doomed then
		return 'yellow'
	end
	return 'teal'
end

-- The subject must be detached from graph.nodes when this runs; its own
-- out/inn/dir tables describe how it connects.
local function evaluateDetached(self, subject, useMemo)
	local graph, cascade = self.graph, self.cascade
	local subjectKey = subject.key
	local startKeys = {}
	for key in pairs(subject.inn) do
		startKeys[key] = true
	end
	local comps = cascade.components(graph, startKeys, 'planned')
	local base = {}
	for i, comp in ipairs(comps) do
		base[i] = {}
		for _, tier in ipairs(TIERS) do
			base[i][tier] = baseCascade(self, comp.rep, tier, useMemo)
		end
	end

	graph:attachGhost(subject)
	local newly = { certain = {}, possible = {} }
	for _, tier in ipairs(TIERS) do
		for key in pairs(cascade.run(graph, { [subjectKey] = true }, 'planned', tier)) do
			newly[tier][key] = true
		end
	end
	local doomed, doomedCertain = false, false
	local triggers, triggerMembers = {}, {}
	for i, comp in ipairs(comps) do
		local dooms = false
		for _, tier in ipairs(TIERS) do
			local withSubject = cascade.run(graph, { [comp.rep] = true }, 'planned', tier)
			if withSubject[subjectKey] then
				dooms = true
				doomed = true
				doomedCertain = doomedCertain or tier == 'certain'
			end
			for key in pairs(withSubject) do
				if key ~= subjectKey and not base[i][tier][key] then
					newly[tier][key] = true
				end
			end
		end
		if dooms then
			triggers[#triggers + 1] = comp.rep
			for _, member in ipairs(comp.members) do
				triggerMembers[#triggerMembers + 1] = member
			end
		end
	end
	graph:detachGhost(subject)

	for key in pairs(newly.certain) do
		newly.possible[key] = nil
	end
	local certain, possible = sortedList(newly.certain), sortedList(newly.possible)
	return {
		verdict = verdictOf(#certain, #possible, doomed),
		certain = certain,
		possible = possible,
		certainCount = #certain,
		possibleCount = #possible,
		doomed = doomed,
		doomedCertain = doomedCertain,
		triggers = triggers,
		triggerMembers = triggerMembers,
	}
end

function Placement:evaluate(ghost)
	return evaluateDetached(self, ghost, true)
end

function Placement:evaluateNode(key)
	local node = self.graph.nodes[key]
	if not node then
		return nil
	end
	self.graph:detachGhost(node)
	local result = evaluateDetached(self, node, false)
	self.graph:attachGhost(node)
	return result
end

return Placement
