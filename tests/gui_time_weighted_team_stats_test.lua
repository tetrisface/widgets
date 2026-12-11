-- Run with: lua tests/gui_time_weighted_team_stats_test.lua
-- luacheck: globals dofile print os next
-- Covers the pure parts of the Time Weighted Team Stats panel: stat and sort rules, the
-- dropdown options, layout and hit testing, and the graph's shapes.

local ROOT = 'BAR-Widgets/Widgets/community/gui_time_weighted_team_stats/include/'
local Controls = dofile(ROOT .. 'controls.lua')
local Layout = dofile(ROOT .. 'layout.lua')
local GraphModel = dofile(ROOT .. 'graph_model.lua')
local Theme = dofile(ROOT .. 'theme.lua')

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

section('dropdown options')
do
	eq(values(Controls.AggregationOptions(10, 8)), '1,2,4,8', 'window sizes leaving two windows, plus the current one')
	eq(values(Controls.AggregationOptions(6, 1)), '1,2', 'sizes leaving fewer than two windows are not offered')
	eq(values(Controls.AggregationOptions(0, 8)), '1,2,4,8', 'every size before the data is known')

	local state = { graphMode = 'absolute', graphDeflated = true, groupByAlly = false, selectedAllyTeam = nil, windowAggregation = 4 }
	local single = Controls.Dropdowns(state, { 0 }, 40)
	eq(#single, 5, 'no ally team dropdown with one ally team')
	local both = Controls.Dropdowns(state, { 1, 0 }, 40)
	eq(both[4].id, 'selectedAllyTeam', 'ally team dropdown with two ally teams')
	eq(values(both[4].options), 'false,0,1', 'all teams first, then ally teams in ID order')
	eq(both[4].selected, 1, 'no ally team selected means all teams')
	eq(both[1].options[both[1].selected].short, 'Abs', 'graph mode shows its current value')
	state.selectedAllyTeam = 1
	eq(Controls.Dropdowns(state, { 0, 1 }, 40)[4].selected, 3, 'a selected ally team is marked')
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
	eq(GraphModel.TrimTrailing(teams, 4), 3, 'a nearly empty last window is dropped')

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

if failures > 0 then
	print(string.format('%d failure(s)', failures))
	os.exit(1)
end
print('All time weighted team stats tests passed')
