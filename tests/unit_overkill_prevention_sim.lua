-- Run with: lua tests/unit_overkill_prevention_sim.lua [seeds per row, default 40] [table name or all] [flat|hills|ridge, default hills]
-- Tables: fair, mirrored, rushed, latency, lead, search, budget (ground model), air (air model).
-- luacheck: globals dofile print arg
-- Fights armies in the battle model, with and without the overkill prevention director, and
-- prints how the directed army does. Each seed is fought from both sides of the field, so that
-- neither side has an edge.

local Battle = dofile('tests/unit_overkill_prevention_battle.lua')
local Air = dofile('tests/unit_overkill_prevention_air.lua')

local SEEDS = tonumber(arg and arg[1]) or 40
local ONLY = arg and arg[2] ~= 'all' and arg[2]
local TERRAIN = arg and arg[3] or 'hills'
local MAX_FRAMES = 30 * 600
-- The last planes of an air battle can circle each other without end.
local AIR_FRAMES = 30 * 120
local LATENCY = 6

local MIRRORED = {
	{ 'T1 artillery', { { 'armart', 16 } } },
	{ 'T1 rocket bots', { { 'armrock', 30 } } },
	{ 'T1 plasma bots', { { 'armham', 30 } } },
	{ 'T2 artillery bots', { { 'armfido', 20 } } },
	{ 'T2 mobile artillery', { { 'armmart', 16 } } },
	{ 'T2 starburst rockets', { { 'armmerl', 10 } } },
	{ 'T2 snipers', { { 'armsnipe', 12 } } },
	{ 'tanks + T1 artillery', { { 'armstump', 12 }, { 'armart', 12 } } },
	{ 'plasma + rockets + T1 arty', { { 'armham', 12 }, { 'armrock', 12 }, { 'armart', 8 } } },
	{ 'raiders + snipers', { { 'armpw', 30 }, { 'armsnipe', 8 } } },
	{ 'light tanks (not directed)', { { 'armstump', 24 } } },
}

-- A long-range line against a rush of units that never get an order.
local RUSHED = {
	{ 'T1 artillery < raider bots', { { 'armart', 24 } }, { { 'armpw', 16 } } },
	{ 'rocket bots < raider bots', { { 'armrock', 24 } }, { { 'armpw', 28 } } },
	{ 'rocket bots < raider tanks', { { 'armrock', 24 } }, { { 'armflash', 24 } } },
	{ 'T2 artillery bots < tanks', { { 'armfido', 14 } }, { { 'armstump', 14 } } },
	{ 'snipers < light tanks', { { 'armsnipe', 12 } }, { { 'armstump', 22 } } },
	{ 'starburst rockets < plasma', { { 'armmerl', 10 } }, { { 'armham', 24 } } },
}

-- Groups of fighters on a Fight order at each other, in the air model.
local AIR = {
	{ 'T1 fighters (Arm)', { { 'armfig', 30 } } },
	{ 'T1 fighters (Cor)', { { 'corveng', 30 } } },
	{ 'T2 fighters (Arm)', { { 'armhawk', 30 } } },
	{ 'T2 fighters (Cor)', { { 'corvamp', 30 } } },
	{ '10 T1 fighters', { { 'armfig', 10 } } },
	{ '60 T1 fighters', { { 'armfig', 60 } } },
}

local function copy(source, changes)
	local out = {}
	for key, value in pairs(source) do
		out[key] = value
	end
	for key, value in pairs(changes) do
		out[key] = value
	end
	return out
end

--- `options` of the air model (spread, agility) make the battle one in the air.
local function battle(seed, armies, latency, options)
	if options then
		return Air.new(copy(options, { seed = seed, latency = latency or LATENCY, armies = armies })):run(AIR_FRAMES)
	end
	return Battle.new({ seed = seed, latency = latency or LATENCY, armies = armies, terrain = TERRAIN }):run(MAX_FRAMES)
end

