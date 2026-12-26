-- Run with: lua tests/gui_unit_comparison_test.lua
-- luacheck: globals _G type setmetatable dofile print os pcall error next widget include VFS Spring gl GL WG BAR Game UnitDefs UnitDefNames WeaponDefs WeaponDefNames
-- Covers the pure parts of Unit Comparison: damage and firing cost per turret, which turrets and
-- targets are compared, the two cost per DPS figures, and the button and table layout; then the
-- widget itself in a fake game: the button, the table's rows and its controls.

local ROOT = 'Widgets/gui_unit_comparison/include/'
local Metrics = dofile(ROOT .. 'metrics.lua')
local Catalog = dofile(ROOT .. 'catalog.lua')
local Panel = dofile(ROOT .. 'panel.lua')

local failures = 0

local function eq(actual, expected, message)
	if actual ~= expected then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

local function near(actual, expected, message)
	if type(actual) ~= 'number' or math.abs(actual - expected) > 1e-6 * math.max(1, math.abs(expected)) then
		error(string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)), 2)
	end
end

local function test(name, body)
	local ok, message = pcall(body)
	print((ok and '  ok   ' or '  FAIL ') .. name)
	if not ok then
		failures = failures + 1
		print('         ' .. tostring(message))
	end
end

--------------------------------------------------------------------------------
-- Defs in the shape of the engine's UnitDefs and WeaponDefs (custom params are strings there)
--------------------------------------------------------------------------------

local ARMOR = { default = 0, vtol = 1, raptor = 2, raptorqueen = 3 }

local function merged(base, fields)
	for key, value in pairs(fields or {}) do
		base[key] = value
	end
	return base
end

local function weapon(fields)
	return merged({
		type = 'Cannon', description = 'Gun', range = 500, sprayAngle = 0, accuracy = 0, damageAreaOfEffect = 0, edgeEffectiveness = 0.5, impactOnly = false, noExplode = false, reload = 1, salvoSize = 1, projectiles = 1, stockpile = false,
		stockpileTime = 0, metalCost = 0, energyCost = 0, paralyzer = false, interceptor = 0,
		damages = { [0] = 100, 100, 100, 100 }, customParams = {},
	}, fields)
end

local function turret(fields)
	return merged({
		name = 'turret', translatedHumanName = 'Turret', isImmobile = true, isFactory = false, canKamikaze = false, canFly = false, speed = 0,
		metalCost = 100, energyCost = 0, metalUpkeep = 0, energyUpkeep = 0, minWaterDepth = -5000, armorType = 0,
		health = 100, xsize = 2, collisionVolume = { scaleX = 0, scaleY = 0, scaleZ = 0 },
		weapons = {}, buildOptions = {}, customParams = {}, modCategories = { notair = true },
	}, fields)
end

-- The rule of BAR's common/weapons.lua for guns: a salvo per reload. Sweeping beams carry their
-- own shots and period here.
local function firingCycle(def)
	if def.sweep then
		return def.sweep.shots, def.sweep.period
	end
	return def.salvoSize * def.projectiles, def.reload
end

local GROUND = { armor = 0, categories = { notair = true } }
local AIR = { armor = 1, categories = { vtol = true } }

local function measure(unitDef, weaponDefs, target, extra)
	local env = merged({ weaponDefs = weaponDefs, weaponDefNames = {}, unitDefNames = {}, firingCycle = firingCycle, hasWater = false }, extra)
	return Metrics.measure(env, unitDef, target or GROUND)
end

local function armed(...)
	local mounts = {}
	for i, id in ipairs({ ... }) do
		mounts[i] = { weaponDef = id }
	end
	return turret({ weapons = mounts })
end

print('Damage')

test('a salvo counts every projectile', function()
	local m = measure(armed(1), { weapon({ salvoSize = 3, projectiles = 2, reload = 2 }) })
	near(m.dps, 300, '100 x 3 x 2 / 2 s')
end)

test('damage is read for the armour of the target', function()
	local defs = { weapon({ damages = { [0] = 100, 10, 40, 250 } }) }
	near(measure(armed(1), defs, { armor = 3, categories = {} }).dps, 250, 'against the boss')
	near(measure(armed(1), defs, { armor = 2, categories = {} }).dps, 40, 'against the swarm')
end)

