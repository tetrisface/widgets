-- Numeric helpers shared by the eco cons modules.
local Numbers = {}

-- value mapped linearly from [inMin, inMax] onto [outMin, outMax], clamped to the input range
function Numbers.interpolate(value, inMin, inMax, outMin, outMax)
  local clamped = value < inMin and inMin or (value > inMax and inMax or value)
  return outMin + (clamped - inMin) / (inMax - inMin) * (outMax - outMin)
end

function Numbers.clamp01(value)
  if not value or value < 0 then
    return 0
  end
  if value > 1 then
    return 1
  end
  return value
end

function Numbers.safeDivide(numerator, denominator, fallback)
  if denominator and denominator ~= 0 then
    return numerator / denominator
  end
  return fallback or 0
end

return Numbers
