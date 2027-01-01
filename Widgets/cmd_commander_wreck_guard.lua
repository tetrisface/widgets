-- luacheck: no self

function widget:GetInfo()
	return {
		name = 'Commander Wreck Guard',
		desc = 'Keeps your units from reclaiming commander wrecks. Hold Space and click the wreck to reclaim all but the last part of it',
		author = 'tetrisface',
		date = '2027-01-01',
		license = 'Public Domain',
		layer = 1, -- answers an idle turret after ImmobileBuilder (0) and sees a click before CommandInsert (5)
		enabled = true
	}
end

local Echo = Spring.Echo
local GetFeatureDefID = Spring.GetFeatureDefID
local GetFeatureHealth = Spring.GetFeatureHealth
local GetFeaturePosition = Spring.GetFeaturePosition
local GetFeatureRadius = Spring.GetFeatureRadius
local GetFeatureResources = Spring.GetFeatureResources
local GetFeatureResurrect = Spring.GetFeatureResurrect
local GetFeaturesInCylinder = Spring.GetFeaturesInCylinder
local GetGameFrame = Spring.GetGameFrame
local GetMyTeamID = Spring.GetMyTeamID
local GetTeamUnitsByDefs = Spring.GetTeamUnitsByDefs
local GetUnitCurrentCommand = Spring.GetUnitCurrentCommand
local GetUnitDefID = Spring.GetUnitDefID
local GetUnitPosition = Spring.GetUnitPosition
local GiveOrderArrayToUnit = Spring.GiveOrderArrayToUnit
local ValidFeatureID = Spring.ValidFeatureID
local bitAnd = math.bit_and

local CMD_FIGHT, CMD_INSERT, CMD_MOVE, CMD_RECLAIM = CMD.FIGHT, CMD.INSERT, CMD.MOVE, CMD.RECLAIM
local CMD_REMOVE, CMD_REPAIR = CMD.REMOVE, CMD.REPAIR
local OPT_ALT, OPT_CTRL, OPT_INTERNAL, OPT_META = CMD.OPT_ALT, CMD.OPT_CTRL, CMD.OPT_INTERNAL, CMD.OPT_META
local AT_POSITION = {'alt'} -- an INSERT with this option counts places in the queue, -1 is the end
local FEATURE_ID_OFFSET = (Engine.FeatureSupport and Engine.FeatureSupport.noOffsetForFeatureID) and 0 or Game.maxUnits

local LEAVE_SHARE = 0.1    -- of a wreck that is reclaimed on purpose
local LEAD_FRAMES = 20     -- from a look at the wreck until an order has stopped its builders, with room to spare
local POLL_FRAMES = 5
local HELP_FRAMES = 15     -- between two searches for work for the guarded turrets
local SETTLE_FRAMES = 15   -- a unit is left alone this long while its orders are on their way
local WALK_MARGIN = 300    -- a builder this far out of reach of the wreck is looked at already
local REACH_MARGIN = 24    -- a turret this far out of reach counts as in reach
local ARRIVED = 128        -- a fight this close to its end cannot walk away from the wreck
local MAX_TARGETS = 20     -- wrecks a unit gets in place of an area order; the area stays behind them
local QUEUE_LOOK = 3       -- an area further back waits, the work in front of it may take long
local QUEUE_SCAN = 200

local reach, immobile, reclaimSpeed, canAssist = {}, {}, {}, {} -- by unitDefID, of units that reclaim
local reclaimerDefIDs = {}
local isCommander = {}     -- by unit name

local newFeatures = {}
local wrecks = {}          -- featureID -> {x, z, radius}, the commander wrecks on the map
local permitted = {}       -- featureID -> {unitID -> true}, the units the player sent to reclaim it
local guarded = {}         -- turrets on a FIGHT order that skips every wreck that can be resurrected
local suspects = {}        -- units that got an order which may touch a commander wreck
local settledAt = {}       -- unitID -> frame

--------------------------------------------------------------------------------
-- Looking
--------------------------------------------------------------------------------

