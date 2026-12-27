-- The bar of the rewind, at the bottom centre of the screen, and the small chip that stands there
-- while the game is live. Screen coordinates (y up). Layout and hit testing are pure; the draw
-- functions take gl and a font.
--
--   [ play ][ 1x ][=========|------------------------][ -1:23 ][ LIVE ]
--             ^ the speeds open over it while the cursor is on it

local Panel = {}

local COLOR = {
	fill = { 0.05, 0.06, 0.08, 0.88 },
	chip = { 1, 1, 1, 0.06 },
	hover = { 1, 1, 1, 0.10 },
	track = { 1, 1, 1, 0.10 },
	played = { 0.30, 0.94, 0.78, 0.30 },
	accent = { 0.30, 0.94, 0.78, 1 },
	text = { 1, 1, 1, 1 },
	quiet = { 0.72, 0.77, 0.82, 1 },
}
Panel.COLOR = COLOR

-- Design pixels at a 1440 px tall view.
local SIZE = { height = 30, width = 820, play = 34, speed = 58, time = 68, live = 58, row = 24, font = 13, chipWidth = 78, chipHeight = 22, track = 6 }
local WIDTH_SHARE = 0.46 -- of the view, at most
local BOTTOM_SHARE = 0.055 -- of the view height, under the bar

local LIT = { play = true, speed = true, live = true } -- the controls that light up under the cursor

local floor, min, max = math.floor, math.min, math.max

local function round(value)
	return floor(value + 0.5)
end

--- Game time as m:ss.
function Panel.time(seconds)
	seconds = floor(seconds + 0.5)
	return string.format('%d:%02d', floor(seconds / 60), seconds % 60)
end

function Panel.inside(rect, x, y)
	return x >= rect[1] and x <= rect[3] and y >= rect[2] and y <= rect[4]
end