test('a weapon that cannot aim at the target deals nothing and costs nothing', function()
	local flak = turret({ weapons = { { weaponDef = 1, onlyTargets = { vtol = true } } } })
	local defs = { weapon({ energyCost = 50 }) }
	near(measure(flak, defs, GROUND).dps, 0, 'flak on ground units')
	near(measure(flak, defs, GROUND).energyPerSecond, 0, 'flak firing cost on ground units')
	near(measure(flak, defs, AIR).dps, 100, 'flak on aircraft')
end)

test('stun, dummy, shield and interceptor weapons deal no damage', function()
	for name, fields in pairs({
		paralyzer = { paralyzer = true }, bogus = { customParams = { bogus = '1' } }, shield = { type = 'Shield' },
		interceptor = { interceptor = 1 }, unmounted = { customParams = { weapons_group = '-1' } },
	}) do
		near(measure(armed(1), { weapon(fields) }).dps, 0, name)
	end
end)

test('only one of a turret\'s exclusive weapon sets fires', function()
	local m = measure(armed(1, 2, 3), {
		weapon({ customParams = { weapons_group = '0' } }),
		weapon({ customParams = { weapons_group = '1' }, energyCost = 5 }),
		weapon({ customParams = { weapons_group = '2' }, damages = { [0] = 300 }, energyCost = 7 }),
	})
	near(m.dps, 400, 'always on + the best set')
	near(m.energyPerSecond, 7, 'the firing cost follows the set')
end)

test('a smart select backup weapon does not add to its main weapon', function()
	local m = measure(armed(1, 2), { weapon({ customParams = { smart_priority = '1' } }), weapon({ customParams = { smart_backup = '1' } }) })
	near(m.dps, 100, 'main weapon only')
end)

test('cluster bomblets count, limited to 3 - 24 like the gadget', function()
	local names = { turret_bomblet = weapon({ damages = { [0] = 20 } }) }
	local function cluster(count)
		local defs = { weapon({ customParams = { cluster_def = 'turret_bomblet', cluster_number = count } }) }
		return measure(armed(1), defs, GROUND, { weaponDefNames = names }).dps
	end
	near(cluster('5'), 200, '100 + 5 x 20')
	near(cluster('99'), 580, '100 + 24 x 20')
end)

test('a split shell deals its children\'s damage in place of its own', function()
	local names = { child = weapon({ damages = { [0] = 30 } }) }
	local defs = { weapon({ customParams = { speceffect = 'split', speceffect_def = 'child', number = '6' } }) }
	near(measure(armed(1), defs, GROUND, { weaponDefNames = names }).dps, 180, '6 x 30')
end)

test('lightning sparks hit the units around the target, so a lone boss takes none', function()
	local defs = { weapon({ customParams = { spark_forkdamage = '0.5', spark_maxunits = '3' } }) }
	near(measure(armed(1), defs, GROUND).dps, 250, '100 + 3 x 50')
	near(measure(armed(1), defs, { armor = 0, categories = {}, single = true }).dps, 100, 'boss')
end)

test('burning ground adds damage up to the soft cap of the gadget', function()
	local function burning(dps, time)
		return measure(armed(1), { weapon({ customParams = { area_onhit_damage = dps, area_onhit_time = time } }) }).dps
	end
	near(burning('50', '1'), 150, 'one patch at a time')
	near(burning('50', '10'), 100 + 120 + 0.2 * (500 - 120), 'ten patches overlap')
	near(burning('200', '1'), 300, 'one strong patch is not capped')
end)

test('drones add their damage, and their first build to the upfront cost', function()
	local drone = turret({ metalCost = 999, weapons = { { weaponDef = 2 } } })
	local defs = {
		weapon({ damages = { [0] = 0 }, customParams = { carried_unit = 'drone', maxunits = '6', metalcost = '15', energycost = '500' } }),
		weapon({ damages = { [0] = 10 } }),
	}
	local m = measure(armed(1), defs, GROUND, { unitDefNames = { drone = drone } })
	near(m.dps, 60, '6 drones x 10')
	near(m.metal, 190, '100 + 6 x 15')
	near(m.energy, 3000, '6 x 500')
end)

test('torpedoes deal nothing on a map without water', function()
	local defs = { weapon({ type = 'TorpedoLauncher' }) }
	near(measure(armed(1), defs).dps, 0, 'dry')
	near(measure(armed(1), defs, GROUND, { hasWater = true }).dps, 100, 'wet')
end)

print('Effective damage')

-- Raptors of 100 health, one per 100 x 100 elmos.
local function crowd(fields)
	return { armor = 0, categories = { notair = true }, bodyRadius = 20, density = 1e-4, healths = merged({ 100 }, fields) }
end

