-- luacheck: globals dofile
-- The team's economy as eco cons judges it: one sample every RESOURCE_SAMPLE_INTERVAL frames gives
-- levels, trends, stalls and leaks, and how much each eco type is needed; and the arithmetic of
-- whether finishing a target stalls a resource. Pure: the caller reads the engine and passes numbers.

local function sibling(name)
  local path = 'LuaUI/Widgets/eco_cons/include/' .. name .. '.lua'
  if VFS and VFS.Include then
    return VFS.Include(path)
  end
  return dofile((path:gsub('^LuaUI/', '')))
end

local Numbers = sibling('numbers')
local interpolate, safeDivide = Numbers.interpolate, Numbers.safeDivide

local Economy = {}

local STALL_LEVEL = 0.01           -- resource fraction below this == stalling
local LEAK_LEVEL = 0.99            -- resource fraction above this == leaking
local METAL_LEVEL_FULL = 0.96      -- metal level at which the conversion floor may be raised
local POWER_NEED_AFFORDABLE_FLOOR = 0.75 -- minimum buildpower priority when eco can afford it
local STALL_RUNWAY_SECONDS = 2     -- storage empties within this at the current pull == already stalling
-- Storage is judged by how long it covers a drain: many seconds early in a game, milliseconds
-- late, when the flows dwarf the storage.
local STORAGE_URGENT_SECONDS = 5   -- lasting this or less: energy need 1, and no more build power assisted
local STORAGE_CALM_SECONDS = 60    -- lasting this or more: energy need 0.5
local TREND_WINDOW = 5             -- samples in the income/expense trend window
local TREND_DEADBAND = 0.001       -- |mean(income - expense)| below this fraction of storage per second counts as flat

-- energy conversion (mmLevel is the storage fraction converters may not eat below;
-- the game converts at most 2 * (1 - mmLevel) * energyStorage per second, whatever the converter count)
local MM_LEVEL_BIAS = 0.12         -- margin above mmLevel before energy counts as surplus
local MM_LEVEL_MIN = 0.12          -- top bar UI floor for the conversion level
local MM_LEVEL_MAX = 0.75          -- MM_LEVEL_MAX + MM_LEVEL_BIAS must stay below LEAK_LEVEL
local MM_LEVEL_STEP = 0.02         -- conversion level change per resource sample
local MM_SATURATION = 0.95         -- mmUse / mmCapacity at or above this == converters saturated

-- A resource as GetTeamResources returns it. supply is own income plus what allies hand over: all
-- that expense may draw on.
function Economy.resource(current, storage, pull, income, expense, _shareSlider, _sent, received)
  current = current or 0
  storage = storage or 0
  income = income or 0
  expense = expense or 0
  local localDelta = income - expense
  local level = safeDivide(current, storage, 0)
  return {
    current = current,
    storage = storage,
    expenseWanted = pull or 0,
    income = income,
    expenseActual = expense,
    supply = income + (received or 0),
    localDelta = localDelta,
    level = level,
    isOverflowing = level > LEAK_LEVEL,
    isLocallyPositive = localDelta > 0,
    isLocallyNegative = localDelta < 0
  }
end

-- Converter state as published by game_energy_conversion.lua (BAR converter defs carry no
-- energyUpkeep, so unit-def upkeep sums cannot tell whether converters are saturated).
function Economy.conversion(level, use, capacity)
  use = use or 0
  capacity = capacity or 0
  return {
    available = level ~= nil,
    level = level or 0,
    use = use,
    capacity = capacity,
    saturated = use >= capacity * MM_SATURATION, -- true with zero converters: nothing throttles the surplus
    floor = math.min((level or 0) + MM_LEVEL_BIAS, LEAK_LEVEL)
  }
end

-- The last TREND_WINDOW samples' net flow (income - expense) per resource.
function Economy.newTrendWindow()
  return {metal = {}, energy = {}, cursor = 0}
end

function Economy.recordTrend(window, metal, energy)
  window.cursor = (window.cursor % TREND_WINDOW) + 1
  window.metal[window.cursor] = metal.localDelta
  window.energy[window.cursor] = energy.localDelta
end

-- Sign of the windowed mean: 1 rising, -1 falling, 0 flat (within the dead band).
function Economy.trendSign(samples, deadband)
  local count = #samples
  if count == 0 then
    return 0
  end
  local sum = 0
  for i = 1, count do
    sum = sum + samples[i]
  end
  local mean = sum / count
  if mean > deadband then
    return 1
  end
  if mean < -deadband then
    return -1
  end
  return 0
end

-- What each resource has to spare per second for assisting. Storage counts until it would last less
-- than STORAGE_URGENT_SECONDS: most of what there is to spend in the opening, next to nothing against
-- the flows late in a game. Assisting can be undone within seconds, so unlike placed build power it
-- may live off storage. What converters use is spare too: they shut off on their own.
function Economy.assistSpare(metal, energy, conversion)
  return
    metal.supply + metal.current / STORAGE_URGENT_SECONDS - metal.expenseActual,
    energy.supply + energy.current / STORAGE_URGENT_SECONDS + conversion.use - energy.expenseActual