--- @param view table { viewX, viewY, scale, rewinding, menu = the speed menu is open, speeds = { ... } }
function Panel.layout(view)
	local function px(size)
		return round(size * view.scale)
	end
	local height = px(SIZE.height)
	local width = min(px(SIZE.width), round(view.viewX * WIDTH_SHARE))
	local left = round((view.viewX - width) / 2)
	local bottom = round(view.viewY * BOTTOM_SHARE)
	local top = bottom + height
	local layout = { rewinding = view.rewinding, font = px(SIZE.font), trackHeight = px(SIZE.track) }
	layout.bar = { left, bottom, left + width, top }

	local x = left
	local function take(size)
		local rect = { x, bottom, x + px(size), top }
		x = rect[3]
		return rect
	end
	layout.play = take(SIZE.play)
	layout.speed = take(SIZE.speed)
	local right = left + width
	layout.live = { right - px(SIZE.live), bottom, right, top }
	layout.time = { layout.live[1] - px(SIZE.time), bottom, layout.live[1], top }
	local gap = px(10)
	layout.track = { x + gap, bottom, layout.time[1] - gap, top }

	local chipWidth, chipHeight = px(SIZE.chipWidth), px(SIZE.chipHeight)
	local chipLeft = round((view.viewX - chipWidth) / 2)
	layout.chip = { chipLeft, bottom, chipLeft + chipWidth, bottom + chipHeight }

	-- The speeds, the fastest on top, and the row that turns the direction. The menu starts at the
	-- top edge of the bar: a cursor on its way up never leaves it.
	if view.rewinding and view.menu then
		local rows, row = {}, px(SIZE.row)
		local y = top
		rows[1] = { rect = { layout.speed[1], y, layout.speed[3], y + row }, value = 'reverse' }
		for i = 1, #view.speeds do
			y = y + row
			rows[#rows + 1] = { rect = { layout.speed[1], y, layout.speed[3], y + row }, value = view.speeds[i] }
		end
		layout.menu = rows
		layout.menuRect = { layout.speed[1], top, layout.speed[3], y + row }
	end
	return layout
end

--- What is under the cursor.
--- @return string|nil 'play', 'speed', 'track', 'live', 'bar' (the bar, beside its controls), 'menu' or 'chip'
--- @return any the speed, or 'reverse', of a menu row
function Panel.hit(layout, x, y)
	if not layout.rewinding then
		return Panel.inside(layout.chip, x, y) and 'chip' or nil
	end
	if layout.menu then
		for i = 1, #layout.menu do
			if Panel.inside(layout.menu[i].rect, x, y) then
				return 'menu', layout.menu[i].value
			end
		end
	end
	if not Panel.inside(layout.bar, x, y) then
		return nil
	end
	for _, name in ipairs({ 'play', 'speed', 'track', 'live' }) do
		if Panel.inside(layout[name], x, y) then
			return name
		end
	end
	return 'bar'
end

--- The frame at screen position `x` of the track, for a history from `first` to `head`.
function Panel.frameAt(layout, x, first, head)
	local track = layout.track
	local share = max(0, min(1, (x - track[1]) / (track[3] - track[1])))
	return round(first + share * (head - first))
end

--- A speed as its label: 2x, 0.5x, and -2x when the rewind plays backward.
function Panel.speedLabel(speed, direction)
	return string.format('%s%gx', direction < 0 and '-' or '', speed)
end

local function box(gl, rect, color)
	gl.Color(color[1], color[2], color[3], color[4])
	gl.Rect(rect[1], rect[2], rect[3], rect[4])
end

local function centre(rect)
	return (rect[1] + rect[3]) / 2, (rect[2] + rect[4]) / 2
end

--- @param state table { playing, speed, direction, first, head, playhead, framesPerSecond,
---   hover = Panel.hit name, hoverValue, hoverX = cursor x }
function Panel.draw(gl, font, layout, state)
	box(gl, layout.bar, COLOR.fill)
	if LIT[state.hover] then
		box(gl, layout[state.hover], COLOR.hover)
	end

	-- The track: the part behind the playhead is filled, the playhead is a line.
	local track = layout.track
	local middle = (track[2] + track[4]) / 2
	local half = layout.trackHeight / 2
	local span = max(1, state.head - state.first)
	local at = track[1] + (track[3] - track[1]) * max(0, min(1, (state.playhead - state.first) / span))
	box(gl, { track[1], middle - half, track[3], middle + half }, COLOR.track)
	box(gl, { track[1], middle - half, at, middle + half }, COLOR.played)
	box(gl, { at - 1, track[2] + half, at + 1, track[4] - half }, COLOR.accent)

	if layout.menu then
		box(gl, layout.menuRect, COLOR.fill)
		for i = 1, #layout.menu do
			local row = layout.menu[i]
			if state.hover == 'menu' and state.hoverValue == row.value then
				box(gl, row.rect, COLOR.hover)
			end
		end
	end

	font:Begin()
	local function print(text, rect, color)
		local x, y = centre(rect)
		font:SetTextColor(color[1], color[2], color[3], color[4])
		font:Print(text, x, y, layout.font, 'cvo')
	end
	print(state.playing and 'II' or '>', layout.play, COLOR.accent)
	print(Panel.speedLabel(state.speed, state.direction), layout.speed, COLOR.text)
	print('-' .. Panel.time((state.head - state.playhead) / state.framesPerSecond), layout.time, COLOR.text)
	print('LIVE', layout.live, COLOR.quiet)
	if layout.menu then
		for i = 1, #layout.menu do
			local row = layout.menu[i]
			if row.value == 'reverse' then
				print(state.direction < 0 and 'forward' or 'back', row.rect, COLOR.quiet)
			else
				print(Panel.speedLabel(row.value, 1), row.rect, row.value == state.speed and COLOR.accent or COLOR.text)
			end
		end
	end
	-- The time under the cursor, over the track.
	if state.hover == 'track' and state.hoverX then
		local frame = Panel.frameAt(layout, state.hoverX, state.first, state.head)
		font:SetTextColor(COLOR.quiet[1], COLOR.quiet[2], COLOR.quiet[3], 1)
		font:Print('-' .. Panel.time((state.head - frame) / state.framesPerSecond), state.hoverX, track[4] + layout.font * 0.7, layout.font, 'cvo')
	end
	font:End()
	gl.Color(1, 1, 1, 1)
end

--- The chip of the live game: a click on it starts the rewind.
function Panel.drawChip(gl, font, layout, hover)
	box(gl, layout.chip, COLOR.fill)
	if hover then
		box(gl, layout.chip, COLOR.hover)
	end
	local x, y = centre(layout.chip)
	font:Begin()
	font:SetTextColor(COLOR.quiet[1], COLOR.quiet[2], COLOR.quiet[3], 1)
	font:Print('REWIND', x, y, layout.font * 0.85, 'cvo')
	font:End()
	gl.Color(1, 1, 1, 1)
end

--- A thin frame around the view: the picture is not the live game.
function Panel.drawFrame(gl, viewX, viewY, thickness)
	local color = COLOR.accent
	gl.Color(color[1], color[2], color[3], 0.55)
	gl.Rect(0, 0, viewX, thickness)
	gl.Rect(0, viewY - thickness, viewX, viewY)
	gl.Rect(0, thickness, thickness, viewY - thickness)
	gl.Rect(viewX - thickness, thickness, viewX, viewY - thickness)
	gl.Color(1, 1, 1, 1)
end

return Panel