--- Fights `army` against `enemy` for every seed, from both sides of the field. Only `army` gets
--- a director; nil fights without one.
--- @return table outcome Of `army`: wins and worthLeft in percent, overkill and missed in
--- percent of the damage fired, orders per shot, and the length of the fight in seconds. Of the
--- enemy: enemyLeft, enemyOverkill, enemyMissed.
local function fight(army, enemy, director, latency, air)
	local sum = { wins = 0, left = 0, enemyLeft = 0, fired = 0, over = 0, missed = 0, enemyFired = 0, enemyOver = 0, enemyMissed = 0, orders = 0, shots = 0, frames = 0 }
	local count = 0
	for seed = 1, SEEDS do
		for side = 1, 2 do
			local armies = {}
			armies[side] = { units = army, director = director }
			armies[3 - side] = { units = enemy }
			local result = battle(seed, armies, latency, air)
			local own, other = result[side], result[3 - side]
			count = count + 1
			sum.wins = sum.wins + (result.winner == side and 1 or result.winner == 0 and 0.5 or 0)
			sum.left, sum.enemyLeft = sum.left + own.worthLeft, sum.enemyLeft + other.worthLeft
			sum.fired, sum.over, sum.missed = sum.fired + own.fired, sum.over + own.over, sum.missed + own.missed
			sum.enemyFired, sum.enemyOver, sum.enemyMissed = sum.enemyFired + other.fired, sum.enemyOver + other.over, sum.enemyMissed + other.missed
			sum.orders, sum.shots, sum.frames = sum.orders + own.orders, sum.shots + own.shots, sum.frames + result.frames
		end
	end
	return {
		wins = 100 * sum.wins / count,
		left = 100 * sum.left / count,
		enemyLeft = 100 * sum.enemyLeft / count,
		overkill = 100 * sum.over / sum.fired,
		missed = 100 * sum.missed / sum.fired,
		enemyOverkill = 100 * sum.enemyOver / sum.enemyFired,
		enemyMissed = 100 * sum.enemyMissed / sum.enemyFired,
		ordersPerShot = sum.orders / sum.shots,
		seconds = sum.frames / count / 30,
	}
end

local FORMAT = '%-28s %11s %13s %13s %13s %7s %5s'

local function heading(title, wins)
	print('\n' .. title)
	print(string.format(FORMAT, '', wins, 'army left %', 'overkill %', 'missed %', 'orders', 'fight'))
	print(string.format(FORMAT, '', '', 'with / w/o', 'with / w/o', 'with / w/o', '/ shot', 's'))
end

local function pair(with, without)
	return string.format('%4.0f / %-4.0f', with, without)
end

--- A row for equal armies: the army without a director is the enemy in the same battles.
local function mirrorRow(name, outcome)
	print(string.format(FORMAT, name, string.format('%5.0f', outcome.wins), pair(outcome.left, outcome.enemyLeft),
		pair(outcome.overkill, outcome.enemyOverkill), pair(outcome.missed, outcome.enemyMissed),
		string.format('%.2f', outcome.ordersPerShot), string.format('%.0f', outcome.seconds)))
end

--- A row for one army in the same battles, fought with and without a director.
local function compareRow(name, with, without)
	print(string.format(FORMAT, name, pair(with.wins, without.wins), pair(with.left, without.left),
		pair(with.overkill, without.overkill), pair(with.missed, without.missed),
		string.format('%.2f', with.ordersPerShot), string.format('%.0f', with.seconds)))
end

local TABLES = {}

function TABLES.mirrored()
	heading('Equal armies, one with the director', 'wins %')
	for _, scenario in ipairs(MIRRORED) do
		mirrorRow(scenario[1], fight(scenario[2], scenario[2], Battle.DIRECTOR))
	end
end

--- A check of the model: with no director the first army must win half of the battles. The
--- other tables fight every seed from both sides, which hides an edge that one side has.
function TABLES.fair()
	print('\nEqual armies without a director: wins % of the first army (50 = neither side has an edge)')
	for _, scenario in ipairs(MIRRORED) do
		local wins = 0
		for seed = 1, SEEDS * 2 do
			local winner = battle(seed, { { units = scenario[2] }, { units = scenario[2] } }).winner
			wins = wins + (winner == 1 and 1 or winner == 0 and 0.5 or 0)
		end
		print(string.format('%-28s %5.0f', scenario[1], 100 * wins / (SEEDS * 2)))
	end
	for _, scenario in ipairs(AIR) do
		local wins = 0
		for seed = 1, SEEDS * 2 do
			local winner = battle(seed, { { units = scenario[2] }, { units = scenario[2] } }, nil, {}).winner
			wins = wins + (winner == 1 and 1 or winner == 0 and 0.5 or 0)
		end
		print(string.format('%-28s %5.0f', scenario[1], 100 * wins / (SEEDS * 2)))
	end
