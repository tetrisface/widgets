-- Run with: lua tests/unit_overkill_prevention_test.lua
-- luacheck: globals dofile print os pcall error type UnitDefs WeaponDefs Game CMD GameCMD include widget widgetHandler Spring
-- Covers the pure parts of Overkill Prevention: which weapons it directs, how long their shots
-- fly, the damage ledger, and the decisions the director takes through its engine port.

local ROOT = 'Widgets/unit_overkill_prevention/include/'
local Profile = dofile(ROOT .. 'profile.lua')
local Ledger = dofile(ROOT .. 'ledger.lua')
local Director = dofile(ROOT .. 'director.lua')

local failures = 0

local function check(ok, message)
	if not ok then
		error(message, 3)
	end
end

local function eq(actual, expected, message)
	check(actual == expected, string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)))
end

local function near(actual, expected, tolerance, message)
	check(type(actual) == 'number' and math.abs(actual - expected) <= tolerance,
		string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)))
end

local function section(name)
	print('  ' .. name)
end

local function test(name, body)
	local ok, message = pcall(body)
	if not ok then
		failures = failures + 1
		print('    FAIL ' .. name .. '\n         ' .. tostring(message))
	end
end

print('Running overkill prevention tests...')

-- Defs in the shape of the engine's UnitDefs and WeaponDefs. Speeds are per frame, as there.
local RULES = { minReloadFrames = 45, minPlaneReloadFrames = 15, minRange = 600, minFlightFrames = 20, planeReach = 2, gravity = 0.13 }

local function weaponDef(fields)
	local def = {
		type = 'Cannon', range = 700, reload = 4, projectilespeed = 20, startvelocity = 20, weaponAcceleration = 0,
		myGravity = 0, highTrajectory = 0, uptime = 0, damageAreaOfEffect = 0, salvoSize = 1, projectiles = 1,
		proximityPriority = 1, damages = { [0] = 100 },
		-- The engine gives interceptor as a number: 0 is true in Lua.
		paralyzer = false, stockpile = false, manualFire = false, interceptor = 0,
	}
	for key, value in pairs(fields) do
		def[key] = value
	end
	return def
end

local function unitWith(...)
	local weaponDefs, unitDef = { ... }, { weapons = {} }
	for i = 1, #weaponDefs do
		unitDef.weapons[i] = { weaponDef = i, slavedTo = 0 }
	end
	return unitDef, weaponDefs
end

local function profileOf(...)
	local unitDef, weaponDefs = unitWith(...)
	return Profile.fromDefs(unitDef, weaponDefs, RULES)
end

-- profile ----------------------------------------------------------------

section('profile: which weapons are directed')

test('a long-range gun with a long reload is directed', function()
	local profile = profileOf(weaponDef({ range = 710, reload = 4.3 }))
	eq(profile.weaponNum, 1, 'weapon')
	eq(profile.reloadFrames, 129, 'reload in frames')
	eq(profile.range, 710, 'range')
end)

test('a gun that reloads faster than an order arrives is not', function()
	eq(profileOf(weaponDef({ range = 710, reload = 1.2 })), nil, 'profile')
end)

test('a short-range gun is directed only when its shot is slow', function()
	local slow = profileOf(weaponDef({ type = 'MissileLauncher', range = 475, reload = 3.8, projectilespeed = 6, startvelocity = 6 }))
	eq(slow and slow.weaponNum, 1, 'slow rocket')
	eq(profileOf(weaponDef({ type = 'LaserCannon', range = 475, reload = 3.8, projectilespeed = 100, startvelocity = 100 })), nil, 'fast bolt')
end)

test('weapons the player or a script fires are never directed', function()
	for _, flag in ipairs({ 'paralyzer', 'stockpile', 'manualFire' }) do
		eq(profileOf(weaponDef({ [flag] = true })), nil, flag)
	end
	eq(profileOf(weaponDef({ interceptor = 1 })), nil, 'interceptor')
	eq(profileOf(weaponDef({ type = 'Shield' })), nil, 'shield')
	eq(profileOf(weaponDef({ damages = { [0] = 0 } })), nil, 'no damage')
end)

