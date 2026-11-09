-- Run with: lua tests/gui_chain_explosions_test.lua
-- luacheck: globals UnitDefs WeaponDefNames Spring gl GL WG VFS Game widget widgetHandler dofile error print type setmetatable next

local failures = 0

local function fail(message)
	failures = failures + 1
	error(message, 3)
end

local function eq(actual, expected, message)
	if actual ~= expected then
		fail(string.format('%s: expected %s, got %s', message or 'eq', tostring(expected), tostring(actual)))
	end
end

local function near(actual, expected, tolerance, message)
	if type(actual) ~= 'number' or math.abs(actual - expected) > tolerance then
		fail(string.format('%s: expected %s within %s, got %s', message or 'near', tostring(expected), tostring(tolerance), tostring(actual)))
	end
end

local function truthy(value, message)
	if not value then
		fail(string.format('%s: expected truthy, got %s', message or 'truthy', tostring(value)))
	end
end

local function falsy(value, message)
	if value then
		fail(string.format('%s: expected falsy, got %s', message or 'falsy', tostring(value)))
	end
end

local function section(name)
	print('  ' .. name)
end

print('Running chain explosions tests...')

-- volume -----------------------------------------------------------------

section('volume')
local Volume = dofile('Widgets/gui_chain_explosions/include/volume.lua')
local F0, F1 = Volume.frame(0), Volume.frame(1)
eq(F0.fx, 0, 'frame 0 front x'); eq(F0.fz, 1, 'frame 0 front z'); eq(F0.rx, -1, 'frame 0 right x'); eq(F0.rz, 0, 'frame 0 right z')
eq(F1.fx, 1, 'frame 1 front x'); eq(F1.fz, 0, 'frame 1 front z'); eq(F1.rx, 0, 'frame 1 right x'); eq(F1.rz, 1, 'frame 1 right z')

local box = Volume.shape('box', 91, 57, 59, 0, 0, -2)
near(Volume.surfaceDistance(box, F0, 0, 0, 0, 10, 10, 10), 0, 1e-6, 'box inside')
near(Volume.surfaceDistance(box, F0, 0, 0, 0, 100, 0, 0), 100 - 45.5, 1e-4, 'box x face')
near(Volume.surfaceDistance(box, F0, 0, 0, 0, 55.5, 38.5, 0), math.sqrt(10 ^ 2 + 10 ^ 2), 1e-4, 'box edge')
near(Volume.surfaceDistance(box, F0, 0, 0, 0, 0, 0, 100), 100 - 29.5, 1e-4, 'box z face facing 0')
near(Volume.surfaceDistance(box, F1, 0, 0, 0, 0, 0, 100), 100 - 45.5, 1e-4, 'facing 1 swaps extents')
local cx, cy, cz = Volume.centre(box, F0, 10, 20, 30)
near(cx, 10, 1e-6, 'centre x'); near(cy, 20, 1e-6, 'centre y'); near(cz, 28, 1e-6, 'centre z offset along front')
local cx1, _, cz1 = Volume.centre(box, F1, 10, 20, 30)
near(cz1, 30, 1e-6, 'facing 1 centre z'); near(cx1, 8, 1e-6, 'facing 1 centre x')

local sph = Volume.shape('sphere', 64, 64, 64, 0, 0, 0)
near(Volume.surfaceDistance(sph, F0, 0, 0, 0, 0, 50, 0), 18, 1e-6, 'sphere outside')
near(Volume.surfaceDistance(sph, F0, 0, 0, 0, 0, 10, 0), 0, 1e-6, 'sphere inside')

local cyl = Volume.shape('cylinder', 42, 34, 42, 0, 0, 0, 1)
near(Volume.surfaceDistance(cyl, F0, 0, 0, 0, 30, 0, 0), 9, 1e-6, 'cylinder tube')
near(Volume.surfaceDistance(cyl, F0, 0, 0, 0, 0, 30, 0), 13, 1e-6, 'cylinder cap')
near(Volume.surfaceDistance(cyl, F0, 0, 0, 0, 24, 20, 0), math.sqrt(3 ^ 2 + 3 ^ 2), 1e-6, 'cylinder rim')

local ell = Volume.shape('ellipsoid', 80, 40, 60, 0, 0, 0)
near(Volume.surfaceDistance(ell, F0, 0, 0, 0, 10, 5, 5), 0, 1e-6, 'ellipsoid inside')
near(Volume.surfaceDistance(ell, F0, 0, 0, 0, 100, 0, 0), 60, 0.6, 'ellipsoid major axis')
near(Volume.surfaceDistance(ell, F0, 0, 0, 0, 0, 50, 0), 30, 0.3, 'ellipsoid minor axis')

local fromBox = Volume.fromDef({ type = 'box', scaleX = 91, scaleY = 57, scaleZ = 59, offsetX = 0, offsetY = 0, offsetZ = -2 }, { radius = 60, height = 57 }, 12, 10)
eq(fromBox.hx, 45.5, 'def box half extent'); eq(fromBox.oz, -2, 'def box offset')
local foot = Volume.fromDef({ type = 'sphere', scaleX = 1, scaleY = 1, scaleZ = 1, offsetX = 0, offsetY = 0, offsetZ = 0, defaultToSphere = true, defaultToFootPrint = true }, { radius = 40, height = 52 }, 8, 8)
eq(foot.kind, 'box', 'footprint default kind'); eq(foot.hx, 32, 'footprint hx'); eq(foot.hy, 26, 'footprint hy'); eq(foot.hz, 32, 'footprint hz')
local defsph = Volume.fromDef({ type = 'sphere', scaleX = 1, scaleY = 1, scaleZ = 1, offsetX = 0, offsetY = 0, offsetZ = 0, defaultToSphere = true, defaultToFootPrint = false }, { radius = 40, height = 52 }, 8, 8)
eq(defsph.kind, 'sphere', 'sphere default kind'); eq(defsph.hx, 40, 'sphere default radius')
local live = Volume.fromLive(42, 34, 42, 0, 0, 0, 1, 1)
eq(live.kind, 'cylinder', 'live kind'); eq(live.axis, 1, 'live axis'); eq(live.hy, 17, 'live half height')
near(box.bound, math.sqrt(45.5 ^ 2 + 28.5 ^ 2 + 29.5 ^ 2), 1e-6, 'box bounding radius')
near(cyl.bound, math.sqrt(17 ^ 2 + 21 ^ 2), 1e-6, 'cylinder bounding radius')

-- damage -----------------------------------------------------------------

