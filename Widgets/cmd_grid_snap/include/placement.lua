-- Whether a building can stand on a position, and which buildings the game places itself.

local Lattice = include('Widgets/cmd_grid_snap/include/lattice.lua')

local Placement = {}

local isMex, isGeo, floats = {}, {}, {}
for defID, def in pairs(UnitDefs) do
	isMex[defID] = (def.extractsMetal or 0) > 0
	isGeo[defID] = def.needGeo == true
	floats[defID] = def.floatOnWater == true
end

--- Buildings that need a metal spot or a vent: the game's own snapping finds their place.
function Placement.needsSpot(defID)
	local finder = WG.resource_spot_finder
	return isGeo[defID] or (isMex[defID] and not (finder and finder.isMetalMap))
end

function Placement.footprint(defID, facing)
	return Lattice.footprint(UnitDefs[defID], facing)
end

--- The ground under the cursor as the engine finds it for this building, or nil.
function Placement.cursorPosition(defID, x, y)
	local _, position = Spring.TraceScreenRay(x, y, true, false, false, defID ~= nil and not floats[defID])
	if position then
		return position[1], position[3]
	end
end

function Placement.height(defID, x, z, facing)
	local _, y = Spring.Pos2BuildPos(defID, x, Spring.GetGroundHeight(x, z), z, facing)
	return y
end

local function hasMetal(x, z)
	local finder = WG.resource_spot_finder
	if not finder or finder.isMetalMap then
		return true
	end
	local spot = finder.GetClosestMexSpot(x, z)
	return spot and finder.IsMexPositionValid(spot, x, z) and true or false
end

function Placement.isFree(defID, x, z, facing)
	local width, depth = Placement.footprint(defID, facing)
	if x < width / 2 or z < depth / 2 or x > Game.mapSizeX - width / 2 or z > Game.mapSizeZ - depth / 2 then
		return false
	end
	if Spring.TestBuildOrder(defID, x, Placement.height(defID, x, z, facing), z, facing) == 0 then
		return false
	end
	return not isMex[defID] or hasMetal(x, z)
end

function Placement.overlap(a, b)
	local widthA, depthA = Placement.footprint(a.defID, a.facing)
	local widthB, depthB = Placement.footprint(b.defID, b.facing)
	return math.abs(a.x - b.x) < (widthA + widthB) / 2 and math.abs(a.z - b.z) < (depthA + depthB) / 2
end

--- Closes the category of the grid menu after a placement, as the engine's own placement does.
function Placement.closeMenu(queueing)
	local menu = WG.gridmenu
	if not menu or not menu.clearCategory or not menu.getAlwaysReturn or not menu.setCurrentCategory then
		return
	end
	if menu.getAlwaysReturn() then
		menu.setCurrentCategory(nil)
	elseif not queueing then
		menu.clearCategory()
	end
end

return Placement