test('of several weapons the one with the biggest volley is directed', function()
	local profile = profileOf(weaponDef({ damages = { [0] = 100 } }), weaponDef({ damages = { [0] = 60 }, salvoSize = 3 }))
	eq(profile.weaponNum, 2, 'weapon')
	eq(profile:damageTo(0), 180, 'volley damage')
end)

test('aircraft are left alone', function()
	local unitDef, weaponDefs = unitWith(weaponDef({}))
	unitDef.canFly = true
	eq(Profile.fromDefs(unitDef, weaponDefs, RULES), nil, 'profile')
end)

-- A fighter in the shape of BAR's: its missile fires at nothing but aircraft and reloads fast.
local function fighterDefs(onlyTargets)
	local unitDef, weaponDefs = unitWith(weaponDef({ type = 'MissileLauncher', range = 680, reload = 0.9 }))
	unitDef.canFly, unitDef.isFighterAirUnit = true, true
	unitDef.weapons[1].onlyTargets = onlyTargets or { vtol = true }
	return unitDef, weaponDefs
end

test('a fighter is directed with a reload too short for a ground unit, and reaches past its range', function()
	local unitDef, weaponDefs = fighterDefs()
	local profile = Profile.fromDefs(unitDef, weaponDefs, RULES)
	eq(profile.reloadFrames, 27, 'reload in frames')
	eq(profile.plane, true, 'plane')
	eq(profile.reach, 1360, 'reach')
	eq(profileOf(weaponDef({ range = 710, reload = 4.3 })).reach, 710, 'reach of a ground unit')
end)

test('a fighter whose weapon also fires at ground units is left alone', function()
	local unitDef, weaponDefs = fighterDefs({ notsub = true })
	eq(Profile.fromDefs(unitDef, weaponDefs, RULES), nil, 'profile')
end)

test('damage follows the armour class of the target', function()
	local profile = profileOf(weaponDef({ damages = { [0] = 100, [3] = 25 } }))
	eq(profile:damageTo(3), 25, 'listed class')
	eq(profile:damageTo(7), 100, 'unlisted class falls back to the default')
end)

section('profile: flight time')

test('a shell on the low arc: T = 2 v sin(a) / g', function()
	-- v 20, g 0.276, 710 away: sin(2a) = 0.4899, a = 14.667 deg, T = 2 * 20 * 0.2532 / 0.276
	local profile = profileOf(weaponDef({ range = 710, myGravity = 0.276 }))
	near(profile:flightFrames(710), 36.7, 0.1, 'frames')
end)

test('the same shell on the high arc flies almost four times as long', function()
	local profile = profileOf(weaponDef({ range = 710, myGravity = 0.276, highTrajectory = 1 }))
	near(profile:flightFrames(710), 140.2, 0.1, 'frames')
end)

test('a shell with no gravity of its own uses the map gravity', function()
	-- v 20, g 0.13, 500 away: sin(2a) = 0.1625, a = 4.676 deg, T = 2 * 20 * 0.08152 / 0.13
	near(profileOf(weaponDef({})):flightFrames(500), 25.08, 0.05, 'frames')
end)

test('a rocket at constant speed needs distance / speed', function()
	local profile = profileOf(weaponDef({ type = 'MissileLauncher', range = 475, projectilespeed = 6.25, startvelocity = 6.25 }))
	near(profile:flightFrames(475), 76, 1e-6, 'frames')
end)

test('a rocket that speeds up: the time to top speed, then the rest at top speed', function()
	-- from 2 to 10 at 0.5 per frame: 16 frames over 96 elmos
	local profile = profileOf(weaponDef({ type = 'MissileLauncher', projectilespeed = 10, startvelocity = 2, weaponAcceleration = 0.5 }))
	near(profile:flightFrames(200), 16 + 104 / 10, 1e-6, 'past top speed')
	near(profile:flightFrames(50), (math.sqrt(54) - 2) / 0.5, 1e-6, 'still speeding up')
end)

