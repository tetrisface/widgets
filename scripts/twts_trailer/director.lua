-- Runs the real widget against a mock Spring/gl and a scripted 8v8 game, and records what it
-- draws: one JSON line per trailer frame, per shot, for replay.js to draw on a canvas.
-- Usage: lua director.lua <widget dir> <build dir> [shots file]
local WIDGET_DIR, BUILD = arg[1], arg[2]
local INCLUDE = WIDGET_DIR .. '/include/'

local VSX, VSY = 3840, 2160 -- a 4K view: the widget's own scale becomes 1.5, crisp at 1080p
local FPS = 30
-- What the recording covers, in screen pixels from the top-left: the panel and room for its menus.
local PANEL = { x = 1400, y = 300, w = 1280, h = 860 }
local REGION = { x = PANEL.x - 110, y = PANEL.y - 40, w = PANEL.w + 220, h = PANEL.h + 420 }

local metrics = dofile(BUILD .. '/metrics.lua')
local StatsEngine = dofile(INCLUDE .. 'stats_engine.lua')
local KEYS = StatsEngine.STAT_KEYS

--------------------------------------------------------------------------------
-- The game: 16 players whose economies inflate, with two story arcs
--------------------------------------------------------------------------------

local PLAYERS = {
	{ 'EarlyGameGary', 0.20, 0.85, 0.95 }, { 'LateGameLarry', 0.62, 0.42, 1.00 },
	{ 'NanoNancy', 0.00, 0.45, 1.00 }, { 'WindmillWendy', 0.35, 0.90, 0.45 },
	{ 'FrontlineFred', 0.10, 0.65, 0.55 }, { 'GeoGreg', 0.60, 0.80, 1.00 },
	{ 'PorcPatty', 0.15, 0.55, 0.20 }, { 'BomberBob', 0.80, 0.68, 1.00 },
	{ 'TickTina', 1.00, 0.20, 0.15 }, { 'FusionFiona', 1.00, 0.55, 0.10 },
	{ 'ReclaimRita', 1.00, 0.85, 0.15 }, { 'CommDropCarl', 1.00, 0.35, 0.65 },
	{ 'SeaSid', 0.65, 0.15, 0.15 }, { 'AirAlice', 0.95, 0.70, 0.55 },
	{ 'RezRandy', 0.80, 0.50, 0.15 }, { 'T3Tom', 0.95, 0.90, 0.60 },
}
local TEAMS = #PLAYERS -- team IDs 0..15, gaia is 16
local GARY, LARRY = 0, 1

local function smoothstep(a, b, x)
	local t = math.max(0, math.min(1, (x - a) / (b - a)))
	return t * t * (3 - 2 * t)
end

math.randomseed(20261213)
local traits = {}
for t = 0, TEAMS - 1 do
	traits[t] = { base = 0.75 + 0.45 * math.random(), period = 3 + 6 * math.random(), phase = 6.28 * math.random(), keyPhase = {} }
	for k, key in ipairs(KEYS) do
		traits[t].keyPhase[key] = 6.28 * math.random() + k
	end
end

-- A player's weight in a stat at `minutes`; shares are weights over their sum.
local function weight(team, key, minutes)
	local trait = traits[team]
	local w = trait.base * (1 + 0.3 * math.sin(6.2832 * minutes / trait.period + trait.phase + (key == 'metalProduced' and 0 or trait.keyPhase[key])))
	if team == GARY then
		-- Carries the early game, then bleeds out at the front.
		w = 2.6 - 2.45 * smoothstep(16, 26, minutes)
		if key == 'damageDealt' or key == 'unitsKilled' then w = w * 1.5 end
	elseif team == LARRY then
		-- Does nothing for half an hour, then booms.
		w = 0.12 + 5.4 * smoothstep(30, 39, minutes)
		if key == 'damageDealt' or key == 'unitsKilled' then w = 0.1 + 1.2 * smoothstep(34, 40, minutes) end
	end
	return w
end

-- Per second, per player, at the start; everything inflates with the economy.
local RATES = {
	metalProduced = 2, metalUsed = 1.9, metalExcess = 0.05, metalSent = 0.08, metalReceived = 0.08,
	energyProduced = 45, energyUsed = 40, energyExcess = 3, energySent = 1.5, energyReceived = 1.5,
	damageDealt = 6, damageReceived = 6, unitsProduced = 0.05, unitsKilled = 0.03, unitsDied = 0.03,
}

