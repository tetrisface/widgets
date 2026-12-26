-- The button beside the top bar, the table it opens and the card of the turret pointed at, in
-- screen coordinates (y up). Layout and hit testing are pure; the draw functions take gl and a font.

local Panel = {}

local COLOR = {
	fill = { 0.05, 0.06, 0.08, 0.88 },
	card = { 0.05, 0.06, 0.08, 0.96 }, -- it can lie over the table
	head = { 1, 1, 1, 0.05 },
	hover = { 1, 1, 1, 0.10 },
	chip = { 1, 1, 1, 0.06 },
	chipOn = { 0.30, 0.94, 0.78, 0.20 },
	accent = { 0.30, 0.94, 0.78, 1 },
	text = { 1, 1, 1, 1 },
	quiet = { 0.72, 0.77, 0.82, 1 },
}

-- Design pixels at a 1440 px tall view.
local SIZE = { row = 22, bar = 28, chip = 20, chipPad = 7, chipGap = 2, groupGap = 14, pad = 8, icon = 20, font = 12.5, small = 11.5, gap = 4 }
local MAX_ROWS = 18
local CARD = { picture = 96, step = 30, icon = 28, line = 15, title = 24, titleFont = 17, font = 13.5, small = 11.5, pad = 10, gap = 6, maxText = 340 }

-- From left to right; the name takes the first `NAME_WIDTH`, every number is right-aligned.
local NAME_WIDTH = 210
local COLUMNS = {
	{ key = 'metal', width = 58, label = 'Metal', hint = 'Metal to build it (with its first drones)' },
	{ key = 'energy', width = 58, label = 'Energy', hint = 'Energy to build it (with its first drones)' },
	{ key = 'dps', width = 58, label = 'DPS', hint = 'Damage per second on paper: every shot hits one unit that never dies.' },
	{ key = 'effective', width = 92, label = 'Effective DPS', hint = 'Damage per second that counts in a fight with a crowd, estimated.\nLess for short range (others kill the wave first), spread and overkill.\nMore for blasts, fire and piercing shots that hit several.' },
	{ key = 'range', width = 56, label = 'Range', hint = 'Longest range of the weapons that hurt the target' },
	{ key = 'firing', width = 104, label = 'Firing /s', hint = 'Energy and metal per second in a fight, with upkeep.\nLess for short range, as it fires only while somebody is in reach.' },
	{ key = 'upfront', width = 84, label = 'Build / DPS', hint = 'Build cost per point of effective DPS, in metal.\nEnergy is priced by your converters. Lower is better.' },
	{ key = 'total', width = 104, label = '+ %d min fight', hint = 'Build cost plus the firing cost of a fight this long, per point of effective DPS, in metal.\nLower is better.' },
}

local function floor(value)
	return math.floor(value + 0.5)
end

--- Where the button goes: in the top bar's free area, `reserved` px in, as high as the wind panel.
--- @param free number[] WG.topbar.GetFreeArea()
--- @param skew table|nil WG.topbar.GetSkewConfig()
--- @return table { x1, y1, x2, y2, skew = how far the bottom edge sits left of the top edge }
function Panel.button(free, skew, reserved, width)
	local slanted = skew and skew.useSkew
	local height = free[4] - free[2]
	local bottom = free[2] + (slanted and math.floor(height * (1 - skew.smallElementHeightFraction) + 1e-6) or 0)
	local left = free[1] + reserved
	return { left, bottom, left + width, free[4], skew = slanted and (free[4] - bottom) * skew.skewTan or 0 }
end

