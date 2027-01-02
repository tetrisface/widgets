-- Everything the widget draws: outlines on the ground, building ghosts and the queue strip at the
-- cursor. The shapes are display lists that are built again only when the scene changes.

local Overlay = {}

local OWNER = 'cmd_grid_snap'
local BLOCKED = { 1, 0.25, 0.2 }
local WHITE = { 1, 1, 1 }

local glColor, glVertex, glRect = gl.Color, gl.Vertex, gl.Rect

local lists = {}
local ghosts = {}
local team = { id = 0, colour = WHITE }

function Overlay.setTeam(teamID)
	local r, g, b = Spring.GetTeamColor(teamID)
	team = { id = teamID, colour = { r, g, b } }
end

local function setList(name, draw)
	if lists[name] then
		gl.DeleteList(lists[name])
	end
	lists[name] = draw and gl.CreateList(draw) or nil
end

-- shapes: { defID, x, y, z, facing, alpha }
local function setGhosts(shapes)
	local drawShape = WG.DrawUnitShapeGL4
	if not drawShape then
		return
	end
	for i, shape in ipairs(shapes) do
		ghosts[i] = drawShape(
			shape.defID, shape.x, shape.y, shape.z, shape.facing * math.pi / 2, shape.alpha,
			team.id, 0.15, shape.ok and 0.3 or 0, ghosts[i], OWNER
		)
	end
	for i = #ghosts, #shapes + 1, -1 do
		WG.StopDrawUnitShapeGL4(ghosts[i])
		ghosts[i] = nil
	end
end

local function corners(x, y, z, halfWidth, halfDepth)
	glVertex(x - halfWidth, y, z - halfDepth)
	glVertex(x + halfWidth, y, z - halfDepth)
	glVertex(x + halfWidth, y, z + halfDepth)
	glVertex(x - halfWidth, y, z + halfDepth)
end

-- Two neighbours share a line, so each outline lies a little inside its building.
local function drawFootprint(shape, colour, fill, line)
	local halfWidth, halfDepth, y = shape.width / 2 - 2, shape.depth / 2 - 2, shape.y + 2
	if fill > 0 then
		glColor(colour[1], colour[2], colour[3], fill)
		gl.BeginEnd(GL.QUADS, corners, shape.x, y, shape.z, halfWidth, halfDepth)
	end
	glColor(colour[1], colour[2], colour[3], line)
	gl.BeginEnd(GL.LINE_LOOP, corners, shape.x, y, shape.z, halfWidth, halfDepth)
end

--- Shows buildings about to be placed.
---@param shapes table[] { defID, x, y, z, facing, width, depth, ok }
function Overlay.showPlacement(shapes)
	setGhosts(shapes)
	setList('hud', nil)
	setList('world', function()
		gl.LineWidth(2.5)
		for _, shape in ipairs(shapes) do
			drawFootprint(shape, shape.ok and team.colour or BLOCKED, 0.16, 0.95)
		end
		gl.LineWidth(1)
	end)
end

local function pathThrough(shapes)
	for _, shape in ipairs(shapes) do
		glVertex(shape.x, shape.y + 4, shape.z)
	end
end

-- A bar across the path, between the last build on one side of a cut and the first on the other.
local function drawCut(a, b)
	local dx, dz = b.x - a.x, b.z - a.z
	local length = math.sqrt(dx * dx + dz * dz)
	if length == 0 then
		return
	end
	local x, y, z = (a.x + b.x) / 2, math.max(a.y, b.y) + 6, (a.z + b.z) / 2
	local sideX, sideZ = -dz / length * 30, dx / length * 30
	gl.LineWidth(6)
	glColor(0, 0, 0, 0.6)
	gl.Shape(GL.LINES, { { v = { x - sideX, y, z - sideZ } }, { v = { x + sideX, y, z + sideZ } } })
	gl.LineWidth(3)
	glColor(1, 1, 1, 1)
	gl.Shape(GL.LINES, { { v = { x - sideX, y, z - sideZ } }, { v = { x + sideX, y, z + sideZ } } })
end

