-- luacheck: globals pcall coroutine BAR
-- luacheck: no self
function widget:GetInfo()
	return {
		name = 'Eco Build Orders',
		desc = 'A button beside the top bar opens the build order that makes your economy grow fastest: per builder, what to build next and when. Searched from the live unit defs, your stock and the metal spots near you, so tweak mods count. It gives no orders.',
		author = 'tetrisface',
		date = '2026',
		license = 'GNU GPL, v2 or later',
		layer = -1000, -- the open plan draws over the panels below the top bar
		enabled = true,
	}
end

-- The widget wires the modules to the game. include/: catalog (which units make an economy),
-- economy (one played forward in time), policy (the rule of thumb), planner (the search), world
-- (the state read from the game) and panel (button and plan).
-- include() hands the module this widget's environment; BAR's sandbox runs a VFS.Include without
-- one in an empty environment.
local INCLUDE = 'Widgets/gui_eco_build_orders/include/'
local Catalog = include(INCLUDE .. 'catalog.lua')
local Economy = include(INCLUDE .. 'economy.lua')
local Planner = include(INCLUDE .. 'planner.lua')
local World = include(INCLUDE .. 'world.lua')
local Panel = include(INCLUDE .. 'panel.lua')

local spGetMouseState = Spring.GetMouseState
local glCallList, glCreateList, glDeleteList = gl.CallList, gl.CreateList, gl.DeleteList
-- The game's own clock: os.clock counts the processor time of every thread on some systems.
local spGetTimer, spDiffTimers = Spring.GetTimer, Spring.DiffTimers

local NAME = 'eco_build_orders'
local LABEL = 'Eco order'
local LABEL_HEIGHT = 0.36 -- of the button's height
local CONVERTER_PANEL_WIDTH = 72 -- gui_converter_usage.lua, which takes the start of the free area
local PLACE_SECONDS = 0.5 -- how often the button checks whether the top bar moved
local REST_SECONDS = 20 -- once the game runs: from the end of a search to the next one, on the game as it then is
local WINDOW_SECONDS = 120 -- once the game runs, only the orders this far ahead are searched
local MAX_WALKS = 6
local KICKS = 40 -- before the start, when the walks have found their plan and there is time left
-- Plays one walk may take. The first orders are tried first, so a walk cut short leaves the far
-- end of the plan to the rule of thumb; the next search, later in the game, reaches further.
local PLAYS_BEFORE_START, PLAYS = 4000, 800
-- Seconds of search per screen frame: before the start nothing else needs the time.
local BUDGET_BEFORE_START, BUDGET = 0.004, 0.0005

local chosen = { minutes = 5 }
local OPTIONS = {
	{ id = 'minutes', choices = { { value = 5, label = '5 min' }, { value = 10, label = '10 min' }, { value = 15, label = '15 min' } } },
}
local OPTION_HINT = 'How far ahead the plan looks. It is made for the most metal by then:\nwhat is made on the way, and the income at the end.'

