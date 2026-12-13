-- luacheck: globals setmetatable
-- The team's assisting builders: a record per unit plus a stable iteration order, kept in step here
-- and only here.

local Roster = {}
Roster.__index = Roster

-- Factories build in place, so they are never sent to assist.
function Roster.isAssistingBuilder(unitDef)
  return unitDef ~= nil and unitDef.isBuilder and unitDef.canAssist and not unitDef.isFactory
end

-- newSetList: common/SetList.lua's NewSetList, whose Remove swaps the last key into the gap.
function Roster.new(newSetList)
  return setmetatable({records = {}, order = newSetList()}, Roster)
end

function Roster:get(unitId)
  return self.records[unitId]
end

function Roster:count()
  return self.order.count
end

-- The builder's record, added when the unit is one; nil for any other unit.
function Roster:add(unitId, unitDefId, unitDef)
  local existing = self.records[unitId]
  if existing or not Roster.isAssistingBuilder(unitDef) then
    return existing
  end
  local builder = {id = unitId, def = unitDef, defID = unitDefId, lastOrder = 0}
  self.records[unitId] = builder
  self.order:Add(unitId)
  return builder
end

function Roster:remove(unitId)
  self.records[unitId] = nil
  self.order:Remove(unitId)
end

local function nextBuilder(roster, index)
  index = index + 1
  local unitId = roster.order.list[index]
  if unitId ~= nil then
    return index, roster.records[unitId]
  end
end

-- for index, builder in roster:iterate(). A builder removed during the loop swap-moves the last one
-- into its slot, which this pass then skips: none is visited twice and none comes back nil.
function Roster:iterate()
  return nextBuilder, self, 0
end

return Roster
