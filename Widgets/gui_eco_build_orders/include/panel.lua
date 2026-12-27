-- The button beside the top bar and the plan it opens: one row per builder, its orders from left to
-- right as unit pictures with the time each one starts. Screen coordinates (y up). Rows, layout and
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
local SIZE = { row = 46, bar = 28, chip = 20, chipPad = 7, chipGap = 2, pad = 8, name = 150, builder = 24, cell = 40, icon = 30, font = 12.5, small = 11, gap = 4 }
local MAX_ROWS, MAX_CELLS = 12, 16

local function floor(value)
	return math.floor(value + 0.5)
end

--- Game time as m:ss.
function Panel.time(seconds)
	seconds = math.floor(seconds + 0.5)
	return string.format('%d:%02d', math.floor(seconds / 60), seconds % 60)
end

--- The plan as rows: per builder its orders, with those of one kind in a row folded into one cell.
--- A wait is no order to show.
--- @param steps table[] Planner.steps result
--- @param builders table { [builder key] = { def, label } }
--- @return table[] { key, def, label, cells = { { def, label, time, count, assists, finished } } }
function Panel.rows(steps, builders)
	local rows, byKey = {}, {}
	for _, step in ipairs(steps) do
		if step.def then
			local row = byKey[step.builder]
			if not row then
				local builder = builders[step.builder] or {}
				row = { key = step.builder, def = builder.def, label = builder.label or step.builder, cells = {} }
				byKey[step.builder] = row
				rows[#rows + 1] = row
			end
			local last = row.cells[#row.cells]
			if last and last.def == step.def and last.assists == step.assists then
				last.count = last.count + 1
				last.finished = step.finished
			else
				row.cells[#row.cells + 1] = { def = step.def, label = step.label, time = step.time, count = 1, assists = step.assists, finished = step.finished }
			end
		end
	end
	return rows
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

--- @param view table { left, top, viewX, scale, rows = Panel.rows result, options = { { id, choices = { { value, label } } } }, measure(text, size) }
function Panel.layout(view)
	local s = view.scale
	local function px(size)
		return floor(size * s)
	end
	local cells = 1
	for _, row in ipairs(view.rows) do
		cells = math.max(cells, #row.cells)
	end
	local nameWidth = px(SIZE.name) + px(SIZE.builder) + 2 * px(SIZE.pad)
	cells = math.max(1, math.min(cells, MAX_CELLS, math.floor((view.viewX - nameWidth - px(SIZE.pad)) / px(SIZE.cell))))
	local width = nameWidth + cells * px(SIZE.cell) + px(SIZE.pad)
	local fitting = math.floor((view.top - px(SIZE.bar) - px(SIZE.gap)) / px(SIZE.row))
	local shown = math.min(#view.rows, MAX_ROWS, math.max(1, fitting))
	local height = px(SIZE.bar) + px(SIZE.row) * math.max(shown, 1) + px(SIZE.gap)
	local left = math.max(0, math.min(floor(view.left), view.viewX - width))
	local top = floor(view.top)
	local layout = {
		rect = { left, top - height, left + width, top },
		barRect = { left, top - px(SIZE.bar), left + width, top },
		scale = s, font = SIZE.font * s, small = SIZE.small * s, pad = px(SIZE.pad),
		chips = {}, rows = {},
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
	end
	layout.note = { x = left + width - px(SIZE.pad), y = barMiddle }

	local y = top - px(SIZE.bar)
	local inset = (px(SIZE.cell) - px(SIZE.icon)) / 2
	for i = 1, shown do
		local row = view.rows[i]
		local bottom = y - px(SIZE.row)
		local middle = (y + bottom) / 2
		local line = {
			row = row, rect = { left, bottom, left + width, y },
			picture = { left + px(SIZE.pad), floor(middle - px(SIZE.builder) / 2), left + px(SIZE.pad) + px(SIZE.builder), floor(middle + px(SIZE.builder) / 2) },
			nameX = left + 2 * px(SIZE.pad) + px(SIZE.builder), nameWidth = px(SIZE.name) - px(SIZE.pad), middle = middle,
			cells = {},
		}
		for j = 1, math.min(#row.cells, cells) do
			local cellLeft = left + nameWidth + (j - 1) * px(SIZE.cell)
			local iconTop = y - px(SIZE.gap)
			line.cells[j] = {
				cell = row.cells[j],
				rect = { cellLeft, bottom, cellLeft + px(SIZE.cell), y },
				icon = { floor(cellLeft + inset), iconTop - px(SIZE.icon), floor(cellLeft + inset) + px(SIZE.icon), iconTop },
				textX = cellLeft + px(SIZE.cell) / 2, textY = bottom + (iconTop - px(SIZE.icon) - bottom) / 2,
			}
		end
		layout.rows[i] = line
		y = bottom
	end
	layout.body = { left, layout.rect[2], left + width, top - px(SIZE.bar) }
	return layout
end

function Panel.inside(rect, x, y)
	return x >= rect[1] and x < rect[3] and y >= rect[2] and y < rect[4]
end

--- What is at (x, y): { kind = 'option', id, value }, { kind = 'cell', cell, row, rect },
--- { kind = 'row', row, rect }, { kind = 'panel' }, or nil outside the panel.
function Panel.hit(layout, x, y)
	if not Panel.inside(layout.rect, x, y) then
		return nil
	end
	for _, chip in ipairs(layout.chips) do
		if Panel.inside(chip.rect, x, y) then
			return { kind = 'option', id = chip.id, value = chip.value, rect = chip.rect }
		end
	end
	for _, line in ipairs(layout.rows) do
		if Panel.inside(line.rect, x, y) then
			for _, cell in ipairs(line.cells) do
				if Panel.inside(cell.rect, x, y) then
					return { kind = 'cell', cell = cell.cell, row = line.row, rect = cell.rect }
				end
			end
			return { kind = 'row', row = line.row, rect = line.rect }
		end
	end
	return { kind = 'panel' }
end

--- The line a cell shows when pointed at.
function Panel.cellText(cell)
	local name = (cell.assists and 'Help to build: ' or '') .. cell.label .. (cell.count > 1 and ' x ' .. cell.count or '')
	local done = cell.finished and ', done ' .. Panel.time(cell.finished) or ''
	return name .. '\nStart ' .. Panel.time(cell.time) .. done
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

--- @param state table { chosen = { [option id] = value }, note, empty }
function Panel.draw(gl, font, layout, state)
	box(gl, layout.rect, COLOR.fill)
	box(gl, layout.barRect, COLOR.head)
	for _, chip in ipairs(layout.chips) do
		box(gl, chip.rect, state.chosen[chip.id] == chip.value and COLOR.chipOn or COLOR.chip)
	end
	for _, line in ipairs(layout.rows) do
		gl.Color(1, 1, 1, 1)
		if line.row.def then
			picture(gl, line.row.def, line.picture)
		end
		for _, cell in ipairs(line.cells) do
			-- What a builder only helps with is drawn fainter than what it builds itself.
			gl.Color(1, 1, 1, cell.cell.assists and 0.45 or 1)
			picture(gl, cell.cell.def, cell.icon)
		end
	end
	gl.Texture(false)

	local print = printer(font)
	font:Begin()
	for _, chip in ipairs(layout.chips) do
		local on = state.chosen[chip.id] == chip.value
		print(chip.label, (chip.rect[1] + chip.rect[3]) / 2, (chip.rect[2] + chip.rect[4]) / 2, layout.small, on and COLOR.accent or COLOR.quiet, 'cvo')
	end
	print(state.note, layout.note.x, layout.note.y, layout.small, COLOR.quiet, 'rvo')
	for _, line in ipairs(layout.rows) do
		print(fitted(font, line.row.label, layout.font, line.nameWidth), line.nameX, line.middle, layout.font, COLOR.text, 'vo')
		for _, cell in ipairs(line.cells) do
			print(Panel.time(cell.cell.time), cell.textX, cell.textY, layout.small, COLOR.quiet, 'cvo')
			if cell.cell.count > 1 then
				print('x' .. cell.cell.count, cell.icon[3], cell.icon[2] + layout.small * 0.5, layout.small, COLOR.accent, 'rvo')
			end
		end
	end
	if #layout.rows == 0 then
		print(state.empty, layout.body[1] + layout.pad, (layout.body[2] + layout.body[4]) / 2, layout.font, COLOR.quiet, 'vo')
	end
	font:End()
	gl.Color(1, 1, 1, 1)
end

function Panel.drawHover(gl, target)
	if target.rect then
		box(gl, target.rect, COLOR.hover)
		gl.Color(1, 1, 1, 1)
	end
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
