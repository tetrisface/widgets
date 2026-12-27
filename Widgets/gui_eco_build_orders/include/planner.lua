-- Finds the orders that make an economy grow fastest. Pure.
--
-- A plan is one queue of orders per builder. A builder whose queue has run out follows the rule
-- of thumb (policy.lua), so every plan plays to the end. The search walks through a plan and, at
-- each order, plays every other choice to the horizon: another order in its place, an order put in
-- before it, the order left out. It keeps the first change that plays out better and walks on.
-- A walk over an empty plan tries every choice against the rule of thumb alone.
-- Walks stop at a plan that no single change betters. A kick changes a few orders at random and
-- walks on from there: about one kick in four finds a better plan.

local Planner = {}

local function includeSibling(name)
	return include('Widgets/gui_eco_build_orders/include/' .. name .. '.lua')
end

local Policy = includeSibling('policy')

local floor = math.floor

-- A plan is worth the income it reaches. The metal it made on the way counts for this share only:
-- enough to put the plan that got there sooner first, too little to trade income for it.
local MADE_SHARE = 0.1
local MAX_WALKS = 12
local KICK_ORDERS = 3 -- orders a kick changes
local KICK_WALKS = 4

--- What a plan is worth, in metal: its income at the horizon over as long as the plan took, and a
--- share of the metal made on the way.
--- @param horizon number Seconds the plan covers
function Planner.score(economy, horizon)
	return economy:prospect() * horizon + economy.produced * MADE_SHARE
end

-- Orders from the queues first; then, and for an order that cannot be followed, the rule of thumb.
-- One builder's queue can be read a step ahead or behind, to try an order left out or put in.
local function follow(queues, shiftedKey, shift)
	return function(economy, builder, refused)
		if not refused then
			local queue = queues[builder.key]
			local at = builder.decisions + 1
			if builder.key == shiftedKey then
				at = at + shift
			end
			local token = queue and queue[at]
			if token ~= nil then
				return token
			end
		end
		return Policy.decide(economy, builder, refused)
	end
end

--- Plays a plan from the start state.
--- @param keepLog boolean Record every order in the result's `log`
--- @return table The economy at the horizon
function Planner.play(start, queues, untilTime, keepLog)
	local economy = start:clone()
	economy.log = keepLog and {} or nil
	return economy:run(untilTime, follow(queues))
end