local function effective(weaponFields, target)
	return measure(armed(1), { weapon(weaponFields) }, target or crowd()).effective
end

test('small shots that all hit are as effective as on paper', function()
	near(effective({ damages = { [0] = 50 } }), 50, '2 hits per raptor')
end)

test('damage beyond the health of the target is lost', function()
	near(effective({ damages = { [0] = 5000 } }), 100, 'one raptor per shot')
	near(effective({ damages = { [0] = 60 } }), 50, '120 for 100 health')
	near(effective({ damages = { [0] = 5000 } }, crowd({ 100, 10000 })), (10 + 100) / (1 / 10 + 2 / 100), 'the mix of health decides')
end)

test('a piercing shot keeps what is left for the raptors behind', function()
	local plain, piercing = { damages = { [0] = 5000 } }, { damages = { [0] = 5000 }, customParams = { overpenetrate = '1' }, impactOnly = true, noExplode = true }
	eq(effective(piercing) > 1.4 * effective(plain), true, 'more than one raptor')
	near(effective(merged(piercing, { damages = { [0] = 100 } })), 100, 'never more than its damage')
end)

test('a blast counts every raptor it reaches', function()
	local small, large = effective({ damageAreaOfEffect = 60 }), effective({ damageAreaOfEffect = 200 })
	eq(small > 100, true, 'more than its target')
	eq(large > 2 * small, true, 'and grows with the radius')
	eq(effective({ damageAreaOfEffect = 200, impactOnly = true }), effective({}), 'without a blast it has one target')
end)

test('spread misses the target, more so at long range', function()
	local pellets = { damages = { [0] = 12.5 }, projectiles = 8, sprayAngle = 0.1 }
	local near_, far = effective(merged({ range = 100 }, pellets)), effective(merged({ range = 1500 }, pellets))
	near(near_, 100, 'every pellet hits at close range')
	eq(far < 75, true, 'many miss at long range')
end)

test('a beam fades with distance and deals its damage frame by frame', function()
	local beam = { type = 'BeamLaser', minIntensity = 0, beamtime = 0.01, beamburst = false, damages = { [0] = 80 } }
	near(effective(beam, crowd({ 50 })), 50, '62.5% at 75% of the range')
	near(effective(merged(beam, { minIntensity = 1 }), crowd({ 80 })), 80, 'unless the weapon says otherwise')
	near(effective(merged(beam, { damages = { [0] = 1000 } })), 100, 'a flash loses what one raptor cannot take')
	near(effective(merged(beam, { beamtime = 1 })), 1000, 'a long beam goes on to the next raptor')
end)

test('a weapon that others outrange has nobody in reach for most of a fight', function()
	local far = effective({ range = 500 }, merged(crowd(), { reach = 500 }))
	near(far, 100, 'always busy')
	near(effective({ range = 800 }, merged(crowd(), { reach = 500 })), 100, 'reaching further adds no time')
	eq(effective({ range = 250 }, merged(crowd(), { reach = 500 })) < far / 8, true, 'half the range, far less than half the time')
end)

test('a weapon pays for its shots only while it has somebody in reach', function()
	local target = merged(crowd(), { reach = 500 })
	local gun = measure(merged(armed(1), { energyUpkeep = 5 }), { weapon({ range = 250, energyCost = 100 }) }, target)
	near(gun.energyPerSecond, 5 + 100 * gun.effective / gun.dps, 'the share of its damage, and upkeep all the time')
end)

test('burning ground hurts every raptor that stands in it', function()
	local burn = { damages = { [0] = 50 }, customParams = { area_onhit_damage = '50', area_onhit_time = '1', area_onhit_range = '100' } }
	eq(effective(burn) > 50 + 2 * 50, true, 'more than one unit burns')
end)

test('a lone boss takes no splash and loses nothing to overkill', function()
	local boss = { armor = 0, categories = {}, single = true, bodyRadius = 70 }
	near(effective({ damages = { [0] = 5000 }, damageAreaOfEffect = 200 }, boss), 5000, 'all of it lands')
	eq(effective({ sprayAngle = 0.3, range = 1500 }, boss) < 50, true, 'a wide spread still misses')
end)

print('Firing cost')

test('a shot is paid once per salvo, not per projectile', function()
	local m = measure(armed(1, 1), { weapon({ salvoSize = 4, projectiles = 2, reload = 2, energyCost = 100, metalCost = 6 }) })
	near(m.energyPerSecond, 100, 'two mounts, 100 E every 2 s each')
	near(m.metalPerSecond, 6, 'two mounts, 6 M every 2 s each')
end)