--- @param view table { left, top, viewX, scale, rowCount, scroll, minutes, options, measure(text, size) }
---   options: { { id, choices = { { value, label } } } }
function Panel.layout(view)
	local designWidth = NAME_WIDTH + SIZE.pad
	for _, column in ipairs(COLUMNS) do
		designWidth = designWidth + column.width
	end
	local s = math.min(view.scale, (view.viewX - #COLUMNS) / designWidth) -- a pixel per column for rounding
	local function px(size)
		return floor(size * s)
	end
	local width = px(NAME_WIDTH) + px(SIZE.pad)
	for _, column in ipairs(COLUMNS) do
		width = width + px(column.width)
	end
	local fitting = math.floor((view.top - px(SIZE.bar) - px(SIZE.gap)) / px(SIZE.row)) - 1 -- under the header
	local maxRows = math.max(1, math.min(MAX_ROWS, fitting))
	local shown = math.min(view.rowCount, maxRows)
	local height = px(SIZE.bar) + px(SIZE.row) * (math.max(shown, 1) + 1) + px(SIZE.gap)
	local left = math.max(0, math.min(floor(view.left), view.viewX - width))
	local top = floor(view.top)
	local layout = {
		rect = { left, top - height, left + width, top },
		scale = s, font = SIZE.font * s, small = SIZE.small * s, icon = px(SIZE.icon), pad = px(SIZE.pad),
		chips = {}, heads = {}, rows = {}, columns = {},
		scrollMax = math.max(0, view.rowCount - maxRows),
	}

	local x = left + px(SIZE.pad)
	local barMiddle = top - px(SIZE.bar) / 2
	for _, option in ipairs(view.options) do
		for _, choice in ipairs(option.choices) do
			local chipWidth = floor(view.measure(choice.label, layout.small)) + 2 * px(SIZE.chipPad)
			layout.chips[#layout.chips + 1] = {
				id = option.id, value = choice.value, label = choice.label,
				rect = { x, floor(barMiddle - px(SIZE.chip) / 2), x + chipWidth, floor(barMiddle + px(SIZE.chip) / 2) },
			}
			x = x + chipWidth + px(SIZE.chipGap)
		end
		x = x + px(SIZE.groupGap)
	end
	layout.note = { x = left + width - px(SIZE.pad), y = barMiddle }

	local headTop = top - px(SIZE.bar)
	local right = left + px(NAME_WIDTH)
	for i, column in ipairs(COLUMNS) do
		local nextRight = right + px(column.width)
		layout.columns[i] = { key = column.key, right = nextRight }
		layout.heads[i] = {
			key = column.key, label = column.label:format(view.minutes), hint = column.hint, right = nextRight,
			rect = { right, headTop - px(SIZE.row), nextRight, headTop },
		}
		right = nextRight
	end
	layout.headRect = { left, headTop - px(SIZE.row), left + width, headTop }

	local scroll = math.max(0, math.min(view.scroll, layout.scrollMax))
	local y = headTop - px(SIZE.row)
	for i = 1, shown do
		layout.rows[i] = { index = scroll + i, rect = { left, y - px(SIZE.row), left + width, y } }
		y = y - px(SIZE.row)
	end
	layout.body = { left, layout.rect[2], left + width, headTop - px(SIZE.row) }
	return layout
end

function Panel.inside(rect, x, y)
	return x >= rect[1] and x < rect[3] and y >= rect[2] and y < rect[4]
end

--- What is at (x, y): { kind = 'option', id, value }, { kind = 'sort', key, hint },
--- { kind = 'row', index, rect }, { kind = 'panel' }, or nil outside the panel.
function Panel.hit(layout, x, y)
	if not Panel.inside(layout.rect, x, y) then
		return nil
	end
	for _, chip in ipairs(layout.chips) do
		if Panel.inside(chip.rect, x, y) then
			return { kind = 'option', id = chip.id, value = chip.value }
		end
	end
	for _, head in ipairs(layout.heads) do
		if Panel.inside(head.rect, x, y) then
			return { kind = 'sort', key = head.key, hint = head.hint }
		end
	end
	for _, row in ipairs(layout.rows) do
		if Panel.inside(row.rect, x, y) then
			return { kind = 'row', index = row.index, rect = row.rect }
		end
	end
	return { kind = 'panel' }
end

--- A number in at most four digits or so: 0.42, 12.3, 90, 640, 12.5k, 3.1M.
function Panel.short(value)
	if value >= 999500 then
		return string.format('%.1fM', value / 1e6)
	elseif value >= 9999.5 then
		return string.format('%.1fk', value / 1000)
	elseif value >= 99.5 or value == math.floor(value) then
		return string.format('%.0f', value)
	elseif value >= 9.95 then
		return string.format('%.1f', value)
	end
	return string.format('%.2f', value)
end

Panel.EVOLVES = '  (evolves)'

local function firingText(metalPerSecond, energyPerSecond)
	local texts = {}
	if energyPerSecond > 0 then
		texts[#texts + 1] = Panel.short(energyPerSecond) .. ' E'
	end
	if metalPerSecond > 0 then
		texts[#texts + 1] = Panel.short(metalPerSecond) .. ' M'
	end
	return #texts > 0 and table.concat(texts, ' ') or '-'
end

--- The weapons behind a row's numbers, one line each.
--- @return string[]
function Panel.weaponLines(row)
	local lines = {}
	for _, part in ipairs(row.parts) do
		local count = part.count > 1 and part.count .. ' x ' or ''
		local cost = part.metalPerSecond + part.energyPerSecond > 0 and ', ' .. firingText(part.metalPerSecond, part.energyPerSecond) .. ' /s' or ''
		lines[#lines + 1] = string.format('%s DPS, %s effective%s: %s%s', Panel.short(part.dps), Panel.short(part.effective), cost, count, part.name)
	end
	return lines
end

--- The card of a turret: its picture, name and weapons, and the units that lead to it. Beside the
--- table, or over it but clear of the row when the table leaves no room.
--- @param view table { panel, row (rects), viewX, viewY, scale, measure(text, size), name, lines, heading, hint, steps = { { defID, name, evolves } } }
function Panel.card(view)
	local function px(size)
		return floor(size * view.scale)
	end
	local pad, gap = px(CARD.pad), px(CARD.gap)
	local card = { name = view.name, picture = view.steps[#view.steps].defID, titleFont = CARD.titleFont * view.scale, font = CARD.font * view.scale, small = CARD.small * view.scale, texts = {}, steps = {}, maxText = px(CARD.maxText) }

	local beside, below = view.measure(view.name, card.titleFont), view.measure(view.heading, card.small)
	for _, line in ipairs(view.lines) do
		beside = math.max(beside, view.measure(line, card.small))
	end
	if view.hint then
		below = math.max(below, view.measure(view.hint, card.small))
	end
	for _, step in ipairs(view.steps) do
		below = math.max(below, px(CARD.icon) + pad + view.measure(step.name .. (step.evolves and Panel.EVOLVES or ''), card.font))
	end
	local textX = px(CARD.picture) + pad
	local width = 2 * pad + floor(math.max(textX + math.min(beside, card.maxText), math.min(below, textX + card.maxText)))
	local headHeight = math.max(px(CARD.picture), px(CARD.title) + #view.lines * px(CARD.line))
	local height = 2 * pad + headHeight + gap + px(CARD.line) * (view.hint and 2 or 1) + gap + #view.steps * px(CARD.step)

	local panel, row = view.panel, view.row
	local left, top = panel[3] + gap, row[4]
	if left + width > view.viewX then
		left = panel[1] - gap - width
	end
	if left < 0 then
		left = math.max(0, math.min(panel[3], view.viewX) - width)
		top = row[2] - gap - height >= 0 and row[2] - gap or row[4] + gap + height
	end
	top = math.min(view.viewY, math.max(height, top))
	card.rect = { left, top - height, left + width, top }

	local x, y = left + pad, top - pad
	card.pictureRect = { x, y - px(CARD.picture), x + px(CARD.picture), y }
	card.title = { x = x + textX, y = y - px(CARD.title) / 2 }
	for i, line in ipairs(view.lines) do
		card.texts[i] = { text = line, x = x + textX, y = y - px(CARD.title) - (i - 0.5) * px(CARD.line) }
	end
	y = y - headHeight - gap
	card.heading = { text = view.heading, x = x, y = y - px(CARD.line) / 2 }
	y = y - px(CARD.line)
	if view.hint then
		card.texts[#card.texts + 1] = { text = view.hint, x = x, y = y - px(CARD.line) / 2 }
		y = y - px(CARD.line)
	end
	y = y - gap
	for i, step in ipairs(view.steps) do
		local bottom = y - i * px(CARD.step)
		card.steps[i] = { defID = step.defID, name = step.name, evolves = step.evolves, rect = { x, bottom, x + px(CARD.icon), bottom + px(CARD.icon) }, textX = x + px(CARD.icon) + pad }
	end
	return card
end

local function fitted(font, text, size, width)
	if font:GetTextWidth(text) * size <= width then
		return text
	end
	while #text > 1 and font:GetTextWidth(text .. '..') * size > width do
		text = text:gsub('[^\128-\191][\128-\191]*$', '') -- a whole UTF-8 character
	end
	return text .. '..'
end

local function box(gl, rect, color)
	gl.Color(color[1], color[2], color[3], color[4])
	gl.Rect(rect[1], rect[2], rect[3], rect[4])
end

local function picture(gl, defID, rect)
	gl.Texture('#' .. defID)
	gl.TexRect(rect[1], rect[2], rect[3], rect[4])
end

local function printer(font)
	return function(text, x, y, size, color, align)
		font:SetTextColor(color[1], color[2], color[3], color[4])
		font:Print(text, x, y, size, align)
	end
end

local function cellText(row, key)
	if key == 'firing' then
		return firingText(row.metalPerSecond, row.energyPerSecond)
	end
	return Panel.short(row[key])
end

--- @param state table { rows, chosen = { [option id] = value }, sortKey, note, empty }
function Panel.draw(gl, font, layout, state)
	box(gl, layout.rect, COLOR.fill)
	box(gl, layout.headRect, COLOR.head)
	for _, chip in ipairs(layout.chips) do
		box(gl, chip.rect, state.chosen[chip.id] == chip.value and COLOR.chipOn or COLOR.chip)
	end
	gl.Color(1, 1, 1, 1)
	for _, line in ipairs(layout.rows) do
		local inset = (line.rect[4] - line.rect[2] - layout.icon) / 2
		local x, y = line.rect[1] + layout.pad, line.rect[2] + inset
		picture(gl, state.rows[line.index].defID, { x, y, x + layout.icon, y + layout.icon })
	end
	gl.Texture(false)

	local print = printer(font)
	font:Begin()
	for _, chip in ipairs(layout.chips) do
		local on = state.chosen[chip.id] == chip.value
		print(chip.label, (chip.rect[1] + chip.rect[3]) / 2, (chip.rect[2] + chip.rect[4]) / 2, layout.small, on and COLOR.accent or COLOR.quiet, 'cvo')
	end
	print(state.note, layout.note.x, layout.note.y, layout.small, COLOR.quiet, 'rvo')
	for _, head in ipairs(layout.heads) do
		print(head.label, head.right, (head.rect[2] + head.rect[4]) / 2, layout.small, state.sortKey == head.key and COLOR.accent or COLOR.quiet, 'rvo')
	end
	for _, line in ipairs(layout.rows) do
		local row, middle = state.rows[line.index], (line.rect[2] + line.rect[4]) / 2
		local nameX = line.rect[1] + 2 * layout.pad + layout.icon
		print(fitted(font, row.name, layout.font, layout.heads[1].rect[1] - nameX), nameX, middle, layout.font, COLOR.text, 'vo')
		for _, column in ipairs(layout.columns) do
			print(cellText(row, column.key), column.right, middle, layout.font, state.sortKey == column.key and COLOR.text or COLOR.quiet, 'rvo')
		end
	end
	if #layout.rows == 0 then
		print(state.empty, layout.body[1] + layout.pad, (layout.body[2] + layout.body[4]) / 2, layout.font, COLOR.quiet, 'vo')
	end
	font:End()
	gl.Color(1, 1, 1, 1)
end

function Panel.drawHover(gl, layout, target)
	for _, row in ipairs(layout.rows) do
		if target.kind == 'row' and row.index == target.index then
			box(gl, row.rect, COLOR.hover)
		end
	end
	for _, head in ipairs(layout.heads) do
		if target.kind == 'sort' and head.key == target.key then
			box(gl, head.rect, COLOR.hover)
		end
	end
	for _, chip in ipairs(layout.chips) do
		if target.kind == 'option' and chip.id == target.id and chip.value == target.value then
			box(gl, chip.rect, COLOR.hover)
		end
	end
	gl.Color(1, 1, 1, 1)
end

--- @param card table Panel.card result
function Panel.drawCard(gl, font, card)
	box(gl, card.rect, COLOR.card)
	gl.Color(1, 1, 1, 1)
	picture(gl, card.picture, card.pictureRect)
	for _, step in ipairs(card.steps) do
		picture(gl, step.defID, step.rect)
	end
	gl.Texture(false)

	local print = printer(font)
	font:Begin()
	print(fitted(font, card.name, card.titleFont, card.maxText), card.title.x, card.title.y, card.titleFont, COLOR.text, 'vo')
	print(card.heading.text, card.heading.x, card.heading.y, card.small, COLOR.accent, 'vo')
	for _, line in ipairs(card.texts) do
		print(fitted(font, line.text, card.small, card.maxText), line.x, line.y, card.small, COLOR.quiet, 'vo')
	end
	for _, step in ipairs(card.steps) do
		local name = fitted(font, step.name, card.font, card.maxText) .. (step.evolves and Panel.EVOLVES or '')
		print(name, step.textX, (step.rect[2] + step.rect[4]) / 2, card.font, COLOR.text, 'vo')
	end
	font:End()
end

--- @param element function WG.FlowUI.Draw.Element
function Panel.drawButton(font, element, button, label, fontSize, isOpen)
	local slant = button.skew > 0 and { blx = -button.skew, brx = -button.skew } or nil
	element(button[1], button[2], button[3], button[4], 0, 0, 1, 1, nil, nil, nil, nil, nil, nil, nil, nil, nil, slant)
	local color = isOpen and COLOR.accent or COLOR.text
	font:Begin()
	font:SetTextColor(color[1], color[2], color[3], color[4])
	font:Print(label, (button[1] + button[3] - button.skew) / 2, (button[2] + button[4]) / 2, fontSize, 'cvo')
	font:End()
end

return Panel
