-- luacheck: globals BAR
-- luacheck: no self
function widget:GetInfo()
	return {
		name = 'Unit Comparison',
		desc = 'A button beside the top bar opens a table of the turrets you can build, by cost per effective DPS: the build cost alone, and with the cost of firing. Reads the live unit defs, so tweak mods count.',
		author = 'tetrisface',
		date = '2026',
		license = 'GNU GPL, v2 or later',
		layer = -1000, -- the open table draws over the panels below the top bar
		enabled = true,
	}
end

-- The widget wires the modules to the game. What is measured lives in include/: metrics (damage and
-- cost of one turret), catalog (which turrets and targets, and the way to them) and panel (button,
-- table and card).
-- include() hands the module this widget's environment; BAR's sandbox runs a VFS.Include without
-- one in an empty environment.
local INCLUDE = 'Widgets/gui_unit_comparison/include/'
local Metrics = include(INCLUDE .. 'metrics.lua')
local Catalog = include(INCLUDE .. 'catalog.lua')
local Panel = include(INCLUDE .. 'panel.lua')
local getFiringCycle = VFS.Include('common/weapons.lua', widget).GetFiringCycle

local spGetMouseState = Spring.GetMouseState
local spGetTeamRulesParam = Spring.GetTeamRulesParam
local glCallList, glCreateList, glDeleteList = gl.CallList, gl.CreateList, gl.DeleteList

local NAME = 'unit_comparison'
local LABEL = 'Cost / DPS'
local LABEL_HEIGHT = 0.36 -- of the button's height
local CONVERTER_PANEL_WIDTH = 72 -- gui_converter_usage.lua, which takes the start of the free area
local PLACE_SECONDS = 0.5 -- how often the button checks whether the top bar moved
local WHEEL_ROWS = 3
local ZOOM_STEP, ZOOM_MIN, ZOOM_MAX = 1.1, 0.7, 2.5

local chosen = { target = 'swarm', minutes = 10, scope = 'mine' }
local sortKey, descending = 'total', false
local zoom = 1
local HIGH_FIRST = { dps = true, effective = true, range = true }

local OPTIONS = {
	{ id = 'target', choices = { { value = 'swarm', label = 'Ground' }, { value = 'boss', label = 'Boss' }, { value = 'air', label = 'Air' } } },
	{ id = 'minutes', choices = { { value = 1, label = '1 min' }, { value = 5, label = '5 min' }, { value = 10, label = '10 min' }, { value = 30, label = '30 min' } } },
	{ id = 'scope', choices = { { value = 'mine', label = 'My builders' }, { value = 'team', label = 'Team builders' } } },
}
local OPTION_HINTS = {
	target = 'What the turrets shoot at. Damage is read for its armour, and weapons that cannot aim at it are left out.',
	minutes = 'How long the fight lasts, for the last column.',
	scope = 'Turrets that your own builders lead to, or those of your whole team.',
}

local font
local viewX, viewY = 0, 0
local button -- Panel.button result, nil without a top bar
local isOpen = false
local layout
local rows, note = {}, ''
local scroll = 0
local stale = true -- the open table has to be laid out and drawn again
local lists = {} -- display lists: button, buttonBlur, panel, card
local cardRow -- the row whose card is shown
local targets, techTree, hasWater -- worked out when the table first opens
local routes = {} -- the ways from the units owned now: { mine, team }, each { ways, owners }
local sincePlaced = PLACE_SECONDS

local function replaceList(key, draw, ...)
	if lists[key] then
		glDeleteList(lists[key])
	end
	lists[key] = glCreateList(draw, ...)
end

--------------------------------------------------------------------------------
-- What the table shows
--------------------------------------------------------------------------------

local function enemy()
	local gametype = BAR.Utilities.Gametype
	return gametype.IsRaptors() and 'raptors' or gametype.IsScavengers() and 'scavengers' or nil
end