section('damage')
local Damage = dofile('Widgets/gui_chain_explosions/include/damage.lua')
near(Damage.falloff(0.5, 240, 0), 1, 1e-9, 'd below 1 is full damage')
near(Damage.falloff(240, 240, 0), 0.001 / 240.001, 1e-9, 'edge of radius')
near(Damage.falloff(48, 240, 0), (240.001 - 48) / 240.001, 1e-9, 'linear falloff')
near(Damage.falloff(48, 240, 1), 1, 1e-9, 'edge effectiveness 1 is no falloff')
near(Damage.falloff(100, 320, 0.5), (320.001 - 100) / (320.001 - 50), 1e-9, 'partial edge effectiveness')
eq(Damage.falloff(241, 240, 0), 0, 'outside radius')
local fusionExplosion = { R = 240, edge = 0, damages = { [0] = 2650, [1] = 1560 } }
near(Damage.edgeWeight(fusionExplosion, 0, 48), 2650 * (240.001 - 48) / 240.001, 1e-6, 'weight by armor type 0')
near(Damage.edgeWeight(fusionExplosion, 1, 0), 1560, 1e-9, 'weight by armor type 1')
local barFlank = { min = 1, max = 2 }
near(Damage.flankFactor(barFlank, 1, 0, 0, 1, 0, 0), 1, 1e-9, 'armour faces the source')
near(Damage.flankFactor(barFlank, 1, 0, 0, -1, 0, 0), 2, 1e-9, 'source behind the armour')
near(Damage.flankFactor(barFlank, 1, 0, 0, 0, 0, 1), 1.5, 1e-9, 'source at a right angle')
near(Damage.freshBound(barFlank), 1.5 - 0.5 * math.sqrt(99) / 10, 1e-9, 'fresh first-hit bound')
for mobility = 0, 10, 0.25 do
	for deg = 0, 360, 5 do
		local ax, az = math.cos(math.rad(deg)), math.sin(math.rad(deg))
		local nx, ny, nz = Damage.swing(ax, 0, az, 1, 0, 0, mobility)
		local engine = Damage.flankFactor(barFlank, ax, 0, az, nx, ny, nz)
		truthy(engine <= Damage.flankFactor(barFlank, ax, 0, az, 1, 0, 0) + 1e-9, 'live-direction bound at mobility ' .. mobility .. ' deg ' .. deg)
		if mobility >= 10 then
			truthy(engine <= Damage.freshBound(barFlank) + 1e-9, 'fresh bound at deg ' .. deg)
		end
	end
end

-- fixture: real BAR numbers for the eco buildings, one synthetic victim -----

local FUSION, AFUS, WIND, ESTOR, MMKR, LLT, TANK, VICTIM = 1, 2, 3, 4, 5, 6, 7, 9
local W_FUSION, W_AFUS, W_ESTOR, W_ADVMM = 'fusionExplosion', 'customfusionexplo', 'energystorage', 'advmetalmaker'
WeaponDefNames = {
	[W_FUSION] = { id = 1, damageAreaOfEffect = 240, edgeEffectiveness = 0, damages = { [0] = 2650, [1] = 1560 } },
	[W_AFUS] = { id = 2, damageAreaOfEffect = 640, edgeEffectiveness = 0, damages = { [0] = 10600, [1] = 2000 } },
	[W_ESTOR] = { id = 3, damageAreaOfEffect = 210, edgeEffectiveness = 0, damages = { [0] = 980, [1] = 980 } },
	[W_ADVMM] = { id = 4, damageAreaOfEffect = 160, edgeEffectiveness = 0, damages = { [0] = 1220, [1] = 1220 } },
}
local function def(id, name, hp, explosion, colVol, xsize, zsize, metal, energy, extra)
	local d = {
		id = id, name = name, health = hp, deathExplosion = explosion, armorType = 0, isImmobile = true,
		collisionVolume = colVol, xsize = xsize, zsize = zsize, metalCost = metal, energyCost = energy,
		weapons = {}, customParams = { techlevel = 2 }, radius = 60,
	}
	for k, v in pairs(extra or {}) do d[k] = v end
	return d
end
local function BOX(x, y, z, ox, oy, oz)
	return { type = 'box', scaleX = x, scaleY = y, scaleZ = z, offsetX = ox or 0, offsetY = oy or 0, offsetZ = oz or 0, boundingRadius = math.sqrt((x / 2) ^ 2 + (y / 2) ^ 2 + (z / 2) ^ 2) }
end
local function CYL(x, y, z)
	return { type = 'cylinder', scaleX = x, scaleY = y, scaleZ = z, offsetX = 0, offsetY = 0, offsetZ = 0, boundingRadius = math.sqrt((y / 2) ^ 2 + (x / 2) ^ 2) }
end
UnitDefs = {
	[FUSION] = def(FUSION, 'armfus', 3800, W_FUSION, BOX(91, 57, 59, 0, 0, -2), 12, 10, 3350, 18000),
	[AFUS] = def(AFUS, 'armafus', 7900, W_AFUS, BOX(96, 96, 96), 12, 12, 9700, 69000),
	[WIND] = def(WIND, 'armwin', 196, '', CYL(34, 87, 34), 6, 6, 40, 175),
	[ESTOR] = def(ESTOR, 'armestor', 1890, W_ESTOR, CYL(42, 34, 42), 6, 6, 170, 1700),
	[MMKR] = def(MMKR, 'armmmkr', 445, W_ADVMM, { type = 'sphere', scaleX = 1, scaleY = 1, scaleZ = 1, offsetX = 0, offsetY = 0, offsetZ = 0, defaultToSphere = true, defaultToFootPrint = true }, 8, 8, 380, 21000),
	[LLT] = def(LLT, 'armllt', 620, '', CYL(32, 77, 32), 4, 4, 85, 680, { weapons = { {} }, customParams = { techlevel = 1 } }),
	[TANK] = def(TANK, 'armstump', 1000, '', BOX(30, 30, 40), 4, 4, 150, 1500, { isImmobile = false }),
	-- synthetic: 2130 health sits between 1x and 2x of the 2120 a fusion deals at 48 elmos
	[VICTIM] = def(VICTIM, 'victim', 2130, '', BOX(96, 96, 96), 12, 12, 100, 100),
}
local DIMS = {
	[FUSION] = { radius = 60, height = 57, midx = 0, midy = 28, midz = 0 },
	[AFUS] = { radius = 83, height = 96, midx = 0, midy = 48, midz = 0 },
	[WIND] = { radius = 45, height = 87, midx = 0, midy = 43, midz = 0 },
	[ESTOR] = { radius = 30, height = 34, midx = 0, midy = 17, midz = 0 },
	[MMKR] = { radius = 45, height = 52, midx = 0, midy = 26, midz = 0 },
	[LLT] = { radius = 40, height = 77, midx = 0, midy = 38, midz = 0 },
	[VICTIM] = { radius = 83, height = 96, midx = 0, midy = 48, midz = 0 },
}
local function dims(defID)
	return DIMS[defID]
end

-- defs -------------------------------------------------------------------

section('defs')
local Defs = dofile('Widgets/gui_chain_explosions/include/defs.lua')
local defs = Defs.new(UnitDefs, WeaponDefNames, dims)
local fus = defs:get(FUSION)
eq(fus.maxHealth, 3800, 'max health'); eq(fus.explosion.R, 240, 'explosion radius'); eq(fus.explosion.damages[0], 2650, 'explosion damage')
eq(fus.shape.hx, 45.5, 'def shape'); eq(fus.midy, 28, 'model mid y'); near(fus.cost, 3350 + 18000 / 60, 1e-9, 'cost'); eq(fus.footRadius, 48, 'foot radius')
eq(defs:get(WIND).explosion, nil, 'no explosion')
eq(defs:get(MMKR).shape.kind, 'box', 'footprint default'); eq(defs:get(MMKR).shape.hx, 32, 'footprint half extent')
eq(defs:get(TANK), nil, 'mobile unit is not a node def')
truthy(defs:isMajor(FUSION, 3000), 'fusion is major'); falsy(defs:isMajor(MMKR, 3000), 'converter is not major')
truthy(defs:isLowTierDefence(LLT), 'llt is low-tier defence'); falsy(defs:isLowTierDefence(FUSION), 'fusion is not defence')
near(defs:maxReach(), 640 + math.sqrt(48 ^ 2 + 48 ^ 2 + 48 ^ 2), 1e-6, 'max reach')
UnitDefs[8] = def(8, 'armdrag', 3800, '', BOX(16, 16, 16), 2, 2, 1, 1, { customParams = { decoration = 1 } })
eq(Defs.new(UnitDefs, WeaponDefNames, dims):get(8), nil, 'decoration is not a node def')
UnitDefs[8] = nil