--- Shows the build queue: the slice in the team colour, the rest thin and white, a white bar at
--- each cut, and the slice at its new place while it moves.
---@param queue table[] shapes of all builds in the order of the queue
---@param targets table[]? shapes of the slice at its new place
function Overlay.showQueue(queue, first, last, targets)
	setGhosts(targets or {})
	setList('world', function()
		gl.LineWidth(1.5)
		for i, shape in ipairs(queue) do
			if i < first or i > last then
				drawFootprint(shape, WHITE, 0, 0.45)
			elseif targets then
				drawFootprint(shape, team.colour, 0, 0.4)
			end
		end
		gl.LineWidth(2.5)
		local slice = targets or { unpack(queue, first, last) }
		for _, shape in ipairs(slice) do
			drawFootprint(shape, shape.ok == false and BLOCKED or team.colour, 0.22, 0.95)
		end
		glColor(team.colour[1], team.colour[2], team.colour[3], 0.7)
		gl.BeginEnd(GL.LINE_STRIP, pathThrough, slice)
		if first > 1 then
			drawCut(queue[first - 1], queue[first])
		end
		if last < #queue then
			drawCut(queue[last], queue[last + 1])
		end
		gl.LineWidth(1)
	end)
end

--------------------------------------------------------------------------------
-- The queue strip
--------------------------------------------------------------------------------

local ICON, GAP, PADDING, BAR, TEXT = 30, 2, 6, 4, 13
local MAX_STRIP = 420

--- Runs of the same building, each with its first and last place in the queue.
function Overlay.runs(queue)
	local runs = {}
	for i, shape in ipairs(queue) do
		local run = runs[#runs]
		if run and run.defID == shape.defID then
			run.last = i
		else
			runs[#runs + 1] = { defID = shape.defID, first = i, last = i }
		end
	end
	return runs
end

-- The part of a run that is in the slice, from 0 to 1 along the run.
local function covered(run, first, last)
	local size = run.last - run.first + 1
	return math.max(0, (first - run.first) / size), math.min(1, (last - run.first + 1) / size)
end

--- The strip at the cursor: one picture for each run of the same building, its count, and a bar
--- under the part that is in the slice.
function Overlay.showStrip(queue, first, last, font)
	local runs = Overlay.runs(queue)
	local step = math.min(ICON + GAP, MAX_STRIP / #runs)
	local size = step - GAP
	local title = (last - first + 1) .. ' of ' .. #queue
	local hint = 'Scroll: slice   Shift: slide   Ctrl: by type'
	local width = math.max(step * #runs - GAP, font:GetTextWidth(hint) * (TEXT - 2), font:GetTextWidth(title) * TEXT)
	local height = size + BAR + 2 * TEXT + 10
	setList('hud', function()
		glColor(0, 0, 0, 0.62)
		glRect(-PADDING, -PADDING, width + PADDING, height + PADDING)
		for i, run in ipairs(runs) do
			local left, bottom = (i - 1) * step, TEXT + 4
			local from, to = covered(run, first, last)
			local isIn = to > from
			glColor(1, 1, 1, isIn and 1 or 0.3)
			gl.Texture('#' .. run.defID)
			gl.TexRect(left, bottom + BAR, left + size, bottom + BAR + size)
			gl.Texture(false)
			if isIn then
				glColor(team.colour[1], team.colour[2], team.colour[3], 1)
				glRect(left + from * size, bottom, left + to * size, bottom + BAR - 1)
			end
		end
		font:Begin()
		font:SetTextColor(1, 1, 1, 1)
		font:Print(title, 0, height - TEXT + 2, TEXT, 'o')
		for i, run in ipairs(runs) do
			if run.last > run.first then
				font:Print(run.last - run.first + 1, (i - 1) * step + size - 1, TEXT + 6 + BAR, TEXT - 2, 'or')
			end
		end
		font:SetTextColor(0.75, 0.75, 0.75, 1)
		font:Print(hint, 0, 1, TEXT - 2, 'o')
		font:End()
		glColor(1, 1, 1, 1)
	end)
end

--------------------------------------------------------------------------------

function Overlay.hide()
	if not lists.world then
		return
	end
	setGhosts({})
	setList('world', nil)
	setList('hud', nil)
end

function Overlay.drawWorld()
	if not lists.world then
		return
	end
	gl.Texture(false)
	gl.DepthTest(false)
	gl.CallList(lists.world)
	glColor(1, 1, 1, 1)
end

function Overlay.drawScreen()
	if not lists.hud then
		return
	end
	local x, y = Spring.GetMouseState()
	gl.PushMatrix()
	gl.Translate(x + 28, y + 24, 0)
	gl.CallList(lists.hud)
	gl.PopMatrix()
end

return Overlay
