-- Run with: lua tests/gui_time_weighted_team_stats_test.lua
-- luacheck: globals dofile print os next
-- Covers the pure parts of the Time Weighted Team Stats panel: stat and sort rules, the
-- dropdown options, layout and hit testing, and the graph's shapes.

local ROOT = 'BAR-Widgets/Widgets/community/gui_time_weighted_team_stats/include/'
local Controls = dofile(ROOT .. 'controls.lua')
local Layout = dofile(ROOT .. 'layout.lua')
local GraphModel = dofile(ROOT .. 'graph_model.lua')
local Theme = dofile(ROOT .. 'theme.lua')
local StatsEngine = dofile(ROOT .. 'stats_engine.lua')
local Live = dofile(ROOT .. 'live.lua')

local failures = 0

local function check(ok, message)
	if not ok then
		failures = failures + 1
		print('    FAIL ' .. message)
	end
end

local function eq(actual, expected, message)
	check(actual == expected, string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)))
end

local function near(actual, expected, tolerance, message)
	check(math.abs(actual - expected) <= tolerance, string.format('%s: expected %s, got %s', message, tostring(expected), tostring(actual)))
end

local function section(name)
	print('  ' .. name)
end

local function values(options)
	local out = {}
	for i, option in ipairs(options) do
		out[i] = tostring(option.value)
	end
	return table.concat(out, ',')
end

print('Running time weighted team stats tests...')

section('stat selection cycles the sort')
do
	local function select(active, key, ascending, clicked)
		local a, k, asc = Controls.SelectStat(active, key, ascending, clicked)
		return a .. '/' .. tostring(k) .. '/' .. tostring(asc)
	end
	eq(select('metalProduced', 'metalProduced', false, 'damageDealt'), 'damageDealt/damageDealt/false', 'a new stat sorts descending by it')
	eq(select('damageDealt', 'damageDealt', false, 'damageDealt'), 'damageDealt/damageDealt/true', 'clicking it again sorts ascending')
	eq(select('damageDealt', 'damageDealt', true, 'damageDealt'), 'damageDealt/nil/false', 'a third click sorts by contribution index')
	eq(select('damageDealt', nil, false, 'damageDealt'), 'damageDealt/damageDealt/false', 'a fourth click sorts descending again')
	eq(select('damageDealt', 'damageDealt', false, 'dmgEff'), 'dmgEff/damageDealt/false', 'a graph-only stat keeps the table sort')
	eq(select('dmgEff', 'damageDealt', true, 'dmgEff'), 'dmgEff/damageDealt/true', 'clicking a graph-only stat again changes nothing')
end

section('ratio stats only in the Lines graph')
do
	local tabs = { { key = 'damageDealt' }, { key = 'dmgEff' } }
	local function keys(list)
		local out = {}
		for i, tab in ipairs(list) do
			out[i] = tab.key
		end
		return table.concat(out, ',')
	end
	eq(keys(Controls.StatTabs(tabs, 'normalized')), 'damageDealt', 'a stacked graph drops the ratio stat')
	eq(keys(Controls.StatTabs(tabs, 'overlay')), 'damageDealt,dmgEff', 'the Lines graph offers it')
	eq(Controls.StatForMode('dmgEff', 'absolute'), 'damageDealt', 'a stacked graph shows damage dealt in its place')
	eq(Controls.StatForMode('dmgEff', 'overlay'), 'dmgEff', 'the Lines graph keeps it')
	eq(Controls.StatForMode('metalProduced', 'normalized'), 'metalProduced', 'other stats stay in every mode')
end

