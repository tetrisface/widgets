-- How long a shot flies and how high its path goes, from the weapon def.
--
-- The game tells a widget where and when a shot exploded and who owns the weapon, not when it was
-- fired. The flight is worked out backward from the impact: good enough to draw the shot coming in
-- from its owner. Lengths are elmos, times are game frames.

local Ballistics = {}

local sqrt, asin, cos, ceil, min, max, pi = math.sqrt, math.asin, math.cos, math.ceil, math.min, math.max, math.pi

local KIND = {
	Cannon = 'shell',
	AircraftBomb = 'bomb',
	LaserCannon = 'bolt',
	DGun = 'bolt',
	Flame = 'bolt',
	MissileLauncher = 'missile',
	TorpedoLauncher = 'missile',
	StarburstLauncher = 'starburst',
	BeamLaser = 'beam',
	LightningCannon = 'beam',
}

local MAX_FRAMES = 600
local STARBURST_ARC = 0.35 -- height of the path of a missile that starts straight up, as a share of its range

--- @param weaponDef table a WeaponDefs entry (type, projectilespeed, myGravity, damageAreaOfEffect, visuals)
--- @param gravity number of the map, elmos per frame per frame
--- @return table|nil { kind, speed, gravity, radius, r, g, b }, nil for a weapon that fires no shot
function Ballistics.profile(weaponDef, gravity)
	local kind = KIND[weaponDef.type]
	if not kind then
		return nil
	end
	local visuals = weaponDef.visuals or {}
	local own = weaponDef.myGravity
	return {
		kind = kind,
		speed = max(1, weaponDef.projectilespeed or 1),
		gravity = own and own > 0 and own or gravity,
		radius = max(6, min(400, weaponDef.damageAreaOfEffect or 8)),
		r = visuals.colorR or 1,
		g = visuals.colorG or 0.8,
		b = visuals.colorB or 0.4,
	}
end

--- @param distance number over the ground, from the owner to the impact
--- @param drop number how far the impact is under the owner
--- @return integer frames of flight
--- @return number height of the path over the straight line, at its middle
function Ballistics.flight(profile, distance, drop)
	local kind = profile.kind
	if kind == 'beam' then
		return 0, 0
	end
	local frames
	if kind == 'shell' then
		-- The low one of the two throws that reach this far.
		local reach = profile.gravity * distance / (profile.speed * profile.speed)
		local angle = reach >= 1 and pi / 4 or 0.5 * asin(reach)
		frames = distance / (profile.speed * cos(angle))
	elseif kind == 'bomb' then
		frames = sqrt(2 * max(drop, 1) / profile.gravity)
	else
		frames = sqrt(distance * distance + drop * drop) / profile.speed
	end
	frames = min(MAX_FRAMES, ceil(frames))
	if kind == 'shell' or kind == 'bomb' then
		-- A thrown thing is over the straight line to its target by g t (T - t) / 2.
		return frames, profile.gravity * frames * frames / 8
	end
	return frames, kind == 'starburst' and distance * STARBURST_ARC or 0
end

--- The height of the path for a shot that is known by its flight time only.
function Ballistics.arc(profile, frames, distance)
	if profile.kind == 'shell' or profile.kind == 'bomb' then
		return profile.gravity * frames * frames / 8
	end
	return profile.kind == 'starburst' and distance * STARBURST_ARC or 0
end

return Ballistics