-- graph ------------------------------------------------------------------

-- units[unitID] = {defID, team, x, y, z, facing, health, finished, fx, fz}
local function fakeEngine(units)
	return {
		unitDefID = function(id) return units[id] and units[id].defID end,
		unitTeam = function(id) return units[id] and units[id].team end,
		unitPosition = function(id)
			local u = units[id]
			if not u then return nil end
			local d = DIMS[u.defID]
			return u.x, u.y, u.z, u.x + d.midx, u.y + d.midy, u.z + d.midz
		end,
		unitHealth = function(id)
			local u = units[id]
			if not u then return nil end
			return u.health or UnitDefs[u.defID].health, UnitDefs[u.defID].health, u.finished == false and 0.5 or 1
		end,
		unitColVol = function() return nil end,
		unitBuildFacing = function(id) return units[id] and units[id].facing or 0 end,
		unitArmored = function() return false, 1 end,
		unitFlanking = function(id)
			local u = units[id]
			if not u then return nil end
			return 1, u.fx or 0, 0, u.fz or 1, 1, 2
		end,
		isAlliedTeam = function(team) return team <= 1 end,
	}
end

section('graph')
local Graph = dofile('Widgets/gui_chain_explosions/include/graph.lua')
local units = {
	[10] = { defID = FUSION, team = 0, x = 0, y = 0, z = 0 },
	[11] = { defID = FUSION, team = 0, x = 96, y = 0, z = 0 },
	[12] = { defID = WIND, team = 1, x = 0, y = 0, z = 120 },
	[13] = { defID = FUSION, team = 2, x = 200, y = 0, z = 0 },
}
local g = Graph.new(defs, fakeEngine(units))
truthy(g:addUnit(10, true), 'own fusion added'); truthy(g:addUnit(11, true), 'second fusion added'); truthy(g:addUnit(12, false), 'allied wind added')
eq(g:addUnit(13, true), nil, 'enemy team is not a node')
local w = g.nodes[10].out[11]
near(w, 2650 * (240.001 - 50.5) / 240.001, 1e-6, 'edge weight at the box face')
near(g.nodes[11].inn[10], w, 1e-9, 'mirrored in-edge')
near(g.nodes[11].dir[10].x, -1, 1e-9, 'direction from victim to source')
eq(g.nodes[12].state, 'building', 'unfinished state'); eq(g.nodes[12].out[10], nil, 'wind has no explosion')
truthy(g.nodes[10].out[12] > 0, 'fusion reaches the wind')
eq(g.nodes[10].fresh, false, 'scanned unit is not fresh'); eq(g.nodes[12].fresh, true, 'unit created under watch is fresh')
local v0 = g.version
g:remove(11)
eq(g.nodes[10].out[11], nil, 'edge removed'); truthy(g.version > v0, 'version bumps on removal')
g:remove(999); g:onHit(999); g:refresh(999)
local q = g:addQueued('q1', AFUS, 1, 300, 0, 0, 0)
eq(q.state, 'queued', 'queued state'); eq(q.health, 7900, 'queued health is max'); near(q.cy, 48, 1e-9, 'queued centre from model mid')
truthy(g.nodes[10].inn['q1'] > 0, 'queued afus reaches the fusion')
units[20] = { defID = AFUS, team = 1, x = 300, y = 0, z = 0 }
g:promote('q1', 20)
eq(g.nodes['q1'], nil, 'queued key gone'); eq(g.nodes[20].state, 'building', 'promoted state')
truthy(g.nodes[10].inn[20] > 0, 'edge re-keyed'); eq(g.nodes[10].inn['q1'], nil, 'old edge key gone'); eq(g.nodes[20].fresh, true, 'promoted node is fresh')
g:setFinished(20); eq(g.nodes[20].state, 'finished', 'finished state')
local ghost = g:ghost(FUSION, 0, 0, -96, 0, 0)
truthy(ghost.inn[10] > 0, 'ghost takes damage from the fusion'); truthy(ghost.out[10] > 0, 'ghost reaches the fusion'); eq(g.nodes[10].inn.ghost, nil, 'ghost not mirrored by default')
g:attachGhost(ghost); truthy(g.nodes[10].inn.ghost > 0, 'ghost attached'); g:detachGhost(ghost); eq(g.nodes[10].inn.ghost, nil, 'ghost detached')
local neighbourCount = 0
for _ in g:neighbours(0, 0) do neighbourCount = neighbourCount + 1 end
eq(neighbourCount, 3, 'neighbours in the surrounding cells')
-- health sweeps do not churn the version: small changes and construction progress are absorbed, big changes bump
local uh = { [1] = { defID = FUSION, team = 0, x = 0, y = 0, z = 0, health = 3800 }, [2] = { defID = FUSION, team = 0, x = 400, y = 0, z = 0, finished = false, health = 1000 } }
local gh = Graph.new(defs, fakeEngine(uh)); gh:addUnit(1, true); gh:addUnit(2, false)
local vh = gh.version
uh[1].health = 3790; gh:refresh(1)
eq(gh.version, vh, 'tiny health change does not bump the version'); eq(gh.nodes[1].health, 3790, 'health is still tracked')
uh[2].health = 2000; gh:refresh(2)
eq(gh.version, vh, 'construction progress does not bump the version'); eq(gh.nodes[2].health, 2000, 'construction health tracked')
uh[1].health = 2000; gh:refresh(1)
truthy(gh.version > vh, 'large health change bumps the version')
-- structural changes bump the topology version too; live refreshes and hits do not
local th = gh.topologyVersion
gh:onHit(1); uh[1].health = 1000; gh:refresh(1)
eq(gh.topologyVersion, th, 'hits and health changes leave the topology version')
gh:setFinished(2)
truthy(gh.topologyVersion > th, 'finishing a building bumps the topology version')
th = gh.topologyVersion; gh:remove(1)
truthy(gh.topologyVersion > th, 'removal bumps the topology version')
-- a refresh updates the flank bounds in place instead of allocating a table per sweep
local flankTable = gh.nodes[2].flank
gh:refresh(2)
eq(gh.nodes[2].flank, flankTable, 'flank table reused across refreshes')

-- cascade ----------------------------------------------------------------

section('cascade')
local Cascade = dofile('Widgets/gui_chain_explosions/include/cascade.lua')
local function count(set)
	local n = 0
	for _ in pairs(set) do n = n + 1 end
	return n