section('dropdown options')
do
	eq(values(Controls.AggregationOptions(10, 8)), '1,2,8', 'window sizes with four complete windows, plus the current one')
	eq(values(Controls.AggregationOptions(12, 1)), '1,2', 'sizes with fewer windows are not offered')
	eq(values(Controls.AggregationOptions(0, 8)), '1,2,4,8', 'every size before the data is known')

	local steps = {}
	for _, raw in ipairs({ 0, 7, 8, 16, 31, 32 }) do
		steps[#steps + 1] = Controls.Aggregation(raw, 8)
	end
	eq(table.concat(steps, ','), '1,1,2,4,4,8', 'the window size steps up to the chosen one as windows complete')
	eq(Controls.Aggregation(100, 2), 2, 'never past the chosen window size')

	local state = { graphMode = 'absolute', graphDeflated = true, groupByAlly = false, selectedAllyTeam = nil, windowAggregation = 4 }
	local single = Controls.Dropdowns(state, { 0 }, 40)
	eq(#single, 6, 'no ally team dropdown with one ally team')
	local both = Controls.Dropdowns(state, { 1, 0 }, 40)
	eq(both[5].id, 'selectedAllyTeam', 'ally team dropdown with two ally teams')
	eq(values(both[5].options), 'false,0,1', 'all teams first, then ally teams in ID order')
	eq(both[5].selected, 1, 'no ally team selected means all teams')
	eq(both[1].options[both[1].selected].short, 'Abs', 'graph mode shows its current value')
	state.selectedAllyTeam = 1
	eq(Controls.Dropdowns(state, { 0, 1 }, 40)[5].selected, 3, 'a selected ally team is marked')

	local function side(allyID, gadgetAI) return { allyID = allyID, gadgetAI = gadgetAI } end
	eq(Controls.DefaultAllyTeam({ side(0, false), side(1, true) }), 0, 'against a gadget AI, the players are shown')
	eq(Controls.DefaultAllyTeam({ side(0, true), side(1, false) }), 1, 'whichever ally team the players are')
	eq(Controls.DefaultAllyTeam({ side(0, false), side(1, false) }), nil, 'a game between players shows all')
	eq(Controls.DefaultAllyTeam({ side(0, false), side(1, false), side(2, true) }), nil, 'with a third side, all')
	eq(Controls.DefaultAllyTeam({ side(0, true), side(1, true) }), nil, 'gadget AIs against each other, all')
end

-- Text measures as 6 px per character at size 10.
local function measure(_, text, size)
	return #text * size * 0.6
end

local function spec(overrides)
	local dropdowns = Controls.Dropdowns({ graphMode = 'normalized', graphDeflated = true, groupByAlly = true, windowAggregation = 8 }, { 0, 1 }, 64)
	local columns = {}
	for _, key in ipairs({ 'a', 'b', 'c', 'd', 'e', 'f', 'g' }) do
		columns[#columns + 1] = { key = key, label = key:upper() }
	end
	columns[#columns + 1] = { key = 'eff', label = 'Eff', fixed = 'effW', info = 'eff' }
	columns[#columns + 1] = { key = 'res', label = 'Res', fixed = 'resW', info = 'res' }
	local s = {
		width = 476, heightRequest = 600, scale = 1, fontScales = { header = 1, graph = 1, table = 1 },
		hasData = true, graphVisible = true, tableVisible = true,
		dropdowns = dropdowns,
		tabs = { { key = 'a', label = 'A' }, { key = 'b', label = 'B' }, { key = 'dmgEff', label = 'DmgEff' } },
		views = { { mode = 'raw', label = 'Raw' }, { mode = 'share', label = 'Share' } },
		columns = columns,
		groupSizes = { 8, 8 },
	}
	for k, v in pairs(overrides or {}) do
		s[k] = v
	end
	return s
end

section('panel height')
do
	local L = Layout.Compute(spec(), Theme.size, measure)
	eq(L.height, 600, 'with the graph shown, the panel keeps the requested height')
	eq(L.rows[#L.rows].y2, L.height, 'the last row is the bottom edge')
	local short = Layout.Compute(spec({ heightRequest = 100 }), Theme.size, measure)
	eq(short.graph.y2 - short.graph.y1, Theme.size.graphMinH, 'the graph never shrinks below its minimum')
	local wrapped = Layout.Compute(spec({ graphVisible = false, heightRequest = 900 }), Theme.size, measure)
	eq(wrapped.graph, nil, 'no graph when hidden')
	eq(wrapped.height, wrapped.rows[#wrapped.rows].y2, 'without the graph, the panel wraps the table')
	check(wrapped.height < 900, 'without the graph, the requested height is ignored')
	local empty = Layout.Compute(spec({ hasData = false }), Theme.size, measure)
	eq(empty.height, empty.empty.y2, 'before data, the panel is the header and the note')
	eq(#empty.rows, 0, 'before data, no rows')
end

section('hit testing')
do
	local L = Layout.Compute(spec(), Theme.size, measure)
	local tab = L.tabs.items[2]
	local hit = Layout.Hit(L, (tab.x1 + tab.x2) / 2, (tab.y1 + tab.y2) / 2)
	eq(hit.kind .. ':' .. hit.key, 'stat:b', 'a tab selects its stat')
	local cell = L.theadCells[3]
	hit = Layout.Hit(L, cell.x2 - 2, (cell.y1 + cell.y2) / 2)
	eq(hit.kind .. ':' .. hit.key, 'stat:c', 'a column header selects its stat')
	hit = Layout.Hit(L, L.theadCells[8].x1 + 2, L.theadCells[8].y1 + 2)
	eq(hit.kind, 'info', 'the efficiency headers only explain themselves')
	hit = Layout.Hit(L, L.width - 2, L.height - 2)
	eq(hit.kind, 'grip', 'the grip wins over the last row under it')
	hit = Layout.Hit(L, 60, (L.rows[3].y1 + L.rows[3].y2) / 2)
	eq(hit.kind .. ':' .. hit.index, 'row:3', 'a row')
	hit = Layout.Hit(L, L.drops[1].x1 - 4, 4)
	eq(hit.kind, 'move', 'the free header moves the panel')
	eq(Layout.Hit(L, L.width + 1, 10), nil, 'outside the panel')
	local drop = L.drops[1]
	hit = Layout.Hit(L, (drop.x1 + drop.x2) / 2, (drop.y1 + drop.y2) / 2)
	eq(hit.kind .. ':' .. hit.id, 'drop:graphMode', 'a dropdown button')
end

section('a table too tall for the screen scrolls')
do
	-- 80 players, with the screen's bottom edge 600 px under the panel's top.
	local huge = { groupSizes = { 40, 40 }, maxBottom = 600 }
	local L = Layout.Compute(spec(huge), Theme.size, measure)
	eq(L.height, 600, 'the panel ends at the screen\'s bottom edge')
	eq(L.graph.y2 - L.graph.y1, Theme.size.graphMinH, 'the graph gives way first')
	eq(L.rows[1].index, 1, 'the list starts at its top')
	check(#L.rows < 80, 'only the rows that show are placed')

	local fits = Layout.Compute(spec({ maxBottom = 500 }), Theme.size, measure)
	eq(fits.height, 500, 'a table that fits above the edge only shortens the graph')
	eq(#fits.rows, 16, 'and shows every row')
	eq(fits.scrollbar, nil, 'without a scrollbar')

	local low = Layout.Compute(spec({ groupSizes = { 40, 40 }, maxBottom = 100 }), Theme.size, measure)
	check(low.body.y2 - low.body.y1 >= 3 * Theme.size.rowH, 'a panel too low for its table still shows three rows')

	local bar = L.scrollbar
	eq(Layout.Hit(L, L.width - 2, bar.y1 + 2), bar, 'the scrollbar takes the cursor along the right edge')
	eq(Layout.Hit(L, L.width - 2, L.height - 2).kind, 'grip', 'but leaves the corner to the grip')

	Layout.Scroll(L, math.huge)
	local last = L.rows[#L.rows]
	eq(last.index, 80, 'scrolled to its end, the list shows its last row')
	eq(last.y2, L.height, 'on the panel\'s bottom edge')
	eq(bar.thumbY2, bar.y2, 'with the thumb at the end of its way')
	Layout.Scroll(L, -50)
	eq(L.rows[1].index .. ':' .. L.rows[1].y1, '1:' .. L.body.y1, 'and never scrolls past its top')

	Layout.Scroll(L, Layout.ThumbScroll(L, bar.y2 - (bar.thumbY2 - bar.thumbY1)))
	eq(L.rows[#L.rows].index, 80, 'the thumb dragged to the end of its way shows the last row')
	eq(Layout.ThumbScroll(L, bar.y1), 0, 'and at its start, the first')

	Layout.Scroll(L, 9) -- half a row
	eq(Layout.Hit(L, 20, L.body.y1 - 2).kind, 'panel', 'a row takes no cursor where the table\'s head covers it')
	eq(Layout.Hit(L, 20, L.body.y1 + 2).index, 1, 'only where it shows')

	huge.scroll = 200
	eq(Layout.Compute(spec(huge), Theme.size, measure).body.scroll, 200, 'a new layout keeps the scroll')
	eq(Layout.Compute(spec({ maxBottom = 600, scroll = 200 }), Theme.size, measure).body.scroll, 0, 'as far as the list still reaches')
end

section('dropdown menus')
do
	local L = Layout.Compute(spec(), Theme.size, measure)
	local last = L.drops[#L.drops]
	local M = Layout.Menu(L, last, spec().dropdowns[#L.drops], Theme.size, measure, 2000)
	check(M.x2 <= L.width, 'the last menu stays inside the panel')
	eq(M.x2, last.x2, 'it right-aligns with its button')
	check(M.y1 > last.y2, 'it opens below its button')
	check(Layout.MenuHolds(M, M.x1 + 1, (last.y2 + M.y1) / 2), 'the gap to the menu keeps it open, across its whole width')
	check(not Layout.MenuHolds(M, M.x1 - 5, M.y1 + 5), 'leaving the menu closes it')
	local item = M.items[2]
	eq(Layout.MenuItem(M, item.x1 + 2, item.y1 + 2), item, 'an option under the cursor')
	local flipped = Layout.Menu(L, last, spec().dropdowns[#L.drops], Theme.size, measure, last.y2 + 20)
	check(flipped.y2 < last.y1, 'without room below, the menu opens above')
end

section('narrow header')
do
	eq(Layout.Compute(spec({ width = 900 }), Theme.size, measure).title.text, 'Time Weighted Team Stats', 'the full title when there is room')
	eq(Layout.Compute(spec(), Theme.size, measure).title.text, 'TWTS', 'the short title when the controls leave little room')
	eq(Layout.Compute(spec({ width = 120 }), Theme.size, measure).title.text, nil, 'no title without room')

	local wide = Layout.Compute(spec(), Theme.size, measure)
	eq(#wide.drops, #spec().dropdowns, 'dropdowns sit in the header when they fit')
	eq(wide.settings, nil, 'no settings button when they fit')
	local narrow = Layout.Compute(spec({ width = 240 }), Theme.size, measure)
	eq(#narrow.drops, 0, 'dropdowns that do not fit fold away')
	local b = narrow.settings
	check(b ~= nil and b.x1 >= 0, 'into a settings button inside the panel')
	local hit = Layout.Hit(narrow, (b.x1 + b.x2) / 2, (b.y1 + b.y2) / 2)
	eq(hit.kind .. ':' .. hit.index, 'drop:settings', 'the settings button opens like a dropdown')

	local dropdowns = spec().dropdowns
	local M = Layout.Settings(narrow, b, dropdowns, Theme.size, measure, 2000)
	local options, selected, inside = 0, {}, true
	for _, d in ipairs(dropdowns) do
		options = options + #d.options
	end
	for _, chip in ipairs(M.items) do
		inside = inside and chip.x1 >= M.x1 and chip.x2 <= M.x2 and chip.y1 >= M.y1 and chip.y2 <= M.y2
		if chip.selected then
			selected[chip.dropdownId] = (selected[chip.dropdownId] or 0) + 1
		end
	end
	eq(#M.items, options, 'every option of every dropdown is a chip')
	check(inside, 'chips stay inside the menu')
	for _, d in ipairs(dropdowns) do
		eq(selected[d.id], 1, d.id .. ' marks its one current option')
	end
	check(Layout.MenuHolds(M, M.x1 + 1, (b.y2 + M.y1) / 2), 'the gap to the settings menu keeps it open')
	check(M.x1 < 0, 'the settings menu is wider than the narrow panel')
	eq(Layout.Settings(narrow, b, dropdowns, Theme.size, measure, 2000, -10).x1, -10, 'but stays on screen at its left edge')

	local allyIDs = {}
	for i = 1, 12 do
		allyIDs[i] = i - 1
	end
	local many = Layout.Settings(narrow, b, Controls.Dropdowns({ graphMode = 'normalized', graphDeflated = true, groupByAlly = true, windowAggregation = 8, curveSmoothing = 1 }, allyIDs, 64), Theme.size, measure, 2000)
	local allyLines, allyBottom, nextTop = {}, 0, math.huge
	for _, chip in ipairs(many.items) do
		if chip.dropdownId == 'selectedAllyTeam' then
			allyLines[chip.y1] = true
			allyBottom = math.max(allyBottom, chip.y2)
		elseif chip.dropdownId == 'windowAggregation' then
			nextTop = math.min(nextTop, chip.y1)
		end
	end
	check(next(allyLines, next(allyLines)) ~= nil, 'many ally teams wrap onto more lines')
	check(nextTop >= allyBottom, 'the next row starts below the wrapped chips')
end

section('graph shapes')
do
	local teams = {
		{ data = { 1, 2, 3, 0.1 }, rawData = { 10, 20, 30, 1 } },
		{ data = { 3, 2, 1, 0.1 }, rawData = { 30, 20, 10, 1 } },
	}

	local shape = GraphModel.Build(teams, 3, 'normalized', true, 4)
	eq(shape.samples, 9, 'four samples per window gap')
	local top = shape.bands[2].up
	local inverted, overTop = false, false
	for i = 1, shape.samples do
		near(top[i], 1, 1e-9, 'normalized stacks fill the graph at sample ' .. i)
		inverted = inverted or shape.bands[2].lo[i] > top[i]
	end
	check(not inverted, 'bands never invert')
	near(shape.bands[1].up[1], 0.25, 1e-9, 'normalized uses raw values: 10 of 40')

	local smooth = GraphModel.Smooth({ 0, 1, 0, 1 }, 4, 3)
	near(smooth[4], 1, 1e-9, 'the curve passes through each window')
	near(smooth[7], 0, 1e-9, 'the curve passes through each window')

	local spiky = GraphModel.Build({ { data = { 0, 0, 1, 0, 0 } }, { data = { 1, 1, 0, 1, 1 } } }, 5, 'absolute', false, 6)
	for i = 1, spiky.samples do
		overTop = overTop or spiky.bands[2].up[i] > 1 + 1e-9
		inverted = inverted or spiky.bands[1].up[i] < spiky.bands[1].lo[i]
	end
	check(not overTop, 'smoothing overshoot never leaves the graph')
	check(not inverted, 'smoothing overshoot never inverts a band')

	eq(GraphModel.Build(teams, 3, 'normalized', true, 4, 0).samples, 3, 'sharp curves are straight lines between windows')
	local five = {
		{ data = { 1, 9, 1, 1, 1 }, rawData = { 1, 9, 1, 1, 1 } },
		{ data = { 3, 1, 2, 5, 1 }, rawData = { 3, 1, 2, 5, 1 } },
	}
	for level = 0, 3 do
		local stacked = GraphModel.Build(five, 5, 'normalized', true, 4, level)
		local full = true
		for i = 1, stacked.samples do
			full = full and math.abs(stacked.bands[2].up[i] - 1) < 1e-9
		end
		check(full, 'normalized stacks fill the graph at every sample with smoothing ' .. level)
	end
	local spike = { { data = { 0, 0, 1, 0, 0 } } }
	local curved = GraphModel.Build(spike, 5, 'overlay', false, 1, 1).bands[1].up[3]
	local smoother = GraphModel.Build(spike, 5, 'overlay', false, 1, 3).bands[1].up[3]
	check(smoother < curved, 'more smoothing lowers a one-window spike')

	local absolute, maxVal = GraphModel.Heights(teams, 3, 'absolute', true)
	eq(maxVal, 40, 'time weighted absolute height is the raw total')
	near(absolute[1][1] + absolute[2][1], 1, 1e-9, 'the tallest window reaches the top')
end

section('graph live end')
do
	local function teamsEndingAt(last)
		return {
			{ data = { 1, 3, 2, 5, 4, 2, last }, rawData = { 1, 3, 2, 5, 4, 2, last } },
			{ data = { 2, 1, 4, 1, 3, 5, 2 }, rawData = { 2, 1, 4, 1, 3, 5, 2 } },
		}
	end
	for _, mode in ipairs({ 'normalized', 'absolute', 'overlay' }) do
		for smoothing = 0, 3 do
			local wc, top = 7, 20
			local start = GraphModel.TailStart(wc, smoothing)
			local before = GraphModel.Build(teamsEndingAt(1), wc, mode, false, 4, smoothing, 1, top)
			local after = GraphModel.Build(teamsEndingAt(9), wc, mode, false, 4, smoothing, 1, top)
			local tail = GraphModel.Build(teamsEndingAt(9), wc, mode, false, 4, smoothing, start, top)
			local steady, matches = true, true
			for t = 1, 2 do
				for i = 1, tail.firstSample do
					steady = steady and before.bands[t].up[i] == after.bands[t].up[i]
				end
				for i = 1, tail.samples do
					matches = matches and math.abs(tail.bands[t].up[i] - after.bands[t].up[tail.firstSample + i - 1]) < 1e-12
				end
			end
			local label = mode .. ', smoothing ' .. smoothing
			check(steady, label .. ': the live point leaves the graph before its end alone')
			check(matches, label .. ': the live end matches a full build')
		end
	end
end

section('graph hover')
do
	-- Two players swap shares: 20/80 in the first window, 80/20 in the second.
	local swap = {
		{ data = { 2, 8 }, rawData = { 2, 8 } },
		{ data = { 8, 2 }, rawData = { 8, 2 } },
	}
	local sharp = GraphModel.Build(swap, 2, 'normalized', false, 4, 0)
	-- At 0.4 of the gap the drawn edge has climbed from 0.2 to 0.44, so 0.4 is still player 1.
	local s = GraphModel.SampleAt(sharp, 0.4)
	eq(GraphModel.BandAt(sharp, sharp, s, 0.4, false, 0), 1, 'the band under the pointer follows the drawn edge between windows')
	eq(GraphModel.BandAt(sharp, sharp, s, 0.5, false, 0), 2, 'above the edge is the band stacked on it')
	local lo, up = GraphModel.EdgesAt(sharp, sharp, GraphModel.SampleAt(sharp, 1), 2, 2)
	near(up - lo, 0.2, 1e-9, "a band's share is its thickness")

	local absolute = GraphModel.Build(swap, 2, 'absolute', false, 4, 0, 1, 20)
	eq(GraphModel.BandAt(absolute, absolute, 1, 0.9, false, 0), nil, 'above an absolute stack is no band')
	local lines = GraphModel.Build(swap, 2, 'overlay', false, 4, 0, 1, 10)
	eq(GraphModel.BandAt(lines, lines, 1, 0.75, true, 0.1), 2, 'overlay picks the nearest line')
	eq(GraphModel.BandAt(lines, lines, 1, 0.5, true, 0.1), nil, 'overlay picks no line out of reach')

	-- The live point sits half a gap past the last full window.
	local three = {
		{ data = { 1, 1, 1 }, rawData = { 1, 1, 1 } },
		{ data = { 1, 1, 9 }, rawData = { 1, 1, 9 } },
	}
	local body = GraphModel.Build({ three[1], { data = { 1, 1, 1 }, rawData = { 1, 1, 1 } } }, 3, 'normalized', false, 4, 0, 1, nil, 0.5)
	local tail = GraphModel.Build(three, 3, 'normalized', false, 4, 0, GraphModel.TailStart(3, 0), nil, 0.5)
	eq(GraphModel.SampleAt(tail, 1.25), 2.5, 'the last gap is shortened to its elapsed share')
	eq(GraphModel.SampleAt(tail, 1.5), 3, 'now is the last sample')
	near(select(2, GraphModel.EdgesAt(body, tail, 3, 1, 1)), 0.1, 1e-9, 'the live end replaces the samples it rebuilt')
	near(select(2, GraphModel.EdgesAt(body, tail, 1, 1, 1)), 0.5, 1e-9, 'the body holds the samples before the live end')
	lo, up = GraphModel.EdgesAt(body, tail, 3, 1, 2)
	near(up - lo, 1, 1e-9, 'a group of bands spans from its first bottom to its last top')
end

section('running totals')
do
	local keys = StatsEngine.STAT_KEYS
	-- Inflating windows with a quiet one: team 1 leads early, team 2 late.
	local raw = { [1] = { 8, 30, 0, 100, 50 }, [2] = { 2, 30, 0, 300, 950 } }
	local function firstWindows(count)
		local all = {}
		for teamID, series in pairs(raw) do
			all[teamID] = {}
			for w = 1, count do
				local delta = {}
				for _, key in ipairs(keys) do
					delta[key] = series[w]
				end
				all[teamID][w] = delta
			end
		end
		return all
	end
	local _, _, _, pwRaw = StatsEngine.ComputeWeightedStats(firstWindows(5), 'laplace')

	local plain = StatsEngine.RunningTotals(pwRaw, { 1, 2 }, 'metalProduced', 5, false)
	for w, total in ipairs({ 8, 38, 38, 138, 188 }) do
		near(plain[1][w], total, 1e-9, 'raw: every window so far, after window ' .. w)
	end

	local weighted = StatsEngine.RunningTotals(pwRaw, { 1, 2 }, 'metalProduced', 5, true)
	for w = 1, 5 do
		local _, shown = StatsEngine.ComputeWeightedStats(firstWindows(w), 'laplace')
		near(weighted[1][w], shown[1].metalProduced, 1e-9, 'time weighted: what the table showed after window ' .. w)
		near(weighted[1][w] + weighted[2][w], plain[1][w] + plain[2][w], 1e-9, 'the group still adds up to its raw total after window ' .. w)
	end
	eq(#StatsEngine.RunningTotals(pwRaw, { 1, 2 }, 'metalProduced', 0, true)[1], 0, 'nothing before the first complete window')
end

section('live window')
do
	local keys = StatsEngine.STAT_KEYS
	local teamIDs = { 1, 2, 3 }
	-- Every window totals 100 in every stat, so one more window leaves the smoothing prior and
	-- the time weighting scale as they are.
	local function value(teamID, w)
		local wobble = 3 * (w % 2)
		return ({ 10 + w, 20 + wobble, 70 - w - wobble })[teamID]
	end
	local function windows(count)
		local all = {}
		for _, teamID in ipairs(teamIDs) do
			all[teamID] = {}
			for w = 1, count do
				local delta = {}
				for _, key in ipairs(keys) do
					delta[key] = value(teamID, w)
				end
				all[teamID][w] = delta
			end
		end
		return all
	end
	local function perTeam()
		local out = {}
		for _, teamID in ipairs(teamIDs) do
			out[teamID] = {}
		end
		return out
	end

	local W = 4
	local shares0, _, pwShares, pwRaw, pwDeflated = StatsEngine.ComputeWeightedStats(windows(W), 'laplace')
	local fullShares, fullDeflated, fullPwShares, _, fullPwDeflated = StatsEngine.ComputeWeightedStats(windows(W + 1), 'laplace')
	local frozen = Live.Freeze(pwRaw, pwShares, teamIDs, keys, W)
	local upcoming = perTeam()
	for _, teamID in ipairs(teamIDs) do
		for _, key in ipairs(keys) do
			upcoming[teamID][key] = value(teamID, W + 1)
		end
	end

	local shares, deflated = perTeam(), perTeam()
	Live.Totals(frozen, upcoming, 1, shares, deflated)
	local sameShares, sameDeflated = true, true
	for _, teamID in ipairs(teamIDs) do
		sameShares = sameShares and math.abs(shares[teamID].metalProduced - fullShares[teamID].metalProduced) < 1e-12
		sameDeflated = sameDeflated and math.abs(deflated[teamID].metalProduced - fullDeflated[teamID].metalProduced) < 1e-9
	end
	check(sameShares, 'a finished window counts as one more window: shares')
	check(sameDeflated, 'a finished window counts as one more window: time weighted totals')
	Live.Totals(frozen, upcoming, 0, shares, deflated)
	near(shares[2].damageDealt, shares0[2].damageDealt, 1e-12, 'a window just begun adds nothing yet')

	Live.Point(frozen, upcoming, W + 1, pwRaw, pwShares, pwDeflated)
	near(pwShares[2].energyUsed[W + 1], fullPwShares[2].energyUsed[W + 1], 1e-12, 'the live point has the share a finished window would')
	near(pwDeflated[2].energyUsed[W + 1], fullPwDeflated[2].energyUsed[W + 1], 1e-9, 'and its time weighted value')

	local snapshots = { { frame = 0, metalProduced = 0 }, { frame = 450, metalProduced = 90 }, { frame = 900, metalProduced = 100 } }
	near(Live.CumulativeAt(snapshots, 675, { 'metalProduced' }, {}).metalProduced, 95, 1e-12, 'between snapshots, the running total is interpolated')
	near(Live.CumulativeAt(snapshots, -30, { 'metalProduced' }, {}).metalProduced, 0, 1e-12, 'before the first snapshot, it is the first')
end

if failures > 0 then
	print(string.format('%d failure(s)', failures))
	os.exit(1)
end
print('All time weighted team stats tests passed')