test('a starburst rocket climbs first, then flies the slant', function()
	-- 20 frames up at 0.1 per frame = 20 elmos; slant to 15 away = 25; 45 elmos from rest = sqrt(900) frames
	local profile = profileOf(weaponDef({ type = 'StarburstLauncher', range = 1300, reload = 18, projectilespeed = 10, startvelocity = 0, weaponAcceleration = 0.1, uptime = 20 / 30 }))
	near(profile:flightFrames(15), 30, 1e-6, 'frames')
end)

test('a beam arrives at once', function()
	eq(profileOf(weaponDef({ type = 'BeamLaser', range = 800 })):flightFrames(800), 0, 'frames')
end)

-- ledger -----------------------------------------------------------------

section('ledger')

test('a reserved shot counts for the others, not for the shooter itself', function()
	local ledger = Ledger.new()
	ledger:reserve(1, 11, 100)
	eq(ledger:pending(11), 100, 'for anyone')
	eq(ledger:pending(11, 2), 100, 'for another shooter')
	eq(ledger:pending(11, 1), 0, 'for the shooter')
end)

test('a shooter holds one reservation: a new one moves it', function()
	local ledger = Ledger.new()
	ledger:reserve(1, 11, 100)
	ledger:reserve(1, 12, 80)
	eq(ledger:pending(11), 0, 'old target')
	eq(ledger:pending(12), 80, 'new target')
	ledger:release(1)
	eq(ledger:pending(12), 0, 'released')
end)

test('a shot in the air counts for everyone until it lands', function()
	local ledger = Ledger.new()
	ledger:expire(100)
	ledger:reserve(1, 11, 100)
	ledger:launch(1, 11, 100, 130)
	eq(ledger:pending(11, 1), 100, 'also for its shooter')
	ledger:expire(129)
	eq(ledger:pending(11), 100, 'before the landing')
	ledger:expire(130)
	eq(ledger:pending(11), 0, 'after the landing')
end)

test('shots at one target add up and land one by one', function()
	local ledger = Ledger.new()
	ledger:expire(100)
	ledger:launch(1, 11, 100, 120)
	ledger:launch(2, 11, 50, 140)
	ledger:reserve(3, 11, 25)
	eq(ledger:pending(11), 175, 'all three')
	ledger:expire(125)
	eq(ledger:pending(11), 75, 'first landed')
end)

-- director ---------------------------------------------------------------

-- A world the director sees through its port. Shooters 1..9 and targets 11.. are plain records;
-- a test moves time on by ticking the director and plays the engine's part by hand.
local SHOOTER = { type = 'LaserCannon', range = 1000, reload = 4, projectilespeed = 10, startvelocity = 10 }

