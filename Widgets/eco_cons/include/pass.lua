-- luacheck: globals dofile setmetatable
-- One builder pass: which target each builder works on, the build power on each, and whether
-- finishing a target stalls a resource. Engine reads for the forecast are made once per pass.

local function sibling(name)
  local path = 'LuaUI/Widgets/eco_cons/include/' .. name .. '.lua'
  if VFS and VFS.Include then
    return VFS.Include(path)
  end
  return dofile((path:gsub('^LuaUI/', '')))
end

local Economy = sibling('economy')

local Pass = {}
Pass.__index = Pass

-- engine: Spring. context: {teamId, unitDefs, roster}. targetBuildSpeed: targetId -> build power on
-- it; total: the roster's whole build power.
function Pass.new(engine, context, targetBuildSpeed, total)
  local pass = setmetatable({
    engine = engine,
    context = context,
    targetBuildSpeed = targetBuildSpeed,
    total = total,
    busy = 0,
    forecasts = {},
    willMStall = false,
    willEStall = false
  }, Pass)
  for _, buildSpeed in pairs(targetBuildSpeed) do
    pass.busy = pass.busy + buildSpeed
  end
  -- share of the roster's build power that is building something
  pass.utilization = total > 0 and pass.busy / total or 0
  return pass
end

-- Reads every builder's current target, recorded on its roster entry as builder.targetId, and
-- forecasts whether finishing any of them stalls metal (willMStall) or energy (willEStall).
function Pass.read(engine, context)
  local targetBuildSpeed, total = {}, 0
  for _, builder in context.roster:iterate() do
    local buildSpeed = builder.def.buildSpeed
    builder.targetId = engine.GetUnitIsBuilding(builder.id)
    total = total + buildSpeed
    if builder.targetId then
      targetBuildSpeed[builder.targetId] = (targetBuildSpeed[builder.targetId] or 0) + buildSpeed
    end
  end
  local pass = Pass.new(engine, context, targetBuildSpeed, total)
  for targetId in pairs(targetBuildSpeed) do
    local _, metalStall, energyStall = pass:forecast(targetId)
    pass.willMStall = pass.willMStall or metalStall
    pass.willEStall = pass.willEStall or energyStall
  end
  return pass
end

function Pass:defOf(unitId)
  return self.context.unitDefs[self.engine.GetUnitDefID(unitId)]
end

-- Seconds until the target is finished at the build power on it this pass.
function Pass:secondsLeft(targetId, targetDef)
  local _, _, _, _, build = self.engine.GetUnitHealth(targetId)
  return Economy.secondsLeft(build, targetDef or self:defOf(targetId), self.targetBuildSpeed[targetId] or 0)
end

-- Each resource's flow, from the team totals and every unit's own make and use.
function Pass:flows()
  if self.flowsRead then
    return self.flowsRead
  end
  local engine, teamId = self.engine, self.context.teamId
  local metalNet, energyNet = 0, 0
  for _, unitId in ipairs(engine.GetTeamUnits(teamId)) do
    local metalMake, metalUse, energyMake, energyUse = engine.GetUnitResources(unitId)
    metalNet = metalNet + (metalMake or 0) - (metalUse or 0)
    energyNet = energyNet + (energyMake or 0) - (energyUse or 0)
  end
  local function flow(resourceType, unitNet)
    local current, _, pull, income, _, _, _, received = engine.GetTeamResources(teamId, resourceType)
    return Economy.flow(current or 0, pull or 0, income or 0, received or 0, unitNet)
  end
  self.flowsRead = {metal = flow('metal', metalNet), energy = flow('energy', energyNet)}
  return self.flowsRead
end

-- What the builders draw now, metal and energy per second, beyond what their defs make.
function Pass:builderDraw()
  if self.builderDrawRead then
    return self.builderDrawRead[1], self.builderDrawRead[2]
  end
  local metal, energy = 0, 0
  for _, builder in self.context.roster:iterate() do
    local metalMake, metalUse, energyMake, energyUse = self.engine.GetUnitResources(builder.id)
    metal = metal + (metalUse or 0) - (metalMake or 0) + (builder.def.metalMake or 0)
    energy = energy + (energyUse or 0) - (energyMake or 0) + (builder.def.energyMake or 0)
  end
  self.builderDrawRead = {metal, energy}
  return metal, energy
end

-- Whether finishing the target at its build power stalls either resource, metal, energy.
function Pass:forecast(targetId)
  local cached = self.forecasts[targetId]
  if cached then
    return cached[1], cached[2], cached[3]
  end
  local targetDef = self:defOf(targetId)
  local secondsLeft = self:secondsLeft(targetId, targetDef)
  local metal, energy = Economy.targetDrain(targetDef, self.targetBuildSpeed[targetId])
  local flows = self:flows()
  local builderMetal, builderEnergy = self:builderDraw()
  local energyStall = Economy.willStall(flows.energy, energy, secondsLeft, builderEnergy)
  local metalStall = Economy.willStall(flows.metal, metal, secondsLeft, builderMetal)
  self.forecasts[targetId] = {metalStall or energyStall, metalStall, energyStall}
  return metalStall or energyStall, metalStall, energyStall
end

-- The build points per second at work, the metal and energy they draw and the roster's whole build
-- power, read now; nil while nothing is under construction.
function Pass:drains()
  local busy, metal, energy = 0, 0, 0
  for targetId, buildSpeed in pairs(self.targetBuildSpeed) do
    local def = self:defOf(targetId)
    if def then
      busy = busy + buildSpeed
      metal = metal + buildSpeed * def.metalCost / def.buildTime
      energy = energy + buildSpeed * def.energyCost / def.buildTime
    end
  end
  if busy <= 0 then
    return nil
  end
  return {busy = busy, metal = metal, energy = energy, total = self.total}
end

return Pass