end
-- an advanced fusion at the origin with fusions 96 away: each face is 48 from the afus box, 2650 * (240.001 - 48) / 240.001 = 2120 per fusion
local function afusBase(fusionPositions)
	local u = { [1] = { defID = AFUS, team = 0, x = 0, y = 0, z = 0 } }
	for i, p in ipairs(fusionPositions) do
		u[i + 1] = { defID = FUSION, team = 0, x = p[1], y = 0, z = p[2] }
	end
	local gg = Graph.new(defs, fakeEngine(u))
	for k in pairs(u) do gg:addUnit(k, true) end
	return gg
end
local g2 = afusBase({ { 96, 0 }, { -96, 0 } })
eq(count(Cascade.run(g2, { [2] = true }, 'now', 'certain')), 0, 'one fusion kills nothing: 2120 < 7900')
eq(Cascade.run(g2, { [2] = true, [3] = true }, 'now', 'certain')[1], nil, 'two fusions certain 4240 < 7900')
eq(Cascade.run(g2, { [2] = true, [3] = true }, 'now', 'possible')[1], nil, 'two fusions possible 6360 < 7900')
local g3 = afusBase({ { 96, 0 }, { -96, 0 }, { 0, 96 } })
eq(Cascade.run(g3, { [2] = true, [3] = true, [4] = true }, 'now', 'certain')[1], nil, 'three fusions certain 6360 < 7900')
truthy(Cascade.run(g3, { [2] = true, [3] = true, [4] = true }, 'now', 'possible')[1], 'three fusions possible up to 10600 >= 7900')
local dead = Cascade.run(g3, { [1] = true }, 'now', 'certain')
truthy(dead[2] and dead[3] and dead[4], 'the afus certainly kills every fusion')
eq(dead[1], nil, 'seed excluded from the result')
local g3b = afusBase({ { 0, 96 }, { -96, 0 }, { 96, 0 } })
eq(count(Cascade.run(g3, { [1] = true }, 'now', 'certain')), count(Cascade.run(g3b, { [1] = true }, 'now', 'certain')), 'insertion order does not change the result')
for k in pairs(Cascade.run(g3, { [2] = true, [3] = true }, 'now', 'certain')) do
	truthy(Cascade.run(g3, { [2] = true, [3] = true }, 'now', 'possible')[k], 'possible is a superset of certain')
