-- Collision volume geometry: the engine's point-to-surface distance per shape
-- (rts/Sim/Misc/CollisionVolume.cpp:279-420) and the building frame that maps
-- world points into volume space.

local Volume = {}

local sqrt, abs, max = math.sqrt, math.abs, math.max
local sin, cos = math.sin, math.cos
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

-- frontdir = GetVectorFromHeading(facing * 16384), rightdir = (-front.z, 0, front.x)
-- (rts/Sim/Objects/SolidObject.cpp:440-441); heading 0 points to +z.
local FRAMES = {
	[0] = { fx = 0, fz = 1, rx = -1, rz = 0 },
	[1] = { fx = 1, fz = 0, rx = 0, rz = 1 },
	[2] = { fx = 0, fz = -1, rx = 1, rz = 0 },
	[3] = { fx = -1, fz = 0, rx = 0, rz = -1 },
}

local LIVE_KINDS = { [0] = 'ellipsoid', [1] = 'cylinder', [2] = 'box', [3] = 'sphere' }

function Volume.frame(facing)
	return FRAMES[math.floor(facing or 0) % 4]
end

local function boundingRadius(shape)
	local kind = shape.kind
	if kind == 'box' then
		return sqrt(shape.hx * shape.hx + shape.hy * shape.hy + shape.hz * shape.hz)
	end
	if kind == 'sphere' then
		return shape.hx
	end
	if kind == 'ellipsoid' then
		return max(shape.hx, shape.hy, shape.hz)
	end
	local h = { shape.hx, shape.hy, shape.hz }
	local primary = h[shape.axis + 1]
	local secondary = 0
	for i = 1, 3 do
		if i ~= shape.axis + 1 then
			secondary = max(secondary, h[i])
		end
	end
	return sqrt(primary * primary + secondary * secondary)
end

function Volume.shape(kind, fullX, fullY, fullZ, ox, oy, oz, axis)
	local shape = {
		kind = kind,
		hx = fullX * 0.5,
		hy = fullY * 0.5,
		hz = fullZ * 0.5,
		ox = ox or 0,
		oy = oy or 0,
		oz = oz or 0,
		axis = axis or 1,
	}
	shape.bound = boundingRadius(shape)
	return shape
end

-- Precedence as CollisionVolume::InitDefault (CollisionVolume.h:61-62):
-- footprint box, then model sphere, then the declared shape.
function Volume.fromDef(colVol, dims, xsize, zsize)
	if colVol == nil or colVol.defaultToFootPrint then
		return Volume.shape('box', xsize * 8, dims.height, zsize * 8, 0, 0, 0)
	end
	if colVol.defaultToSphere then
		local diameter = dims.radius * 2
		return Volume.shape('sphere', diameter, diameter, diameter, 0, 0, 0)
	end
	return Volume.shape(colVol.type, colVol.scaleX, colVol.scaleY, colVol.scaleZ, colVol.offsetX, colVol.offsetY, colVol.offsetZ, 1)
end

function Volume.fromLive(sx, sy, sz, ox, oy, oz, volumeType, primaryAxis)
	return Volume.shape(LIVE_KINDS[volumeType] or 'sphere', sx, sy, sz, ox, oy, oz, primaryAxis)
end

function Volume.centre(shape, frame, mx, my, mz)
	return mx + frame.rx * shape.ox + frame.fx * shape.oz,
		my + shape.oy,
		mz + frame.rz * shape.ox + frame.fz * shape.oz
end

local function boxDistance(shape, lx, ly, lz)
	local dx = max(abs(lx) - shape.hx, 0)
	local dy = max(abs(ly) - shape.hy, 0)
	local dz = max(abs(lz) - shape.hz, 0)
	return sqrt(dx * dx + dy * dy + dz * dz)
end

local function cylinderDistance(shape, lx, ly, lz)
	local p = { lx, ly, lz }
	local h = { shape.hx, shape.hy, shape.hz }
	local a = shape.axis + 1
	local b = a % 3 + 1
	local c = b % 3 + 1
	local pSq = p[b] * p[b] + p[c] * p[c]
	local rSq = (h[b] * h[b] + h[c] * h[c]) * 0.5
	if abs(p[a]) <= h[a] then
		return max(sqrt(pSq) - sqrt(rSq), 0)
	end
	if pSq <= rSq then
		return max(abs(p[a]) - h[a], 0)
	end
	local along = abs(p[a]) - h[a]
	local radial = max(sqrt(pSq) - sqrt(rSq), 0)
	return sqrt(along * along + radial * radial)
end

-- Newton iteration from CollisionVolume::GetEllipsoidDistance.
local function ellipsoidDistance(shape, lx, ly, lz)
	local a, b, c = shape.hx, shape.hy, shape.hz
	local a2, b2, c2 = a * a, b * b, c * c
	local x, y, z = abs(lx), abs(ly), abs(lz)
	local xa, yb, zc = x * a, y * b, z * c
	local x2a2, y2b2, z2c2 = x * x / a2, y * y / b2, z * z / c2
	if x2a2 + y2b2 + z2c2 <= 1 then
		return 0
	end
	local theta = atan2(a * y, b * x)
	local phi = atan2(z, c * sqrt(x2a2 + y2b2))
	local currDist = 0
	local lastDist
	for _ = 1, 10 do
		local sint, cost, sinp, cosp = sin(theta), cos(theta), sin(phi), cos(phi)
		local fx, fy, fz = a * cosp * cost - x, b * cosp * sint - y, c * sinp - z
		lastDist = currDist
		currDist = sqrt(fx * fx + fy * fy + fz * fz)
		if abs(currDist - lastDist) < 0.001 * currDist then
			break
		end
		local sin2t = sint * sint
		local xacostYbsint = xa * cost + yb * sint
		local xasintYbcost = xa * sint - yb * cost
		local a2b2costsint = (a2 - b2) * cost * sint
		local a2cos2tB2sin2tC2 = a2 * cost * cost + b2 * sin2t - c2
		local d1 = a2b2costsint * cosp - xasintYbcost
		local d2 = a2cos2tB2sin2tC2 * sinp * cosp - sinp * xacostYbsint + zc * cosp
		local a11 = (a2 - b2) * (1 - 2 * sin2t) * cosp - xacostYbsint
		local a12 = -a2b2costsint * sinp
		local a21 = 2 * a12 * cosp + sinp * xasintYbcost
		local a22 = a2cos2tB2sin2tC2 * (1 - 2 * sinp * sinp) - cosp * xacostYbsint - zc
		local invDet = 1 / (a11 * a22 - a21 * a12)
		theta = theta + (a12 * d2 - a22 * d1) * invDet
		phi = phi + (a21 * d1 - a11 * d2) * invDet
	end
	return currDist
end

function Volume.surfaceDistance(shape, frame, cx, cy, cz, px, py, pz)
	local vx, vy, vz = px - cx, py - cy, pz - cz
	local lx = vx * frame.rx + vz * frame.rz
	local lz = vx * frame.fx + vz * frame.fz
	local kind = shape.kind
	if kind == 'box' then
		return boxDistance(shape, lx, vy, lz)
	end
	if kind == 'sphere' then
		return max(sqrt(lx * lx + vy * vy + lz * lz) - shape.hx, 0)
	end
	if kind == 'cylinder' then
		return cylinderDistance(shape, lx, vy, lz)
	end
	return ellipsoidDistance(shape, lx, vy, lz)
end

return Volume
