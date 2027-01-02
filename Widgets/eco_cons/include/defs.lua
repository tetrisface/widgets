-- Static unit-def knowledge, built once from UnitDefs: each def's eco type and scores, the building
-- families placement extends, and which version of a family each mobile builder places.

local function sibling(name)
  return include('Widgets/eco_cons/include/' .. name .. '.lua')
end

local Numbers = sibling('numbers')

local Defs = {}

-- What three neighbours dying one after another do at most, in hits of the bare explosion: the first
-- turns the victim's armour towards it, and the engine doubles one that comes from behind (flanking).
local CHAIN_HITS = 5

-- power: build power; energy: energy makers; mMM: metal from extractors and makers
Defs.ECO_TYPES = {'power', 'energy', 'mMM'}

function Defs.unitCost(unitDef)
  local cost = unitDef and (unitDef.cost or unitDef.metalCost) or 1
  return cost > 0 and cost or 1
end

function Defs.metalMakingEfficiency(unitDef)
  return unitDef and unitDef.customParams and unitDef.customParams.energyconv_efficiency and
    tonumber(unitDef.customParams.energyconv_efficiency) or
    0
end

-- Energy per second net of the def's own upkeep: tide at the map's strength, wind at its average.
-- game: {tidal, windMin, windMax} as in Game.
function Defs.energyMake(unitDef, game)
  if not unitDef then
    return 0
  end
  local multiplier = (unitDef.customParams and unitDef.customParams.energymultiplier) or 1
  local total = (unitDef.energyMake or 0) - (unitDef.energyUpkeep or 0)
  if unitDef.tidalGenerator and unitDef.tidalGenerator > 0 and game.tidal > 0 then
    total = total + game.tidal * multiplier
  end
  if unitDef.windGenerator and unitDef.windGenerator > 0 then
    local low = math.min(game.windMin, unitDef.windGenerator)
    local high = math.min(game.windMax, unitDef.windGenerator)
    total = total + ((low + high) / 2) * multiplier
  end
  return total
end

-- How well one building of the def uses what it takes up, comparable only within an eco type: energy
-- and build power per square of ground, converters metal per energy eaten. Not per cost: a cheap
-- building pays back sooner than the next tier (wind on a windy map, the T1 construction turret), so
-- cost would keep filling the base with it after the player has moved up.
function Defs.efficiency(unitDef, ecoType, game)
  if ecoType == 'mMM' then
    return Defs.metalMakingEfficiency(unitDef)
  end
  local output = ecoType == 'energy' and Defs.energyMake(unitDef, game) or (unitDef.buildSpeed or 0)
  return Numbers.safeDivide(output, unitDef.xsize * unitDef.zsize, 0)
end

-- Half the def's width as the engine measures blast distance: to its collision volume, which is narrower than
-- the ground it covers.
local function blastHalfWidth(unitDef)
  local volume = unitDef.collisionVolume
  if not volume or volume.defaultToFootPrint or volume.defaultToSphere then
    return math.max(unitDef.xsize, unitDef.zsize) * 4
  end
  return math.max(volume.scaleX, volume.scaleZ) / 2
end

-- Distance between centres up to which neighbours of the def that die can take it with them; 0 where they
-- cannot even when packed. Solves the engine's falloff (R - d) / (R - d * edge) for the distance d that
-- leaves just enough damage to kill.
function Defs.chainReach(unitDef, weaponDefNames)
  local name = unitDef.deathExplosion or ''
  local explosion = weaponDefNames[name] or weaponDefNames[name:lower()]
  local damage = explosion and explosion.damages[unitDef.armorType] or 0
  local neededShare = Numbers.safeDivide(unitDef.health or 0, CHAIN_HITS * damage, 1)
  if neededShare >= 1 then
    return 0
  end
  local radius, edge = explosion.damageAreaOfEffect, explosion.edgeEffectiveness
  local reach = radius * (1 - neededShare) / (1 - neededShare * edge) + blastHalfWidth(unitDef)
  return reach >= math.min(unitDef.xsize, unitDef.zsize) * 8 and reach or 0
end

-- armfus, corfus and legfus_scav are one family: the same building in another faction's or the
-- scavengers' version. Anchors are matched by family; the builder places its own version.
function Defs.familyKey(unitName)
  local name = unitName:gsub('_scav$', '')
  name = name:gsub('^arm', '')
  name = name:gsub('^cor', '')
  name = name:gsub('^leg', '')
  return name
end

function Defs.isScavVersion(unitName)
  return unitName:sub(-5) == '_scav'
end

-- Anything immobile, which includes nano turrets (the engine does not flag those as buildings).
-- Extractors and geothermal need a spot and factories are the player's strategy, so those are never placed.
function Defs.isPlaceable(unitDef)
  return not unitDef.canMove and not unitDef.isFactory and (unitDef.extractsMetal or 0) == 0 and
    not (unitDef.customParams or {}).geothermal
end

local function buildsMobileBuilders(unitDef, unitDefs)
  for _, optionDefID in ipairs(unitDef.buildOptions or {}) do
    local option = unitDefs[optionDefID]
    if option and option.isBuilder and option.canMove then
      return true
    end
  end
  return false