local history, nextEntry, gameFrame = {}, {}, 0
for t = 0, TEAMS do
	local running = { frame = 0 }
	for _, key in ipairs(KEYS) do running[key] = 0 end
	history[t] = { running }
	nextEntry[t] = 0
end

local function copy(source)
	local out = {}
	for k, v in pairs(source) do out[k] = v end
	return out
end

local function engineUpdate(frame)
	if frame % 30 ~= 0 then return end
	local minutes = frame / 1800
	local inflation = math.exp(minutes / 9.5)
	for _, key in ipairs(KEYS) do
		local total, weights = 0, {}
		for t = 0, TEAMS - 1 do
			weights[t] = weight(t, key, minutes)
			total = total + weights[t]
		end
		for t = 0, TEAMS - 1 do
			local running = history[t][#history[t]]
			running[key] = running[key] + RATES[key] * TEAMS * inflation * weights[t] / total
		end
	end
	for t = 0, TEAMS do
		local h = history[t]
		if nextEntry[t] <= frame then
			h[#h].frame = frame
			h[#h + 1] = copy(h[#h])
			nextEntry[t] = frame + 450
			h[#h].frame = nextEntry[t]
		end
	end
end

--------------------------------------------------------------------------------
-- Mock Spring
--------------------------------------------------------------------------------

local function fallback(value)
	return setmetatable({}, { __index = function() return value end })
end

local config = {
	WeightedTeamStats_Position = PANEL.x .. ',' .. PANEL.y,
	WeightedTeamStats_Size = PANEL.w .. ',' .. PANEL.h,
	WeightedTeamStats_CurveSmoothing = '1',
}
local mouse = { x = 0, y = 0 }

Spring = fallback(function() end)
Spring.GetTeamStatsHistory = function(team, from, to)
	local h = history[team]
	if not from then return #h end
	local out = {}
	for i = from, to or #h do out[#out + 1] = copy(h[i]) end
	return out
end
Spring.GetAllyTeamList = function() return { 0, 1, 2 } end
Spring.GetTeamList = function(ally)
	local teams = {}
	if ally == 2 then return { TEAMS } end
	for t = ally * 8, ally * 8 + 7 do teams[#teams + 1] = t end
	return teams
end
Spring.GetTeamInfo = function(team) return team, team, false, false, 'arm', team == TEAMS and 2 or (team < 8 and 0 or 1) end
Spring.GetGaiaTeamID = function() return TEAMS end
Spring.GetTeamColor = function(team) local p = PLAYERS[team + 1] return p[2], p[3], p[4] end
Spring.GetPlayerInfo = function(player) return PLAYERS[player + 1][1] end
Spring.GetConfigString = function(key, default) return config[key] or default end
Spring.SetConfigString = function(key, value) config[key] = value end
Spring.GetConfigFloat = function(_, default) return default end
Spring.GetViewGeometry = function() return VSX, VSY end
Spring.GetMouseState = function() return mouse.x, mouse.y, false, false, false end
Spring.GetModKeyState = function() return false, false, false, false end
Spring.GetGameSpeed = function() return 1, 1, false end
Spring.IsGUIHidden = function() return false end
Spring.GetMyPlayerID = function() return 0 end
Spring.GetTeamLuaAI = function() return '' end
Spring.GetGameFrame = function() return gameFrame end
local function running(team) return history[team][#history[team]] end
Spring.GetTeamResourceStats = function(team, resource)
	local r, p = running(team), resource == 'm' and 'metal' or 'energy'
	return r[p .. 'Used'], r[p .. 'Produced'], r[p .. 'Excess'], r[p .. 'Received'], r[p .. 'Sent']
end
Spring.GetTeamDamageStats = function(team) return running(team).damageDealt, running(team).damageReceived end
Spring.GetTeamUnitStats = function(team) return running(team).unitsKilled, running(team).unitsDied end

--------------------------------------------------------------------------------
-- Mock gl: a recorder. Display lists hold commands; a frame is flattened to screen primitives.
--------------------------------------------------------------------------------

GL = { POINTS = 0, LINES = 1, LINE_LOOP = 2, LINE_STRIP = 3, TRIANGLES = 4, TRIANGLE_STRIP = 5, TRIANGLE_FAN = 6, QUADS = 7 }

local function channel(v)
	v = math.floor((v or 1) * 255 + 0.5)
	return v < 0 and 0 or (v > 255 and 255 or v)
end
local function pack(r, g, b, a)
	if type(r) == 'table' then r, g, b, a = r[1], r[2], r[3], r[4] end
	return (channel(r) << 24) | (channel(g) << 16) | (channel(b) << 8) | channel(a)
end

local rec = { buf = {}, color = 0xFFFFFFFF, width = 1, verts = nil, lists = {}, nextList = 1 }

gl = fallback(function() end)
gl.Color = function(r, g, b, a) rec.color = pack(r, g, b, a) end
gl.LineWidth = function(w) rec.width = w end
gl.Vertex = function(x, y)
	local v = rec.verts
	v[#v + 1], v[#v + 2], v[#v + 3] = x, y, rec.color
end
gl.BeginEnd = function(mode, fn, ...)
	local verts = {}
	rec.verts = verts
	fn(...)
	rec.verts = nil
	rec.buf[#rec.buf + 1] = { 'p', mode, rec.width, verts }
end
gl.Rect = function(x1, y1, x2, y2)
	local c = rec.color
	rec.buf[#rec.buf + 1] = { 'p', GL.QUADS, 1, { x1, y1, c, x2, y1, c, x2, y2, c, x1, y2, c } }
end
gl.PushMatrix = function() rec.buf[#rec.buf + 1] = { 'push' } end
gl.PopMatrix = function() rec.buf[#rec.buf + 1] = { 'pop' } end
gl.Translate = function(x, y) rec.buf[#rec.buf + 1] = { 'tr', x, y } end
gl.Scale = function(x, y) rec.buf[#rec.buf + 1] = { 'sc', x, y } end
gl.CreateList = function(fn, ...)
	local outer = rec.buf
	rec.buf = {}
	fn(...)
	local id = rec.nextList
	rec.nextList = id + 1
	rec.lists[id] = rec.buf
	rec.buf = outer
	return id
end
gl.CallList = function(id) rec.buf[#rec.buf + 1] = { 'call', id } end
gl.DeleteList = function(id) rec.lists[id] = nil end
gl.LoadFont = function(path)
	local face = path:match('([^/]+)%.[ot]tf$')
	local advances = assert(metrics[face], 'no metrics for ' .. path)
	local font = { color = 0xFFFFFFFF, outline = 0x000000FF }
	function font:Begin() end
	function font:End() end
	function font:SetTextColor(r, g, b, a) self.color = pack(r, g, b, a) end
	function font:SetOutlineColor(r, g, b, a) self.outline = pack(r, g, b, a) end
	function font:GetTextWidth(text)
		local width = 0
		for _, code in utf8.codes(text) do
			width = width + (advances[code] or 0.6)
		end
		return width
	end
	function font:Print(text, x, y, size, opts)
		rec.buf[#rec.buf + 1] = { 't', face, text, x, y, size, opts or '', self.color, self.outline }
	end
	return font
end

local function jsonString(s)
	return '"' .. s:gsub('[%c"\\]', function(c) return string.format('\\u%04x', c:byte()) end) .. '"'
end

-- Walks a command buffer with the current transform and appends batches: runs of primitives,
-- and text, in drawing order. Coordinates come out relative to REGION, y down.
local function flatten(buf, state, out)
	for _, cmd in ipairs(buf) do
		local op = cmd[1]
		if op == 'p' then
			local verts, parts = cmd[4], { cmd[2], cmd[3] }
			for i = 1, #verts, 3 do
				local x = state.sx * verts[i] + state.tx - REGION.x
				local y = VSY - (state.sy * verts[i + 1] + state.ty) - REGION.y
				parts[#parts + 1] = string.format('%.1f,%.1f,%d', x, y, verts[i + 2])
			end
			if not state.geometry then
				state.geometry = {}
			end
			state.geometry[#state.geometry + 1] = '[' .. table.concat(parts, ',') .. ']'
		elseif op == 't' then
			if state.geometry then
				out[#out + 1] = '["g",[' .. table.concat(state.geometry, ',') .. ']]'
				state.geometry = nil
			end
			local x = state.sx * cmd[4] + state.tx - REGION.x
			local y = VSY - (state.sy * cmd[5] + state.ty) - REGION.y
			out[#out + 1] = string.format('["t",%s,%s,%.1f,%.1f,%.2f,"%s",%d,%d]', jsonString(cmd[2]), jsonString(cmd[3]), x, y, cmd[6], cmd[7], cmd[8], cmd[9])
		elseif op == 'push' then
			state.stack[#state.stack + 1] = { state.sx, state.sy, state.tx, state.ty }
		elseif op == 'pop' then
			state.sx, state.sy, state.tx, state.ty = table.unpack(table.remove(state.stack))
		elseif op == 'tr' then
			state.tx, state.ty = state.tx + state.sx * cmd[2], state.ty + state.sy * cmd[3]
		elseif op == 'sc' then
			state.sx, state.sy = state.sx * cmd[2], state.sy * cmd[3]
		elseif op == 'call' then
			if rec.lists[cmd[2]] then
				flatten(rec.lists[cmd[2]], state, out)
			end
		end
	end
end

--------------------------------------------------------------------------------
-- Load the widget
--------------------------------------------------------------------------------

WG = {}
VFS = {
	Include = function(path) return dofile(INCLUDE .. path:match('include/(.+)$')) end,
	FileExists = function() return true end,
}
function table.mergeInPlace(target, data, deep)
	for key, value in pairs(data) do
		if type(value) == 'table' and type(target[key] or false) == 'table' then
			table.mergeInPlace(target[key], value, deep)
		else
			target[key] = value
		end
	end
	return target
end
widget = {}
dofile(WIDGET_DIR .. '/gui_time_weighted_team_stats.lua')

local function upvalue(fn, name)
	for i = 1, 255 do
		local n, v = debug.getupvalue(fn, i)
		if not n then return nil end
		if n == name then return v end
	end
end
local function layout() return upvalue(widget.DrawScreen, 'layout') end

--------------------------------------------------------------------------------
-- Shots
--------------------------------------------------------------------------------

local function advance(frames)
	for _ = 1, frames do
		gameFrame = gameFrame + 1
		widget:GameFrame(gameFrame)
		engineUpdate(gameFrame)
	end
end

-- Mouse positions are given in panel coordinates: pixels from the panel's top-left corner.
local function moveTo(px, py)
	mouse.px, mouse.py = px, py
	mouse.x, mouse.y = PANEL.x + px, VSY - (PANEL.y + py)
end
local function click()
	widget:MousePress(mouse.x, mouse.y, 1)
	widget:MouseRelease(mouse.x, mouse.y, 1)
end

local function rectJson(r)
	return string.format('[%.1f,%.1f,%.1f,%.1f]', r.x1, r.y1, r.x2, r.y2)
end

local shotFile
local function beginShot(name)
	shotFile = assert(io.open(BUILD .. '/shots/' .. name .. '.jsonl', 'wb'))
end

-- One trailer frame: the widget updates and draws, and the drawing is written out.
local function frame(extra)
	widget:Update()
	rec.buf = {}
	widget:DrawScreen()
	local out = {}
	local state = { sx = 1, sy = 1, tx = 0, ty = 0, stack = {} }
	flatten(rec.buf, state, out)
	if state.geometry then
		out[#out + 1] = '["g",[' .. table.concat(state.geometry, ',') .. ']]'
	end
	local L = layout()
	local meta = {
		string.format('"time":%.2f', gameFrame / 30),
		string.format('"mouse":[%.1f,%.1f]', (mouse.px or -999) + PANEL.x - REGION.x, (mouse.py or -999) + PANEL.y - REGION.y),
		string.format('"panel":[%d,%d,%d,%d]', PANEL.x - REGION.x, PANEL.y - REGION.y, L.width, L.height),
	}
	if L.graph then
		meta[#meta + 1] = '"graph":' .. rectJson(L.graph)
	end
	if extra then
		meta[#meta + 1] = extra -- more fields, already JSON
	end
	shotFile:write('{', table.concat(meta, ','), ',"b":[', table.concat(out, ','), ']}\n')
end

os.execute('mkdir "' .. (BUILD .. '/shots'):gsub('/', '\\') .. '" 2>nul')
widget:Initialize()

dofile(arg[3] or (arg[0]:gsub('director%.lua$', 'shots.lua')))({
	advance = advance, moveTo = moveTo, click = click, frame = frame, beginShot = beginShot,
	endShot = function() shotFile:close() end, layout = layout, upvalue = upvalue, widget = widget,
	config = config, mouse = mouse, PLAYERS = PLAYERS, PANEL = PANEL, REGION = REGION, FPS = FPS, GARY = GARY, LARRY = LARRY,
	gameFrame = function() return gameFrame end,
})
