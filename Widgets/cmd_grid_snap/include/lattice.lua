-- Where buildings go inside the boxes of the building grid. Plain numbers in elmos, no engine calls.
--
-- A box is one square between two strong lines of Building Grid GL4. Buildings fill it from its
-- top left corner, one pitch (building size + build spacing) apart.

local Lattice = {}

local BOX = 192
-- The engine adds the next building of a drag when the cursor is this close to its centre, in pitches.
local REACH = 0.4

---@return number width, number depth in elmos, turned with the facing
function Lattice.footprint(unitDef, facing)
	local width, depth = unitDef.xsize * 8, unitDef.zsize * 8
	if facing % 2 == 1 then
		return depth, width
	end
	return width, depth
end

--- The centre of the slot nearest to value on one axis of the map.
--- A building larger than a box takes as many whole boxes as it needs.
function Lattice.snapAxis(value, size, pitch, mapSize)
	local period = BOX * math.ceil(size / BOX)
	local slots = math.max(1, math.floor((period + pitch - size) / pitch))
	local box = math.floor(value / period)
	local nearest, nearestDistance = value, math.huge
	for corner = (box - 1) * period, (box + 1) * period, period do
		for slot = 0, slots - 1 do
			local start = corner + slot * pitch
			local centre = start + size / 2
			local distance = math.abs(value - centre)
			if start >= 0 and start + size <= mapSize and distance < nearestDistance then
				nearest, nearestDistance = centre, distance
			end
		end
	end
	return nearest
end

--- The nearest whole number of steps to a distance, as a distance.
function Lattice.roundTo(distance, step)
	return math.floor(distance / step + 0.5) * step
end

local function countAlong(distance, pitch)
	return math.floor(math.abs(distance) / pitch + 1 + REACH)
end

local function signed(distance, pitch)
	return distance < 0 and -pitch or pitch
end

local function line(dx, dz, stepX, stepZ, countX, countZ, straight, add)
	if math.abs(dx) > math.abs(dz) then
		for i = 0, countX - 1 do
			local aside = straight and 0 or i * stepX * dz / dx
			add(i * stepX, Lattice.roundTo(aside, math.abs(stepZ)))
		end
		return
	end
	for i = 0, countZ - 1 do
		local aside = (straight or dz == 0) and 0 or i * stepZ * dx / dz
		add(Lattice.roundTo(aside, math.abs(stepX)), i * stepZ)
	end
end

-- Every second row runs back, so that builders do not walk to the start of each row.
local function filled(stepX, stepZ, countX, countZ, add)
	for row = 0, countZ - 1 do
		for i = 0, countX - 1 do
			add((row % 2 == 0 and i or countX - 1 - i) * stepX, row * stepZ)
		end
	end
end

local function hollow(stepX, stepZ, countX, countZ, add)
	if countX == 1 or countZ == 1 then
		return filled(stepX, stepZ, countX, countZ, add)
	end
	for i = 1, countZ - 1 do
		add(0, i * stepZ)
	end
	for i = 1, countX - 1 do
		add(i * stepX, (countZ - 1) * stepZ)
	end
	for i = countZ - 2, 0, -1 do
		add((countX - 1) * stepX, i * stepZ)
	end
	for i = countX - 2, 0, -1 do
		add(i * stepX, 0)
	end
end

--- The centres of a dragged block, in build order. The shapes are those of the engine's own drag:
--- 'line', 'straight' (Ctrl), 'filled' (Alt) and 'hollow' (Alt + Ctrl).
--- The block is packed from its first building on, also across the lines of the boxes.
---@param limit number the most buildings a drag can hold
function Lattice.block(shape, x, z, cursorX, cursorZ, pitchX, pitchZ, limit)
	local positions = {}
	local function add(offsetX, offsetZ)
		if #positions < limit then
			positions[#positions + 1] = { x = x + offsetX, z = z + offsetZ }
		end
	end
	local dx, dz = cursorX - x, cursorZ - z
	local stepX, stepZ = signed(dx, pitchX), signed(dz, pitchZ)
	local countX = math.min(limit, countAlong(dx, pitchX))
	local countZ = math.min(limit, countAlong(dz, pitchZ))
	if shape == 'filled' then
		filled(stepX, stepZ, countX, countZ, add)
	elseif shape == 'hollow' then
		hollow(stepX, stepZ, countX, countZ, add)
	else
		line(dx, dz, stepX, stepZ, countX, countZ, shape == 'straight', add)
	end
	return positions
end

return Lattice
