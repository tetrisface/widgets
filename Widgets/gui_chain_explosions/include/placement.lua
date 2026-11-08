-- luacheck: globals setmetatable
-- Placement verdict: what a planned building newly dooms, and whether an
-- existing chain dooms it. Always evaluated in planned mode. Base cascades
-- (without the subject) are memoised per graph version and shared across
-- cells; a caller may pass a budget predicate, in which case the result can
-- come back partial and the next call continues from the memo.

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

-- Cascade state of one trigger without the subject. Returns nil when it is
-- not memoised and the budget says stop; at least one state is computed per
-- evaluation so a tight budget still makes progress.
local function baseState(self, rep, tier, context, budget)
	if self.memoVersion ~= self.graph.version then
		self.memo = {}
		self.memoVersion = self.graph.version
	end
	local key = context .. tostring(rep) .. ':' .. tier
	local hit = self.memo[key]
	if hit then
		return hit
	end
	if budget.computed > 0 and budget.shouldStop and budget.shouldStop() then
		return nil
	end
	local _, state = self.cascade.run(self.graph, { [rep] = true }, 'planned', tier)
	self.memo[key] = state
	budget.computed = budget.computed + 1
	return state
end

-- The subject must be detached from graph.nodes when this runs; its own
-- out/inn/dir tables describe how it connects.
local function evaluateDetached(self, subject, context, shouldStop)
	local graph, cascade = self.graph, self.cascade
	local subjectKey = subject.key
	local startKeys = {}
	for key in pairs(subject.inn) do
		startKeys[key] = true
	end
	local comps = cascade.components(graph, startKeys, 'planned')
	local budget = { shouldStop = shouldStop, computed = 0 }
	local base, processed, partial = {}, 0, false
	for i, comp in ipairs(comps) do
		local states = {}
		for _, tier in ipairs(TIERS) do
			states[tier] = baseState(self, comp.rep, tier, context, budget)
			if not states[tier] then
				partial = true
				break
			end
		end
		if partial then
			break
		end
		base[i] = states
		processed = i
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
	for i = 1, processed do
		local comp = comps[i]
		local dooms = false
		for _, tier in ipairs(TIERS) do
			local newlyDead, died = cascade.extend(graph, base[i][tier], subjectKey)
			if died then
				dooms = true
				doomed = true
				doomedCertain = doomedCertain or tier == 'certain'
			end
			for key in pairs(newlyDead) do
				newly[tier][key] = true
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
		partial = partial,
	}
end

function Placement:evaluate(ghost, shouldStop)
	return evaluateDetached(self, ghost, '', shouldStop)
end

-- A registered node evaluated as if it were being placed. Its base states
-- are memoised under their own context, since they are computed with the
-- node detached and must not be reused for ghost evaluations.
function Placement:evaluateNode(key, shouldStop)
	local node = self.graph.nodes[key]
	if not node then
		return nil
	end
	self.graph:detachGhost(node)
	local result = evaluateDetached(self, node, 'without:' .. tostring(key) .. ':', shouldStop)
	self.graph:attachGhost(node)
	return result
end

return Placement
