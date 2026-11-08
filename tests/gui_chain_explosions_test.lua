-- Run with: lua tests/gui_chain_explosions_test.lua
-- luacheck: globals UnitDefs WeaponDefNames Spring gl GL WG VFS Game widget widgetHandler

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

if failures > 0 then
	error(failures .. ' chain explosions tests failed')
end
print('All chain explosions tests passed.')