local function decodeFeatureId(param)
	if FEATURE_ID_OFFSET > 0 then
		return param and param >= FEATURE_ID_OFFSET and param - FEATURE_ID_OFFSET or nil
	end
	-- no-offset engines share the id space with units; a live feature id is the best available test
	return param and ValidFeatureID(param) and param or nil
end

local function isWithin(x1, z1, x2, z2, distance)
	return (x1 - x2) ^ 2 + (z1 - z2) ^ 2 <= distance ^ 2
end

local function touchesWreck(x, z, radius)
	for _, wreck in pairs(wrecks) do
		if isWithin(x, z, wreck.x, wreck.z, radius + wreck.radius) then return true end
	end
	return false
end

-- Meta and Ctrl together make an area reclaim that takes enemy units only.
local function takesWrecks(bits)
	return bitAnd(bits, OPT_META) == 0 or bitAnd(bits, OPT_CTRL) == 0
end

local function isPermitted(featureID, unitID)
	return permitted[featureID] ~= nil and permitted[featureID][unitID] == true
end

-- What an area reclaim of the engine takes, without commanders and wrecks that are being resurrected.
local function isFreeWreck(featureID, ctrl)
	local def = FeatureDefs[GetFeatureDefID(featureID)]
	if wrecks[featureID] or not def or not def.reclaimable or not (ctrl or def.autoreclaim) then return false end
	local _, _, resurrectProgress = GetFeatureHealth(featureID)
	local scavGuard = WG['scav_constructor_guard']
	return resurrectProgress == 0 and not (scavGuard and scavGuard.isProtectedFeature(featureID))
end

-- The nearest of `items` ({id, x, z, radius}), and its index.
local function nearest(items, x, z, limit)
	local best, bestIndex, bestDistance
	for i = 1, #items do
		local item = items[i]
		local distance = (item.x - x) ^ 2 + (item.z - z) ^ 2
		if (not best or distance < bestDistance) and (not limit or distance <= (limit + item.radius) ^ 2) then
			best, bestIndex, bestDistance = item, i, distance
		end
	end
	return best, bestIndex
end

