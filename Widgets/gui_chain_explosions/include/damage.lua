-- Explosion damage formulas: distance falloff (rts/Game/GameHelper.cpp:147-150)
-- and the flanking multiplier a dying building applies to its neighbours
-- (rts/Sim/Units/Unit.cpp:1177-1190, 1329-1333).

local Damage = {}

local sqrt = math.sqrt

-- After a hit the armour direction becomes normalize(dir + attackDir * mobility)
-- and mobility starts at 10. The dot product after that snap is
-- (c + m) / sqrt(1 + 2mc + m^2) for the previous cosine c; its minimum over c
-- is sqrt(m^2 - 1) / m, smallest at m = 10.
local FRESH_DOT = sqrt(99) / 10

function Damage.falloff(d, R, edge)
	if d > R then
		return 0
	end
	if edge == 1 or d < 1 then
		return 1
	end
	return (R + 0.001 - d) / (R + 0.001 - d * edge)
end

function Damage.edgeWeight(explosion, armorType, d)
	local base = explosion.damages[armorType] or 0
	return base * Damage.falloff(d, explosion.R, explosion.edge)
end

function Damage.flankFactor(flank, dx, dy, dz, fx, fy, fz)
	local avg = (flank.min + flank.max) * 0.5
	local dif = (flank.max - flank.min) * 0.5
	return avg - (dx * fx + dy * fy + dz * fz) * dif
end

function Damage.freshBound(flank)
	local avg = (flank.min + flank.max) * 0.5
	local dif = (flank.max - flank.min) * 0.5
	return avg - FRESH_DOT * dif
end

function Damage.swing(dx, dy, dz, fx, fy, fz, mobility)
	local nx, ny, nz = fx + dx * mobility, fy + dy * mobility, fz + dz * mobility
	local len = sqrt(nx * nx + ny * ny + nz * nz)
	if len == 0 then
		return dx, dy, dz
	end
	return nx / len, ny / len, nz / len
end

return Damage