end

-- Energy wanted for anything but conversion beyond what comes in, per second. Converters shut off
-- on their own below their level, so energy they use is surplus, not demand.
function Economy.energyShortfall(energy, conversion)
  return math.max(energy.expenseWanted, energy.expenseActual) - conversion.use - energy.supply
end

-- Build power the given spare resources per second can feed on top of what the team has; nil while
-- nothing is under construction, since then nothing tells what a build point costs. One build point
-- of the current targets costs a known amount of metal and energy, so each resource's spare says how
-- many more build points per second it could feed, and the tighter one rules. Negative while the
-- resources are the bottleneck. drains: Pass:drains().
function Economy.buildPowerFeedable(metalSpare, energySpare, drains)
  if not drains then
    return nil
  end
  local feedable = drains.busy * math.min(
    safeDivide(metalSpare, drains.metal, math.huge),
    safeDivide(energySpare, drains.energy, math.huge)
  )
  return feedable - (drains.total - drains.busy)
end

-- Build power to place. Storage is no supply here: placed build power stays once the storage is
-- empty, and past break-even it only turns a surplus into a stall.
function Economy.buildPowerShortfall(metal, energy, drains)
  return Economy.buildPowerFeedable(metal.supply - metal.expenseActual, energy.supply - energy.expenseActual, drains)
end

local function drainPressure(resource)
  if resource.current <= 0 then
    return 0
  end
  return interpolate((resource.expenseActual - resource.income) / resource.current, 0, 10, 1, 0)
end

local function judge(resource, samples)
  resource.trend = Economy.trendSign(samples, TREND_DEADBAND * resource.storage)
  resource.stalling = resource.level < STALL_LEVEL and resource.trend <= 0
  resource.leaking = resource.isOverflowing and resource.trend > 0
  return resource
end

local function powerNeed(eco, drains, convertersRun, needMM)
  local metal, energy = eco.metal, eco.energy
  local metalSpare, energySpare = Economy.assistSpare(metal, energy, eco.conversion)
  local feedable = Economy.buildPowerFeedable(metalSpare, energySpare, drains)
  if metal.stalling or energy.stalling or metalSpare <= 0 or energySpare <= 0 or (feedable and feedable <= 0) then
    return 0
  end

  local metalPressure = metal.trend < 0 and drainPressure(metal) or metal.level
  local energyPressure = energy.trend < 0 and drainPressure(energy) or energy.level
  if convertersRun and not needMM and energy.trend >= 0 then
    energyPressure = metal.level
  end
  return math.max(POWER_NEED_AFFORDABLE_FLOOR, Numbers.clamp01(metalPressure * energyPressure))
end

-- energy and metal-maker need, while converters are running and energy is not short
local function convertingNeeds(metal, energy, conversion)
  local energyNeed = interpolate(1 - (energy.level - conversion.floor) - (conversion.saturated and 0.5 or 0), 0, 1, 0, 0.5)
  if not (energy.isLocallyPositive and energy.income > math.max(energy.expenseActual, energy.expenseWanted)) then
    return energyNeed, interpolate(energy.level, conversion.floor, 1, 0.5, 1)
  end
  local bothUnmet =
    energy.expenseWanted > energy.expenseActual and metal.expenseWanted > metal.expenseActual and
    energy.expenseActual > 0 and metal.expenseActual > 0
  if not bothUnmet then
    return energyNeed, interpolate(energy.level, conversion.floor, 1, 0.75, 1)
  end
  -- both pulls go unmet: split by how far each is from being met
  local energyRatio = energy.expenseWanted / energy.expenseActual
  local metalRatio = metal.expenseWanted / metal.expenseActual
  local ratioTotal = energyRatio + metalRatio
  if ratioTotal > 0 then
    return energyRatio / ratioTotal, metalRatio / ratioTotal
  end
  return energyNeed, 0
end

