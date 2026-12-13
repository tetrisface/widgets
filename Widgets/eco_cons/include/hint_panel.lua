-- The hint buttons: one per hint, stacked down from the top bar's top edge, their right ends
-- following the slanted left edge of the top bar's metal panel, clear of the minimap; slanted
-- glass like the top bar's, red. Layout is pure; the draw functions take gl and GL.

local Panel = {}

local MARGIN = 8              -- px between the buttons and the top bar or the minimap, scaled
local GAP = 2                 -- px between buttons, scaled
local PADDING = 0.3           -- of the button height, either side of the icon and of the text
local FONT_SIZE = 0.6         -- of the button height
local FALLBACK_RIGHT = 0.3    -- of the screen width: where BAR's top bar starts
local FALLBACK_HEIGHT = 0.028 -- of the screen height: a button's height without a top bar to match
local PULSE_SECONDS = 1.2
local KEY_SUFFIX = ' Ctrl+W'

local VERBS = {
  en = {assist = 'assist', place = 'place'},
  sv = {assist = 'assistera', place = 'placera'}
}

local ICONS = {
  energy = 'LuaUI/Images/energy.png',
  mMM = 'LuaUI/Images/metal.png',
  power = 'LuaUI/Images/groupicons/builder.png'
}

-- Where the buttons go: right is where a button's top-right corner sits at the top, and each lower
-- one follows the top bar's slant. topbar: {position = WG.topbar.GetPosition(), skew =
-- WG.topbar.GetSkewConfig(), elementMargin = WG.FlowUI.elementMargin} or nil; minimap:
-- {Spring.GetMiniMapGeometry()}. BAR's GetPosition()[1] is the metal panel's top-left corner plus
-- the slant over the bar's height and the element margin (gui_top_bar.lua:1541-1550).
function Panel.area(viewSizeX, viewSizeY, topbar, minimap)
  local position = topbar and topbar.position
  local scale = position and position[5] or 1
  local minimapLeft, _, minimapWidth, _, minimized = minimap[1], minimap[2], minimap[3], minimap[4], minimap[5]
  local left = minimized and 0 or minimapLeft + minimapWidth + MARGIN * scale
  if not position then
    return {
      left = left,
      right = math.floor(FALLBACK_RIGHT * viewSizeX),
      top = viewSizeY,
      height = math.floor(FALLBACK_HEIGHT * viewSizeY),
      skewTan = 0,
      scale = 1
    }
  end
  local skew = topbar.skew or {}
  local skewTan = skew.useSkew and skew.skewTan or 0
  local barHeight = position[4] - position[2]
  local panelCorner = position[1] - math.floor(barHeight * skewTan) - (topbar.elementMargin or 0)
  return {
    left = left,
    right = panelCorner - MARGIN * scale,
    top = position[4],
    height = math.floor(barHeight / 2),
    skewTan = skewTan,
    scale = scale
  }
end

-- form 'full': "assist Fusion Reactor · 4"; 'short': "assist · 4"; 'count': "4" (the glyph is drawn
-- beside it).
function Panel.label(hint, language, form)
  local count = #hint.builderIds
  if form == 'count' then
    return tostring(count)
  end
  local verb = (VERBS[language] or VERBS.en)[hint.kind]
  if form == 'short' then
    return string.format('%s · %d', verb, count)
  end
  return string.format('%s %s · %d', verb, hint.label, count)
end

-- The longest label that fits in room px, and its width; nil when not even the count does.
local function fittingLabel(hint, language, isFirst, room, iconAndPadding, measure)
  local full = Panel.label(hint, language, 'full')
  local candidates = {
    isFirst and full .. KEY_SUFFIX or full,
    full,
    Panel.label(hint, language, 'short'),
    Panel.label(hint, language, 'count')
  }
  for _, text in ipairs(candidates) do
    local width = iconAndPadding + measure(text)
    if width <= room then
      return text, width
    end
  end
end