-- The orders as they were given, per builder: the plan in full, with the rule of thumb's part.
local function queuesOf(log)
	local queues = {}
	for i = 1, #log do
		local entry = log[i]
		local queue = queues[entry.builder]
		if not queue then
			queue = {}
			queues[entry.builder] = queue
		end
		queue[#queue + 1] = entry.token
	end
	return queues
end

local function copyQueues(queues)
	local copy = {}
	for key, queue in pairs(queues) do
		local tokens = {}
		for i = 1, #queue do
			tokens[i] = queue[i]
		end
		copy[key] = tokens
	end
	return copy
end

--- One walk through a plan.
--- @param start table Economy; left as it is
--- @param queues table The plan to better; {} for none
--- @param settings table { horizon = seconds after the start, window = seconds after the start in
---   which orders are tried (default: all of them), plays = how many plays the walk may take
---   (default: as many as it needs; past them the orders stay as planned), pause = called
---   through every play, so a caller can spread the work over time }
--- @return table { queues, log, score, income, economy, plays }
function Planner.walk(start, queues, settings)
	local untilTime, horizon = start.time + settings.horizon, settings.horizon
	local pause, lastTried = settings.pause, start.time + (settings.window or settings.horizon)
	local maxPlays = settings.plays or math.huge
	queues = copyQueues(queues)
	local plays = 1
	local bestScore = Planner.score(Planner.play(start, queues, untilTime), horizon)

	-- Plays the economy on from this order with one change to the builder's queue. Every try
	-- plays in the same copy: its result is read before the next one starts.
	local trial
	local function try(economy, builder, token, shift)
		trial = economy:clone(trial)
		if not trial:assign(trial.builders[builder.index], token) then
			return nil
		end
		-- The copy was made while the builders were being asked: it asks the rest of them first.
		trial.changed = true
		plays = plays + 1
		return Planner.score(trial:run(untilTime, follow(queues, builder.key, shift), pause), horizon)
	end

	local function decide(economy, builder, refused)
		if refused then
			return Policy.decide(economy, builder, refused)
		end
		local key, at = builder.key, builder.decisions + 1
		local queue = queues[key]
		if not queue then
			queue = {}
			queues[key] = queue
		end
		-- Past the end of its queue the builder's order is the rule of thumb's, tried like any other.
		local planned = queue[at] or Policy.decide(economy, builder)
		if economy.time > lastTried or plays >= maxPlays then
			queue[at] = planned
			return planned
		end
		local change, changed, changedScore = nil, nil, bestScore
		local choices = economy:choices(builder)
		for i = 1, #choices do
			local token = choices[i]
			if token ~= planned then
				local score = try(economy, builder, token, 0)
				if score and score > changedScore then
					change, changed, changedScore = 'replace', token, score
				end
			end
			if queue[at] then
				local score = try(economy, builder, token, -1)
				if score and score > changedScore then
					change, changed, changedScore = 'insert', token, score
				end
			end
		end
		if queue[at + 1] then
			local score = try(economy, builder, queue[at + 1], 1)
			if score and score > changedScore then
				change, changed, changedScore = 'remove', queue[at + 1], score
			end
		end
		if change == 'insert' then
			table.insert(queue, at, changed)
		elseif change == 'remove' then
			table.remove(queue, at)
		else
			queue[at] = changed or planned
		end
		bestScore = changedScore
		return queue[at]
	end

	local economy = start:clone()
	economy.log = {}
	economy:run(untilTime, decide, pause)
	return {
		queues = queuesOf(economy.log),
		log = economy.log,
		score = Planner.score(economy, horizon),
		income = economy:income(),
		economy = economy,
		plays = plays,
	}
end

--- Walks through the plan again and again until a walk finds nothing better.
--- @param settings table Planner.walk's, and seed = the queues to start from
function Planner.search(start, settings)
	local best = Planner.walk(start, settings.seed or {}, settings)
	for _ = 2, settings.walks or MAX_WALKS do
		local plan = Planner.walk(start, best.queues, settings)
		plan.plays = plan.plays + best.plays
		if plan.score <= best.score then
			best.plays = plan.plays
			break
		end
		best = plan
	end
	return best
end

-- A random generator of its own, so a search gives the same plan each time.
local function generator(seed)
	local state = seed * 7919 % 2147483646 + 1
	return function(n)
		state = state * 16807 % 2147483647
		return state % n + 1
	end
end

--- Kicks a plan and searches on from the kicked one.
--- @param plan table Planner.search result
--- @param settings table Planner.walk's, and kick = which kick this is (another number, another kick)
--- @return table The plan found, or `plan` itself when that is no better
function Planner.kick(start, plan, settings)
	local random = generator(settings.kick)
	local options, names = start.catalog.options, start.catalog.names
	local queues, keys = copyQueues(plan.queues), {}
	for key in pairs(queues) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	for _ = 1, KICK_ORDERS do
		local key = keys[random(#keys)]
		local queue, builds = queues[key], options[names[key:match('^(.*)#')]].builds
		if #queue > 0 and #builds > 0 then
			queue[random(#queue)] = builds[random(#builds)]
		end
	end
	local kicked = Planner.search(start, { horizon = settings.horizon, window = settings.window, plays = settings.plays, pause = settings.pause, seed = queues, walks = KICK_WALKS })
	kicked.plays = kicked.plays + plan.plays
	if kicked.score > plan.score then
		return kicked
	end
	plan.plays = kicked.plays
	return plan
end

--- The orders of a plan in the sequence they are given, for a reader.
--- @return table[] { time, builder, token, def and label = what is built or helped with (nil
---   for a wait), assists, started, finished }
function Planner.steps(plan)
	local steps = {}
	for i = 1, #plan.log do
		local entry = plan.log[i]
		steps[i] = {
			time = floor(entry.time + 0.5),
			builder = entry.builder,
			token = entry.token,
			def = entry.option and entry.option.id,
			label = entry.option and entry.option.label,
			assists = entry.token == 'assist',
			started = entry.started,
			finished = entry.finished,
		}
	end
	return steps
end

return Planner
