-- One team's economy played forward in time: stock, income, builders and what they build. Pure.
-- Between two events every flow is constant, so the model jumps from event to event (a building
-- done, a builder arrived, a stock empty or full) and is exact in between.
--
-- The ground is two kinds of places: the base, where everything without a site is built and where
-- construction turrets reach, and the sites (metal spots, geothermal vents) a builder walks to.
-- luacheck: globals setmetatable

local Economy = {}
Economy.__index = Economy

local EPSILON = 1e-6
-- The converters hold the energy stock near their level, not on it: within this share of the
-- storage below it they still take what is left over.
local LEVEL_BAND = 0.01
local huge, min, max, sqrt = math.huge, math.min, math.max, math.sqrt

Economy.ASSIST, Economy.WAIT = 'assist', 'wait'
local ASSIST, WAIT = Economy.ASSIST, Economy.WAIT

-- What the engine and the game fix. A caller overrides what it has measured.
Economy.RULES = {
	conversionLevel = 0.75, -- converters run while the energy stock is above this share of the storage
	buildRate = 1, -- build time done per second by one point of build power
	placeSeconds = 1, -- a builder's steps and turn before it starts a building in the base
	-- Measured in the engine on Supreme Isthmus (tests/engine/run_eco_build_order.ps1):
	-- Walking time over the time of a straight line at full speed: paths bend, builders turn and
	-- speed up. 1.3 for constructors on trips of about a minute, 1.2 for the commander on short ones.
	walkFactor = 1.3,
	-- A builder that flies goes straight, but brakes and closes in at the end of each trip.
	landSeconds = 9,
	waitSeconds = 15, -- how long a builder told to wait stays idle
	incomeMultiplier = 1,
	-- Quick start (game_quick_start.lua): a build costs its metal, its energy over 60 and its build
	-- time over 300 of the budget, and one that is paid to nine tenths is finished.
	budgetEnergy = 60,
	budgetBuildTime = 300,
	builtEnough = 0.9,
}

local join

-- Makes `into` the same flat table as `from`, with as little new memory as it takes.
local function copyInto(into, from)
	for key in pairs(into) do
		if from[key] == nil then
			into[key] = nil
		end
	end
	for key, value in pairs(from) do
		into[key] = value
	end
	return into
end

-- A list of flat records, copied into the records an old list has where it can.
local function copyRecords(records, old)
	local copies = old or {}
	for i = 1, #records do
		copies[i] = copyInto(copies[i] or {}, records[i])
	end
	for i = #copies, #records + 1, -1 do
		copies[i] = nil
	end
	return copies
end

local function contains(list, value)
	for i = 1, #list do
		if list[i] == value then
			return true
		end
	end
	return false
end