end

--- The engine is the judge of the air model: tests/engine/run_overkill_air.ps1 fights these
--- battles in it. The last rows change what the model estimates, the turn and the spacing.
function TABLES.air()
	heading('Equal groups of fighters, one with the director (air model)', 'wins %')
	for _, scenario in ipairs(AIR) do
		mirrorRow(scenario[1], fight(scenario[2], scenario[2], Air.DIRECTOR, nil, {}))
	end
	for _, change in ipairs({ { 'turn x 0.67', { agility = 0.67 } }, { 'turn x 1.5', { agility = 1.5 } }, { 'spacing 15', { spread = 15 } }, { 'spacing 40', { spread = 40 } } }) do
		mirrorRow('T1 fighters, ' .. change[1], fight(AIR[1][2], AIR[1][2], Air.DIRECTOR, nil, change[2]))
	end
	heading('Frames an order needs to arrive (T1 fighters, air model)', 'wins %')
	for _, latency in ipairs({ 0, 3, 6, 12, 20 }) do
		mirrorRow(tostring(latency), fight(AIR[1][2], AIR[1][2], Air.DIRECTOR, latency, {}))
	end
end

function TABLES.rushed()
	heading('A long-range line against a rush, fought with and without the director', 'wins % w/wo')
	for _, scenario in ipairs(RUSHED) do
		compareRow(scenario[1], fight(scenario[2], scenario[3], Battle.DIRECTOR), fight(scenario[2], scenario[3], nil))
	end
end

--- One setting of the director at several values, in a mirrored and in a rushed battle.
local function sweep(title, values, configOf, latencyOf)
	heading(title .. ' (T1 artillery against itself)', 'wins %')
	for _, value in ipairs(values) do
		mirrorRow(tostring(value), fight(MIRRORED[1][2], MIRRORED[1][2], configOf(value), latencyOf and latencyOf(value)))
	end
	heading(title .. ' (rocket bots < raider bots)', 'wins % w/wo')
	local without = fight(RUSHED[2][2], RUSHED[2][3], nil)
	for _, value in ipairs(values) do
		compareRow(tostring(value), fight(RUSHED[2][2], RUSHED[2][3], configOf(value), latencyOf and latencyOf(value)), without)
	end
end

function TABLES.latency()
	sweep('Frames an order needs to arrive', { 0, 3, 6, 12, 20 }, function() return Battle.DIRECTOR end, function(value) return value end)
end

function TABLES.search()
	sweep('searchRadius: how near the old target another one is looked for first', { 100, 300, 600, 3000 }, function(value) return copy(Battle.DIRECTOR, { searchRadius = value }) end)
end

function TABLES.budget()
	sweep('ordersPerSecond: the most orders per second', { 1, 3, 10, 20, 100 }, function(value) return copy(Battle.DIRECTOR, { ordersPerSecond = value }) end)
end

function TABLES.lead()
	sweep('leadFrames: how long before a shot its target is decided', { 10, 20, 30, 45 }, function(value) return copy(Battle.DIRECTOR, { leadFrames = value }) end)
end

print(string.format('Overkill prevention in the battle model: %d battles per row on %s ground, orders arrive after %d frames.', SEEDS * 2, TERRAIN, LATENCY))
print('army left: worth alive at the end, by health. overkill: damage beyond the health that was left.')
print('missed: damage of shots that hit nobody. Both in percent of the damage fired. w/o: without the director.')

for _, name in ipairs({ 'fair', 'mirrored', 'rushed', 'latency', 'lead', 'search', 'budget', 'air' }) do
	if not ONLY or ONLY == name then
		TABLES[name]()
	end
end