test('a stockpile weapon fires and pays at the pace its missiles are built', function()
	local m = measure(armed(1), { weapon({ stockpile = true, stockpileTime = 300, reload = 2, energyCost = 1000 }) })
	near(m.dps, 10, '100 every 10 s')
	near(m.energyPerSecond, 100, '1000 E every 10 s')
end)

test('a sweeping beam pays for each beam of the sweep', function()
	local beam = weapon({ type = 'BeamLaser', energyCost = 10, sweep = { shots = 20, period = 5 }, customParams = { sweepfire_firetime = '2' } })
	near(measure(armed(1), { beam }).energyPerSecond, 40, '20 beams x 10 E / 5 s')
end)

test('unit upkeep counts, but production does not make a turret cheaper', function()
	local unitDef = armed(1)
	unitDef.energyUpkeep = 30
	near(measure(unitDef, { weapon() }).energyPerSecond, 30, 'upkeep')
	unitDef.energyUpkeep = -30
	near(measure(unitDef, { weapon() }).energyPerSecond, 0, 'production')
end)

print('Cost per DPS')

test('firing cost can turn the ranking around', function()
	local cheap = { effective = 100, metal = 100, energy = 0, metalPerSecond = 0, energyPerSecond = 700 }
	local frugal = { effective = 100, metal = 400, energy = 7000, metalPerSecond = 0, energyPerSecond = 0 }
	local cheapUpfront, cheapTotal = Metrics.costPerDps(cheap, 70, 60)
	local frugalUpfront, frugalTotal = Metrics.costPerDps(frugal, 70, 60)
	near(cheapUpfront, 1, 'upfront leaves firing out')
	near(cheapTotal, 7, '100 M + 60 s x 10 M/s')
	near(frugalUpfront, 5, 'energy counts as metal')
	near(frugalTotal, 5, 'nothing to pay for firing')
end)

print('Which turrets')

-- Units that can only build, by number.
local function builder(name, metalCost, buildOptions, fields)
	return turret(merged({ name = name, translatedHumanName = name, metalCost = metalCost, buildOptions = buildOptions }, fields))
end

local function pathNames(path)
	local list = {}
	for i, step in ipairs(path or {}) do
		list[i] = step.name .. (step.evolves and '*' or '')
	end
	return table.concat(list, ' > ')
end

test('a turret a tweak adds to a builder\'s menu is found, also through factories and evolutions', function()
	local defs = {
		builder('commander', 0, { 2 }, { customParams = { evolution_target = 'com2' } }),
		builder('factory', 0, { 3 }),
		builder('constructor', 0, { 1, 4 }), -- and a cycle back
		builder('turret', 0, {}),
		builder('com2', 0, { 6 }),
		builder('evolved turret', 0, {}),
		builder('nobody builds this', 0, {}),
	}
	local routes = Catalog.routes(Catalog.techTree(defs, { com2 = { id = 5 } }, false), { 1 })
	eq(pathNames(Catalog.path(routes, 4)), 'commander > factory > constructor > turret', 'built by the constructor')
	eq(pathNames(Catalog.path(routes, 6)), 'commander > com2* > evolved turret', 'built by the evolved commander')
	eq(Catalog.path(routes, 7), nil, 'not buildable')
end)

test('the way to a turret has the fewest steps, then the cheapest units', function()
	local defs = {
		builder('commander', 2000, { 2, 3, 4 }),
		builder('dear lab', 900, { 6 }),
		builder('cheap lab', 500, { 5 }),
		builder('hub', 1, { 7 }),
		builder('dear constructor', 300, { 8 }),
		builder('cheap constructor', 100, { 8 }),
		builder('detour', 1, { 5, 6 }),
		builder('turret', 0, {}),
	}
	local function way(...)
		return pathNames(Catalog.path(Catalog.routes(Catalog.techTree(defs, {}, false), { ... }), 8))
	end
	eq(way(1), 'commander > cheap lab > dear constructor > turret', '800 M beats 1000 M, and the detour is a step longer')
	eq(way(1, 6), 'cheap constructor > turret', 'a constructor you own is closer')
end)

test('units the game does not let you build are no way to a turret', function()
	local function reached(fields, hasWater)
		local defs = { builder('commander', 0, { 2 }), builder('yard', 0, { 3 }, fields), builder('turret', 0, {}) }
		return Catalog.path(Catalog.routes(Catalog.techTree(defs, {}, hasWater), { 1 }), 3) ~= nil
	end
	eq(reached({ minWaterDepth = 10 }, false), false, 'shipyard on a dry map')
	eq(reached({ minWaterDepth = 10 }, true), true, 'shipyard on a wet map')
	eq(reached({ maxThisUnit = 0 }, false), false, 'disabled unit')
	eq(reached({ customParams = { maxthisunit = '0' } }, false), false, 'unit disabled by its custom params')
end)