-- Where the tech trees of the teams start: every builder they own and, if asked, their start units.
-- Also which team owns each of them.
local function builderRoots(teams, withStartUnits)
	local roots, owners = {}, {}
	local function add(defID, teamID)
		if techTree[defID] and #techTree[defID].builds > 0 and not owners[defID] then
			roots[#roots + 1] = defID
			owners[defID] = teamID
		end
	end
	for _, teamID in ipairs(teams) do
		add(withStartUnits and tonumber(spGetTeamRulesParam(teamID, 'startUnit')), teamID)
		for defID in pairs(Spring.GetTeamUnitsCounts(teamID) or {}) do
			add(defID, teamID)
		end
	end
	return roots, owners
end

local function teamsIn(scope)
	return scope == 'team' and Spring.GetTeamList(Spring.GetMyAllyTeamID()) or { Spring.GetMyTeamID() }
end

-- Before the game starts nobody owns a unit yet, so the start units count.
local function routesFrom(scope)
	if not routes[scope] then
		local roots, owners = builderRoots(teamsIn(scope), Spring.GetGameFrame() < 1)
		routes[scope] = { ways = Catalog.routes(techTree, roots), owners = owners }
	end
	return routes[scope]
end

local function playerName(teamID)
	local _, leader, _, isAI = Spring.GetTeamInfo(teamID, false)
	if isAI then
		return 'your AI teammate'
	end
	return WG.playernames and WG.playernames.getPlayername(leader) or Spring.GetPlayerInfo(leader, false) or 'a teammate'
end

-- The way to a turret from my units, else from a teammate's, else from the unit to get for it.
-- Returns the steps, a heading and a hint.
local function wayTo(defID)
	local path = Catalog.path(routesFrom('mine').ways, defID)
	if path then
		return path, Spring.GetGameFrame() < 1 and 'Shortest way from your start unit' or 'Shortest way from your units'
	end
	local team = routesFrom('team')
	path = Catalog.path(team.ways, defID)
	if path then -- from a teammate's unit, as mine do not lead there
		return path, 'Shortest way from the units of ' .. playerName(team.owners[path[1].defID]), 'Yours do not lead to it: ask for a builder on the way'
	end
	return Catalog.lastStep(techTree, defID), 'Nobody on your team has a unit that leads to it', 'The cheapest unit that builds it:'
end

local function teamConverterEfficiency()
	local teamID = Spring.GetMyTeamID()
	return (spGetTeamRulesParam(teamID, 'mmCapacity') or 0) > 0 and spGetTeamRulesParam(teamID, 'mmAvgEffi') or nil
end

local function refreshRows()
	if not targets then
		hasWater = Spring.GetGroundExtremes() < 0
		targets = Catalog.targets(UnitDefs, Game.armorTypes, enemy())
		techTree = Catalog.techTree(UnitDefs, UnitDefNames, hasWater)
	end
	local target = targets[chosen.target] or targets.swarm
	local env = {
		weaponDefs = WeaponDefs, weaponDefNames = WeaponDefNames, unitDefNames = UnitDefNames, hasWater = hasWater,
		firingCycle = function(weaponDef)
			return getFiringCycle(weaponDef, weaponDef.reload)
		end,
	}
	local function measure(unitDef)
		return Metrics.measure(env, unitDef, target)
	end
	if target.healths and not target.reach then
		target.reach = Catalog.medianRange(UnitDefs, techTree, measure)
	end
	local roots = builderRoots(teamsIn(chosen.scope), true)
	local reachable = Catalog.routes(techTree, roots)
	local energyPerMetal = Catalog.energyPerMetal(teamConverterEfficiency(), UnitDefs, reachable)
	rows = Catalog.rows({
		unitDefs = UnitDefs, reachable = reachable,
		energyPerMetal = energyPerMetal, seconds = chosen.minutes * 60, costPerDps = Metrics.costPerDps,
		measure = measure,
	})
	Catalog.sort(rows, sortKey, descending)
	note = string.format('1 M = %.0f E', energyPerMetal)
	scroll = 0
	stale = true
	routes = {}
end

-- The boss is offered only in games that have one.
local function offeredOptions()
	local offered = {}
	for i, option in ipairs(OPTIONS) do
		local choices = {}
		for _, choice in ipairs(option.choices) do
			if option.id ~= 'target' or targets[choice.value] then
				choices[#choices + 1] = choice
			end
		end
		offered[i] = { id = option.id, choices = choices }
	end
	return offered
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

local function placeButton()
	local topbar = WG.topbar
	if not (topbar and topbar.GetFreeArea) then
		return
	end
	local free = topbar.GetFreeArea()
	local skew = topbar.GetSkewConfig and topbar.GetSkewConfig()
	local reserved = WG.converter_usage and math.floor(CONVERTER_PANEL_WIDTH * free[5]) + WG.FlowUI.elementMargin or 0
	local placed = Panel.button(free, skew, reserved, 0)
	local height = placed[4] - placed[2]
	placed[3] = math.floor(placed[1] + measureText(LABEL, height * LABEL_HEIGHT) + height * 0.6 + placed.skew)
	if button and button[1] == placed[1] and button[2] == placed[2] and button[3] == placed[3] and button[4] == placed[4] and button.skew == placed.skew then
		return
	end
	button = placed
	WG.unit_comparison = { right = button[3] } -- where the next button in the free area can start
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
		WG.tooltip.AddTooltip(NAME, button, 'Compare the turrets you can build.\nCtrl + mouse wheel over the table zooms it.', nil, LABEL)
	end
end

local function hideCard()
	if cardRow and WG.guishader then
		WG.guishader.RemoveRect(NAME .. '_card')
	end
	cardRow = nil
end

local function showCard(target)
	local row = rows[target.index]
	if row ~= cardRow then
		cardRow = row
		local steps, heading, hint = wayTo(row.defID)
		local card = Panel.card({
			panel = layout.rect, row = target.rect, viewX = viewX, viewY = viewY, scale = layout.scale, measure = measureText,
			name = row.name, lines = Panel.weaponLines(row), heading = heading, hint = hint, steps = steps,
		})
		replaceList('card', Panel.drawCard, gl, font, card)
		if WG.guishader then
			local rect = card.rect
			WG.guishader.InsertRect(rect[1], rect[2], rect[3], rect[4], NAME .. '_card')
		end
	end
	glCallList(lists.card)
end

local function redrawPanel()
	stale = false
	hideCard()
	layout = Panel.layout({
		left = button[1] - button.skew, top = button[2] - WG.FlowUI.elementMargin, viewX = viewX,
		scale = viewY / 1440 * Spring.GetConfigFloat('ui_scale', 1) * zoom,
		rowCount = #rows, scroll = scroll, minutes = chosen.minutes, options = offeredOptions(), measure = measureText,
	})
	local shown = targets[chosen.target] and chosen or { target = 'swarm', minutes = chosen.minutes, scope = chosen.scope }
	replaceList('panel', Panel.draw, gl, font, layout, {
		rows = rows, chosen = shown, sortKey = sortKey, note = note, empty = 'No turret of these builders can hit this target',
	})
	if WG.guishader then
		local rect = layout.rect
		WG.guishader.InsertRect(rect[1], rect[2], rect[3], rect[4], NAME)
	end
end

local function setOpen(open)
	isOpen = open
	drawButton()
	if open then
		refreshRows()
		return
	end
	hideCard()
	if WG.guishader then
		WG.guishader.RemoveRect(NAME)
	end
end

local function showTooltip(target)
	if not WG.tooltip then
		return
	end
	if target.kind == 'sort' then
		WG.tooltip.ShowTooltip(NAME .. '_table', target.hint)
	elseif target.kind == 'option' then
		WG.tooltip.ShowTooltip(NAME .. '_table', OPTION_HINTS[target.id])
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
	if sincePlaced < PLACE_SECONDS then
		return
	end
	sincePlaced = 0
	placeButton()
	if isOpen then
		routes = {} -- units come and go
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
		Panel.drawHover(gl, layout, target)
		Spring.SetMouseCursor('cursornormal')
		showTooltip(target)
	end
	if target and target.kind == 'row' then
		showCard(target)
	else
		hideCard()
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
		refreshRows()
	elseif target.kind == 'sort' then
		if target.key == sortKey then
			descending = not descending
		else
			sortKey, descending = target.key, HIGH_FIRST[target.key] or false
		end
		Catalog.sort(rows, sortKey, descending)
		stale = true
	end
	return true
end

function widget:MouseWheel(up)
	if not isOpen or not layout then
		return false
	end
	local x, y = spGetMouseState()
	if not Panel.inside(layout.rect, x, y) then
		return false
	end
	local _, ctrl = Spring.GetModKeyState()
	if ctrl then
		zoom = math.max(ZOOM_MIN, math.min(ZOOM_MAX, up and zoom * ZOOM_STEP or zoom / ZOOM_STEP))
		stale = true
		return true
	end
	local wanted = math.max(0, math.min(layout.scrollMax, scroll + (up and -WHEEL_ROWS or WHEEL_ROWS)))
	stale = stale or wanted ~= scroll
	scroll = wanted
	return true
end

function widget:Shutdown()
	WG.unit_comparison = nil
	if WG.guishader then
		WG.guishader.RemoveDlist(NAME .. '_button')
		WG.guishader.RemoveRect(NAME)
		WG.guishader.RemoveRect(NAME .. '_card')
	end
	if WG.tooltip then
		WG.tooltip.RemoveTooltip(NAME)
	end
	for _, list in pairs(lists) do
		glDeleteList(list)
	end
end

function widget:GetConfigData()
	return { chosen = chosen, sortKey = sortKey, descending = descending, zoom = zoom }
end

function widget:SetConfigData(data)
	for _, option in ipairs(OPTIONS) do
		for _, choice in ipairs(option.choices) do
			if data.chosen and data.chosen[option.id] == choice.value then
				chosen[option.id] = choice.value
			end
		end
	end
	sortKey = data.sortKey or sortKey
	descending = data.descending == true
	zoom = data.zoom or zoom
end