local function newWorld(overrides)
	local world = { units = {}, orders = {}, blocked = {}, healthReads = 0 }
	local units = world.units
	local config = { leadFrames = 30, pollFrames = 1, idleFrames = 0, settleFrames = 20, stuckFrames = 90, graceFrames = 10, searchRadius = 300, ordersPerSecond = 30 }
	for key, value in pairs(overrides or {}) do
		config[key] = value
	end

	world.director = Director.new({
		reloadFrame = function(id) return units[id] and units[id].reload end,
		weaponTarget = function(id) return units[id].target end,
		playerAttack = function(id) return units[id].playerAttack == true end,
		hasTarget = function(id) return units[id].hasTarget == true end,
		seeking = function(id) return units[id].seeking == true end,
		position = function(id)
			if units[id] then
				return units[id].x, units[id].z
			end
		end,
		health = function(id)
			world.healthReads = world.healthReads + 1
			return units[id] and units[id].health
		end,
		traits = function(id)
			if units[id] and not units[id].unknown then
				return 0, 100
			end
		end,
		enemiesIn = function(x, z, radius)
			local ids = {}
			for id, unit in pairs(units) do
				if unit.enemy and (unit.x - x) ^ 2 + (unit.z - z) ^ 2 <= radius ^ 2 then
					ids[#ids + 1] = id
				end
			end
			table.sort(ids)
			return ids
		end,
		canHit = function(_, _, target) return not world.blocked[target] end,
		setTarget = function(id, target) world.orders[#world.orders + 1] = id .. '>' .. target end,
		cancelTarget = function(id) world.orders[#world.orders + 1] = id .. '>none' end,
	}, Ledger.new(), config)

	function world.shooter(id, reload, target)
		units[id] = { x = 0, z = 0, reload = reload, target = target }
		world.director:add(id, profileOf(weaponDef(SHOOTER)))
	end

	--- A fighter: its other target may be two weapon ranges (1360) away.
	function world.plane(id, reload, target)
		units[id] = { x = 0, z = 0, reload = reload, target = target }
		local unitDef, weaponDefs = fighterDefs()
		world.director:add(id, Profile.fromDefs(unitDef, weaponDefs, RULES))
	end

	function world.enemy(id, health, x)
		units[id] = { x = x or 300, z = 0, health = health, enemy = true }
	end

	--- The shooter fires at `frame`: the engine sets the frame its weapon is ready again.
	function world.fire(id, frame)
		units[id].reload = frame + 120
	end

	function world.ticks(first, last)
		for frame = first, last do
			world.director:tick(frame)
		end
	end

	function world.given()
		return table.concat(world.orders, ' ')
	end

	return world
end

-- Shooter 1 fires at target 11 at frame 101. Its shot flies 30 frames and counts 10 more: it
-- covers 100 health until frame 141.
local function shotInTheAir(world)
	world.shooter(1, 100, 11)
	world.ticks(100, 100)
	world.fire(1, 101)
	world.ticks(101, 101)
end

section('director: diverting')

test('a shooter whose target dies to a shot in the air gets another target', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	shotInTheAir(world)
	world.shooter(2, 150, 11)
	world.ticks(102, 119)
	eq(world.given(), '', 'too early to decide the next shot')
	world.ticks(120, 120)
	eq(world.given(), '2>12', 'orders')
end)

test('a shooter whose target survives the shot in the air keeps it', function()
	local world = newWorld()
	world.enemy(11, 250)
	world.enemy(12, 100)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 125)
	eq(world.given(), '', 'orders')
end)

test('two shooters about to fire do not both take a target that one shot kills', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	world.shooter(1, 100, 11)
	world.shooter(2, 100, 11)
	world.ticks(100, 100)
	eq(world.given(), '2>12', 'orders')
end)

test('every shooter gets its turn within the poll time, and each of them a target of its own', function()
	local world = newWorld({ pollFrames = 4 })
	for id = 1, 8 do
		world.enemy(10 + id, 100)
		world.shooter(id, 100, 11)
	end
	world.ticks(100, 103)
	eq(world.given(), '2>12 3>13 4>14 5>15 6>16 7>17 8>18', 'orders')
end)

test('of two free targets the weaker one is taken, as the engine would', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 5000)
	world.enemy(13, 300)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 102)
	eq(world.given(), '2>13', 'orders')
end)

test('a target the weapon cannot hit is passed over', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	world.enemy(13, 100)
	world.blocked[12] = true
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 102)
	eq(world.given(), '2>13', 'orders')
end)

test('a target out of range is no alternative', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100, 1200)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 102)
	eq(world.given(), '', 'orders')
end)

test('a target near the old one is taken before a better one far from it', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100, 900)
	world.enemy(13, 5000, 350)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 102)
	eq(world.given(), '2>13', 'orders')
end)

test('with no target near the old one, the whole range is searched', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100, 900)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 102)
	eq(world.given(), '2>12', 'orders')
end)

test('a target near the old one but out of range is no alternative', function()
	local world = newWorld()
	world.enemy(11, 100, 900)
	world.enemy(12, 100, 1100)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 102)
	eq(world.given(), '', 'orders')
end)

test('a target of unknown type or health is left to the engine', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	world.units[12].unknown = true
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 102)
	eq(world.given(), '', 'unknown type is no alternative')

	local radar = newWorld()
	radar.enemy(11, nil)
	radar.enemy(12, 100)
	shotInTheAir(radar)
	radar.shooter(2, 102, 11)
	radar.ticks(102, 102)
	eq(radar.given(), '', 'unknown health is never counted as dead')
end)

section('director: the player decides')