--- @param catalog table Catalog.new result
--- @param start table { time, metal, energy, metalStorage, energyStorage, base = { x, z },
---   units = { { def, x, z, site = index of the site it stands on, job = index of the job it works on,
---   guard = index of the unit it guards }, ... } finished units,
---   jobs = { { def, x, z, progress, site }, ... } what is being built,
---   sites = { { kind, x, z, worth, level = 0 }, ... }, rules = overrides of Economy.RULES,
---   quick = { budget, range, discount } the game's quick start: a budget that builds at once what
---   the units marked `quick = true` are told to build within the range of the base, and what the
---   team's first factory is given }
function Economy.new(catalog, start)
	local rules = {}
	for key, value in pairs(Economy.RULES) do
		rules[key] = start.rules and start.rules[key] or value
	end
	local self = setmetatable({
		catalog = catalog,
		rules = rules,
		base = start.base,
		time = start.time or 0,
		metal = start.metal,
		energy = start.energy,
		metalStorage = start.metalStorage,
		energyStorage = start.energyStorage,
		metalIncome = 0,
		energyIncome = 0,
		convertCapacity = 0,
		converters = {}, -- { efficiency, capacity }, the best first
		builders = {},
		jobs = {}, -- what is being built
		nextJob = 1,
		timers = 0, -- builders that walk or wait
		changed = true, -- a builder or a job came or went since the builders were last asked
		-- The sites themselves never change and are shared with every copy. What stands on a
		-- site and whether a builder is on its way to it are numbers apart: a copy is made for
		-- every order the planner tries, and forty records each time is most of its garbage.
		sites = start.sites or {},
		siteLevel = {},
		siteReserved = {},
		counts = {}, -- finished units by def id
		born = {}, -- builders so far by def id, for their keys
		wasted = { metal = 0, energy = 0 },
		stalled = 0, -- seconds in which a missing resource slowed the builders
		produced = 0, -- metal made since the start
		log = nil, -- set to {} to record every order
		quick = start.quick and { budget = start.quick.budget or 0, range = start.quick.range or 0, discount = start.quick.discount or 0 } or nil,
	}, Economy)
	for i, site in ipairs(self.sites) do
		self.siteLevel[i], self.siteReserved[i] = site.level or 0, false
	end
	local jobs = {}
	for i, entry in ipairs(start.jobs or {}) do
		local option = catalog.options[entry.def]
		if option then
			jobs[i] = { id = self.nextJob, option = option, x = entry.x, z = entry.z, site = entry.site, progress = entry.progress, power = 0 }
			self.nextJob = self.nextJob + 1
			self.jobs[#self.jobs + 1] = jobs[i]
			if self.sites[entry.site] then
				self.siteReserved[entry.site] = true
			end
		end
	end
	local builderOf = {} -- by index in start.units
	for i, unit in ipairs(start.units or {}) do
		local option = catalog.options[unit.def]
		if option then
			self:add(option, unit.x or self.base.x, unit.z or self.base.z, unit.site)
			if option.buildPower > 0 then
				builderOf[i] = self.builders[#self.builders]
				builderOf[i].quick = unit.quick
				if jobs[unit.job] then
					join(self, builderOf[i], jobs[unit.job])
				end
			end
		end
	end
	for i, unit in ipairs(start.units or {}) do
		if builderOf[i] and builderOf[unit.guard] then
			builderOf[i].guard = builderOf[unit.guard].index
		end
	end
	return self
end

--- A copy that plays on by itself. Orders are not recorded in it.
--- @param old table|nil A copy that is no longer needed: its tables are used again. The planner
---   makes a copy for every order it tries, and a fresh one each time is most of its garbage.
function Economy:clone(old)
	old = old or {}
	local builders, jobs, converters = old.builders, old.jobs, old.converters
	local siteLevel, siteReserved = old.siteLevel or {}, old.siteReserved or {}
	local counts, born, wasted, quick = old.counts or {}, old.born or {}, old.wasted or {}, old.quick or {}
	local copy = setmetatable(copyInto(old, self), Economy)
	copy.builders = copyRecords(self.builders, builders)
	copy.jobs = copyRecords(self.jobs, jobs)
	copy.converters = copyRecords(self.converters, converters)
	for i = 1, #self.sites do
		siteLevel[i], siteReserved[i] = self.siteLevel[i], self.siteReserved[i]
	end
	copy.siteLevel, copy.siteReserved = siteLevel, siteReserved
	copy.counts, copy.born = copyInto(counts, self.counts), copyInto(born, self.born)
	copy.wasted = copyInto(wasted, self.wasted)
	copy.quick = self.quick and copyInto(quick, self.quick)
	-- The log's entries stay the original's: the copy must not write its own times into them.
	copy.log = nil
	for i = 1, #copy.jobs do
		copy.jobs[i].entry = nil
	end
	for i = 1, #copy.builders do
		copy.builders[i].entry = nil
	end
	return copy
end

-- Metal per second the converters make from this much energy per second, the best ones first.
function Economy:converted(energy)
	local metal = 0
	for i = 1, #self.converters do
		if energy <= 0 then
			break
		end
		local tier = self.converters[i]
		local used = min(energy, tier.capacity)
		metal = metal + used * tier.efficiency
		energy = energy - used
	end
	return metal
end

--- Metal per second this economy keeps making when nothing is built: extractors, makers, and
--- the converters on the energy that is left over.
function Economy:income()
	return self.metalIncome + self:converted(min(max(0, self.energyIncome), self.convertCapacity))
end

--- The income with every job under way counted for the share of it that is built. A plan is
--- judged by this: a building that is done a moment after the horizon still counts for most of
--- what it gives.
function Economy:prospect()
	local metal, energy, capacity, converted = self.metalIncome, self.energyIncome, self.convertCapacity, 0
	local multiplier = self.rules.incomeMultiplier
	for i = 1, #self.jobs do
		local job = self.jobs[i]
		local option, share = job.option, min(1, job.progress)
		local site = self.sites[job.site]
		metal = metal + share * option.metalIncome * multiplier
		energy = energy + share * option.energyIncome * (option.energyIncome > 0 and multiplier or 1)
		if site and site.kind == 'metal' then
			metal = metal + share * (option.siteLevel - self.siteLevel[job.site]) * site.worth * multiplier
		elseif site then
			energy = energy - share * self.siteLevel[job.site] * multiplier
		end
		if option.converts then
			capacity = capacity + share * option.converts.capacity
			converted = converted + share * option.converts.capacity * option.converts.efficiency
		end
	end
	-- The converters under way are counted at their own rate; they run only as far as energy is left.
	local spare = max(0, energy)
	local running = self:converted(min(spare, self.convertCapacity))
	local coming = capacity > self.convertCapacity and converted * min(1, max(0, spare - self.convertCapacity) / (capacity - self.convertCapacity)) or 0
	return metal + running + coming
end

local function addConverter(self, converts)
	local converters = self.converters
	self.convertCapacity = self.convertCapacity + converts.capacity
	for i = 1, #converters do
		if converters[i].efficiency == converts.efficiency then
			converters[i].capacity = converters[i].capacity + converts.capacity
			return
		end
	end
	local at = #converters + 1
	while at > 1 and converters[at - 1].efficiency < converts.efficiency do
		converters[at] = converters[at - 1]
		at = at - 1
	end
	converters[at] = { efficiency = converts.efficiency, capacity = converts.capacity }
end

-- A finished unit joins the economy. On a site it takes the place of what stood there.
function Economy:add(option, x, z, siteIndex)
	local multiplier = self.rules.incomeMultiplier
	self.counts[option.id] = (self.counts[option.id] or 0) + 1
	self.metalIncome = self.metalIncome + option.metalIncome * multiplier
	self.energyIncome = self.energyIncome + option.energyIncome * (option.energyIncome > 0 and multiplier or 1)
	self.metalStorage = self.metalStorage + option.metalStorage
	self.energyStorage = self.energyStorage + option.energyStorage
	local site = self.sites[siteIndex]
	if site then
		if site.kind == 'metal' then
			self.metalIncome = self.metalIncome + (option.siteLevel - self.siteLevel[siteIndex]) * site.worth * multiplier
		else
			self.energyIncome = self.energyIncome - self.siteLevel[siteIndex] * multiplier
		end
		self.siteLevel[siteIndex], self.siteReserved[siteIndex] = option.siteLevel, false
	end
	if option.converts then
		addConverter(self, option.converts)
	end
	if option.buildPower > 0 then
		local born = (self.born[option.id] or 0) + 1
		self.born[option.id] = born
		local builders = self.builders
		builders[#builders + 1] = {
			index = #builders + 1,
			key = option.name .. '#' .. born,
			def = option.id,
			x = x,
			z = z,
			decisions = 0,
			state = 'idle',
		}
		self.changed = true
	end
end

local function findJob(self, id)
	local jobs = self.jobs
	for i = 1, #jobs do
		if jobs[i].id == id then
			return jobs[i]
		end
	end
end

-- Seconds a builder needs to get within reach of a place.
local function travelSeconds(self, option, builder, x, z)
	if not option.speed then
		return 0
	end
	local dx, dz = x - builder.x, z - builder.z
	local seconds = max(0, sqrt(dx * dx + dz * dz) - option.buildRange) / option.speed
	if option.flies then
		return seconds > 0 and seconds + self.rules.landSeconds or 0
	end
	return seconds * self.rules.walkFactor
end

local function reaches(option, builder, x, z)
	if option.speed then
		return true
	end
	local dx, dz = x - builder.x, z - builder.z
	return dx * dx + dz * dz <= option.buildRange * option.buildRange
end

-- The site that pays most per second of walking and building, among those this option improves.
local function bestSite(self, builder, builderOption, option)
	local best, bestScore, bestTravel
	local buildSeconds = option.buildTime / builderOption.buildPower
	local levels, reserved = self.siteLevel, self.siteReserved
	for i = 1, #self.sites do
		local site = self.sites[i]
		if site.kind == option.site and not reserved[i] and levels[i] < option.siteLevel and reaches(builderOption, builder, site.x, site.z) then
			local travel = travelSeconds(self, builderOption, builder, site.x, site.z)
			local gain = (option.siteLevel - levels[i]) * (site.kind == 'metal' and site.worth or 1)
			local score = gain / (travel + buildSeconds)
			if not bestScore or score > bestScore then
				best, bestScore, bestTravel = i, score, travel
			end
		end
	end
	return best, bestTravel
end

--- The site this builder would put the option on, the seconds it walks there, and the level of
--- what stands on the site now.
function Economy:site(builder, option)
	local index, travel = bestSite(self, builder, self.catalog.options[builder.def], option)
	return self.sites[index], travel, self.siteLevel[index]
end

-- The job a builder helps most: the one with the most seconds left, among those it reaches.
-- A builder that guards another one helps with that one's job only.
local function bestJob(self, builder, option)
	if builder.guard then
		local guarded = self.builders[builder.guard]
		local job = guarded.state == 'build' and findJob(self, guarded.job)
		return job and job.id ~= builder.job and reaches(option, builder, job.x, job.z) and job or nil
	end
	local best, bestLeft
	for i = 1, #self.jobs do
		local job = self.jobs[i]
		if job.id ~= builder.job and reaches(option, builder, job.x, job.z) then
			local left = (1 - job.progress) * job.option.buildTime / max(job.power, 1)
			if not bestLeft or left > bestLeft then
				best, bestLeft = job, left
			end
		end
	end
	return best
end

-- A builder walks or waits until `due`; nil ends that.
local function setDue(self, builder, due)
	if due and not builder.due then
		self.timers = self.timers + 1
	elseif builder.due and not due then
		self.timers = self.timers - 1
	end
	builder.due = due
end

local function record(self, builder, token, option)
	builder.decisions = builder.decisions + 1
	builder.entry = nil
	if self.log then
		local entry = { time = self.time, builder = builder.key, token = token, option = option }
		self.log[#self.log + 1] = entry
		builder.entry = entry
	end
end

function join(self, builder, job)
	job.power = job.power + self.catalog.options[builder.def].buildPower
	setDue(self, builder, nil)
	builder.state, builder.job, builder.task = 'build', job.id, nil
	if self.catalog.options[builder.def].speed then
		builder.x, builder.z = job.x, job.z
	end
end

local function startJob(self, builder, option, x, z, siteIndex)
	local job = { id = self.nextJob, option = option, x = x, z = z, site = siteIndex, progress = 0, power = 0, entry = builder.entry }
	self.nextJob = self.nextJob + 1
	self.jobs[#self.jobs + 1] = job
	if builder.entry then
		builder.entry.started = self.time
	end
	join(self, builder, job)
	self.changed = true
end

-- What quick start pays of a building: from the budget, from the factory discount, and its cost.
local function quickPays(self, builder, built, x, z)
	local quick, rules = self.quick, self.rules
	local cost = built.metal + built.energy / rules.budgetEnergy + built.buildTime / rules.budgetBuildTime
	if not quick or cost <= 0 then
		return 0, 0, cost
	end
	local discount = built.discountable and min(quick.discount, cost) or 0
	local dx, dz = x - self.base.x, z - self.base.z
	local inRange = builder.quick and dx * dx + dz * dz <= quick.range * quick.range
	return inRange and min(quick.budget, cost - discount) or 0, discount, cost
end

--- The share of a building that the game's quick start pays when this builder is told to build it
--- at this place now: 1 for one that stands at once.
function Economy:quickShare(builder, built, x, z)
	local budget, discount, cost = quickPays(self, builder, built, x, z)
	local share = cost > 0 and (budget + discount) / cost or 0
	return share > self.rules.builtEnough and 1 or share
end

--- What this builder can be told now: def ids to build, ASSIST and, for a factory, WAIT.
function Economy:choices(builder)
	local option = self.catalog.options[builder.def]
	local choices = {}
	for i = 1, #option.builds do
		local built = self.catalog.options[option.builds[i]]
		if not built.site or bestSite(self, builder, option, built) then
			choices[#choices + 1] = built.id
		end
	end
	if option.assists and bestJob(self, builder, option) then
		choices[#choices + 1] = ASSIST
	end
	if option.factory then
		choices[#choices + 1] = WAIT
	end
	return choices
end

--- Gives an idle builder its next order. False when the order cannot be followed now.
function Economy:assign(builder, token)
	local option = self.catalog.options[builder.def]
	if token == WAIT then
		record(self, builder, token)
		setDue(self, builder, self.time + self.rules.waitSeconds)
		builder.state = 'wait'
		return true
	end
	if token == ASSIST then
		local job = option.assists and bestJob(self, builder, option)
		if not job then
			return false
		end
		-- A construction turret helps by itself: that is no order of the plan.
		if option.speed then
			record(self, builder, token, job.option)
		end
		local travel = travelSeconds(self, option, builder, job.x, job.z)
		if travel > 0 then
			setDue(self, builder, self.time + travel)
			builder.state, builder.job, builder.task = 'move', job.id, nil
		else
			join(self, builder, job)
		end
		return true
	end
	local built = self.catalog.options[token]
	if not built or not contains(option.builds, token) then
		return false
	end
	if option.factory then
		record(self, builder, token, built)
		startJob(self, builder, built, builder.x, builder.z)
		return true
	end
	local x, z, siteIndex, travel = self.base.x, self.base.z
	if built.site then
		siteIndex, travel = bestSite(self, builder, option, built)
		if not siteIndex then
			return false
		end
		local site = self.sites[siteIndex]
		self.siteReserved[siteIndex] = true
		x, z = site.x, site.z
	else
		travel = travelSeconds(self, option, builder, x, z) + self.rules.placeSeconds
	end
	record(self, builder, token, built)
	local share = self:quickShare(builder, built, x, z)
	if share > 0 then
		-- Quick start puts the building there at once, as far as it pays for it. The builder is
		-- free for its next order, or goes to finish the rest.
		local budget, discount = quickPays(self, builder, built, x, z)
		self.quick.budget = self.quick.budget - budget
		self.quick.discount = discount > 0 and 0 or self.quick.discount
		self.changed = true
		if builder.entry then
			builder.entry.started = self.time
		end
		if share >= 1 then
			if builder.entry then
				builder.entry.finished = self.time
			end
			self:add(built, x, z, siteIndex)
			return true
		end
		local job = { id = self.nextJob, option = built, x = x, z = z, site = siteIndex, progress = share, power = 0, entry = builder.entry }
		self.nextJob = self.nextJob + 1
		self.jobs[#self.jobs + 1] = job
		if travel > 0 then
			setDue(self, builder, self.time + travel)
			builder.state, builder.job, builder.task = 'move', job.id, nil
		else
			join(self, builder, job)
		end
		return true
	end
	if travel > 0 then
		setDue(self, builder, self.time + travel)
		builder.state, builder.task = 'move', token
		builder.targetX, builder.targetZ, builder.targetSite = x, z, siteIndex
	else
		startJob(self, builder, built, x, z, siteIndex)
	end
	return true
end

local function release(self, builder)
	setDue(self, builder, nil)
	builder.state, builder.job, builder.task = 'idle', nil, nil
	self.changed = true
end

local function arrive(self, builder)
	if builder.state == 'wait' then
		return release(self, builder)
	end
	local option = self.catalog.options[builder.def]
	if builder.task then
		builder.x, builder.z = builder.targetX, builder.targetZ
		return startJob(self, builder, self.catalog.options[builder.task], builder.targetX, builder.targetZ, builder.targetSite)
	end
	local job = findJob(self, builder.job)
	if job and option then
		return join(self, builder, job)
	end
	release(self, builder)
end

local function complete(self, index)
	local jobs = self.jobs
	local job = jobs[index]
	jobs[index] = jobs[#jobs]
	jobs[#jobs] = nil
	if job.entry then
		job.entry.finished = self.time
	end
	for i = 1, #self.builders do
		local builder = self.builders[i]
		if builder.job == job.id then
			release(self, builder)
		end
	end
	-- What a factory makes leaves it into the base.
	local x, z = job.x, job.z
	if job.option.speed then
		x, z = self.base.x, self.base.z
	end
	self:add(job.option, x, z, job.site)
	self.changed = true
end

-- Seconds until a stock moving at `net` meets the next of its marks.
local function untilMark(stock, net, low, high)
	if net > EPSILON then
		return stock < low - EPSILON and (low - stock) / net or stock < high - EPSILON and (high - stock) / net or huge
	elseif net < -EPSILON then
		return stock > low + EPSILON and (stock - low) / -net or stock > EPSILON and stock / -net or huge
	end
	return huge
end

-- Plays on to the next event, or to `untilTime` when that comes first.
function Economy:step(untilTime)
	local rules, jobs = self.rules, self.jobs
	-- Quick start is over once time moves on: what is left of its budget comes back as metal.
	if self.quick and self.quick.budget > 0 then
		self.metal = min(self.metalStorage, self.metal + self.quick.budget)
		self.quick.budget = 0
	end
	local demandMetal, demandEnergy = 0, 0
	for i = 1, #jobs do
		local job = jobs[i]
		local rate = job.power * rules.buildRate / job.option.buildTime
		job.rate = rate
		demandMetal = demandMetal + rate * job.option.metal
		demandEnergy = demandEnergy + rate * job.option.energy
	end

	local level = rules.conversionLevel * self.energyStorage
	local aboveLevel = self.energy > level + EPSILON
	local atLevel = not aboveLevel and self.energy >= level - LEVEL_BAND * self.energyStorage
	local hasMetal, hasEnergy = self.metal > EPSILON, self.energy > EPSILON
	-- An empty stock slows every builder to what the income pays for. Converted metal is income
	-- too and depends on the energy the builders leave, so the two settle in a few rounds.
	local throttle, usedEnergy, madeMetal = 1, 0, 0
	for _ = 1, 3 do
		local surplus = self.energyIncome - throttle * demandEnergy
		usedEnergy = aboveLevel and self.convertCapacity or atLevel and max(0, min(self.convertCapacity, surplus)) or 0
		madeMetal = self:converted(usedEnergy)
		local limit = 1
		if not hasMetal and demandMetal > 0 then
			limit = min(limit, max(0, self.metalIncome + madeMetal) / demandMetal)
		end
		if not hasEnergy and demandEnergy > 0 then
			limit = min(limit, max(0, self.energyIncome) / demandEnergy)
		end
		if limit == throttle then
			break
		end
		throttle = limit
	end
	local metalNet = self.metalIncome + madeMetal - throttle * demandMetal
	local energyNet = self.energyIncome - usedEnergy - throttle * demandEnergy

	local dt = untilTime - self.time
	for i = 1, #jobs do
		local speed = throttle * jobs[i].rate
		if speed > 0 then
			dt = min(dt, (1 - jobs[i].progress) / speed)
		end
	end
	if self.timers > 0 then
		for i = 1, #self.builders do
			local due = self.builders[i].due
			if due then
				dt = min(dt, due - self.time)
			end
		end
	end
	dt = min(dt, untilMark(self.metal, metalNet, 0, self.metalStorage), untilMark(self.energy, energyNet, level, self.energyStorage))
	dt = max(dt, 0)

	for i = 1, #jobs do
		jobs[i].progress = jobs[i].progress + throttle * jobs[i].rate * dt
	end
	local metal, energy = self.metal + metalNet * dt, self.energy + energyNet * dt
	if metal > self.metalStorage then
		self.wasted.metal = self.wasted.metal + metal - self.metalStorage
		metal = self.metalStorage
	end
	if energy > self.energyStorage then
		self.wasted.energy = self.wasted.energy + energy - self.energyStorage
		energy = self.energyStorage
	end
	-- A stock that came down to the level stays on it, so the converters see it there.
	if energy > level and energy < level + EPSILON then
		energy = level
	end
	self.metal, self.energy = max(0, metal), max(0, energy)
	self.produced = self.produced + (self.metalIncome + madeMetal) * dt
	if throttle < 1 then
		self.stalled = self.stalled + dt
	end
	self.time = self.time + dt
	self.throttle, self.metalNet, self.energyNet = throttle, metalNet, energyNet

	for i = #jobs, 1, -1 do
		if jobs[i].progress >= 1 - EPSILON then
			complete(self, i)
		end
	end
	if self.timers > 0 then
		for i = 1, #self.builders do
			local builder = self.builders[i]
			if builder.due and builder.due <= self.time + EPSILON then
				arrive(self, builder)
			end
		end
	end
end

-- Asks every idle builder for its order. A construction turret helps without being asked.
function Economy:dispatch(decide)
	if not self.changed then
		return
	end
	self.changed = false
	local i = 1
	while self.builders[i] do
		local builder = self.builders[i]
		if builder.state == 'idle' then
			local option = self.catalog.options[builder.def]
			local isTurret = builder.guard or not option.speed and not option.factory and #option.builds == 0
			local token = isTurret and ASSIST or decide(self, builder)
			-- An order that cannot be followed is asked for once more. A builder left without one
			-- stands until something changes.
			if not self:assign(builder, token) and not isTurret then
				self:assign(builder, decide(self, builder, token))
			end
		end
		i = i + 1
	end
end

--- Plays the economy to a time. Idle builders get their orders from `decide(economy, builder,
--- refused)`, which returns a def id to build, Economy.ASSIST or Economy.WAIT; `refused` is the
--- order it gave before, when the builder could not follow it.
--- @param pause function|nil Called after every event, so a caller can spread the work over time
function Economy:run(untilTime, decide, pause)
	while true do
		self:dispatch(decide)
		-- An order given now can start a job at once and so leave another builder able to help.
		if not self.changed then
			if self.time >= untilTime - EPSILON then
				return self
			end
			self:step(untilTime)
			if pause then
				pause()
			end
		end
	end
end

return Economy
