-- Run with: lua tests/commands_queue_memory_test.lua [path to commands.lua]
-- luacheck: globals UnitDefs UnitDefNames KEYSYMS CMD VFS Spring Json widget table arg dofile error print setmetatable ipairs pairs type math string collectgarbage
-- BAR turns a user widget off when one call-in allocates more than 256 MB, garbage included.
-- The queue keys run over every order of every selected builder, so they must stay far below that.

local widgetPath = arg and arg[1] or 'Widgets/commands.lua'
local BUDGET_MB = 64

-- 51 builders with 151 orders each: a queue rewrite taken from a real match
local BUILDERS, ORDERS = 51, 151
local NANOS = 60
local SPACING = 48

local function fields(count)
	local result = {}
	for i = 1, count do
		result['param' .. i] = 'value' .. i
	end
	return result
end

-- The engine builds a new table on every read of these fields (rts/Lua/LuaUnitDefs.cpp)
local function engineDef(def)
	local params, options = def.customParams or fields(25), def.buildOptions or {}
	def.customParams, def.buildOptions = nil, nil
	return setmetatable(def, {
		__index = function(_, key)
			local source = key == 'customParams' and params or key == 'buildOptions' and options
			if not source then
				return nil
			end
			local fresh = {}
			for k, v in pairs(source) do
				fresh[k] = v
			end
			return fresh
		end
	})
end

UnitDefs, UnitDefNames = {}, {}
local function addDef(name, def)
	def.id, def.name = #UnitDefs + 1, name
	def.speed, def.xsize, def.zsize = def.speed or 0, def.xsize or 6, def.zsize or 6
	def.extractsMetal = def.extractsMetal or 0
	UnitDefs[def.id] = engineDef(def)
	UnitDefNames[name] = UnitDefs[def.id]
	return def.id
end

for _, name in ipairs({
	'armnanotc', 'armnanotc2plat', 'armnanotcplat', 'armnanotct2', 'armrespawn',
	'cornanotc', 'cornanotc2plat', 'cornanotcplat', 'cornanotct2', 'correspawn'
}) do
	addDef(name, {buildDistance = 4000, buildSpeed = 200, isBuilder = true})
end
addDef('armhuge', {xsize = 24, zsize = 24})
local ARMWALL, CORWALL = addDef('armwall', {}), addDef('corwall', {})
local ARMMEX = addDef('armmex', {extractsMetal = 0.001})
local ARMMOHO = addDef('armmoho', {extractsMetal = 0.004})
local ARMGEO = addDef('armgeo', {customParams = {geothermal = '1'}})
local ARMAGEO = addDef('armageo', {customParams = {geothermal = '1'}})

local function buildList(...)
	local options = {...}
	for i = #options + 1, 200 do
		options[i] = 100000 + i
	end
	return options
end
local ARMCK = addDef('armck', {speed = 40, buildSpeed = 100, buildOptions = buildList(ARMWALL, ARMMOHO, ARMAGEO)})
local CORCK = addDef('corck', {speed = 40, buildSpeed = 100, buildOptions = buildList(CORWALL)})

KEYSYMS = {W = 1, A = 2, S = 3, D = 4, F = 5, Q = 6, E = 7, G = 8}
CMD = {STOP = 0, REMOVE = 2, WAIT = 5, ATTACK = 20, RECLAIM = 90, REPEAT = 115, INSERT = 1, OPT_SHIFT = 32}
Json = {}
VFS = {
	Include = function(path)
		return path:find('helpers.lua', 1, true) and dofile('Widgets/helpers.lua') or {}
	end
}

local function deepCopy(source)
	local result = {}
	for key, value in pairs(source) do
		result[key] = type(value) == 'table' and deepCopy(value) or value
	end
	return result
end
table.copy = deepCopy
function table.contains(source, wanted)
	for _, value in pairs(source) do
		if value == wanted then
			return true
		end
	end
	return false
end

local units, queues, selected, given = {}, {}, {}, {}

local function addUnit(defId, x, z, queue)
	local id = #units + 1
	units[id], queues[id] = {defId = defId, x = x, z = z}, queue
	return id
end