end
local u4 = { [1] = { defID = FUSION, team = 0, x = 0, y = 0, z = 0 }, [2] = { defID = WIND, team = 0, x = 96, y = 0, z = 0 } }
local g4 = Graph.new(defs, fakeEngine(u4)); g4:addUnit(1, false); g4:addUnit(2, true)
eq(Cascade.run(g4, { [1] = true }, 'now', 'certain')[2], nil, 'unfinished fusion is no source in now mode')
truthy(Cascade.run(g4, { [1] = true }, 'planned', 'certain')[2], 'unfinished fusion is a source in planned mode')
g4:addQueued('q', FUSION, 0, -96, 0, 0, 0)
eq(Cascade.run(g4, { [1] = true }, 'now', 'certain').q, nil, 'queued node absent in now mode')
truthy(Cascade.run(g4, { [1] = true }, 'planned', 'certain').q == nil, 'queued fusion survives a fusion blast in planned mode (2120 < 3800)')
-- fresh victim: 2120 * 1.0025 < 2130 so it survives even "possible"; once hit, with armour facing +x and the fusion at -x, up to 2x lands it in "possible" only
local uv = { [1] = { defID = FUSION, team = 0, x = 0, y = 0, z = 0 }, [2] = { defID = VICTIM, team = 0, x = 96, y = 0, z = 0, fx = 1, fz = 0 } }
local gv = Graph.new(defs, fakeEngine(uv)); gv:addUnit(1, true); gv:addUnit(2, false)
eq(Cascade.run(gv, { [1] = true }, 'planned', 'possible')[2], nil, 'fresh victim survives')
gv:onHit(2)
truthy(Cascade.run(gv, { [1] = true }, 'planned', 'possible')[2], 'hit victim facing away may die')
eq(Cascade.run(gv, { [1] = true }, 'planned', 'certain')[2], nil, 'hit victim does not certainly die')
-- key order: numbers ascending before strings, without converting keys to strings
truthy(Cascade.keyLess(9, 12), 'numbers compare numerically'); truthy(Cascade.keyLess(12, 'q1'), 'numbers sort before strings'); falsy(Cascade.keyLess('q1', 9), 'strings sort after numbers')
-- components: two afus 160 apart kill each other (8745 >= 7900) and share a component; the fusion at 400 is killed (7378) but cannot kill back (530)
local u5 = { [1] = { defID = AFUS, team = 0, x = 0, y = 0, z = 0 }, [2] = { defID = AFUS, team = 0, x = 160, y = 0, z = 0 }, [3] = { defID = FUSION, team = 0, x = 400, y = 0, z = 0 } }
local g5 = Graph.new(defs, fakeEngine(u5)); for k in pairs(u5) do g5:addUnit(k, true) end
local comps, compOf = Cascade.components(g5, { [1] = true, [2] = true, [3] = true }, 'now')
eq(compOf[1], compOf[2], 'mutual killers share a component'); truthy(compOf[3] ~= compOf[1], 'one-way victim is its own component')
eq(#comps, 2, 'two components')
-- extend: continuing a memoised base state with a newly attached node equals a fresh run with that node present.
-- fusion at the origin; wind at 241 survives it alone in the certain tier (176 < 196); an estor ghost at 81 dies (1987 >= 1890) and its blast finishes the wind
local ux = { [1] = { defID = FUSION, team = 0, x = 0, y = 0, z = 0 }, [2] = { defID = WIND, team = 0, x = 241, y = 0, z = 0 } }
local gx = Graph.new(defs, fakeEngine(ux)); gx:addUnit(1, true); gx:addUnit(2, true)
for _, tier in ipairs({ 'certain', 'possible' }) do
	local baseSet, baseState = Cascade.run(gx, { [1] = true }, 'planned', tier)
	truthy(baseState, 'run returns its state (' .. tier .. ')')
	local ghostX = gx:ghost(ESTOR, 81, 0, 0, 0, 0)
	gx:attachGhost(ghostX)
	local fresh = Cascade.run(gx, { [1] = true }, 'planned', tier)
	local newly, died = Cascade.extend(gx, baseState, 'ghost')
	truthy(died, 'estor ghost dies to the fusion (' .. tier .. ')')
	for key in pairs(fresh) do
		if key ~= 'ghost' and not baseSet[key] then truthy(newly[key], 'extend finds ' .. tostring(key) .. ' (' .. tier .. ')') end
	end
	for key in pairs(newly) do
		truthy(fresh[key] and not baseSet[key], 'extend adds nothing beyond the fresh run (' .. tier .. ')')
	end
	gx:detachGhost(ghostX)
	eq(gx.nodes[2].inn.ghost, nil, 'ghost detached (' .. tier .. ')')
end
local baseC, stateC = Cascade.run(gx, { [1] = true }, 'planned', 'certain')
eq(baseC[2], nil, 'wind survives the fusion alone')
local ghostC = gx:ghost(ESTOR, 81, 0, 0, 0, 0); gx:attachGhost(ghostC)
local newlyC = Cascade.extend(gx, stateC, 'ghost')
truthy(newlyC[2], 'the estor blast finishes the wind'); gx:detachGhost(ghostC)
local far = gx:ghost(ESTOR, 900, 0, 0, 0, 0); gx:attachGhost(far)
local newlyFar, diedFar = Cascade.extend(gx, stateC, 'ghost')
falsy(diedFar, 'ghost out of reach does not die'); eq(next(newlyFar), nil, 'and nothing new dies'); gx:detachGhost(far)

-- placement --------------------------------------------------------------

section('placement')
local Placement = dofile('Widgets/gui_chain_explosions/include/placement.lua')
local u6 = { [1] = { defID = WIND, team = 0, x = 2000, y = 0, z = 2000 } }
local g6 = Graph.new(defs, fakeEngine(u6)); g6:addUnit(1, true)
eq(Placement.new(g6, Cascade):evaluate(g6:ghost(FUSION, 0, 0, 0, 0, 0)).verdict, 'teal', 'nothing in reach is teal')
-- a wind ghost 60 from a fusion dies (tube distance 43, 2174 >= 196) and kills nothing
local u7 = { [1] = { defID = FUSION, team = 0, x = 0, y = 0, z = 0 } }
local g7 = Graph.new(defs, fakeEngine(u7)); g7:addUnit(1, true)
local r7 = Placement.new(g7, Cascade):evaluate(g7:ghost(WIND, 60, 0, 0, 0, 0))
eq(r7.verdict, 'yellow', 'leaf victim is yellow'); truthy(r7.doomed, 'ghost doomed'); eq(r7.triggers[1], 1, 'trigger is the fusion')
eq(g7.nodes.ghost, nil, 'ghost detached after evaluation'); eq(g7.nodes[1].inn.ghost, nil, 'no ghost edge left behind')
-- an afus ghost between two fusions certainly kills both: 10600 * (640.001 - 50.5) / 640.001 = 9764 each
local u8 = { [1] = { defID = FUSION, team = 0, x = -96, y = 0, z = 0 }, [2] = { defID = FUSION, team = 0, x = 96, y = 0, z = 0 } }
local g8 = Graph.new(defs, fakeEngine(u8)); g8:addUnit(1, true); g8:addUnit(2, true)
local r8 = Placement.new(g8, Cascade):evaluate(g8:ghost(AFUS, 0, 0, 0, 0, 0))
eq(r8.verdict, 'red', 'certain new deaths are red'); eq(r8.certainCount, 2, 'two certain victims'); eq(r8.possibleCount, 0, 'possible excludes certain')
-- a fusion ghost next to a standing VICTIM with armour facing +z: 2120 certain < 2130, 2120 * 1.5 possible >= 2130
local u9 = { [1] = { defID = VICTIM, team = 0, x = 96, y = 0, z = 0 } }
local g9 = Graph.new(defs, fakeEngine(u9)); g9:addUnit(1, true)
local r9 = Placement.new(g9, Cascade):evaluate(g9:ghost(FUSION, 0, 0, 0, 0, 0))
eq(r9.verdict, 'orange', 'possible-only deaths are orange'); eq(r9.certainCount, 0, 'no certain victims'); eq(r9.possibleCount, 1, 'one possible victim')
-- a third fusion around an afus is only yellow: no single trigger's chain reaches the afus
local u9b = { [1] = { defID = AFUS, team = 0, x = 0, y = 0, z = 0 }, [2] = { defID = FUSION, team = 0, x = 96, y = 0, z = 0 }, [3] = { defID = FUSION, team = 0, x = -96, y = 0, z = 0 } }
local g9b = Graph.new(defs, fakeEngine(u9b)); for k in pairs(u9b) do g9b:addUnit(k, true) end
eq(Placement.new(g9b, Cascade):evaluate(g9b:ghost(FUSION, 0, 0, 96, 0, 0)).verdict, 'yellow', 'third fusion around an afus')
-- queued orders count: an afus ghost next to five queued fusions in a row certainly kills all five
local g10 = Graph.new(defs, fakeEngine({}))
for i = 1, 5 do g10:addQueued('q' .. i, FUSION, 0, 96 * i, 0, 0, 0) end
local r10 = Placement.new(g10, Cascade):evaluate(g10:ghost(AFUS, 0, 0, 0, 0, 0))
eq(r10.verdict, 'red', 'queued fusions die'); eq(r10.certainCount, 5, 'all five queued fusions')
-- victim lists come out in key order: unit ids ascending, then queued keys
local u10b = { [12] = { defID = FUSION, team = 0, x = 96, y = 0, z = 0 }, [9] = { defID = FUSION, team = 0, x = -96, y = 0, z = 0 } }
local g10b = Graph.new(defs, fakeEngine(u10b)); g10b:addUnit(12, true); g10b:addUnit(9, true); g10b:addQueued('q1', FUSION, 0, 0, 0, 96, 0)
local r10b = Placement.new(g10b, Cascade):evaluate(g10b:ghost(AFUS, 0, 0, 0, 0, 0))
eq(r10b.certain[1], 9, 'lowest unit id first'); eq(r10b.certain[2], 12, 'unit ids ascending'); eq(r10b.certain[3], 'q1', 'queued keys last')
-- evaluateNode on a registered allied afus gives the ghost's verdict and leaves the graph intact
u8[3] = { defID = AFUS, team = 1, x = 0, y = 0, z = 0 }; g8:addUnit(3, true)
local rn = Placement.new(g8, Cascade):evaluateNode(3)
eq(rn.verdict, 'red', 'registered node verdict'); eq(rn.certainCount, 2, 'registered node victims')
truthy(g8.nodes[3], 'node restored'); truthy(g8.nodes[1].inn[3] > 0, 'node edges restored')
-- base cascades are memoised while the graph version is unchanged
local runs = 0
local counting = setmetatable({ run = function(...) runs = runs + 1; return Cascade.run(...) end }, { __index = Cascade })
local evm = Placement.new(g8, counting)
evm:evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0))
local firstRuns = runs
evm:evaluate(g8:ghost(WIND, 0, 0, 220, 0, 0))
truthy(runs - firstRuns < firstRuns, 'second evaluation reuses base cascades')
-- a budget turns an evaluation partial; the next call finishes it and matches a single-shot result
local stops = 0
local evb = Placement.new(g8, Cascade)
local budgeted = evb:evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0), function() stops = stops + 1; return stops > 1 end)
truthy(budgeted.partial, 'evaluation stops at the budget'); truthy(budgeted.verdict, 'partial result still has a verdict')
local finished = evb:evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0), function() return false end)
falsy(finished.partial, 'second call completes')
local single = Placement.new(g8, Cascade):evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0))
eq(finished.verdict, single.verdict, 'budgeted result equals the single-shot verdict'); eq(#finished.triggers, #single.triggers, 'same triggers')
-- a partial result carries a continuation that finishes without redoing the components or the own cascades
local runsA = 0
local countingA = setmetatable({ run = function(...) runsA = runsA + 1; return Cascade.run(...) end }, { __index = Cascade })
local evA = Placement.new(g8, countingA)
local partialA = evA:evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0), function() return true end)
truthy(partialA.partial and partialA.resume, 'partial result offers resume')
local resumed = partialA.resume(function() return false end)
falsy(resumed.partial, 'resume completes'); eq(resumed.verdict, single.verdict, 'resumed verdict matches'); eq(#resumed.triggers, #single.triggers, 'resumed triggers match')
local runsB = 0
local countingB = setmetatable({ run = function(...) runsB = runsB + 1; return Cascade.run(...) end }, { __index = Cascade })
Placement.new(g8, countingB):evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0))
eq(runsA, runsB, 'partial plus resume does the same work as one shot')
eq(g8.nodes.ghost, nil, 'ghost detached after resume')
-- evaluateNode is repeatable on one evaluator, can be budgeted, and does not disturb later ghost evaluations
local evn = Placement.new(g8, Cascade)
local first = evn:evaluateNode(3)
eq(evn:evaluateNode(3).certainCount, first.certainCount, 'node evaluation repeats')
falsy(evn:evaluateNode(3, function() return true end).partial, 'memoised node evaluation completes under a budget')
eq(evn:evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0)).verdict, single.verdict, 'ghost verdict unaffected by node evaluations')
-- the memo follows a caller-supplied version: a graph version bump alone keeps it, a new caller version flushes it
local epoch, runsE = 1, 0
local countingE = setmetatable({ run = function(...) runsE = runsE + 1; return Cascade.run(...) end }, { __index = Cascade })
local evE = Placement.new(g8, countingE, function() return epoch end)
evE:evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0))
local coldRuns = runsE
u8[1].health = 1000; g8:refresh(1)
evE:evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0))
truthy(runsE - coldRuns < coldRuns, 'a graph version bump alone keeps the memo')
epoch = 2
local warmRuns = runsE
evE:evaluate(g8:ghost(WIND, 0, 0, 200, 0, 0))
eq(runsE - warmRuns, coldRuns, 'a new caller version recomputes the base cascades')
u8[1].health = nil; g8:refresh(1)

