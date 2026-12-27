-- The rule of thumb that gives a builder its next order when the plan has none. The planner tries
-- every other order against it, so it only has to be sound, not clever. Pure.
--
-- A builder builds what pays for itself soonest, the wait for its cost included. While energy runs
-- out only energy counts. While both stocks last long at the rate they are spent, more build power
-- comes first.

local Policy = {}

local min, max, huge = math.min, math.max, math.huge

local ASSIST, WAIT = 'assist', 'wait'

local CONVERSION_FALLBACK = 1 / 70 -- metal per energy, when the game has no converter
local RUNWAY = 20 -- seconds of building the energy stock must cover
-- More build power pays while the metal stock lasts this long and the energy stock that long.
local METAL_LASTS, ENERGY_LASTS = 90, 45
local LONG_JOB = 10 -- seconds a job must have left before a builder goes to help with it

local function isMadeOrComing(economy, defID)
	if economy.born[defID] then
		return true
	end
	for i = 1, #economy.jobs do
		if economy.jobs[i].option.id == defID then
			return true
		end
	end
	for i = 1, #economy.builders do
		if economy.builders[i].task == defID then
			return true
		end
	end
	return false
end

local function hasFactory(economy)
	local options = economy.catalog.options
	for defID in pairs(economy.born) do
		if options[defID].factory then
			return true
		end
	end
	for i = 1, #economy.jobs do
		if economy.jobs[i].option.factory then
			return true
		end
	end
	for i = 1, #economy.builders do
		local task = economy.builders[i].task
		if task and options[task].factory then
			return true
		end
	end
	return false
end

-- What the jobs under way take per second at full speed, and the seconds the longest has left.
local function demand(economy)
	local metal, energy, longest = 0, 0, 0
	local buildRate = economy.rules.buildRate
	for i = 1, #economy.jobs do
		local job = economy.jobs[i]
		local rate = job.power * buildRate / job.option.buildTime
		metal, energy = metal + rate * job.option.metal, energy + rate * job.option.energy
		if job.power > 0 then
			longest = max(longest, (1 - job.progress) / rate)
		end
	end
	return metal, energy, longest
end

-- Seconds a stock lasts at what goes out and comes in.
local function lasts(stock, income, spent)
	return spent > income and stock / (spent - income) or huge
end

-- True when the economy can pay for more build power: with this builder at work on it, both
-- stocks still last long.
local function feeds(economy, demandMetal, demandEnergy, builderOption, built)
	local rate = builderOption.buildPower * economy.rules.buildRate / built.buildTime
	return built.metal <= economy.metal and built.energy <= economy.energy
		and lasts(economy.metal, economy.metalIncome, demandMetal + rate * built.metal) > METAL_LASTS
		and lasts(economy.energy, economy.energyIncome, demandEnergy + rate * built.energy) > ENERGY_LASTS
end

-- A factory makes each kind of builder it can once, and more while the economy can pay for them.
local function factoryOrder(economy, option, demandMetal, demandEnergy)
	local options = economy.catalog.options
	local best, bestValue
	for i = 1, #option.builds do
		local built = options[option.builds[i]]
		if #built.builds > 0 and not isMadeOrComing(economy, built.id) then
			return built.id
		end
		local value = built.buildPower / built.metal
		if (not bestValue or value > bestValue) and feeds(economy, demandMetal, demandEnergy, option, built) then
			best, bestValue = built.id, value
		end
	end
	return best or WAIT
end

-- Seconds until the stock and what comes in on top of the jobs under way cover a cost.
local function waitFor(cost, stock, net)
	if cost <= stock then
		return 0
	end
	return net > 0 and (cost - stock) / net or huge
end

-- Build power per metal that building this adds: its own, or for the team's first factory that of
-- the best builder it makes, with the builder's cost.
local function powerPerMetal(economy, built, factoryMade)
	if not built.factory then
		return built.buildPower / built.metal
	end
	local perMetal = 0
	for i = 1, factoryMade and 0 or #built.builds do
		local made = economy.catalog.options[built.builds[i]]
		perMetal = max(perMetal, made.buildPower / (built.metal + made.metal))
	end
	return perMetal
end

--- @param refused any The order this builder could not follow, when it is asked again
--- @return number|string A def id to build, 'assist' or 'wait'
function Policy.decide(economy, builder, refused)
	local options = economy.catalog.options
	local option = options[builder.def]
	if refused then
		local choices = economy:choices(builder)
		for i = 1, #choices do
			if choices[i] ~= refused then
				return choices[i]
			end
		end
		return WAIT
	end

	local demandMetal, demandEnergy, longest = demand(economy)
	if option.factory then
		return factoryOrder(economy, option, demandMetal, demandEnergy)
	end
	local metalNet, energyNet = economy.metalIncome - demandMetal, economy.energyIncome - demandEnergy
	local energyShort = energyNet < 0 and economy.energy < -energyNet * RUNWAY
	local price = economy.catalog.conversion > 0 and economy.catalog.conversion or CONVERSION_FALLBACK
	local spareEnergy = max(0, economy.energyIncome - economy.convertCapacity)
	local factoryMade = hasFactory(economy)

	local best, bestPayback = nil, huge
	local power, bestPower = nil, 0
	for i = 1, #option.builds do
		local built = options[option.builds[i]]
		local seconds = built.buildTime / option.buildPower
		local metal, energy = built.metalIncome, built.energyIncome
		local site
		if built.site then
			local travel, level
			site, travel, level = economy:site(builder, built)
			if site then
				seconds = seconds + travel
				if site.kind == 'metal' then
					metal = metal + (built.siteLevel - level) * site.worth
				else
					energy = energy - level
				end
			end
		end
		if built.converts then
			metal = metal + min(built.converts.capacity, spareEnergy) * built.converts.efficiency
		end
		-- While energy runs out only energy counts.
		local value = energyShort and energy or metal + energy * price
		if value > 0 and (not built.site or site) then
			-- What the game's quick start pays for costs neither resources nor time.
			local left = 1 - economy:quickShare(builder, built, site and site.x or economy.base.x, site and site.z or economy.base.z)
			seconds = max(seconds * left, waitFor(built.metal * left, economy.metal, metalNet), waitFor(built.energy * left, economy.energy, energyNet))
			local payback = seconds + (built.metal + built.energy * price) * left / value
			if payback < bestPayback then
				best, bestPayback = built.id, payback
			end
		end
		if built.buildPower > 0 then
			local perMetal = powerPerMetal(economy, built, factoryMade)
			if perMetal > bestPower and feeds(economy, demandMetal, demandEnergy, option, built) then
				power, bestPower = built.id, perMetal
			end
		end
	end
	if power and not energyShort then
		return power
	end
	-- With an empty stock a new building only takes resources from the ones under way.
	local stalled = (economy.throttle or 1) < 1 and not energyShort
	if option.assists and longest > LONG_JOB and (stalled or not best) then
		return ASSIST
	end
	return best or (option.assists and longest > 0 and ASSIST) or WAIT
end

return Policy