-- One button per hint, most urgent on top. measure(text) gives the text's width in px at the
-- buttons' font size. A label too wide for the room between the minimap and the top bar gives up
-- the key, then the building's name, then the verb; a hint without room even for its count gets
-- no button.
function Panel.layout(hints, area, measure, language)
  local buttons = {}
  local height = area.height
  local padding = math.floor(height * PADDING)
  local y1 = area.top
  for i, hint in ipairs(hints) do
    local x1 = area.right + (area.top - y1) * area.skewTan
    local text, width = fittingLabel(hint, language, i == 1, x1 - area.left, height + 2 * padding, measure)
    if text then
      buttons[#buttons + 1] = {
        x0 = x1 - width,
        y0 = y1 - height,
        x1 = x1,
        y1 = y1,
        hint = hint,
        text = text,
        pulse = i == 1 and not hint.visited,
        skew = height * area.skewTan,
        padding = padding,
        icon = ICONS[hint.ecoType]
      }
      y1 = y1 - height - math.floor(GAP * area.scale)
    end
  end
  return buttons
end

function Panel.fontSize(area)
  return area.height * FONT_SIZE
end

function Panel.hit(buttons, x, y)
  for _, button in ipairs(buttons) do
    if x >= button.x0 and x <= button.x1 + button.skew and y >= button.y0 and y <= button.y1 then
      return button.hint
    end
  end
end

-- slanting like the metal panel's left edge: the bottom edge sits skew px right of the top one
local function parallelogram(gl, x0, y0, x1, y1, skew)
  gl.Vertex(x0, y1)
  gl.Vertex(x1, y1)
  gl.Vertex(x1 + skew, y0)
  gl.Vertex(x0 + skew, y0)
end

-- seconds: time for the pulse; font: a FontGL (Begin, Print, End) or nil.
function Panel.draw(gl, GL, buttons, seconds, font, fontSize)
  local glow = 0.5 + 0.5 * math.sin(seconds * 2 * math.pi / PULSE_SECONDS)
  for _, button in ipairs(buttons) do
    local x0, y0, x1, y1, skew = button.x0, button.y0, button.x1, button.y1, button.skew
    if button.pulse then
      gl.Color(0.45 + 0.4 * glow, 0.07 + 0.05 * glow, 0.07 + 0.05 * glow, 0.85 + 0.1 * glow)
    else
      gl.Color(0.32, 0.07, 0.07, 0.8)
    end
    gl.BeginEnd(GL.QUADS, parallelogram, gl, x0, y0, x1, y1, skew)
    gl.Color(1, 0.3, 0.3, button.pulse and 1 or 0.6)
    gl.BeginEnd(GL.LINE_LOOP, parallelogram, gl, x0, y0, x1, y1, skew)

    local iconSize = y1 - y0 - 2 * button.padding
    local iconX = x0 + skew / 2 + button.padding
    if button.icon then
      gl.Color(1, 1, 1, 1)
      gl.Texture(button.icon)
      gl.TexRect(iconX, y0 + button.padding, iconX + iconSize, y0 + button.padding + iconSize)
      gl.Texture(false)
    end
    if font then
      font:Begin()
      font:Print(button.text, iconX + iconSize + button.padding, (y0 + y1) / 2, fontSize, 'vo')
      font:End()
    end
  end
  gl.Color(1, 1, 1, 1)
end

local function footprintLoop(gl, groundHeight, x, z, halfX, halfZ)
  gl.Vertex(x - halfX, groundHeight(x - halfX, z - halfZ) + 2, z - halfZ)
  gl.Vertex(x + halfX, groundHeight(x + halfX, z - halfZ) + 2, z - halfZ)
  gl.Vertex(x + halfX, groundHeight(x + halfX, z + halfZ) + 2, z + halfZ)
  gl.Vertex(x - halfX, groundHeight(x - halfX, z + halfZ) + 2, z + halfZ)
end

-- Outlines every spot of each place hint on the ground. footprintOf(unitDefID, facing) gives the
-- half extents; groundHeight(x, z) the ground.
function Panel.drawSpots(gl, GL, hints, footprintOf, groundHeight)
  local drawn = false
  for _, hint in ipairs(hints) do
    if hint.kind == 'place' then
      if not drawn then
        gl.Color(1, 0.3, 0.3, 0.85)
        gl.LineWidth(2)
        drawn = true
      end
      for _, spot in ipairs(hint.spots) do
        local halfX, halfZ = footprintOf(hint.unitDefID, spot.facing)
        gl.BeginEnd(GL.LINE_LOOP, footprintLoop, gl, groundHeight, spot.x, spot.z, halfX, halfZ)
      end
    end
  end
  if drawn then
    gl.LineWidth(1)
    gl.Color(1, 1, 1, 1)
  end
end

return Panel