-- The free wrecks in a circle, each the nearest to the one before, and whether there are more.
local function targetsIn(unitID, x, z, radius, ctrl)
	local atX, _, atZ = GetUnitPosition(unitID)
	local defID = GetUnitDefID(unitID)
	local free, route = {}, {}
	for _, featureID in ipairs(GetFeaturesInCylinder(x, z, radius)) do
		if isFreeWreck(featureID, ctrl) then
			local featureX, _, featureZ = GetFeaturePosition(featureID)
			local item = {id = featureID, x = featureX, z = featureZ, radius = GetFeatureRadius(featureID)}
			if not immobile[defID] or isWithin(atX, atZ, item.x, item.z, reach[defID] + item.radius) then
				free[#free + 1] = item
			end
		end
	end
	while #free > 0 and #route < MAX_TARGETS do
		local target, index = nearest(free, atX, atZ)
		free[index] = free[#free]
		free[#free] = nil
		route[#route + 1] = target
		atX, atZ = target.x, target.z
	end
	return route, #free > 0
end

--------------------------------------------------------------------------------
-- Ordering
--------------------------------------------------------------------------------

local function give(unitID, orders)
	settledAt[unitID] = GetGameFrame() + SETTLE_FRAMES
	GiveOrderArrayToUnit(unitID, orders)
end

-- Internal orders, as the engine's own picks are: a unit on repeat does not queue them again.
local function addReclaims(orders, targets, position)
	for i = 1, #targets do
		local place = position < 0 and position or position + i - 1
		orders[#orders + 1] = {CMD_INSERT, {place, CMD_RECLAIM, OPT_INTERNAL, targets[i].id + FEATURE_ID_OFFSET}, AT_POSITION}
	end
	return orders
end

-- Orders that reclaim an area {x, y, z, radius} without its commander wrecks, for the end of a mobile
-- unit's queue and the front of a turret's. Nil when the area has no commander wreck.
local function areaOrders(unitID, area, ctrl)
	if not touchesWreck(area[1], area[3], area[4]) then return nil end
	local targets, hasMore = targetsIn(unitID, area[1], area[3], area[4], ctrl)
	local position = immobile[GetUnitDefID(unitID)] and 0 or -1
	local orders = addReclaims({}, targets, position)
	if hasMore then
		local bits = OPT_INTERNAL + (ctrl and OPT_CTRL or 0)
		orders[#orders + 1] = {CMD_INSERT, {position < 0 and position or #targets, CMD_RECLAIM, bits, area[1], area[2], area[3], area[4]}, AT_POSITION}
	end
	return orders
end

-- Puts the wrecks of an area order in its place in the queue.
local function spellOutArea(unitID, index, areaTag, pickTag, bits, x, z, radius)
	local targets, hasMore = targetsIn(unitID, x, z, radius, bitAnd(bits, OPT_CTRL) ~= 0)
	local orders = addReclaims({}, targets, index - 1)
	local tags = {}
	if not hasMore then tags[#tags + 1] = areaTag end
	tags[#tags + 1] = pickTag
	if #tags > 0 then orders[#orders + 1] = {CMD_REMOVE, tags, 0} end
	give(unitID, orders)
end

-- A mobile builder on a fight or patrol picked the wreck: it takes the other wrecks around, or else
-- walks on, as it would pick the same wreck again.
local function leaveFight(unitID, pickTag, x, z, radius)
	local targets = targetsIn(unitID, x, z, radius, false)
	if #targets > 0 then
		local orders = addReclaims({}, targets, 0)
		orders[#orders + 1] = {CMD_REMOVE, {pickTag}, 0}
		give(unitID, orders)
		return
	end
	local tags, goalX, goalY, goalZ = {pickTag}, nil, nil, nil
	for i = 2, QUEUE_SCAN do
		local id, _, tag, p1, p2, p3, p4, p5, p6 = GetUnitCurrentCommand(unitID, i)
		if id ~= CMD_FIGHT then break end
		goalX, goalY, goalZ = p4 or p1, p5 or p2, p6 or p3
		table.insert(tags, 1, tag) -- the front goes last: the engine starts the next order when it does
	end
	local unitX, _, unitZ = GetUnitPosition(unitID)
	if isWithin(unitX, unitZ, goalX, goalZ, ARRIVED) then
		give(unitID, {{CMD_REMOVE, tags, 0}})
	else
		give(unitID, {{CMD_INSERT, {0, CMD_MOVE, OPT_INTERNAL, goalX, goalY, goalZ}, AT_POSITION}, {CMD_REMOVE, {pickTag}, 0}})
	end
end

-- Takes what would reclaim a commander wreck out of a unit's queue.
local function clean(unitID, depth)
	local tags = {}
	for i = 1, depth do
		local id, bits, tag, p1, p2, p3, p4, p5 = GetUnitCurrentCommand(unitID, i)
		if not id then break end
		if id == CMD_RECLAIM and p4 and not p5 then
			if i <= QUEUE_LOOK and takesWrecks(bits) and touchesWreck(p1, p3, p4) then
				return spellOutArea(unitID, i, tag, nil, bits, p1, p3, p4)
			end
		elseif id == CMD_RECLAIM and wrecks[decodeFeatureId(p1)] then
			if bitAnd(bits, OPT_INTERNAL) == 0 then
				if not isPermitted(decodeFeatureId(p1), unitID) then table.insert(tags, 1, tag) end
			else
				-- the engine's pick, for the order behind it
				local nextID, nextBits, nextTag, n1, _, n3, n4, n5 = GetUnitCurrentCommand(unitID, i + 1)
				if nextID == CMD_RECLAIM and n4 and not n5 then
					return spellOutArea(unitID, i + 1, nextTag, tag, nextBits, n1, n3, n4)
				elseif nextID == CMD_FIGHT and p5 then
					return leaveFight(unitID, tag, p2, p4, p5)
				elseif nextID and nextID < 0 then
					Echo('Commander Wreck Guard: cancelled a building on top of a commander wreck')
					return give(unitID, {{CMD_REMOVE, {nextTag, tag}, 0}})
				end
				table.insert(tags, 1, tag)
			end
		end
	end
	if #tags > 0 then give(unitID, {{CMD_REMOVE, tags, 0}}) end
end

-- Swaps a turret's standing FIGHT for one that skips wrecks that can be resurrected (Alt), or back.
local function setFight(unitID, wantSafe)
	local tags, goalX, goalY, goalZ, goalBits = {}, nil, nil, nil, nil
	for i = 1, QUEUE_SCAN do
		local id, bits, tag, p1, p2, p3, p4, p5, p6 = GetUnitCurrentCommand(unitID, i)
		if not id then break end
		if id == CMD_FIGHT and (bitAnd(bits, OPT_ALT) ~= 0) ~= wantSafe then
			goalX, goalY, goalZ, goalBits = p4 or p1, p5 or p2, p6 or p3, bits
			table.insert(tags, 1, tag)
		elseif id == CMD_RECLAIM and wrecks[decodeFeatureId(p1)] and bitAnd(bits, OPT_INTERNAL) ~= 0 then
			tags[#tags + 1] = tag
		end
	end
	if not goalX then return false end
	local bits = goalBits - bitAnd(goalBits, OPT_INTERNAL) + (wantSafe and OPT_ALT or -OPT_ALT)
	give(unitID, {{CMD_INSERT, {-1, CMD_FIGHT, bits, goalX, goalY, goalZ}, AT_POSITION}, {CMD_REMOVE, tags, 0}})
	return true
end

-- That FIGHT leaves out frames under construction too, so the turrets get those and the other wrecks here.
local function helpOut(turrets, beingReclaimed)
	local seen, frames, spare = {}, {}, {}
	local metal, storage = Spring.GetTeamResources(GetMyTeamID(), 'metal')
	for _, wreck in pairs(wrecks) do
		local radius = 0
		for _, turret in ipairs(turrets) do radius = math.max(radius, 2 * turret.reach + wreck.radius) end
		for _, unitID in ipairs(Spring.GetUnitsInCylinder(wreck.x, wreck.z, radius, GetMyTeamID())) do
			if not seen[unitID] and Spring.GetUnitIsBeingBuilt(unitID) and not beingReclaimed[unitID] then
				local x, _, z = GetUnitPosition(unitID)
				frames[#frames + 1] = {id = unitID, x = x, z = z, radius = Spring.GetUnitRadius(unitID)}
			end
			seen[unitID] = true
		end
		for _, featureID in ipairs(metal < storage and GetFeaturesInCylinder(wreck.x, wreck.z, radius) or {}) do
			local key = featureID + FEATURE_ID_OFFSET
			if not seen[key] and (GetFeatureResurrect(featureID) or '') ~= '' and isFreeWreck(featureID) then
				local x, _, z = GetFeaturePosition(featureID)
				spare[#spare + 1] = {id = key, x = x, z = z, radius = GetFeatureRadius(featureID)}
			end
			seen[key] = true
		end
	end
	for _, turret in ipairs(turrets) do
		if GetUnitCurrentCommand(turret.id) == CMD_FIGHT then
			local frame = turret.canAssist and nearest(frames, turret.x, turret.z, turret.reach)
			local target = frame or nearest(spare, turret.x, turret.z, turret.reach)
			if target and target.id ~= turret.id then
				give(turret.id, {{CMD_INSERT, {0, frame and CMD_REPAIR or CMD_RECLAIM, OPT_INTERNAL, target.id}, AT_POSITION}})
			end
		end
	end
end

-- Sends builders away from a wreck in time to leave some of it: the strongest first.
local function throttle(featureID, workers)
	local _, _, _, _, left, reclaimTime = GetFeatureResources(featureID)
	local _, gameSpeed = Spring.GetGameSpeed()
	local leadSeconds = LEAD_FRAMES / 30 * math.max(1, gameSpeed or 1)
	local budget = (left - LEAVE_SHARE) * reclaimTime / leadSeconds
	table.sort(workers, function(a, b)
		if a.speed ~= b.speed then return a.speed < b.speed end
		return a.id < b.id
	end)
	local used, staying = 0, 0
	for _, worker in ipairs(workers) do
		used = used + worker.speed
		if used <= budget then
			staying = staying + 1
		else
			permitted[featureID][worker.id] = nil
			give(worker.id, {{CMD_REMOVE, {worker.tag}, 0}})
		end
	end
	if staying > 0 then return end
	permitted[featureID] = nil
	for _, unitID in ipairs(GetTeamUnitsByDefs(GetMyTeamID(), reclaimerDefIDs)) do suspects[unitID] = true end
	Echo(string.format('Commander Wreck Guard: %d%% of the commander wreck is left%s', math.floor(left * 100 + 0.5),
		left > 0.5 and ', these builders are too strong to stop in time' or ''))
end

--------------------------------------------------------------------------------
-- Call-ins
--------------------------------------------------------------------------------

-- Keeps the commander wrecks among new features; true when there is one.
local function takeIn(featureIDs)
	local found = false
	for featureID in pairs(featureIDs) do
		if isCommander[GetFeatureResurrect(featureID)] then
			local x, _, z = GetFeaturePosition(featureID)
			wrecks[featureID] = {x = x, z = z, radius = GetFeatureRadius(featureID)}
			found = true
		end
	end
	return found
end

local function look(frame)
	local turrets, workers, beingReclaimed, stillGuarded = {}, {}, {}, {}
	for featureID, wreck in pairs(wrecks) do
		local x, _, z = GetFeaturePosition(featureID)
		wreck.x, wreck.z = x or wreck.x, z or wreck.z
	end
	for _, unitID in ipairs(GetTeamUnitsByDefs(GetMyTeamID(), reclaimerDefIDs)) do
		local defID = GetUnitDefID(unitID)
		local x, _, z = GetUnitPosition(unitID)
		local isSettled = frame >= (settledAt[unitID] or 0)
		local id, bits, tag, target, _, _, p4, p5 = GetUnitCurrentCommand(unitID, 1)
		local targetFeature = id == CMD_RECLAIM and (p5 or not p4) and decodeFeatureId(target) or nil
		if id == CMD_RECLAIM and not targetFeature and (p5 or not p4) then beingReclaimed[target] = true end
		if immobile[defID] and touchesWreck(x, z, reach[defID] + REACH_MARGIN) then
			stillGuarded[unitID] = true
			turrets[#turrets + 1] = {id = unitID, x = x, z = z, reach = reach[defID], canAssist = canAssist[defID]}
			if isSettled and setFight(unitID, true) then isSettled = false end
		end
		if isSettled and touchesWreck(x, z, reach[defID] + WALK_MARGIN) then
			clean(unitID, QUEUE_LOOK)
			if targetFeature and isPermitted(targetFeature, unitID) and bitAnd(bits, OPT_INTERNAL) == 0 then
				workers[targetFeature] = workers[targetFeature] or {}
				table.insert(workers[targetFeature], {id = unitID, tag = tag, speed = reclaimSpeed[defID]})
			end
		end
	end
	for unitID in pairs(guarded) do
		if not stillGuarded[unitID] then setFight(unitID, false) end
	end
	guarded = stillGuarded
	for featureID, list in pairs(workers) do throttle(featureID, list) end
	if frame % HELP_FRAMES < POLL_FRAMES and #turrets > 0 then helpOut(turrets, beingReclaimed) end
end

function widget:GameFrame(frame)
	local hasNewWreck = next(newFeatures) ~= nil and takeIn(newFeatures)
	if next(newFeatures) then newFeatures = {} end
	if not next(wrecks) and not next(guarded) then return end
	if hasNewWreck or frame % POLL_FRAMES == 0 then look(frame) end
	for unitID in pairs(suspects) do
		if frame >= (settledAt[unitID] or 0) then
			suspects[unitID] = nil
			if GetUnitDefID(unitID) then clean(unitID, QUEUE_SCAN) end
		end
	end
end

function widget:CommandNotify(id, params, options)
	if id ~= CMD_RECLAIM or not next(wrecks) then return false end
	local selected = Spring.GetSelectedUnits()
	if #params == 1 then
		local featureID = decodeFeatureId(params[1])
		if not wrecks[featureID] then return false end
		if not options.meta then
			Echo('Commander Wreck Guard: hold Space to reclaim a commander wreck')
			return true
		end
		permitted[featureID] = permitted[featureID] or {}
		for _, unitID in ipairs(selected) do permitted[featureID][unitID] = true end
		return false
	end
	if #params ~= 4 or options.meta or not touchesWreck(params[1], params[3], params[4]) then return false end
	for _, unitID in ipairs(selected) do
		local defID = GetUnitDefID(unitID)
		if reach[defID] then
			local orders = areaOrders(unitID, params, options.ctrl)
			if not options.shift and not immobile[defID] then table.insert(orders, 1, {CMD.STOP, {}, 0}) end
			give(unitID, orders)
		end
	end
	return true
end

-- Orders of other widgets, which CommandNotify does not see.
function widget:UnitCommand(unitID, unitDefID, _, id, params)
	if not reach[unitDefID] or not next(wrecks) then return end
	local first = 1
	if id == CMD_INSERT then id, first = params[2], 4 end
	if id ~= CMD_RECLAIM then return end
	local count = #params - first + 1
	if count == 4 and touchesWreck(params[first], params[first + 2], params[first + 3])
		or count ~= 4 and wrecks[decodeFeatureId(params[first])] then
		suspects[unitID] = true
	end
end

-- The game answers an idle turret with a FIGHT order that takes commander wrecks; this one replaces it.
function widget:UnitIdle(unitID)
	if not guarded[unitID] then return end
	local x, y, z = GetUnitPosition(unitID)
	-- the engine drops a fight that ends too close to the unit
	local goalX, goalZ = x + (x > Game.mapSizeX / 2 and -50 or 50), z + (z > Game.mapSizeZ / 2 and -50 or 50)
	GiveOrderArrayToUnit(unitID, {{CMD_FIGHT, {goalX, y, goalZ}, OPT_META + OPT_ALT}})
end

-- Looked at in the next frame: missions and scenarios say only after this what a wreck resurrects into.
function widget:FeatureCreated(featureID)
	newFeatures[featureID] = true
end

function widget:FeatureDestroyed(featureID)
	newFeatures[featureID], wrecks[featureID], permitted[featureID] = nil, nil, nil
end

local function forget(unitID)
	guarded[unitID], suspects[unitID], settledAt[unitID] = nil, nil, nil
	for _, units in pairs(permitted) do units[unitID] = nil end
end

function widget:UnitDestroyed(unitID)
	forget(unitID)
end

function widget:UnitTaken(unitID)
	forget(unitID)
end

function widget:PlayerChanged()
	if Spring.GetSpectatingState() then widgetHandler:RemoveWidget() end
end

function widget:Initialize()
	if Spring.GetSpectatingState() or Spring.IsReplay() or widget.canControlUnits == false then
		widgetHandler:RemoveWidget()
		return
	end
	for defID, def in pairs(UnitDefs) do
		local customParams = def.customParams
		if customParams.iscommander or customParams.isscavcommander then isCommander[def.name] = true end
		if def.canReclaim then
			reclaimerDefIDs[#reclaimerDefIDs + 1] = defID
			reach[defID], reclaimSpeed[defID], canAssist[defID] = def.buildDistance, def.reclaimSpeed, def.canAssist
			immobile[defID] = not def.canMove and not def.isFactory
		end
	end
	local features = {}
	for _, featureID in ipairs(Spring.GetAllFeatures()) do features[featureID] = true end
	takeIn(features)
	WG['commander_wreck_guard'] = {
		isProtectedFeature = function(featureID) return wrecks[featureID] ~= nil end,
		areaOrders = areaOrders
	}
end

function widget:Shutdown()
	WG['commander_wreck_guard'] = nil
	for unitID in pairs(guarded) do setFight(unitID, false) end
end