-- queue feed -------------------------------------------------------------

section('queue feed')
local QueueFeed = dofile('Widgets/gui_chain_explosions/include/queue_feed.lua')
local function fakeApi()
	local cbs = { added = {}, removed = {}, created = {} }
	local active = {}
	local function unregister(_, cb)
		for _, list in pairs(cbs) do
			for i = #list, 1, -1 do
				if list[i] == cb then table.remove(list, i) end
			end
		end
	end
	return {
		OnBuildCommandAdded = function(cb) cbs.added[#cbs.added + 1] = cb; return { eventName = 'onBuildCommandAdded', callback = cb } end,
		OnBuildCommandRemoved = function(cb) cbs.removed[#cbs.removed + 1] = cb; return { eventName = 'onBuildCommandRemoved', callback = cb } end,
		OnUnitCreated = function(cb) cbs.created[#cbs.created + 1] = cb; return { eventName = 'onUnitCreated', callback = cb } end,
		UnregisterCallback = unregister,
		ForEachActiveBuildCommand = function(cb) for id, e in pairs(active) do cb(id, e) end end,
		_cbs = cbs,
		_active = active,
	}
end
local feedEvents = {}
local feed = QueueFeed.new(defs, function(team) return team <= 1 end, {
	added = function(key, defID, team, x, y, z, facing) feedEvents[#feedEvents + 1] = 'add:' .. key .. ':' .. defID .. ':' .. team .. ':' .. x .. ':' .. y .. ':' .. z .. ':' .. facing end,
	removed = function(key) feedEvents[#feedEvents + 1] = 'rem:' .. key end,
	created = function(key, unitID) feedEvents[#feedEvents + 1] = 'cre:' .. key .. ':' .. unitID end,
})
falsy(feed:attach(nil), 'no api means not attached')
local api = fakeApi()
truthy(feed:attach(api), 'attached'); truthy(feed.attached, 'attached flag')
local entry = { unitDefId = FUSION, teamId = 1, positionX = 100, positionY = 10, positionZ = 200, rotation = 1 }
api._cbs.added[1]('1_100_200', entry)
eq(feedEvents[#feedEvents], 'add:1_100_200:1:1:100:10:200:1', 'allied building order forwarded')
api._cbs.added[1]('7_0_0', { unitDefId = TANK, teamId = 1, positionX = 0, positionY = 0, positionZ = 0, rotation = 0 })
eq(#feedEvents, 1, 'a mobile unit order is ignored')
api._cbs.added[1]('1_5_5', { unitDefId = FUSION, teamId = 2, positionX = 5, positionY = 0, positionZ = 5, rotation = 0 })
eq(#feedEvents, 1, 'an enemy order is ignored')
api._cbs.created[1](55, FUSION, '1_100_200', entry)
eq(feedEvents[#feedEvents], 'cre:1_100_200:55', 'creation forwarded')
api._cbs.removed[1]('1_100_200', entry)
eq(feedEvents[#feedEvents], 'rem:1_100_200', 'removal forwarded')
api._active['2_300_300'] = { unitDefId = AFUS, teamId = 0, positionX = 300, positionY = 0, positionZ = 300, rotation = 2 }
feed:replay()
eq(feedEvents[#feedEvents], 'add:2_300_300:2:0:300:0:300:2', 'replay forwards active orders')
feed:detach(); eq(#api._cbs.added, 0, 'callbacks unregistered'); falsy(feed.attached, 'detached flag')

-- notify -----------------------------------------------------------------

section('notify')
local Notify = dofile('Widgets/gui_chain_explosions/include/notify.lua')
local cfg = { majorCost = 3000, beaconSeconds = 30, seenSeconds = 2, shareSeconds = 60 }
local nnodes = {
	myfus = { key = 'myfus', team = 0, defID = FUSION, x = 0, y = 0, z = 0 },
	mymm = { key = 'mymm', team = 0, defID = MMKR, x = 50, y = 0, z = 0 },
	myllt = { key = 'myllt', team = 0, defID = LLT, x = 60, y = 0, z = 0 },
	theirs = { key = 'theirs', team = 1, defID = AFUS, x = 200, y = 5, z = 0 },
	theirwind = { key = 'theirwind', team = 1, defID = WIND, x = 250, y = 0, z = 0 },
}
local function res(certain, possible, doomed, members)
	return { certain = certain or {}, possible = possible or {}, doomed = doomed or false, triggerMembers = members or {} }
end
local n = Notify.new(cfg, 0, defs)
local pact = n:decide(nnodes.theirs, res({ 'myfus' }), nnodes)
eq(pact.level, 'pact', 'major victim of mine is a pact'); eq(pact.colour, 'red', 'certain pact is red'); eq(pact.victims[1], 'myfus', 'victim listed'); eq(pact.certainCount, 1, 'certain count')
eq(n:decide(nnodes.theirs, res({}, { 'myfus' }), nnodes).colour, 'orange', 'possible pact is orange')
eq(n:decide(nnodes.theirs, res({}, {}, true, { 'myfus' }), nnodes).level, 'pact', 'their major doomed by my major is a pact')
eq(n:decide(nnodes.theirwind, res({}, {}, true, { 'myfus' }), nnodes), nil, 'their minor building doomed by mine is silent')
truthy(n:decide(nnodes.theirs, res({ 'myfus' }), nnodes), 'pact repeats')
local loss = n:decide(nnodes.theirs, res({ 'mymm', 'myllt' }), nnodes)
eq(loss.level, 'loss', 'minor victims are a loss'); eq(loss.colour, 'yellow', 'loss is yellow'); eq(#loss.victims, 1, 'low-tier defence dropped')
eq(n:decide(nnodes.theirs, res({ 'mymm' }), nnodes), nil, 'same pattern is silent')
eq(n:decide(nnodes.theirs, res({ 'myllt' }), nnodes), nil, 'only low-tier defence is silent')
eq(n:decide(nnodes.theirs, res({}, {}, true, { 'mymm' }), nnodes), nil, 'doomed by a non-major is silent')
eq(n:decide(nnodes.myfus, res({ 'mymm' }), nnodes), nil, 'own nodes never notify')
eq(n:decide(nnodes.theirs, res({ 'theirwind' }), nnodes), nil, 'allied-only victims are silent')
n:raise(pact, 100)
eq(#n:beacons(), 1, 'beacon raised'); eq(n:newest().decision.key, 'theirs', 'newest beacon')
n:tick(101, 1, function() return false end); eq(#n:beacons(), 1, 'unseen beacon stays')
n:tick(102, 1, function() return true end); n:tick(103, 1, function() return true end)
eq(#n:beacons(), 0, 'seen for 2 s expires')
n:raise(pact, 200); n:tick(231, 1, function() return false end); eq(#n:beacons(), 0, 'lifetime expires')
n:raise(pact, 300); n:retract('theirs'); eq(#n:beacons(), 0, 'retracted')
n:raise(pact, 400); n:rekey('theirs', 77)
eq(n:newest().decision.key, 77, 'beacon follows a re-keyed node'); n:retract(77); eq(#n:beacons(), 0, 'retract by the new key')
local intents = n:shareIntents({ decision = pact }, nnodes)
eq(intents[1].kind, 'point', 'point first'); eq(intents[1].text, '1', 'digit label'); eq(intents[1].x, 200, 'point at the site')
eq(intents[2].kind, 'line', 'line per victim'); eq(intents[2].x1, 200, 'line from the site'); eq(intents[2].x2, 0, 'line to the victim')
local erase = n:eraseIntents(intents)
eq(erase[1].kind, 'erase', 'erase intents'); eq(#erase, 3, 'point plus both line ends')

-- render -----------------------------------------------------------------

section('render')
local Render = dofile('Widgets/gui_chain_explosions/include/render_gl4.lua')
-- an instance buffer writes twelve floats per instance into one array it keeps across resets
local buffer = Render.newBuffer()
buffer:add(1, 2, 3, 48, Render.COLOUR.red, Render.KIND.solid, 1, 0)
eq(buffer.count, 1, 'one instance'); eq(#buffer.flat, 12, 'twelve floats per instance'); eq(buffer.flat[4], 48, 'radius in posscale.w'); eq(buffer.flat[9], 0, 'kind in params.x'); eq(buffer.flat[10], 1, 'pulse in params.y')
local flatBefore = buffer.flat
buffer:reset(); buffer:add(4, 5, 6, 10, Render.COLOUR.teal, Render.KIND.reach, 0, 0)
eq(buffer.flat, flatBefore, 'reset keeps the array'); eq(buffer.count, 1, 'count restarts'); eq(buffer.flat[1], 4, 'slots are overwritten')
local glCalls, lastUpload = {}, nil
local glObject = setmetatable({}, { __index = function(_, name) return function(_, a, b, c, d, e) glCalls[#glCalls + 1] = name .. ':' .. tostring(a); if name == 'Upload' then lastUpload = { a, b, c, d, e } end; return true end end })
local fakeShader = setmetatable({ shaderObj = 1 }, { __index = function(_, name) return function() glCalls[#glCalls + 1] = 'shader:' .. name; return true end end })
local fakeGl = {
	GetVBO = function() return glObject end,
	GetVAO = function() return glObject end,
	GetUniformLocation = function() return 0 end,
	LuaShader = setmetatable({ GetEngineUniformBufferDefs = function() return '' end }, { __call = function() return fakeShader end }),
	Texture = function() end, DepthTest = function() end, Culling = function() end,
	UniformFloat = function() end, UniformInt = function() end,
}
local renderer = Render.new(fakeGl, { ARRAY_BUFFER = 1, TRIANGLE_FAN = 6 }, function() end)
truthy(renderer:init(), 'renderer initialises'); eq(renderer.capacity, 2048, 'initial capacity')
local many = Render.newBuffer()
for i = 1, 2049 do many:add(i, 0, 0, 10, Render.COLOUR.teal, Render.KIND.overview, 0, 0) end
renderer:upload(many.flat, many.count)
eq(renderer.capacity, 4096, 'buffer grows past capacity'); eq(renderer.count, 2049, 'all instances kept')
-- after a reset the array still holds the old tail; only the live range is uploaded
many:reset(); many:add(1, 0, 0, 10, Render.COLOUR.teal, Render.KIND.overview, 0, 0)
renderer:upload(many.flat, many.count)
eq(renderer.count, 1, 'count follows the live range'); eq(lastUpload[5], 12, 'upload stops at the live range')
glCalls = {}
renderer:draw(1.5)
truthy(#glCalls > 0, 'draw issues GL calls')
renderer:upload({}, 0)
glCalls = {}
renderer:draw(1.5)
eq(#glCalls, 0, 'nothing drawn when empty')
renderer:shutdown()

-- widget -----------------------------------------------------------------

section('widget')
local wunits = {
	[10] = { defID = FUSION, team = 0, x = -96, y = 0, z = 0 },
	[11] = { defID = FUSION, team = 0, x = 96, y = 0, z = 0 },
}
local wengine = fakeEngine(wunits)
local activeCommand, mousePos, hoverUnit = nil, nil, nil
local sounds, markers, camera = {}, { points = 0, lines = 0, erased = 0 }, {}
local wapi = fakeApi()
local timer = 0
VFS = { Include = function(path) return dofile((path:gsub('^LuaUI/', ''))) end }
WG = { BuilderQueueApi = wapi }
Game = { mapSizeX = 8192, mapSizeZ = 8192 }
GL = { ARRAY_BUFFER = 1, TRIANGLE_FAN = 6, LINE_LOOP = 2 }
gl = fakeGl
Spring = {
	GetAllUnits = function()
		local list = {}
		for id in pairs(wunits) do list[#list + 1] = id end
		table.sort(list)
		return list
	end,
	GetUnitDefID = wengine.unitDefID,
	GetUnitTeam = wengine.unitTeam,
	GetUnitPosition = function(id) return wengine.unitPosition(id) end,
	GetUnitHealth = function(id)
		local h, mh, bp = wengine.unitHealth(id)
		if not h then return nil end
		return h, mh, 0, 0, bp
	end,
	GetUnitCollisionVolumeData = function() return nil end,
	GetUnitBuildFacing = wengine.unitBuildFacing,
	GetUnitArmored = wengine.unitArmored,
	-- unkeyed form only: mode, moveFactor, minDamage, maxDamage, dirX, dirY, dirZ, mobility
	GetUnitFlanking = function(id, key)
		local u = wunits[id]
		if not u or key ~= nil then return nil end
		return 1, 0.01, 1, 1.5, u.fx or 0, 0, u.fz or 1, 10
	end,
	GetMyTeamID = function() return 0 end,
	GetMyAllyTeamID = function() return 0 end,
	GetTeamAllyTeamID = function(team) return team <= 1 and 0 or 1 end,
	GetUnitDefDimensions = dims,
	GetActiveCommand = function()
		if activeCommand then return 1, activeCommand, 20, 'build' end
		return nil
	end,
	GetMouseState = function() return 100, 100 end,
	TraceScreenRay = function(_, _, onlyCoords)
		if onlyCoords then
			if mousePos then return 'ground', mousePos end
			return nil
		end
		if hoverUnit then return 'unit', hoverUnit end
		return nil
	end,
	Pos2BuildPos = function(_, x, y, z) return x, y, z end,
	GetBuildFacing = function() return 0 end,
	-- the handler diffs the selection every frame and fires SelectionChanged; the widget must not poll it
	GetSelectedUnits = function() error('selection polled') end,
	GetTimer = function() return timer end,
	DiffTimers = function(a, b, ms) return (a - b) * (ms and 1000 or 1) end,
	WorldToScreenCoords = function() return 500, 500, 0.5 end,
	GetViewGeometry = function() return 1000, 1000, 0, 0 end,
	Echo = function() end,
	PlaySoundFile = function(name) sounds[#sounds + 1] = name end,
	MarkerAddPoint = function() markers.points = markers.points + 1 end,
	MarkerAddLine = function() markers.lines = markers.lines + 1 end,
	MarkerErasePosition = function() markers.erased = markers.erased + 1 end,
	SetCameraTarget = function(x, y, z) camera.x, camera.y, camera.z = x, y, z end,
	GetGameFrame = function() return 0 end,
}
local actions = {}
widgetHandler = {
	AddAction = function(_, name, fn) actions[name] = fn end,
	RemoveAction = function(_, name) actions[name] = nil end,
	RemoveWidget = function() end,
}
widget = {}
dofile('Widgets/gui_chain_explosions/gui_chain_explosions.lua')
eq(widget:Initialize(), true, 'widget initialises')
local function updates(times)
	for _ = 1, times do
		timer = timer + 0.016
		widget:Update(0.016)
	end
end
updates(50)
local state = widget._state
truthy(state.scanned, 'initial scan done'); truthy(state.graph:has(10), 'first fusion registered'); truthy(state.graph:has(11), 'second fusion registered')
eq(state.graph.nodes[11].flank.max, 1.5, 'flank bounds read through the unkeyed call')
activeCommand = -AFUS; mousePos = { 0, 0, 0 }
updates(1)
eq(state.placement.result.verdict, 'red', 'afus ghost between the fusions is red'); truthy(state.renderer.count > 0, 'instances uploaded')
mousePos = nil
updates(1)
eq(state.placement.result, nil, 'cursor off the map clears the result'); eq(state.renderer.count, 0, 'instances cleared')
-- with no time budget the verdict arrives partial and is resumed over the next updates
widget._config.placementBudgetMs = 0
state.graph.version = state.graph.version + 1; state.graph.topologyVersion = state.graph.topologyVersion + 1
mousePos = { 0, 0, 0 }
updates(1)
truthy(state.placement.result.partial, 'first update gives a partial verdict'); eq(state.placement.result.verdict, 'red', 'own cascade already red')
updates(6)
falsy(state.placement.result.partial, 'later updates complete the verdict'); eq(state.placement.result.verdict, 'red', 'completed verdict')
widget._config.placementBudgetMs = 2
mousePos = nil
updates(1)
activeCommand = nil
wapi._cbs.added[1]('2_300_0', { unitDefId = AFUS, teamId = 1, positionX = 300, positionY = 0, positionZ = 0, rotation = 0 })
updates(5)
eq(#state.notifier:beacons(), 1, 'allied afus next to my fusion raises a pact beacon'); eq(sounds[1], 'beep4', 'beacon plays a sound')
truthy(state.renderer.count > 0, 'beacon instances uploaded')
actions.chain_explosions_share()
eq(markers.points, 1, 'share drops a point'); truthy(markers.lines >= 1, 'share draws lines to my victims')
actions.chain_explosions_jump()
eq(camera.x, 300, 'jump moves the camera to the beacon')
actions.chain_explosions_share()
truthy(markers.erased >= 1, 'second press erases the markers')
wapi._cbs.removed[1]('2_300_0', {})
eq(#state.notifier:beacons(), 0, 'cancelled order retracts the beacon')
-- an allied order whose construction starts before the worker evaluated it still notifies, under the unit's key
wapi._cbs.added[1]('2_300_300', { unitDefId = AFUS, teamId = 1, positionX = 300, positionY = 0, positionZ = 300, rotation = 0 })
wunits[30] = { defID = AFUS, team = 1, x = 300, y = 0, z = 300 }
widget:UnitCreated(30, AFUS, 1, nil)
updates(5)
eq(#state.notifier:beacons(), 1, 'beacon raised for the promoted order'); eq(state.notifier:newest().decision.key, 30, 'beacon keyed by the unit')
widget:UnitDestroyed(30, AFUS, 1)
eq(#state.notifier:beacons(), 0, 'destroying the unit retracts its beacon')
widget:UnitTaken(10, FUSION, 0, 2)
falsy(state.graph:has(10), 'unit taken by an enemy team is dropped')
-- a unit shared to an ally: UnitTaken fires before the engine changes the team, UnitGiven after
widget:UnitTaken(11, FUSION, 0, 1)
falsy(state.graph:has(11), 'taken unit is dropped until it is given')
wunits[11].team = 1
widget:UnitGiven(11, FUSION, 1, 0)
eq(state.graph.nodes[11].team, 1, 'given unit carries the new team')
widget:UnitDamaged(4242, FUSION, 0, 10, false, 1, 1, 11, FUSION, 0)
widget:UnitDestroyed(4242, FUSION, 0)
widget:SelectionChanged({ 11 })
updates(1)
truthy(state.seedResult, 'selecting a registered unit shows its cascade')
widget:SelectionChanged({})
updates(1)
eq(state.seedResult, nil, 'clearing the selection clears the view')
hoverUnit = 11
updates(20)
truthy(state.seedResult, 'hovering a registered unit shows its cascade')
-- live damage is coalesced: a hit keeps the shown cascade until liveRefreshSeconds pass, a new building refreshes it at once
local shown = state.seedResult
wunits[11].health = 1000
widget:UnitDamaged(11, FUSION, 1, 2800, false, 1, 1, nil)
updates(3)
eq(state.seedResult, shown, 'a hit within the hold keeps the shown cascade')
updates(70)
truthy(state.seedResult ~= shown, 'the hold expiring refreshes the cascade')
shown = state.seedResult
wunits[11].health = 1500
widget:UnitDamaged(11, FUSION, 1, 500, false, 1, 1, nil)
wunits[31] = { defID = FUSION, team = 0, x = 96, y = 0, z = 200 }
widget:UnitCreated(31, FUSION, 0, nil)
updates(1)
truthy(state.seedResult ~= shown, 'a new building refreshes the cascade at once')
hoverUnit = nil; activeCommand = -AFUS; mousePos = { 0, 0, 0 }
updates(5)
local verdict = state.placement.result
wunits[11].health = 1000
widget:UnitDamaged(11, FUSION, 1, 500, false, 1, 1, nil)
updates(3)
eq(state.placement.result, verdict, 'a hit within the hold keeps the placement verdict')
activeCommand = nil; mousePos = nil
updates(1)
widget:Shutdown()
eq(actions.chain_explosions_jump, nil, 'actions removed on shutdown')

if failures > 0 then
	error(failures .. ' chain explosions tests failed')
end
print('All chain explosions tests passed.')