test('a unit under a player attack order gets no order, and its shot still counts', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	world.shooter(1, 100, 11)
	world.shooter(2, 100, 11)
	world.units[1].playerAttack = true
	world.units[2].playerAttack = true
	world.shooter(3, 100, 11)
	world.ticks(100, 100)
	eq(world.given(), '3>12', 'orders')
end)

test('a target the player set is not replaced, until it is gone', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.units[2].hasTarget = true
	world.director:playerTarget(2, 102)
	world.ticks(102, 130)
	eq(world.given(), '', 'while the player target stands')
	world.units[2].hasTarget = false
	world.ticks(131, 131)
	eq(world.given(), '2>12', 'after it is gone')
end)

test('an attack order from the player ends a target the widget set', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 102)
	world.units[2].target = 12
	world.units[2].playerAttack = true
	world.ticks(103, 103)
	eq(world.given(), '2>12 2>none', 'orders')
end)

section('director: finishing survivors')

test('a target that outlives the shot sent at it is free again for the next shooter', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 5000)
	shotInTheAir(world)
	world.shooter(2, 170, 11)
	world.shooter(3, 171, 11)
	world.ticks(102, 140)
	eq(world.given(), '2>12', 'while the shot is in the air')
	world.units[2].target = 12
	world.ticks(141, 160)
	eq(world.given(), '2>12', 'once it has landed and 11 still lives')
end)

test('with nothing else worth a shot the unit keeps its target and gets no order', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.shooter(3, 102, 12)
	world.ticks(102, 102)
	world.units[2].target = 12
	world.fire(3, 103)
	world.ticks(103, 110)
	eq(world.given(), '2>12', 'orders')
end)

section('director: limits')

test('an order is given time to arrive before the shooter is judged again', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	world.enemy(13, 100)
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.ticks(102, 102)
	world.units[13].health = 50 -- 13 now ranks first, but the order for 12 is on its way
	world.ticks(103, 122)
	eq(world.given(), '2>12', 'one order while it settles')
end)

test('an order the weapon never took is withdrawn and not given again', function()
	local world = newWorld()
	world.enemy(11, 200)
	world.enemy(12, 100)
	world.shooter(2, 100, 11)
	world.shooter(3, 100, 11)
	world.shooter(4, 100, 11)
	world.ticks(100, 100)
	eq(world.given(), '4>12', 'the third shot would be one too many')
	world.ticks(101, 170)
	eq(world.given(), '4>12 4>none', 'still aiming at 11 after the settle time')
end)

test('a shooter that is ready but does not fire holds its target only for a while', function()
	local early = newWorld()
	early.enemy(11, 100)
	early.enemy(12, 100)
	early.shooter(1, 100, 11)
	early.shooter(2, 150, 11)
	early.ticks(100, 120)
	eq(early.given(), '2>12', 'held while shooter 1 is fresh')

	local late = newWorld()
	late.enemy(11, 100)
	late.enemy(12, 100)
	late.shooter(1, 100, 11)
	late.shooter(2, 240, 11)
	late.ticks(100, 210)
	eq(late.given(), '', 'no longer held after 90 frames')
end)

test('a horde in range costs a bounded look', function()
	local world = newWorld()
	world.enemy(11, 100)
	for id = 12, 511 do
		world.enemy(id, 100)
	end
	shotInTheAir(world)
	world.shooter(2, 102, 11)
	world.healthReads = 0
	world.ticks(102, 102)
	eq(world.given(), '2>12', 'orders')
	check(world.healthReads <= 80, 'health was read ' .. world.healthReads .. ' times for one decision')
end)

