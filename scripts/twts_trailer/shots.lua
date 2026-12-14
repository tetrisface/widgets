-- The trailer's shots of the widget: what the game and the mouse do, frame by frame. Each shot
-- becomes build/shots/<name>.jsonl. Times are in seconds from the shot's start, at 30 fps.
return function(d)
	local widget, FPS = d.widget, d.FPS

	local function smooth(u)
		u = math.max(0, math.min(1, u))
		return u * u * (3 - 2 * u)
	end

	-- The mouse along keys { time, x, y } in panel coordinates, easing between them.
	local function along(keys, t)
		if t <= keys[1][1] then return keys[1][2], keys[1][3] end
		for i = 2, #keys do
			local a, b = keys[i - 1], keys[i]
			if t <= b[1] then
				local u = smooth((t - a[1]) / (b[1] - a[1]))
				return a[2] + (b[2] - a[2]) * u, a[3] + (b[3] - a[3]) * u
			end
		end
		return keys[#keys][2], keys[#keys][3]
	end

	local function target(kind, field, value)
		for _, t in ipairs(d.layout().targets) do
			if t.kind == kind and (not field or t[field] == value) then
				return t, (t.x1 + t.x2) / 2, (t.y1 + t.y2) / 2
			end
		end
	end

	local function clickTarget(kind, field, value)
		local _, x, y = target(kind, field, value)
		d.moveTo(x, y)
		widget:Update()
		d.click()
		widget:Update()
	end

	-- The middle of a team's band at panel x, found by asking the widget what is hovered there.
	local function bandMiddle(teamID, x)
		local g = d.layout().graph
		local first, last
		for y = g.y2 - 2, g.y1 + 2, -3 do
			d.moveTo(x, y)
			widget:Update()
			local band = d.upvalue(widget.DrawScreen, 'graphHoverBand')
			local teams = d.upvalue(d.upvalue(widget.DrawScreen, 'GraphInfo'), 'graphTeamsInDrawOrder')
			if band and teams[band] and teams[band].teamID == teamID then
				first, last = first or y, y
			end
		end
		return first and (first + last) / 2
	end

	local OFF = { -600, -600 }

	----------------------------------------------------------------------------
	-- timelapse: a game from its first second to 28:00, slow at first
	----------------------------------------------------------------------------
	d.beginShot('timelapse')
	d.moveTo(OFF[1], OFF[2])
	local frames = 4 * FPS
	for k = 0, frames - 1 do
		local goal = math.floor(31 + (28 * 1800 - 31) * (k / (frames - 1)) ^ 1.7)
		d.advance(math.max(0, goal - d.gameFrame()))
		d.frame()
	end
	d.endShot()

	----------------------------------------------------------------------------
	-- live: on to 40:00, the live end bending as it goes
	----------------------------------------------------------------------------
	d.beginShot('live')
	for _ = 1, 4 * FPS do
		d.advance(180)
		d.frame()
	end
	d.endShot()

	----------------------------------------------------------------------------
	-- hover: along Gary's band, then over to Larry's
	----------------------------------------------------------------------------
	local g = d.layout().graph
	local garyY = bandMiddle(d.GARY, 300) or (g.y2 - 60)
	local garyY2 = bandMiddle(d.GARY, 520) or garyY
	local larryY = bandMiddle(d.LARRY, 1180) or (g.y2 - 200)
	local midY = (g.y1 + g.y2) / 2
	d.beginShot('hover')
	local hoverKeys = {
		{ 0, -80, g.y2 + 60 }, { 0.55, 300, garyY }, { 1.5, 520, garyY2 }, { 2.35, 1180, larryY },
		{ 3.0, 1120, larryY - 20 }, { 3.6, 900, midY - 120 }, { 4, 760, midY - 60 },
	}
	for k = 0, 4 * FPS - 1 do
		d.advance(1)
		d.moveTo(along(hoverKeys, k / FPS))
		d.frame()
	end
	d.endShot()

	----------------------------------------------------------------------------
	-- modes: the graph dropdown, clicking Absolute, Lines and Normalized on the beat
	----------------------------------------------------------------------------
	local _, dropX, dropY = target('drop', 'id', 'graphMode')
	d.moveTo(dropX, dropY)
	widget:Update()
	local items = d.upvalue(widget.DrawScreen, 'openMenu').items
	local function item(i) return (items[i].x1 + items[i].x2) / 2 - 40, (items[i].y1 + items[i].y2) / 2 end
	local ax, ay = item(2)
	local lx, ly = item(3)
	local nx, ny = item(1)
	d.moveTo(760, midY - 60)
	widget:Update()
	d.beginShot('modes')
	local modeKeys = {
		{ 0, 760, midY - 60 }, { 0.4, dropX, dropY }, { 0.85, ax, ay }, { 1.4, ax, ay }, { 1.85, lx, ly },
		{ 2.4, lx, ly }, { 2.85, nx, ny }, { 3.3, nx, ny }, { 3.8, 900, midY + 120 }, { 4, 940, midY + 140 },
	}
	for k = 0, 4 * FPS - 1 do
		d.advance(1)
		d.moveTo(along(modeKeys, k / FPS))
		if k == 1 * FPS or k == 2 * FPS or k == 3 * FPS then
			widget:Update()
			d.click()
		end
		d.frame()
	end
	d.endShot()

	----------------------------------------------------------------------------
	-- hero: the graph alone, for the outro
	----------------------------------------------------------------------------
	d.moveTo(OFF[1], OFF[2])
	d.beginShot('hero')
	for _ = 1, 3 do
		d.advance(1)
		d.frame()
	end
	d.endShot()

	----------------------------------------------------------------------------
	-- table: raw totals first, then the click on Time weighted
	----------------------------------------------------------------------------
	clickTarget('toggle', 'id', 'tableVisible')
	clickTarget('toggle', 'id', 'graphVisible')
	clickTarget('view', 'mode', 'raw')
	local PanelView = d.upvalue(widget.DrawScreen, 'PanelView')
	local function rowsJson()
		local parts = {}
		local rects = {}
		for _, t in ipairs(d.layout().targets) do
			if t.kind == 'row' then rects[#rects + 1] = t end
		end
		for i, row in ipairs(PanelView().rows) do
			local r = rects[i]
			if r and (row.team_id == d.GARY or row.team_id == d.LARRY) then
				parts[#parts + 1] = string.format('"%s":{"rank":%d,"rect":[%d,%d,%d,%d]}', row.team_id == d.GARY and 'gary' or 'larry', i, r.x1, r.y1, r.x2, r.y2)
			end
		end
		return '"rows":{' .. table.concat(parts, ',') .. '}'
	end
	local _, viewX, viewY = target('view', 'mode', 'time_weighted')
	local _, rawX, rawY = target('view', 'mode', 'raw')
	d.beginShot('table')
	local tableKeys = {
		{ 0, rawX, rawY }, { 0.7, 620, 330 }, { 1.9, 700, 300 }, { 2.75, viewX, viewY }, { 3.5, viewX, viewY },
		{ 4.4, 760, 420 }, { 6, 820, 520 },
	}
	for k = 0, 6 * FPS - 1 do
		d.advance(1)
		d.moveTo(along(tableKeys, k / FPS))
		if k == 3 * FPS then
			widget:Update()
			d.click()
		end
		d.frame(rowsJson())
	end
	d.endShot()
	print('shots written; game ended at frame', d.gameFrame())
end