local font
local viewX, viewY = 0, 0
local button -- Panel.button result, nil without a top bar
local isOpen = false
local layout
local rows, note = {}, ''
local empty = '' -- shown in place of the rows while there are none
local SEARCHING = 'Searching for the best order ...'
local stale = true -- the open plan has to be laid out and drawn again
local lists = {} -- display lists: button, buttonBlur, panel
local sincePlaced = PLACE_SECONDS
local catalogs = {} -- by the def ids they start from
local walkable = {} -- the ground a builder walks to, by flood level and start square (World.start's cache)
local replays -- what players reached in this setup by minute; false when not known
local search -- { routine, start = World.start result, started = the game ran, ended = timer, plan = the best so far }
local sliceStart, sliceSeconds = spGetTimer(), 0

local function replaceList(key, draw, ...)
	if lists[key] then
		glDeleteList(lists[key])
	end
	lists[key] = glCreateList(draw, ...)
end

--------------------------------------------------------------------------------
-- The plan
--------------------------------------------------------------------------------

local function averageWind()
	local ok, wind = pcall(function()
		return VFS.Include('common/wind_functions.lua', widget).getAverageWind()
	end)
	return ok and tonumber(wind) or (Game.windMin + Game.windMax) / 2
end

-- One catalog per set of builders: the engine makes new tables at each read of a unit def's build
-- options and custom params.
local function catalogFor(roots)
	table.sort(roots)
	local key = table.concat(roots, ',')
	if not catalogs[key] then
		catalogs[key] = Catalog.new(UnitDefs, { wind = averageWind(), tidal = Game.tidal, hasWater = false }, roots)
	end
	return catalogs[key]
end

-- Elmos from the start within which the game's quick start builds at once.
local function quickRange()
	local options = Spring.GetModOptions()
	local override = options.enable_quickstart_overrides and tonumber(options.override_quick_start_range) or 0
	if override > 0 then
		return math.max(override, 200)
	end
	local ok, config = pcall(VFS.Include, 'luarules/configs/quick_start_build_defs.lua', widget)
	local amount = ok and config and config.amountConfig and config.amountConfig[options.quick_start_amount or 'normal']
	return amount and amount.range or 435
end

local function readStart()
	local finder = WG['resource_spot_finder'] or {}
	return World.start({
		spring = Spring, unitDefs = UnitDefs, unitDefNames = UnitDefNames,
		metalSpots = finder.metalSpotsList, geoSpots = finder.geoSpotsList,
		modOptions = Spring.GetModOptions(), isPvE = BAR.Utilities.Gametype.IsPvE(),
		mapSize = { x = Game.mapSizeX, z = Game.mapSizeZ }, horizon = chosen.minutes * 60,
		guardCommand = CMD.GUARD, quickRange = quickRange(), cache = walkable,
	}, catalogFor)
end

-- The builders of a played plan by key, for the rows: those that stand and those the plan makes.
local function buildersOf(economy)
	local builders, counts = {}, {}
	for _, builder in ipairs(economy.builders) do
		counts[builder.def] = (counts[builder.def] or 0) + 1
	end
	for _, builder in ipairs(economy.builders) do
		local option = economy.catalog.options[builder.def]
		local number = counts[builder.def] > 1 and ' ' .. builder.key:match('#(%d+)$') or ''
		builders[builder.key] = { def = builder.def, label = option.label .. number }
	end
	return builders
end

-- What players reached in past games like this one, when scripts/eco_replay_stats.py has been run.
local function replayNote()
	if replays == nil then
		local ok, setups = pcall(include, 'Widgets/gui_eco_build_orders/data/replays.lua')
		replays = ok and setups and setups[World.setupKey(Game.mapName, Spring.GetModOptions())] or false
	end
	local reached = replays and replays[chosen.minutes]
	return reached and string.format('   replays: top %.0f, median %.0f of %d', reached.top, reached.median, reached.teams) or ''
end

local function show(shown, plan)
	shown.plan = plan
	rows = Panel.rows(Planner.steps(plan), buildersOf(plan.economy))
	note = string.format('%.1f metal /s at %s', plan.income, Panel.time(plan.economy.time)) .. replayNote()
	stale = true
end

-- Orders the last plan gave after `time`, as the queues a new search starts from.
local function remaining(plan, time)
	local queues = {}
	for _, entry in ipairs(plan and plan.log or {}) do
		if entry.time > time then
			queues[entry.builder] = queues[entry.builder] or {}
			table.insert(queues[entry.builder], entry.token)
		end
	end
	return queues
end

local function pause()
	if spDiffTimers(spGetTimer(), sliceStart) >= sliceSeconds then
		coroutine.yield()
	end
end

-- What a plan made before the start depends on.
local function startKey()
	local teamID = Spring.GetMyTeamID()
	local x, _, z = Spring.GetTeamStartPosition(teamID)
	return table.concat({ tostring(Spring.GetTeamRulesParam(teamID, 'startUnit')), tostring(x), tostring(z) }, ' ')
end

-- A search from the game as it is now. It shows each walk's plan as soon as it is better.
local function beginSearch()
	local start = readStart()
	local last = search and search.plan
	local started = Spring.GetGameFrame() > 0
	search = { start = start, started = started, ended = spGetTimer(), minutes = chosen.minutes, key = startKey() }
	if not start then
		rows, note, empty, stale = {}, '', 'Choose a start position', true
		return
	end
	local economy = Economy.new(start.catalog, start)
	local settings = { horizon = chosen.minutes * 60, window = started and WINDOW_SECONDS or nil, plays = started and PLAYS or PLAYS_BEFORE_START, pause = pause }
	local queues = remaining(last, start.time)
	local this = search
	search.routine = coroutine.create(function()
		-- A plan to show at once: the last one as far as it still holds, then the rule of thumb.
		-- In a game with many builders the first walk takes a while.
		show(this, Planner.walk(economy, queues, { horizon = settings.horizon, plays = 0, pause = pause }))
		local best
		for _ = 1, MAX_WALKS do
			local plan = Planner.walk(economy, best and best.queues or queues, settings)
			if best and plan.score <= best.score then
				break
			end
			best = plan
			show(this, plan)
		end
		for kick = 1, started and 0 or KICKS do
			settings.kick = kick
			local plan = Planner.kick(economy, best, settings)
			if plan ~= best then
				best = plan
				show(this, plan)
			end
		end
	end)
end

-- Once the game runs a search starts again, from the game as it then is, a while after the last
-- one ended. Before the start it starts again when the start position, the start unit or the
-- choice changed. A search from before the start ends when the game starts.
local function isOutdated(started, running)
	if not search or search.minutes ~= chosen.minutes or search.started ~= started then
		return true
	end
	if started then
		return not running and spDiffTimers(spGetTimer(), search.ended) > REST_SECONDS
	end
	return search.key ~= startKey()
end

-- The search goes on for this frame's share of time.
--- @param check boolean Look whether the search has to start again; not needed every frame
local function advanceSearch(check)
	local started = Spring.GetGameFrame() > 0
	local running = search and search.routine and coroutine.status(search.routine) ~= 'dead'
	if check and isOutdated(started, running) then
		return beginSearch()
	end
	if running then
		sliceStart, sliceSeconds = spGetTimer(), started and BUDGET or BUDGET_BEFORE_START
		local ok, message = coroutine.resume(search.routine)
		if not ok then
			Spring.Echo('Eco Build Orders: ' .. tostring(message))
			search.routine = nil
		end
		search.ended = spGetTimer()
	end
end

--------------------------------------------------------------------------------
-- Button and panel
--------------------------------------------------------------------------------

local function measureText(text, size)
	return font:GetTextWidth(text) * size
end

local function slantedShape(rect)
	gl.BeginEnd(GL.QUADS, function()
		gl.Vertex(rect[1] - rect.skew, rect[2])
		gl.Vertex(rect[3] - rect.skew, rect[2])
		gl.Vertex(rect[3], rect[4])
		gl.Vertex(rect[1], rect[4])
	end)
end

local function drawButton()
	local size = (button[4] - button[2]) * LABEL_HEIGHT
	replaceList('button', Panel.drawButton, font, WG.FlowUI.Draw.Element, button, LABEL, size, isOpen)
end

-- After the Converter Usage panel and the Unit Comparison button, when they are there.
local function placeButton()
	local topbar = WG.topbar
	if not (topbar and topbar.GetFreeArea) then
		return
	end
	local free = topbar.GetFreeArea()
	local skew = topbar.GetSkewConfig and topbar.GetSkewConfig()
	local margin = WG.FlowUI.elementMargin
	local reserved = WG.converter_usage and math.floor(CONVERTER_PANEL_WIDTH * free[5]) + margin or 0
	if WG.unit_comparison then
		reserved = math.max(reserved, WG.unit_comparison.right - free[1] + margin)
	end
	local placed = Panel.button(free, skew, reserved, 0)
	local height = placed[4] - placed[2]
	placed[3] = math.floor(placed[1] + measureText(LABEL, height * LABEL_HEIGHT) + height * 0.6 + placed.skew)
	if button and button[1] == placed[1] and button[2] == placed[2] and button[3] == placed[3] and button[4] == placed[4] and button.skew == placed.skew then
		return
	end
	button = placed
	stale = true
	drawButton()
	if WG.guishader then
		local previous = lists.buttonBlur
		lists.buttonBlur = glCreateList(slantedShape, button)
		WG.guishader.InsertDlist(lists.buttonBlur, NAME .. '_button')
		if previous then
			glDeleteList(previous)
		end
	end
	if WG.tooltip then
		WG.tooltip.AddTooltip(NAME, button, 'The build order that makes your economy grow fastest.\nClick a builder in it to select that unit.', nil, LABEL)
	end
end

local function redrawPanel()
	stale = false
	layout = Panel.layout({
		left = button[1] - button.skew, top = button[2] - WG.FlowUI.elementMargin, viewX = viewX,
		scale = viewY / 1440 * Spring.GetConfigFloat('ui_scale', 1),
		rows = rows, options = OPTIONS, measure = measureText,
	})
	replaceList('panel', Panel.draw, gl, font, layout, { chosen = chosen, note = note, empty = empty })
	if WG.guishader then
		local rect = layout.rect
		WG.guishader.InsertRect(rect[1], rect[2], rect[3], rect[4], NAME)
	end
end

local function setOpen(open)
	isOpen = open
	drawButton()
	if open then
		search = nil -- a plan from before the panel was shut is of an older game
		rows, note, empty, stale = {}, '', SEARCHING, true
	elseif WG.guishader then
		WG.guishader.RemoveRect(NAME)
	end
end

local function showTooltip(target)
	if not WG.tooltip then
		return
	end
	if target.kind == 'option' then
		WG.tooltip.ShowTooltip(NAME .. '_plan', OPTION_HINT)
	elseif target.kind == 'cell' then
		WG.tooltip.ShowTooltip(NAME .. '_plan', Panel.cellText(target.cell))
	end
end

--------------------------------------------------------------------------------
-- Callins
--------------------------------------------------------------------------------

function widget:ViewResize()
	viewX, viewY = Spring.GetViewGeometry()
	font = WG.fonts.getFont(2)
	button = nil
	sincePlaced = PLACE_SECONDS
end

function widget:Initialize()
	widget:ViewResize()
end

function widget:Update(dt)
	sincePlaced = sincePlaced + dt
	local tick = sincePlaced >= PLACE_SECONDS
	if tick then
		sincePlaced = 0
		placeButton()
	end
	if isOpen then
		advanceSearch(tick)
	end
end

function widget:DrawScreen()
	if not button then
		return
	end
	glCallList(lists.button)
	if not isOpen then
		return
	end
	if stale then
		redrawPanel()
	end
	glCallList(lists.panel)
	local x, y = spGetMouseState()
	local target = Panel.hit(layout, x, y)
	if target then
		Panel.drawHover(gl, target)
		Spring.SetMouseCursor('cursornormal')
		showTooltip(target)
	end
end

function widget:IsAbove(x, y)
	if not button then
		return false
	end
	return Panel.inside(button, x, y) or (isOpen and layout ~= nil and Panel.inside(layout.rect, x, y))
end

function widget:MousePress(x, y, mouseButton)
	if not widget:IsAbove(x, y) then
		return false
	end
	if mouseButton ~= 1 then
		return true -- clicks on the panel never reach the world behind it
	end
	if Panel.inside(button, x, y) then
		setOpen(not isOpen)
		return true
	end
	local target = Panel.hit(layout, x, y)
	if target.kind == 'option' then
		chosen[target.id] = target.value
		stale = true
	elseif target.row and search and search.start then
		local unitID = search.start.unitIDs[target.row.key]
		if unitID then
			Spring.SelectUnitArray({ unitID })
		end
	end
	return true
end

function widget:Shutdown()
	if WG.guishader then
		WG.guishader.RemoveDlist(NAME .. '_button')
		WG.guishader.RemoveRect(NAME)
	end
	if WG.tooltip then
		WG.tooltip.RemoveTooltip(NAME)
	end
	for _, list in pairs(lists) do
		glDeleteList(list)
	end
end

function widget:GetConfigData()
	return { minutes = chosen.minutes }
end

function widget:SetConfigData(data)
	for _, choice in ipairs(OPTIONS[1].choices) do
		if data.minutes == choice.value then
			chosen.minutes = choice.value
		end
	end
end