test('no more orders are given per second than the budget allows', function()
	local world = newWorld({ ordersPerSecond = 2 })
	for id = 1, 8 do
		world.enemy(10 + id, 100)
		world.shooter(id, 100, 11)
	end
	world.ticks(100, 114)
	eq(world.given(), '2>12 3>13', 'the first second')
	world.ticks(115, 115)
	eq(#world.orders, 3, 'orders half a second later')
	eq(world.orders[3]:match('>(%d+)$'), '14', 'the third goes to the next free target')
end)

test('a reload frame that creeps on, as it does while a unit is stunned, is no shot', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	world.shooter(1, 100, 11)
	world.shooter(2, 240, 11)
	for frame = 100, 210 do
		if frame % 15 == 0 then
			world.units[1].reload = world.units[1].reload + 1
		end
		world.ticks(frame, frame)
	end
	eq(world.given(), '', 'orders')
end)

test('with no shooter in a fight the director rests, then looks again', function()
	local world = newWorld({ idleFrames = 30 })
	world.enemy(11, 100)
	world.enemy(12, 100)
	world.shooter(1, 100, nil)
	world.shooter(2, 100, nil)
	world.ticks(100, 100)
	world.units[1].target = 11
	world.units[2].target = 11
	world.ticks(101, 129)
	eq(world.given(), '', 'resting')
	world.ticks(130, 130)
	eq(world.given(), '2>12', 'awake')
end)

section('director: planes')

test('planes that look for a target get one each before they find the same one', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100)
	world.plane(1, 0, nil)
	world.plane(2, 0, nil)
	world.units[1].seeking, world.units[2].seeking = true, true
	world.ticks(100, 115)
	eq(world.given(), '1>11 2>12', 'orders, given once while they are on their way')
end)

test('a plane that does not look for a target gets none', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.plane(1, 0, nil)
	world.ticks(100, 115)
	eq(world.given(), '', 'orders')
end)

test('a plane flies to its other target: it may be out of range, within its reach', function()
	local world = newWorld()
	world.enemy(11, 100)
	world.enemy(12, 100, 1000)
	world.enemy(13, 100, 1400)
	shotInTheAir(world)
	world.plane(2, 100, 11)
	world.ticks(102, 102)
	eq(world.given(), '2>12', 'orders')
end)

-- widget -----------------------------------------------------------------

-- The widget file against a fake Spring: artillery units of team 0 (1, 2, ...) aim at enemy 11,
-- which one shot kills; enemies 12, 13, ... stand next to it, one for each further unit.
local CMD_SET_TARGET = 34923