Spring = {
	Echo = function() end,
	SendCommands = function() end,
	GetMyTeamID = function() return 0 end,
	GetActiveCommand = function() return 0, 0 end,
	GetSelectedUnits = function() return deepCopy(selected) end,
	GetUnitDefID = function(id) return units[id].defId end,
	GetUnitPosition = function(id) return units[id].x, 0, units[id].z end,
	GetUnitBuildFacing = function() return 0 end,
	GetUnitHealth = function() return 100, 100, 0, 0, 1 end,
	GetTeamUnitsByDefs = function()
		local found = {}
		for id, unit in ipairs(units) do
			if unit.defId == UnitDefNames.armnanotc.id then
				found[#found + 1] = id
			end
		end
		return found
	end,
	GetUnitsInRectangle = function(x1, z1, x2, z2)
		local found = {}
		for id, unit in ipairs(units) do
			if unit.x >= x1 and unit.x <= x2 and unit.z >= z1 and unit.z <= z2 then
				found[#found + 1] = id
			end
		end
		return found
	end,
	GetUnitCommands = function(id)
		local commands = {}
		for i, order in ipairs(queues[id] or {}) do
			commands[i] = {
				id = order[1], tag = i, params = {order[2], 0, order[3], 0},
				options = {coded = 32, alt = false, ctrl = false, shift = true, right = false, meta = false, internal = false}
			}
		end
		return commands
	end,
	GiveOrderToUnit = function() end,
	GiveOrderArrayToUnit = function(id, orders) given[id] = orders end,
}

local function reset()
	units, queues, selected, given = {}, {}, {}, {}
end

widget = {}
dofile(widgetPath)
widget:Initialize()

local KEYS = {
	{name = 'Ctrl+F transpose', key = KEYSYMS.F, mods = {ctrl = true}},
	{name = 'Ctrl+Alt+F snake', key = KEYSYMS.F, mods = {ctrl = true, alt = true}},
	{name = 'Ctrl+Shift+F clusters', key = KEYSYMS.F, mods = {ctrl = true, shift = true}},
	{name = 'Ctrl+Alt+Shift+F corner', key = KEYSYMS.F, mods = {ctrl = true, alt = true, shift = true}},
	{name = 'Shift+Alt+F pooling', key = KEYSYMS.F, mods = {alt = true, shift = true}},
	{name = 'Shift+Q redundancy', key = KEYSYMS.Q, mods = {shift = true}},
}

local failures = 0
local function report(ok, message)
	if not ok then
		failures = failures + 1
	end
	print((ok and '  ok   ' or '  FAIL ') .. message)
end

print('Queue keys stay below ' .. BUDGET_MB .. ' MB with ' .. BUILDERS .. ' builders x ' .. ORDERS .. ' orders in a dense base')
reset()
local queue = {}
for i = 0, ORDERS - 1 do
	-- every fourth column is open ground, the rest of the base is built
	queue[#queue + 1] = {-ARMWALL, (4 * (i % 12)) * SPACING, math.floor(i / 12) * SPACING}
end
for column = 0, 47 do
	for row = 0, 15 do
		if column % 4 ~= 0 then
			addUnit(ARMWALL, column * SPACING, row * SPACING)
		end
	end
end
for i = 1, NANOS do
	addUnit(UnitDefNames.armnanotc.id, 1000 + i, 2000)
end
for i = 1, BUILDERS do
	selected[i] = addUnit(i % 2 == 0 and ARMCK or CORCK, i * 10, 1500, queue)
end

for _, press in ipairs(KEYS) do
	given = {}
	collectgarbage('collect')
	collectgarbage('stop')
	local before = collectgarbage('count')
	widget:KeyPress(press.key, press.mods, false)
	local usedMB = (collectgarbage('count') - before) / 1024
	collectgarbage('restart')
	local rewritten = 0
	for _ in pairs(given) do
		rewritten = rewritten + 1
	end
	report(usedMB < BUDGET_MB and rewritten > 0, string.format('%-24s %7.1f MB, %d queues rewritten', press.name, usedMB, rewritten))
end

print('Blocked spots are dropped, upgrades in place are kept')
for _, case in ipairs({
	{name = 'wall on wall', order = ARMWALL, blocker = ARMWALL, kept = false},
	{name = 'moho on mex', order = ARMMOHO, blocker = ARMMEX, kept = true},
	{name = 'advanced geo on geo', order = ARMAGEO, blocker = ARMGEO, kept = true},
	{name = 'wall on geo', order = ARMWALL, blocker = ARMGEO, kept = false},
	{name = 'advanced geo on wall', order = ARMAGEO, blocker = ARMWALL, kept = false},
}) do
	reset()
	addUnit(case.blocker, 480, 480)
	selected[1] = addUnit(ARMCK, 0, 0, {{-case.order, 480, 480}, {-ARMWALL, 960, 960}})
	widget:KeyPress(KEYSYMS.F, {ctrl = true, alt = true}, false)
	local kept = false
	for _, order in ipairs(given[selected[1]]) do
		kept = kept or order[2][1] == 480
	end
	report(kept == case.kept, case.name .. (case.kept and ' kept' or ' dropped'))
end

if failures > 0 then
	error(failures .. ' failures')
end
print('all passed')
