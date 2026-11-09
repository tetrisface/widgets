-- luacheck: globals setmetatable
-- Placement verdict: what a planned building newly dooms, and whether an
-- existing chain dooms it. Always evaluated in planned mode. Base cascades
-- (without the subject) are memoised per version and shared across cells;
-- the version comes from `versionOf` (the graph version by default), which
-- lets a caller hold the memo across live-value changes it chooses to
-- absorb. A caller may pass a budget predicate; the result then comes back
-- partial with a `resume` continuation that carries the components and the
-- subject's own cascades forward instead of recomputing them.

local Placement = {}
Placement.__index = Placement

local TIERS = { 'certain', 'possible' }

function Placement.new(graph, cascade, versionOf)
	return setmetatable({
		graph = graph,
		cascade = cascade,
		versionOf = versionOf or function() return graph.version end,
		memo = {},
		memoVersion = nil,
	}, Placement)
end

local function sortedList(set, keyLess)
	local list = {}
	for key in pairs(set) do
		list[#list + 1] = key
	end
	table.sort(list, keyLess)
	return list
end

local function copyList(list)
	local copy = {}
	for i = 1, #list do
		copy[i] = list[i]
	end
	return copy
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
-- call so a tight budget still makes progress.
local function baseState(self, rep, tier, context, budget)
	local version = self.versionOf()
	if self.memoVersion ~= version then
		self.memo = {}
		self.memoVersion = version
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

-- Everything about one evaluation that does not depend on the budget: the
-- trigger components and the subject's own cascades. The subject must be
-- detached from graph.nodes on entry and is left detached.
local function newContext(self, subject, context, isNode)
	local graph, cascade = self.graph, self.cascade
	local startKeys = {}
	for key in pairs(subject.inn) do
		startKeys[key] = true
	end
	local ctx = {
		subject = subject,
		context = context,
		isNode = isNode,
		version = self.versionOf(),
		comps = cascade.components(graph, startKeys, 'planned'),
		base = {},
		processed = 0,
		newly = { certain = {}, possible = {} },
		doomed = false,
		doomedCertain = false,
		triggers = {},
		triggerMembers = {},
	}
	graph:attachGhost(subject)
	for _, tier in ipairs(TIERS) do
		for key in pairs(cascade.run(graph, { [subject.key] = true }, 'planned', tier)) do
			ctx.newly[tier][key] = true
		end
	end
	graph:detachGhost(subject)
	return ctx
end

local advance

local function buildResult(self, ctx, partial)
	local certainSet, possibleSet = {}, {}
	for key in pairs(ctx.newly.certain) do
		certainSet[key] = true
	end
	for key in pairs(ctx.newly.possible) do
		if not certainSet[key] then
			possibleSet[key] = true
		end
	end
	local keyLess = self.cascade.keyLess
	local certain, possible = sortedList(certainSet, keyLess), sortedList(possibleSet, keyLess)
	local result = {
		verdict = verdictOf(#certain, #possible, ctx.doomed),
		certain = certain,
		possible = possible,
		certainCount = #certain,
		possibleCount = #possible,
		doomed = ctx.doomed,
		doomedCertain = ctx.doomedCertain,
		triggers = copyList(ctx.triggers),
		triggerMembers = copyList(ctx.triggerMembers),
		partial = partial,
	}
	if partial then
		result.resume = function(shouldStop)
			return self:resumeContext(ctx, shouldStop)
		end
	end
	return result
end

-- Processes as many trigger components as the budget allows. The subject
-- must be detached on entry and is left detached.
advance = function(self, ctx, shouldStop)
	local graph, cascade = self.graph, self.cascade
	local budget = { shouldStop = shouldStop, computed = 0 }
	local first = ctx.processed + 1
	local last, partial = ctx.processed, false
	for i = first, #ctx.comps do
		local states = {}
		for _, tier in ipairs(TIERS) do
			states[tier] = baseState(self, ctx.comps[i].rep, tier, ctx.context, budget)
			if not states[tier] then
				partial = true
				break
			end
		end
		if partial then
			break
		end
		ctx.base[i] = states
		last = i
	end
	if last >= first then
		graph:attachGhost(ctx.subject)
		for i = first, last do
			local comp = ctx.comps[i]
			local dooms = false
			for _, tier in ipairs(TIERS) do
				local newlyDead, died = cascade.extend(graph, ctx.base[i][tier], ctx.subject.key)
				if died then
					dooms = true
					ctx.doomed = true
					ctx.doomedCertain = ctx.doomedCertain or tier == 'certain'
				end
				for key in pairs(newlyDead) do
					ctx.newly[tier][key] = true
				end
			end
			if dooms then
				ctx.triggers[#ctx.triggers + 1] = comp.rep
				for _, member in ipairs(comp.members) do
					ctx.triggerMembers[#ctx.triggerMembers + 1] = member
				end
			end
		end
		graph:detachGhost(ctx.subject)
	end
	ctx.processed = last
	return buildResult(self, ctx, partial)
end

function Placement:resumeContext(ctx, shouldStop)
	local subject = ctx.subject
	if ctx.isNode then
		if self.graph.nodes[subject.key] ~= subject then
			return nil
		end
		self.graph:detachGhost(subject)
	end
	if ctx.version ~= self.versionOf() then
		ctx = newContext(self, subject, ctx.context, ctx.isNode)
	end
	local result = advance(self, ctx, shouldStop)
	if ctx.isNode then
		self.graph:attachGhost(subject)
	end
	return result
end

function Placement:evaluate(ghost, shouldStop)
	return advance(self, newContext(self, ghost, '', false), shouldStop)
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
	local result = advance(self, newContext(self, node, 'without:' .. tostring(key) .. ':', true), shouldStop)
	self.graph:attachGhost(node)
	return result
end

return Placement