-- With `fighters` the units of team 0 are fighters whose weapons aim at nothing yet. game.queue
-- holds a unit's commands as { cmdID, options, target, tag }, the first in front.
local function loadWidget(shooters, fighters)
	local game = { orders = {}, selected = {}, frame = 0, command = {}, queue = {}, rules = {}, lit = {}, units = {} }
	local units, team = game.units, {}
	for i = 1, shooters or 2 do
		units[i] = { team = 0, def = 1, x = 0, y = 0, z = 0, target = not fighters and 11 or nil }
		units[10 + i] = { team = 1, def = 2, x = 280 + 20 * i, y = fighters and 200 or 0, z = 0, health = 100 }
		team[i] = i
	end
	UnitDefs = {
		{ weapons = { { weaponDef = 7, slavedTo = 0, onlyTargets = { vtol = true } } }, canFly = fighters or false, isFighterAirUnit = fighters or false, armorType = 0, power = 170, health = 100 },
		{ weapons = {}, canFly = false, armorType = 0, power = 60, health = 100 },
	}
	WeaponDefs = { [7] = weaponDef(fighters and { type = 'MissileLauncher', range = 680, reload = 0.9, damages = { [0] = 182 } } or { range = 710, reload = 4.3, damages = { [0] = 182 } }) }
	Game = { gravity = 120 }
	CMD = { ATTACK = 20, AREA_ATTACK = 21, MANUALFIRE = 105, STOP = 0, FIGHT = 16, INSERT = 1, REMOVE = 2, OPT_INTERNAL = 8, OPT_ALT = 128 }
	GameCMD = { UNIT_SET_TARGET_NO_GROUND = 34922, UNIT_SET_TARGET = CMD_SET_TARGET, UNIT_CANCEL_TARGET = 34924, UNIT_SET_TARGET_RECTANGLE = 34925 }
	include = dofile
	widget = { canControlUnits = true }
	widgetHandler = { RemoveWidget = function() game.removed = true end }
	Spring = {
		ENEMY_UNITS = -4,
		Echo = function() end,
		GetSpectatingState = function() return false end,
		IsReplay = function() return false end,
		GetMyTeamID = function() return 0 end,
		GetGameFrame = function() return game.frame end,
		GetTeamUnits = function() return team end,
		GetSelectedUnits = function() return game.selected end,
		GetUnitDefID = function(id) return units[id] and units[id].def end,
		GetUnitWeaponState = function(_, weaponNum, key)
			check(weaponNum == 1 and key == 'reloadFrame', 'weapon state read as ' .. tostring(weaponNum) .. ' ' .. tostring(key))
			return 0
		end,
		GetUnitWeaponTarget = function(id)
			if units[id].target then
				return 1, false, units[id].target
			end
			return 0
		end,
		GetUnitCurrentCommand = function(id, index)
			local command = game.queue[id] and game.queue[id][index or 1] or not index and game.command[id]
			if command then
				return command[1], command[2], command[4] or 1, command[3]
			end
		end,
		GetUnitRulesParam = function(id, key) return game.rules[id] and game.rules[id][key] end,
		GetUnitPosition = function(id)
			if units[id] then
				return units[id].x, units[id].y, units[id].z
			end
		end,
		GetGroundHeight = function() return 0 end,
		GetUnitHealth = function(id) return units[id] and units[id].health, 100 end,
		GetUnitsInCylinder = function(x, z, radius, allegiance)
			check(allegiance == -4, 'the search asks for enemy units')
			local ids = {}
			for id, unit in pairs(units) do
				if unit.team == 1 and (unit.x - x) ^ 2 + (unit.z - z) ^ 2 <= radius ^ 2 then
					ids[#ids + 1] = id
				end
			end
			table.sort(ids)
			return ids
		end,
		GetUnitsInBox = function(minX, minY, minZ, maxX, maxY, maxZ, allegiance)
			check(allegiance == -4, 'the search asks for enemy units')
			local ids = {}
			for id, unit in pairs(units) do
				if unit.team == 1 and unit.x >= minX and unit.x <= maxX and unit.y >= minY and unit.y <= maxY and unit.z >= minZ and unit.z <= maxZ then
					ids[#ids + 1] = id
				end
			end
			table.sort(ids)
			return ids
		end,
		GetUnitWeaponTryTarget = function() return true end,
		GetUnitWeaponTestTarget = function() return true end,
		GiveOrderToUnit = function(id, cmdID, params, options)
			params = type(params) == 'table' and table.concat(params, ' ') or tostring(params)
			game.orders[#game.orders + 1] = string.format('%d %d %s %s', id, cmdID, params, tostring(options))
		end,
	}
	WG = {
		ObjectSpotlight = {
			addSpotlight = function(objectType, owner, id)
				check(objectType == 'unit' and type(owner) == 'string', 'a spotlight on a unit, under a name')
				game.lit[#game.lit + 1] = id
			end,
		},
	}
	dofile('Widgets/unit_overkill_prevention/unit_overkill_prevention.lua')
	widget:Initialize()

	function game.frames(first, last)
		for frame = first, last do
			game.frame = frame
			widget:GameFrame(frame)
		end
	end

	function game.ordersFor(id)
		local own = {}
		for _, order in ipairs(game.orders) do
			if order:match('^(%d+) ') == tostring(id) then
				own[#own + 1] = order
			end
		end
		return table.concat(own, ', ')
	end

	return game
end

section('widget')

test('the second unit on a target that one shot kills gets a set target order', function()
	local game = loadWidget()
	game.frames(100, 110)
	eq(table.concat(game.orders, ', '), '2 34923 12 0', 'orders')
end)

test('a unit on an attack order from the player gets none, and the other unit yields to it', function()
	local game = loadWidget()
	game.command[2] = { 20, 0 }
	game.frames(100, 110)
	eq(game.ordersFor(2), '', 'orders for the unit the player directs')
	eq(game.ordersFor(1), '1 34923 12 0', 'orders for the other unit')
end)

test('an attack that a Fight order made is no player order', function()
	local game = loadWidget()
	game.command[2] = { 20, 8 }
	game.frames(100, 110)
	eq(table.concat(game.orders, ', '), '2 34923 12 0', 'orders')
end)

test('a set target from the player hands the selected unit over', function()
	local game = loadWidget()
	game.selected = { 2 }
	game.rules[2] = { hasPriorityTarget = 1 }
	game.frame = 99
	eq(widget:CommandNotify(CMD_SET_TARGET, { 11 }, {}), false, 'the command still goes to the engine')
	game.frames(100, 160)
	eq(game.ordersFor(2), '', 'orders for the unit')
end)

test('an order lights up the unit and its new target, a few times a second at most', function()
	local game = loadWidget(6)
	game.frames(100, 110)
	eq(#game.orders, 5, 'orders')
	eq(table.concat(game.lit, ' '), '2 12', 'lit up')
end)

test('a unit that leaves the team is no longer directed', function()
	local game = loadWidget()
	widget:UnitTaken(2, 1, 0, 1)
	game.frames(100, 110)
	eq(#game.orders, 0, 'orders')
end)

test('where the game forbids unit control the widget removes itself', function()
	local game = loadWidget()
	eq(game.removed, nil, 'removed while control is allowed')
	widget.canControlUnits = false
	widget:Initialize()
	eq(game.removed, true, 'removed')
end)

section('widget: fighters')

-- Fighters 1 and 2 of team 0 on a Fight order (16). Enemy planes 11, 12, 13: one missile kills.
-- An attack order in front of a queue reads: insert (1) at 0, Attack (20), no options, target.
local function loadFighters()
	local game = loadWidget(3, true)
	game.queue[1], game.queue[2] = { { 16, 0 } }, { { 16, 0 } }
	return game
end

test('fighters on a Fight order get an attack order each, before they have a target', function()
	local game = loadFighters()
	game.frames(100, 110)
	eq(table.concat(game.orders, ', '), '1 1 0 20 0 11 128, 2 1 0 20 0 12 128', 'orders')
end)

test('an attack that a fighter\'s Fight order made is no player order, an attack alone is', function()
	local game = loadFighters()
	game.queue[1] = { { 20, 0, 11 }, { 16, 0 } }
	game.queue[2] = { { 20, 0, 11 } }
	game.frames(100, 110)
	eq(table.concat(game.orders, ', '), '1 1 0 20 0 12 128', 'orders: the unit the player directs keeps its target')
end)

test('a new attack order takes the place of the one the widget gave before', function()
	local game = loadFighters()
	game.frames(100, 110)
	game.queue[2] = { { 20, 0, 12, 7 }, { 16, 0 } }
	game.units[12].health = 0
	game.frames(111, 150)
	eq(game.ordersFor(2), '2 1 0 20 0 12 128, 2 2 7 0, 2 1 0 20 0 13 128', 'orders')
end)

test('a fighter on a Move order keeps its course: it gets no attack order', function()
	local game = loadFighters()
	game.queue[1], game.queue[2] = { { 10, 0 } }, { { 10, 0 } }
	game.units[1].target, game.units[2].target = 11, 11
	game.frames(100, 110)
	eq(table.concat(game.orders, ', '), '', 'orders')
	game.queue[2] = { { 16, 0 } }
	game.frames(111, 120)
	eq(table.concat(game.orders, ', '), '2 1 0 20 0 12 128', 'orders once the second one is on a Fight order')
end)

test('an attack order of the player on the target the widget chose is the player\'s', function()
	local game = loadFighters()
	game.frames(100, 110)
	game.selected = { 2 }
	widget:CommandNotify(20, { 12 }, {})
	game.queue[2] = { { 20, 0, 12 } }
	game.units[12].health = 0
	game.frames(111, 150)
	eq(game.ordersFor(2), '2 1 0 20 0 12 128', 'orders')
end)

test('a fighter takes a radar dot in the air for a plane like itself, and looks at nothing on the ground', function()
	local game = loadFighters()
	for id = 11, 13 do
		game.units[id].def, game.units[id].health = nil, nil
	end
	game.units[11].y = 0
	game.frames(100, 110)
	eq(table.concat(game.orders, ', '), '1 1 0 20 0 12 128, 2 1 0 20 0 13 128', 'orders')
end)

if failures > 0 then
	print(string.format('%d failure(s)', failures))
	os.exit(1)
end
print('All overkill prevention tests passed')