end

-- The def's eco type, or nil when it is none. A factory counts as build power one step removed when
-- it makes the constructors that build the rest.
function Defs.ecoTypeOf(unitDef, unitDefs, game)
  if unitDef.isFactory then
    return buildsMobileBuilders(unitDef, unitDefs) and 'power' or nil
  end
  if unitDef.isBuilder or (unitDef.buildSpeed or 0) > 0 then
    return 'power'
  end
  if Defs.energyMake(unitDef, game) > 0 then
    return 'energy'
  end
  if (unitDef.extractsMetal or 0) > 0 or (unitDef.metalMake or 0) > 0 or Defs.metalMakingEfficiency(unitDef) > 0 then
    return 'mMM'
  end
end

-- What one building of the def does for each eco type per unit of cost, 0..1; whatever builds scores
-- 1.01 as build power.
local function scoresOf(unitDef, game)
  local cost = Defs.unitCost(unitDef)
  local power = #(unitDef.buildOptions or {}) > 0 and 1.01 or Numbers.interpolate(unitDef.buildSpeed or 0, 0, 1000, 0, 1)
  local energy = Numbers.clamp01(Numbers.safeDivide(Defs.energyMake(unitDef, game), cost, 0) * 3)
  local metal = Numbers.clamp01(math.max(
    Numbers.safeDivide(unitDef.extractsMetal or 0, cost, 0) * 50,
    Numbers.safeDivide(unitDef.metalMake or unitDef.makesMetal or 0, cost, 0) * 50,
    Defs.metalMakingEfficiency(unitDef) * 50
  ))
  return power, energy, metal
end

-- family -> the unitDefID the builder places for it, its scavenger version where it has one
local function placeableOptions(builderDef, unitDefs, familyEcoType)
  local byFamily = {}
  for _, optionDefID in ipairs(builderDef.buildOptions) do
    local option = unitDefs[optionDefID]
    local family = option and Defs.familyKey(option.name)
    if family and familyEcoType[family] then
      local current = byFamily[family]
      if not current or (Defs.isScavVersion(option.name) and not Defs.isScavVersion(unitDefs[current].name)) then
        byFamily[family] = optionDefID
      end
    end
  end
  return byFamily
end

function Defs.build(unitDefs, game, weaponDefNames)
  local defs = {
    ecoType = {},                                  -- unitDefID -> eco type
    ofType = {power = {}, energy = {}, mMM = {}},  -- eco type -> {unitDefID...}
    score = {power = {}, energy = {}, mMM = {}},   -- eco type -> unitDefID -> score
    unitLimit = {},                                -- unitDefID -> how many a team may own
    upgradableFrom = {},                           -- tech 1 extractors and geothermals
    upgradableTo = {},                             -- tech 2 extractors and geothermals
    familyDefIds = {},          -- family -> {unitDefID...}: a building in every faction's and the scavengers' version
    familyEcoType = {},         -- family -> eco type
    familyEfficiency = {},      -- family -> Defs.efficiency of its best version
    familyChainReach = {},      -- family -> the longest Defs.chainReach of its versions
    placeableByBuilderDef = {}  -- mobile builder unitDefID -> family -> the unitDefID it builds for that family
  }

  for unitDefID, unitDef in pairs(unitDefs) do
    defs.score.power[unitDefID], defs.score.energy[unitDefID], defs.score.mMM[unitDefID] = scoresOf(unitDef, game)

    local customParams = unitDef.customParams or {}
    -- the game enforces the def's own limit from customParams; maxThisUnit holds only the engine's
    defs.unitLimit[unitDefID] = math.min(unitDef.maxThisUnit, tonumber(customParams.maxthisunit) or math.huge)
    if unitDef.extractsMetal > 0 or customParams.geothermal then
      if customParams.techlevel == '1' then
        defs.upgradableFrom[unitDefID] = true
      elseif customParams.techlevel == '2' then
        defs.upgradableTo[unitDefID] = true
      end
    end

    local ecoType = Defs.ecoTypeOf(unitDef, unitDefs, game)
    if ecoType then
      defs.ecoType[unitDefID] = ecoType
      table.insert(defs.ofType[ecoType], unitDefID)
      if Defs.isPlaceable(unitDef) then
        local family = Defs.familyKey(unitDef.name)
        defs.familyDefIds[family] = defs.familyDefIds[family] or {}
        table.insert(defs.familyDefIds[family], unitDefID)
        defs.familyEcoType[family] = ecoType
        defs.familyEfficiency[family] = math.max(defs.familyEfficiency[family] or 0, Defs.efficiency(unitDef, ecoType, game))
        defs.familyChainReach[family] = math.max(defs.familyChainReach[family] or 0, Defs.chainReach(unitDef, weaponDefNames))
      end
    end
  end

  for unitDefID, unitDef in pairs(unitDefs) do
    if unitDef.isBuilder and unitDef.canMove and unitDef.buildOptions then
      defs.placeableByBuilderDef[unitDefID] = placeableOptions(unitDef, unitDefs, defs.familyEcoType)
    end
  end
  return defs
end

return Defs