test('without a way, the cheapest unit that builds a turret is the one to get', function()
	local defs = { builder('dear', 900, { 3 }), builder('cheap', 200, { 3 }), builder('turret', 0, {}) }
	local tree = Catalog.techTree(defs, {}, false)
	eq(pathNames(Catalog.lastStep(tree, 3)), 'cheap > turret', 'cheapest')
	eq(pathNames(Catalog.lastStep(tree, 1)), 'dear', 'nobody builds it')
end)

test('mobile units, factories and mines are left out', function()
	eq(Catalog.isTurret(armed(1)), true, 'turret')
	eq(Catalog.isTurret(turret()), false, 'unarmed')
	eq(Catalog.isTurret(merged(armed(1), { isImmobile = false })), false, 'mobile')
	eq(Catalog.isTurret(merged(armed(1), { isFactory = true })), false, 'factory')
	eq(Catalog.isTurret(merged(armed(1), { canKamikaze = true })), false, 'mine')
end)

test('targets take armour and categories from the enemy\'s own defs', function()
	local function raptor(armorType, fields)
		return turret(merged({ isImmobile = false, speed = 60, armorType = armorType, customParams = { israptor = '1' }, modCategories = { notair = true, r = true } }, fields))
	end
	local defs = {
		raptor(0), raptor(2, { health = 5000 }), raptor(2, { collisionVolume = { scaleX = 40, scaleY = 20, scaleZ = 60 } }), raptor(3, { health = 1e6 }),
		raptor(1, { canFly = true, modCategories = { vtol = true } }),
		turret({ isImmobile = false, speed = 60, armorType = 0 }),
	}
	local targets = Catalog.targets(defs, ARMOR, 'raptors')
	eq(targets.swarm.armor, 2, 'the armour most raptors on the ground have')
	eq(targets.boss.armor, 3, 'queen')
	eq(targets.boss.single, true, 'the queen is one unit')
	eq(table.concat(targets.swarm.healths, ' '), '100 5000 100', 'the health of each kind, without the queen')
	near(targets.swarm.bodyRadius, (8 + 8 + 25) / 3, 'the footprint stands in for a missing volume')
	eq(targets.air.armor, 1, 'air')
	eq(targets.air.categories.vtol, true, 'air categories')
	eq(Catalog.targets(defs, ARMOR, nil).boss, nil, 'no boss outside raptor and scav games')
end)

test('energy is priced by the team\'s converters, else the cheapest it can build', function()
	local defs = {
		{ metalCost = 400, customParams = { energyconv_efficiency = '0.02', energyconv_capacity = '600' } },
		{ metalCost = 1, customParams = { energyconv_efficiency = '0.0125', energyconv_capacity = '70' } },
	}
	near(Catalog.energyPerMetal(0.025, defs, { true, true }), 40, 'running converters')
	near(Catalog.energyPerMetal(0, defs, { true, true }), 80, 'cheapest converter')
	near(Catalog.energyPerMetal(nil, defs, {}), 70, 'no converter at all')
end)

