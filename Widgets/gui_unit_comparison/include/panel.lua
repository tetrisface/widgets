-- The button beside the top bar and the table it opens, in screen coordinates (y up). Layout and
-- hit testing are pure; the draw functions take gl and a font.

local Panel = {}

local COLOR = {
	fill = { 0.05, 0.06, 0.08, 0.88 },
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

-- From left to right; the name takes the first `NAME_WIDTH`, every number is right-aligned.
local NAME_WIDTH = 210
local COLUMNS = {
	{ key = 'metal', width = 58, label = 'Metal', hint = 'Metal to build it (with its first drones)' },
	{ key = 'energy', width = 58, label = 'Energy', hint = 'Energy to build it (with its first drones)' },
	{ key = 'dps', width = 58, label = 'DPS', hint = 'Damage per second to the chosen target when every shot hits.\nSplash on the units around it is not counted.' },
	{ key = 'range', width = 56, label = 'Range', hint = 'Longest range of the weapons that hurt the target' },
	{ key = 'firing', width = 104, label = 'Firing /s', hint = 'Energy and metal per second while it fires, with upkeep' },
	{ key = 'upfront', width = 84, label = 'Build / DPS', hint = 'Build cost per point of DPS, in metal.\nEnergy is priced by your converters. Lower is better.' },
	{ key = 'total', width = 104, label = '+ %d min firing', hint = 'Build cost plus the chosen time of non-stop firing, per point of DPS, in metal.\nLower is better.' },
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

function Panel.scrollMax(rowCount)
	return math.max(0, rowCount - MAX_ROWS)
end

--- @param view table { left, top, viewX, scale, rowCount, scroll, minutes, options, measure(text, size) }
---   options: { { id, choices = { { value, label } } } }
function Panel.layout(view)
	local s = view.scale
	local function px(size)
		return floor(size * s)
	end
	local width = px(NAME_WIDTH) + px(SIZE.pad)
	for _, column in ipairs(COLUMNS) do
		width = width + px(column.width)
	end
	local shown = math.min(view.rowCount, MAX_ROWS)
	local height = px(SIZE.bar) + px(SIZE.row) * (math.max(shown, 1) + 1) + px(SIZE.gap)
	local left = math.max(0, math.min(floor(view.left), view.viewX - width))
	local top = floor(view.top)
	local layout = {
		rect = { left, top - height, left + width, top },
		font = SIZE.font * s, small = SIZE.small * s, icon = px(SIZE.icon), pad = px(SIZE.pad),
		chips = {}, heads = {}, rows = {}, columns = {},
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

	local scroll = math.max(0, math.min(view.scroll, Panel.scrollMax(view.rowCount)))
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
--- { kind = 'row', index }, { kind = 'panel' }, or nil outside the panel.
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
			return { kind = 'row', index = row.index }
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
function Panel.describe(row)
	local lines = {}
	for _, part in ipairs(row.parts) do
		local count = part.count > 1 and part.count .. ' x ' or ''
		lines[#lines + 1] = string.format('%s%s: %s DPS, firing %s /s', count, part.name, Panel.short(part.dps), firingText(part.metalPerSecond, part.energyPerSecond))
	end
	return table.concat(lines, '\n')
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
		gl.Texture('#' .. state.rows[line.index].defID)
		gl.TexRect(x, y, x + layout.icon, y + layout.icon)
	end
	gl.Texture(false)

	local function print(text, x, y, size, color, align)
		font:SetTextColor(color[1], color[2], color[3], color[4])
		font:Print(text, x, y, size, align)
	end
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
