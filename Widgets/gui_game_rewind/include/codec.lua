-- World values as whole numbers from 0 to 65535, the only kind the history keeps.
-- Units can leave the map (planes) and the ground can change, so each range has a margin; a value
-- past the margin stops at the end of the range.

local Codec = {}

local floor, pi = math.floor, math.pi

local TOP = 65535
local MARGIN = 2048 -- elmos around the map
local BELOW, ABOVE = 1024, 3072 -- elmos under the lowest and over the highest ground

local function quantise(value, low, scale)
	local whole = floor((value - low) * scale + 0.5)
	if whole >= 0 and whole <= TOP then
		return whole
	end
	-- Also the path of a value that is not a number: every comparison with it is false.
	return whole > TOP and TOP or 0
end

--- @param mapX number map size in elmos
--- @param mapZ number
--- @param minY number lowest ground
--- @param maxY number highest ground
function Codec.new(mapX, mapZ, minY, maxY)
	local lowY = minY - BELOW
	local scaleX = TOP / (mapX + 2 * MARGIN)
	local scaleZ = TOP / (mapZ + 2 * MARGIN)
	local scaleY = TOP / (maxY + ABOVE - lowY)
	return {
		x = function(value) return quantise(value, -MARGIN, scaleX) end,
		z = function(value) return quantise(value, -MARGIN, scaleZ) end,
		y = function(value) return quantise(value, lowY, scaleY) end,
		--- @param value number engine heading, -32768 to 32767, 0 faces +z
		heading = function(value) return quantise(value, -32768, 1) end,
		--- How a unit leans: x and z of its up direction, -1 to 1 each, in one number.
		lean = function(x, z)
			x, z = floor(x * 127 + 127.5), floor(z * 127 + 127.5)
			return (x < 0 and 0 or x > 254 and 254 or x) * 256 + (z < 0 and 0 or z > 254 and 254 or z)
		end,
		unLean = function(whole) return (floor(whole / 256) - 127) / 127, (whole % 256 - 127) / 127 end,
		--- Elmos a unit has walked, in eighths; the count starts again after 8192 elmos.
		walked = function(elmos) return floor(elmos * 8) % 65536 end,
		unWalked = function(whole) return whole / 8 end,
		unX = function(whole) return whole / scaleX - MARGIN end,
		unZ = function(whole) return whole / scaleZ - MARGIN end,
		unY = function(whole) return whole / scaleY + lowY end,
		--- @return number radians
		unHeading = function(whole) return (whole - 32768) * (pi / 32768) end,
	}
end

return Codec