local function energyAndMMNeed(eco, convertersRun, willMStall, willEStall)
  local metal, energy, conversion = eco.metal, eco.energy, eco.conversion
  if energy.stalling then
    return 1, 0
  end

  local shortfall = Economy.energyShortfall(energy, conversion)
  if shortfall > 0 then
    -- a real shortage, however full the storage still is; how urgent depends on how long it lasts
    return interpolate(energy.current / shortfall, STORAGE_URGENT_SECONDS, STORAGE_CALM_SECONDS, 1, 0.5), 0
  end

  local metalOverflowing = metal.leaking or metal.isOverflowing
  local energyAboveMMLevel = energy.level > conversion.floor
  -- draining above the converters' level without a shortage: the converters are using the surplus
  local energyInvestmentBlocked = energy.isOverflowing or energy.leaking or (energyAboveMMLevel and energy.isLocallyNegative)
  if energyInvestmentBlocked then
    if not metalOverflowing and energyAboveMMLevel and conversion.saturated and not willEStall then
      return 0, interpolate(energy.level, conversion.floor, 1, 0.75, 1)
    end
    return 0, 0
  end

  if willEStall or energy.trend < 0 then
    return interpolate(energy.level, 0, conversion.floor, 1, 0.75), 0
  end

  local energyNeed, mMMNeed
  if convertersRun then
    energyNeed, mMMNeed = convertingNeeds(metal, energy, conversion)
  elseif energy.trend > 0 then
    energyNeed, mMMNeed = interpolate(energy.level, 0, conversion.floor, 1, 0.75), 0
  else
    energyNeed, mMMNeed = willMStall and interpolate(energy.level, 0, conversion.floor, 1, 0.75) or 0.5, 0
  end

  -- don't build more of a resource type that is already overflowing
  if energy.leaking or energy.isOverflowing then
    energyNeed = 0
  end
  if metalOverflowing then
    mMMNeed = 0
  end
  return energyNeed, mMMNeed
end

-- One sample, judged: {metal, energy, conversion, needEnergy, need = {power, energy, mMM}}, where
-- metal and energy are the given snapshots with trend (-1, 0, 1), stalling and leaking added.
-- input: {metal, energy, conversion, window (with this sample recorded), drains (Pass:drains()),
-- willMStall, willEStall (the last builder pass's forecast)}.
function Economy.sample(input)
  local metal = judge(input.metal, input.window.metal)
  local energy = judge(input.energy, input.window.energy)
  local conversion = input.conversion

  local convertersRun = conversion.saturated and energy.level > conversion.floor
  local needMM = convertersRun and not metal.isOverflowing and (energy.trend >= 0 or energy.leaking or metal.stalling)
  local eco = {
    metal = metal,
    energy = energy,
    conversion = conversion,
    needEnergy = energy.stalling or Economy.energyShortfall(energy, conversion) > 0 or
      not (energy.isOverflowing or energy.leaking or (energy.level > conversion.floor and energy.isLocallyNegative))
  }
  local energyNeed, mMMNeed = energyAndMMNeed(eco, convertersRun, input.willMStall, input.willEStall)
  eco.need = {
    power = powerNeed(eco, input.drains, convertersRun, needMM),
    energy = energyNeed,
    mMM = mMMNeed
  }
  return eco
end

-- Until the first sample: nothing stalls, both resources count as leaking so nothing is reclaimed
-- for them, and every eco type is needed middlingly.
function Economy.initial()
  return {
    metal = {level = 0.5, stalling = false, leaking = true},
    energy = {level = 0.5, stalling = false, leaking = true},
    needEnergy = true,
    need = {power = 0.5, energy = 0.5, mMM = 0.5}
  }
end

-- Conversion level to request, or nil to leave it alone. Raises the floor while metal is
-- full so converters keep energy in storage; lowers it while energy overflows and the
-- floor (not converter capacity) is what throttles conversion. Without converters the level
-- throttles nothing, so a manual setting is left alone.
function Economy.nudgedConversionLevel(conversion, metalLevel, energyLeaking)
  if conversion.capacity <= 0 then return end
  local level = conversion.level
  if metalLevel >= METAL_LEVEL_FULL and not energyLeaking then
    if level >= MM_LEVEL_MAX then return end
    return math.min(MM_LEVEL_MAX, level + MM_LEVEL_STEP)
  end
  if energyLeaking and metalLevel < METAL_LEVEL_FULL and not conversion.saturated then
    if level <= MM_LEVEL_MIN then return end
    return math.max(MM_LEVEL_MIN, level - MM_LEVEL_STEP)
  end
end

-- A resource as stall prediction sees it: current is what is stored, change the team's net flow
-- per second (every unit's make minus use, plus what allies hand over).
function Economy.flow(current, pull, income, received, unitNet)
  local drainRate = pull - income
  return {
    current = current,
    change = received + unitNet,
    alreadyInStall = drainRate > 0 and current < drainRate * STALL_RUNWAY_SECONDS
  }
end

-- Whether drawing consumption per second for secondsLeft empties the resource. released is what the
-- builders draw now, which the target's drain replaces.
function Economy.willStall(flow, consumption, secondsLeft, released)
  local after = flow.current + secondsLeft * (flow.change - consumption + released)
  return (flow.alreadyInStall or after < 0) and consumption > 1
end

function Economy.secondsLeft(build, targetDef, buildSpeed)
  return (1 - build) * targetDef.buildTime / buildSpeed
end

-- metal and energy per second a target draws at the given build speed
function Economy.targetDrain(targetDef, buildSpeed)
  local speed = targetDef.buildTime / buildSpeed
  return targetDef.metalCost / speed, targetDef.energyCost / speed
end

return Economy
