-- Added to the end of cmd_grid_snap.lua by run_grid_snap.ps1: the test holds the mouse and the keys.
-- luacheck: globals widget probe Spring gl setmetatable spGetMouseState InGame
probe = { x = 0, y = 0, idle = 0 }
local traceScreenRay = Spring.TraceScreenRay
Spring = setmetatable({
	GetMouseState = function() return probe.x, probe.y, probe.left or false end,
	GetModKeyState = function() return probe.alt or false, probe.ctrl or false, probe.meta or false, probe.shift or false end,
	GetMouseCursor = function() return 'build' end,
	IsAboveMiniMap = function() return false end,
	-- Without graphics the view is 8 x 8 pixels: too coarse to point at anything.
	TraceScreenRay = function(x, y, onlyGround, ...)
		if Spring.GetViewGeometry() > 8 then return traceScreenRay(x, y, onlyGround, ...) end
		return 'ground', onlyGround and probe.ground or nil
	end,
}, { __index = Spring })
spGetMouseState = Spring.GetMouseState

function widget:UnitIdle()
	probe.idle = probe.idle + 1
end

-- The longest time of each step of a queue move, in ms.
probe.cost = {}
for _, step in ipairs({ 'builds', 'move', 'hasLanded' }) do
	local run = InGame[step]
	InGame[step] = function(...)
		local timer = Spring.GetTimer()
		local a, b = run(...)
		probe.cost[step] = math.max(probe.cost[step] or 0, Spring.DiffTimers(Spring.GetTimer(), timer, true))
		return a, b
	end
end

local drawScreenPost = widget.DrawScreenPost
function widget:DrawScreenPost()
	if drawScreenPost then drawScreenPost(self) end
	if probe.picture then
		local viewX, viewY, left, bottom = Spring.GetViewGeometry()
		gl.SaveImage(left, bottom, viewX, viewY, 'LuaUI/Widgets/' .. probe.picture .. '.png', { alpha = false })
		probe.picture = nil
	end
end