test('rows drop turrets without damage and sort the cheapest DPS first', function()
	local defs = { turret({ metalCost = 300, weapons = { {} } }), turret({ metalCost = 100, weapons = { {} } }), turret({ weapons = { {} } }) }
	local dps = { [defs[1]] = 100, [defs[2]] = 100, [defs[3]] = 0 }
	local rows = Catalog.rows({
		unitDefs = defs, reachable = { {}, {}, {} }, energyPerMetal = 70, seconds = 600,
		costPerDps = Metrics.costPerDps,
		measure = function(unitDef)
			return { dps = dps[unitDef], effective = dps[unitDef], range = 1, metal = unitDef.metalCost, energy = 0, metalPerSecond = 0, energyPerSecond = 0, parts = {} }
		end,
	})
	eq(#rows, 2, 'the turret without damage is left out')
	Catalog.sort(rows, 'upfront', false)
	eq(rows[1].defID, 2, 'cheapest first')
	Catalog.sort(rows, 'upfront', true)
	eq(rows[1].defID, 1, 'reversed')
end)

print('Panel')

local function textWidth(text, size)
	return #text * size * 0.5
end

local function layoutOf(overrides)
	return Panel.layout(merged({
		left = 1000, top = 1300, viewX = 2560, scale = 1, rowCount = 40, scroll = 0, measure = textWidth, minutes = 10,
		options = { { id = 'target', choices = { { value = 'swarm', label = 'Swarm' }, { value = 'air', label = 'Air' } } } },
	}, overrides))
end

test('the button sits right of the converter panel, slanted like the top bar', function()
	local skew = { useSkew = true, skewTan = 0.5, smallElementHeightFraction = 0.8 }
	local button = Panel.button({ 1000, 1400, 1800, 1440, 1 }, skew, 80, 90)
	eq(button[1], 1080, 'left')
	eq(button[3], 1170, 'right')
	eq(button[2], 1408, 'bottom, as high as the wind panel')
	eq(button.skew, 16, 'slant over its height')
	eq(Panel.button({ 1000, 1400, 1800, 1440, 1 }, nil, 0, 90)[2], 1400, 'full height without a slant')
end)

test('the panel stays on screen and scrolls no further than its last row', function()
	local layout = layoutOf({ left = 2500, scroll = 999 })
	eq(layout.rect[3] <= 2560, true, 'right edge on screen')
	eq(layout.rows[#layout.rows].index, 40, 'last row at the bottom')
	eq(layoutOf({ rowCount = 3, scroll = 5 }).rows[1].index, 1, 'a short list does not scroll')
end)

test('a zoomed table stays on screen and still scrolls to its last row', function()
	local normal, zoomed = layoutOf(), layoutOf({ scale = 3 })
	eq(zoomed.icon, 3 * normal.icon, 'larger pictures')
	eq(zoomed.font, 3 * normal.font, 'larger names')
	eq(zoomed.rect[1] >= 0 and zoomed.rect[2] >= 0 and zoomed.rect[3] <= 2560, true, 'on screen')
	eq(#zoomed.rows < #normal.rows, true, 'fewer rows fit')
	local rows = layoutOf({ scale = 3, scroll = zoomed.scrollMax }).rows
	eq(rows[#rows].index, 40, 'the last row can be reached')
	eq(layoutOf({ scale = 9 }).rect[3] <= 2560, true, 'never wider than the screen')
end)

test('the card of a turret stays on screen and leaves its row readable', function()
	local function overlaps(a, b)
		return a[1] < b[3] and b[1] < a[3] and a[2] < b[4] and b[2] < a[4]
	end
	local function check(message, panel, row)
		local rect = Panel.card({
			panel = panel, row = row, viewX = 2560, viewY = 1440, scale = 1, measure = textWidth, name = 'Turret', lines = { 'Gun' },
			heading = 'Way', steps = { { defID = 1, name = 'Commander' }, { defID = 2, name = 'Turret' } },
		}).rect
		eq(rect[1] >= 0 and rect[2] >= 0 and rect[3] <= 2560 and rect[4] <= 1440, true, message .. ': on screen')
		eq(overlaps(rect, row), false, message .. ': clear of the row')
	end
	check('room on the right', { 100, 900, 800, 1300 }, { 100, 1200, 800, 1222 })
	check('room on the left', { 1800, 900, 2560, 1300 }, { 1800, 1200, 2560, 1222 })
	check('table as wide as the screen, upper row', { 0, 0, 2560, 1300 }, { 0, 1200, 2560, 1260 })
	check('table as wide as the screen, lower row', { 0, 0, 2560, 1300 }, { 0, 20, 2560, 80 })
	check('low row beside the table', { 100, 0, 800, 1300 }, { 100, 5, 800, 27 })
end)

test('numbers stay short without losing the digits that rank turrets', function()
	eq(Panel.short(90), '90', 'whole')
	eq(Panel.short(0.589), '0.59', 'small')
	eq(Panel.short(42.86), '42.9', 'tens')
	eq(Panel.short(9999.7), '10.0k', 'rounds up into k')
	eq(Panel.short(1712500), '1.7M', 'millions')
end)

test('clicks find chips, headers and rows, and nothing outside', function()
	local layout = layoutOf()
	local function middle(rect)
		return (rect[1] + rect[3]) / 2, (rect[2] + rect[4]) / 2
	end
	local chip = Panel.hit(layout, middle(layout.chips[2].rect))
	eq(chip.kind .. chip.id .. chip.value, 'optiontargetair', 'chip')
	eq(Panel.hit(layout, middle(layout.heads[1].rect)).kind, 'sort', 'header')
	eq(Panel.hit(layout, middle(layout.rows[3].rect)).index, 3, 'row')
	eq(Panel.hit(layout, layout.rect[1] - 5, layout.rect[2]), nil, 'outside')
end)

print('Widget in a fake game')

-- A commander that builds a gun with costly shots, a dear gun with free shots, and flak.
local function startGame()
	local printed, mouse = {}, { x = 0, y = 0 }
	local game = { ctrl = false, frameNumber = 1, owned = { [0] = { [1] = 1 }, [1] = {} } }
	local fontMock = {
		Begin = function() end, End = function() end, SetTextColor = function() end,
		GetTextWidth = function(_, text) return #text * 0.5 end,
		Print = function(_, text, x, y, size) printed[#printed + 1] = { text = text, x = x, y = y, size = size } end,
	}
	local nothing = function() end
	_G.widget = {}
	_G.include = function(path) return dofile(path) end
	_G.VFS = { Include = function() return { GetFiringCycle = firingCycle } end }
	_G.gl = setmetatable({ CreateList = function(draw, ...) printed = {}; draw(...); return 1 end }, { __index = function() return nothing end })
	_G.GL = { QUADS = 7 }
	_G.Game = { armorTypes = ARMOR }
	_G.BAR = { Utilities = { Gametype = { IsRaptors = function() return false end, IsScavengers = function() return false end } } }
	_G.WG = {
		fonts = { getFont = function() return fontMock end },
		FlowUI = { elementMargin = 5, Draw = { Element = nothing } },
		topbar = { GetFreeArea = function() return { 1000, 1400, 1800, 1440, 1 } end },
	}
	_G.WeaponDefs = {
		weapon({ energyCost = 700 }), weapon(), weapon({ damages = { [0] = 100, 100 } }),
	}
	_G.WeaponDefNames = {}
	_G.UnitDefs = {
		turret({ translatedHumanName = 'Commander', isImmobile = false, speed = 30, buildOptions = { 2, 3, 4 } }),
		turret({ translatedHumanName = 'Hungry', metalCost = 100, weapons = { { weaponDef = 1 } } }),
		turret({ translatedHumanName = 'Frugal', metalCost = 400, weapons = { { weaponDef = 2 } } }),
		turret({ translatedHumanName = 'Flak', weapons = { { weaponDef = 3, onlyTargets = { vtol = true } } } }),
	}
	_G.UnitDefNames = {}
	_G.Spring = {
		GetViewGeometry = function() return 2560, 1440 end, GetConfigFloat = function(_, default) return default end,
		GetMouseState = function() return mouse.x, mouse.y end, SetMouseCursor = nothing,
		GetMyTeamID = function() return 0 end, GetMyAllyTeamID = function() return 0 end, GetTeamList = function() return { 0, 1 } end,
		GetModKeyState = function() return false, game.ctrl, false, false end, GetGameFrame = function() return game.frameNumber end,
		GetTeamInfo = function(teamID) return teamID, 7 end, GetPlayerInfo = function() return 'Bob' end,
		GetTeamRulesParam = function(_, key) return key == 'startUnit' and 1 or nil end,
		GetTeamUnitsCounts = function(teamID) return game.owned[teamID] end, GetGroundExtremes = function() return 10, 200 end,
	}
	dofile('Widgets/gui_unit_comparison/gui_unit_comparison.lua')
	function game.frame()
		_G.widget:Update(1)
		_G.widget:DrawScreen()
	end
	function game.click(x, y)
		mouse.x, mouse.y = x, y
		local taken = _G.widget:MousePress(x, y, 1)
		_G.widget:DrawScreen()
		return taken
	end
	-- Clicks a header or chip by its text.
	function game.clickText(text)
		for _, item in ipairs(printed) do
			if item.text == text then
				return game.click(item.x - 1, item.y)
			end
		end
		error('no text ' .. text, 2)
	end
	-- Points at a turret in the table and gives back the texts of its card.
	function game.hover(name)
		for _, item in ipairs(printed) do
			if item.text == name then
				mouse.x, mouse.y = item.x + 1, item.y
			end
		end
		printed = {}
		game.frame()
		local texts = {}
		for i, item in ipairs(printed) do
			texts[i] = item.text
		end
		return table.concat(texts, '|')
	end
	function game.size(name)
		for _, item in ipairs(printed) do
			if item.text == name then
				return item.size
			end
		end
	end
	-- The turret names shown, top to bottom.
	function game.names()
		local names = {}
		for _, item in ipairs(printed) do
			if item.text == 'Hungry' or item.text == 'Frugal' or item.text == 'Flak' then
				names[#names + 1] = item.text
			end
		end
		return table.concat(names, ' ')
	end
	_G.widget:Initialize()
	game.frame()
	return game
end

test('the button opens the table, cheapest with firing first; the build cost column turns it around', function()
	local game = startGame()
	eq(game.names(), '', 'closed at the start')
	eq(game.click(1010, 1420), true, 'the button takes the click')
	eq(game.names(), 'Frugal Hungry', '10 minutes of firing')
	game.clickText('Build / DPS')
	eq(game.names(), 'Hungry Frugal', 'build cost only')
	game.clickText('Build / DPS')
	eq(game.names(), 'Frugal Hungry', 'the same header again reverses')
	eq(game.click(100, 100), false, 'clicks on the map pass through')
end)

test('the air target lists only what can shoot at aircraft', function()
	local game = startGame()
	_G.UnitDefs[5] = turret({ isImmobile = false, speed = 90, canFly = true, armorType = 1, modCategories = { vtol = true } })
	_G.UnitDefs[2].weapons[1].onlyTargets = { notair = true }
	_G.UnitDefs[3].weapons[1].onlyTargets = { notair = true }
	game.click(1010, 1420)
	eq(game.names(), 'Frugal Hungry', 'ground')
	game.clickText('Air')
	eq(game.names(), 'Flak', 'air')
end)

test('ctrl + mouse wheel over the table zooms it, and the zoom is saved', function()
	local game = startGame()
	game.click(1010, 1420)
	local before = game.size('Frugal')
	game.click(1100, 1350)
	eq(_G.widget:MouseWheel(true), true, 'the wheel alone')
	game.frame()
	eq(game.size('Frugal'), before, 'does not zoom')
	game.ctrl = true
	eq(_G.widget:MouseWheel(true), true, 'taken from the camera')
	game.frame()
	eq(game.size('Frugal') > before, true, 'larger')
	local saved = _G.widget:GetConfigData()
	startGame()
	_G.widget:SetConfigData(saved)
	eq(_G.widget:GetConfigData().zoom, saved.zoom, 'kept for the next game')
end)

local function contains(text, part, message)
	if not text:find(part, 1, true) then
		error(string.format('%s: no "%s" in "%s"', message, part, text), 2)
	end
end

test('the card shows the way from my units, else a teammate\'s, else the builder to get', function()
	local game = startGame()
	_G.UnitDefs[1].buildOptions = { 2, 5 }
	_G.UnitDefs[5] = turret({ translatedHumanName = 'Factory', isFactory = true, buildOptions = { 6 } })
	_G.UnitDefs[6] = turret({ translatedHumanName = 'Constructor', isImmobile = false, speed = 30, buildOptions = { 3 } })
	game.click(1010, 1420)
	local card = game.hover('Frugal')
	contains(card, 'from your units', 'whose units')
	contains(card, 'Commander|Factory|Constructor|Frugal', 'the whole way')

	game.owned = { [0] = {}, [1] = { [6] = 1 } }
	game.click(1010, 1420)
	game.click(1010, 1420)
	card = game.hover('Frugal')
	contains(card, 'the units of Bob', 'whom to ask')
	contains(card, '100 DPS, 100 effective: Gun|Yours do not lead to it: ask for a builder on the way|Constructor|Frugal', 'the way from the unit Bob owns')

	game.owned = { [0] = {}, [1] = {} }
	game.click(1010, 1420)
	game.click(1010, 1420)
	card = game.hover('Frugal')
	contains(card, 'Nobody on your team', 'nobody leads there')
	contains(card, 'Constructor|Frugal', 'the builder to get')
end)

test('before the game starts, the way begins at my start unit', function()
	local game = startGame()
	game.owned, game.frameNumber = { [0] = {}, [1] = {} }, 0
	game.click(1010, 1420)
	local card = game.hover('Frugal')
	contains(card, 'from your start unit', 'nothing is owned yet')
	contains(card, 'Commander|Frugal', 'the whole way')
end)

test('saved choices that no longer exist are dropped', function()
	startGame()
	_G.widget:SetConfigData({ chosen = { target = 'gone', minutes = 30 } })
	eq(_G.widget:GetConfigData().chosen.target, 'swarm', 'unknown target')
	eq(_G.widget:GetConfigData().chosen.minutes, 30, 'known firing time')
end)

if failures > 0 then
	print(failures .. ' failed')
	os.exit(1)
end
print('All unit comparison tests passed')
