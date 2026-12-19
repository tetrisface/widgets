function widget:GetInfo()
	return {
		name = 'Phoenix Engine',
		desc = 'Automatically reclaims blocking units when placing buildings over them.',
		author = 'timuela, tetrisface',
		date = '2025-10-02',
		layer = 0,
		enabled = true,
		handler = true
	}
end

VFS.Include('luaui/Headers/keysym.h.lua')
local pipelinePolicy = VFS.Include('LuaUI/Widgets/phoenix_engine/include/pipeline_policy.lua')
local replacementPolicy = VFS.Include('LuaUI/Widgets/phoenix_engine/include/replacement_policy.lua')

local GetSelectedUnits = Spring.GetSelectedUnits
local GetUnitDefID = Spring.GetUnitDefID
local GetUnitPosition = Spring.GetUnitPosition
local GiveOrderToUnitArray = Spring.GiveOrderToUnitArray
local GetUnitTeam = Spring.GetUnitTeam
local GetMyTeamID = Spring.GetMyTeamID
local GetUnitHealth = Spring.GetUnitHealth
local GetUnitsInRectangle = Spring.GetUnitsInRectangle
local GetUnitIsBeingBuilt = Spring.GetUnitIsBeingBuilt
local GetUnitBuildFacing = Spring.GetUnitBuildFacing
local GetUnitRulesParam = Spring.GetUnitRulesParam
local UnitDefs = UnitDefs
local CMD_RECLAIM = CMD.RECLAIM
local CMD_INSERT = CMD.INSERT
local CMD_OPT_SHIFT = CMD.OPT_SHIFT

-- Command definitions
local CMD_AUTO_REPLACE = 28341
local MODE_AUTO_REPLACE_OFF = 0
local MODE_AUTO_REPLACE_ON = 1
local CMD_AUTO_REPLACE_DESCRIPTION = {
	id = CMD_AUTO_REPLACE,
	type = (CMDTYPE or {ICON_MODE = 5}).ICON_MODE,
	name = 'Auto Replace',
	cursor = nil,
	action = 'auto_replace',
	params = {1, 'auto_replace_off', 'auto_replace_on'}
}

local i18n = (BAR and BAR.I18N) or Spring.I18N
i18n.set('en.ui.orderMenu.auto_replace_off', 'Auto Replace Off')
i18n.set('en.ui.orderMenu.auto_replace_on', 'Auto Replace On')
i18n.set('en.ui.orderMenu.auto_replace_tooltip', 'Automatically reclaim blocking units when placing buildings')

-- Target definitions
local factions = {'arm', 'cor', 'leg'}

local reclaimableTargets = {
	-- wind
	'win',
	'wint2',
	-- metal makers
	'makr',
	'fmkr',
	'mmkr',
	'uwmmm',
	-- nanos
	'nanotc',
	'nanotcplat',
	'nanotct2',
	'nanotc2plat',
	'nanotct3',
	'afus'
}

local buildableTypes = {
	'afust3',
	'mmkrt3',
	'adveconvt3',
	'flak'
}

local reclaimPriorityOrderNames = {
	'afust3_200',
	'afust3',
	'mmkrt3',
	'adveconvt3',
	'afust2',
	'adveconvt2',
	'nanotct3',
	'nanotc3plat',
	'nanotct2',
	'nanotc2plat',
	'nanotc',
	'nanotcplat',
	'wint2',
	'win'
}

local blockedReplacementPairs = {
	{'moho', 'mex'},
	{'mohoconct', 'mex'}, -- combined nano and t2 metal extractor
	{'mohocon', 'mohoconct'}, -- legmohocon morphs into legmohoconct + legmohoconin on completion
	{'mohocon', 'mohoconin'},
	{'mohoconct', 'mohoconin'},
	{'mohoconct', 'mohocon'},
	{'makr', 'nanotc'},
	{'mmkr', 'adveconv'},
	{'mmkrt3', 'adveconvt3'},
	{'mmkrt3_200', 'adveconvt3_200'},
}

local regexBlockedReplacementPairs = {
	{'^[acl][roe][mrg]evfus%d$', '^[acl][roe][mrg]evfus%d$'},
	{'^[acl][roe][mrg]mmkrt3%d$', '^[acl][roe][mrg]mmkrt3%d$'},
	{'%w*moho%w*$', '%w*mex%w*'},
	{'%w*mohocon$', '%w*mohoconct'}, -- legmohocon morphs into legmohoconct + legmohoconin; don't replace them
	{'%w*mohocon$', '%w*mohoconin'},
}

-- add _scav postfix for all items
local scavEntries = {}
for _, name in ipairs(reclaimPriorityOrderNames) do
	table.insert(scavEntries, name .. '_scav')
end
for _, scavName in ipairs(scavEntries) do
	table.insert(reclaimPriorityOrderNames, scavName)
end

local TARGET_UNITDEF_NAMES = {}
local BUILDABLE_UNITDEF_NAMES = {}
local reclaimPriorityOrder = {}

for _, faction in ipairs(factions) do
	for _, reclaimableTarget in ipairs(reclaimableTargets) do
		table.insert(TARGET_UNITDEF_NAMES, faction .. reclaimableTarget)
	end
end
for _, faction in ipairs(factions) do
	for _, buildableType in ipairs(buildableTypes) do
		table.insert(BUILDABLE_UNITDEF_NAMES, faction .. buildableType)
	end
end
-- Rank by position in reclaimPriorityOrderNames so faction equivalents share
-- the same priority; grouping by faction instead would skew every
-- cross-faction comparison in canReplaceUnit
for rank, placingPrio in ipairs(reclaimPriorityOrderNames) do
	for _, faction in ipairs(factions) do
		local def = UnitDefNames[faction .. placingPrio]
		if def then
			reclaimPriorityOrder[def.id] = rank
		end
	end
end

-- Build equality groups: maps unitDefID -> set of equivalent unitDefIDs (same building, different factions)
local FACTION_UNIT_EQUALITY_GROUPS = {}

local
	builderDefs,
	NANO_DEFS,
	NEVER_RECLAIMABLE_UNITDEF_IDS,
	NEVER_REPLACES_UNITDEF_IDS,
	BLOCKED_REPLACEMENT_PAIR_IDS,
	ECONOMICAL_UNITDEF_IDS = {}, {}, {}, {}, {}, {}

for _, target in ipairs({'gate', 'gatet3', 'respawn'}) do
	for _, faction in ipairs(factions) do
		local name = faction .. target
		local def = UnitDefNames and UnitDefNames[name]
		if def then
			NEVER_RECLAIMABLE_UNITDEF_IDS[def.id] = true
		end
	end
end

-- Preserve evolving-family placement rules. Fusion and converter yardmaps
-- enforce their upgrade ladders. Yardmap-free evnano variants use the
-- directional replacement policy in canReplaceUnit instead.
-- Display-name matches (e.g. Base Builder) cover tweak-injected units whose
-- unitdef names are not stable.
for uDefID, uDef in pairs(UnitDefs) do
	if
		replacementPolicy.isProtectedEvolvingUnitName(uDef.name) or
			replacementPolicy.isProtectedHumanName(uDef.translatedHumanName)
	 then
		NEVER_RECLAIMABLE_UNITDEF_IDS[uDefID] = true
	end
end

-- T2 wind should never replace anything (common spam building)
for _, faction in ipairs(factions) do
	local def = UnitDefNames and UnitDefNames[faction .. 'wint2']
	if def then
		NEVER_REPLACES_UNITDEF_IDS[def.id] = true
	end
end

-- Build upgradeable mapping (e.g. T1 to T2)
for _, faction in pairs(factions) do
	for _, fromTo in pairs(blockedReplacementPairs) do
		local from, to = faction .. fromTo[1], faction .. fromTo[2]
		if from and to and UnitDefNames[from] and UnitDefNames[to] then
			-- Spring.Echo(
			-- 	'[PHX_DBG] blocked pair: ' .. from .. '(' .. UnitDefNames[from].id .. ') -> ' .. to .. '(' .. UnitDefNames[to].id .. ')'
			-- )
			if not BLOCKED_REPLACEMENT_PAIR_IDS[UnitDefNames[from].id] then
				BLOCKED_REPLACEMENT_PAIR_IDS[UnitDefNames[from].id] = {}
			end
			BLOCKED_REPLACEMENT_PAIR_IDS[UnitDefNames[from].id][UnitDefNames[to].id] = true
		end
	end
end

-- build regex-based upgradeable mapping
for _, fromTo in pairs(regexBlockedReplacementPairs) do
	local fromPattern, toPattern = fromTo[1], fromTo[2]
	for fromUnitDefID, fromUnitDef in pairs(UnitDefs) do
		if fromUnitDef.name and fromUnitDef.name:match(fromPattern) then
			for toUnitDefID, toUnitDef in pairs(UnitDefs) do
				if toUnitDef.name and toUnitDef.name:match(toPattern) then
					if not BLOCKED_REPLACEMENT_PAIR_IDS[fromUnitDefID] then
						BLOCKED_REPLACEMENT_PAIR_IDS[fromUnitDefID] = {}
					end
					BLOCKED_REPLACEMENT_PAIR_IDS[fromUnitDefID][toUnitDefID] = true
				end
			end
		end
	end
end

-- Function to detect economical buildings (from gui_spectator_hud.lua)
local function IsEconomicalBuilding(unitDefID, unitDef)
	-- Check if it's a nano turret FIRST (nanos might not have isBuilding = true)
	if unitDef.isBuilder and not unitDef.isFactory and not unitDef.canMove then
		return true
	end

	if not unitDef.isBuilding then
		return false
	end

	-- Check if unitgroup is metal or energy
	if
		(unitDef.customParams and unitDef.customParams.unitgroup == 'metal') or
			(unitDef.customParams and unitDef.customParams.unitgroup == 'energy')
	 then
		return true
	end

	-- Check if it's an energy converter (metal maker)
	if unitDef.customParams and unitDef.customParams.energyconv_capacity and unitDef.customParams.energyconv_efficiency then
		return true
	end

	-- Check if it produces resources (metal extraction, energy production)
	if
		(unitDef.extractsMetal and unitDef.extractsMetal > 0) or (unitDef.energyMake and unitDef.energyMake > 0) or
			(unitDef.energyUpkeep and unitDef.energyUpkeep < 0)
	 then
		return true
	end

	return false
end

local function UnitDefHasShield(unitDefID)
	return UnitDefs[unitDefID] and (UnitDefs[unitDefID].hasShield)
end

local function UnitDefTechLevel(unitDefID)
	return UnitDefs[unitDefID] and UnitDefs[unitDefID].customParams and UnitDefs[unitDefID].customParams.techlevel and
		tonumber(UnitDefs[unitDefID].customParams.techlevel) or
		1
end

for uDefID, uDef in pairs(UnitDefs) do
	if uDef.isBuilder then
		builderDefs[uDefID] = true
	end
	if uDef.isBuilder and not uDef.canMove and not uDef.isFactory then
		NANO_DEFS[uDefID] = uDef.buildDistance or 0
	end

	-- Build economical buildings mapping
	if IsEconomicalBuilding(uDefID, uDef) then
		ECONOMICAL_UNITDEF_IDS[uDefID] = true
	end
end

-- Precompute max half-footprint among all reclaimable buildings (in elmos)
local MAX_BLOCKER_HALF_FOOTPRINT = 0
for uDefID, _ in pairs(ECONOMICAL_UNITDEF_IDS) do
	local def = UnitDefs[uDefID]
	local halfFoot = math.max(def.xsize or 2, def.zsize or 2) * 4
	if halfFoot > MAX_BLOCKER_HALF_FOOTPRINT then
		MAX_BLOCKER_HALF_FOOTPRINT = halfFoot
	end
end

-- Build equality groups table - links faction equivalents together
-- First, create a temp mapping: baseName -> {faction defIDs}
local baseNameToDefIDs = {}
for uDefID, uDef in pairs(UnitDefs) do
	-- Include buildings AND nanos (nanos might not have isBuilding = true)
	local isNano = uDef.isBuilder and not uDef.canMove and not uDef.isFactory
	if uDef.isBuilding or isNano then
		local name = uDef.name
		-- Extract base name by removing faction prefix (arm, cor, leg)
		local baseName = name
		if name:sub(1, 3) == 'arm' then
			baseName = name:sub(4)
		elseif name:sub(1, 3) == 'cor' then
			baseName = name:sub(4)
		elseif name:sub(1, 3) == 'leg' then
			baseName = name:sub(4)
		end

		if baseName ~= name then -- Only process if a faction prefix was found
			if not baseNameToDefIDs[baseName] then
				baseNameToDefIDs[baseName] = {}
			end
			table.insert(baseNameToDefIDs[baseName], uDefID)
		end
	end
end

-- Now build the equality groups: each unitDefID maps to a set of its equivalents
for baseName, defIDs in pairs(baseNameToDefIDs) do
	if #defIDs > 1 then -- Only create groups if multiple factions have this building
		for _, defID in ipairs(defIDs) do
			FACTION_UNIT_EQUALITY_GROUPS[defID] = {}
			for _, otherDefID in ipairs(defIDs) do
				if otherDefID ~= defID then
					FACTION_UNIT_EQUALITY_GROUPS[defID][otherDefID] = true
				end
			end
		end
	end
end

-- Configuration
local DEFAULT_PIPELINE_SIZE = 3
local MEDIUM_PIPELINE_SIZE = 6
local SMALL_PIPELINE_SIZE = 20
local NANO_CACHE_UPDATE_INTERVAL = 90
local RECLAIM_RETRY_DELAY = 150
local MAX_RECLAIM_RETRIES = 200
local MAX_CONCURRENT_RECLAIMS = 2
local BUILD_ORDER_RECHECK_DELAY = 90 -- frames a clear position waits for its nanoframe before the builders' queues are read again
local GIVE_UP_DELAY = 150 -- frames a build may stay blocked with nothing that Phoenix can reclaim
local BUILD_POS_TOLERANCE = 8 -- half a build grid step: the engine may snap a build position
local COMPLETION_CHECK_ANY_UNIT = true -- false = match exact unitDefID, true = any completed friendly unit (needed for units that morph/split on completion like legmohocon)

-- States
-- AUTO_REPLACE_ENABLED stores mode: 0 = off, 1 = on
local AUTO_REPLACE_ENABLED, builderPipelines, buildOrderCounter = {}, {}, 0
local nanoCache = {turrets = {}, lastUpdate = 0, needsUpdate = true}
local visualIndicators = {}
local givenBuildOrders = {} -- build orders given in the current pass: they reach the queues some frames later
local ALT = {'alt'}
local CMD_CACHE = {0, CMD_RECLAIM, CMD_OPT_SHIFT, 0}
local F14_MODIFIER_ACTIVE = false

-- Sequential execution tracking
local RECLAIM_SEQUENTIAL_MODE = true -- Limit reclaim to the first blocked builds in the Phoenix queue

-- Helper functions
local function getReclaimPriority(unitDefID)
	return reclaimPriorityOrder[unitDefID]
end

local function canReplaceUnit(existingUnitDefID, placingUnitDefID, mode, modifierActive)
	-- Never replace: same unit
	if existingUnitDefID == placingUnitDefID then
		return false
	end

	-- Never replace: faction equivalents (different faction, same building)
	if
		FACTION_UNIT_EQUALITY_GROUPS[existingUnitDefID] and FACTION_UNIT_EQUALITY_GROUPS[existingUnitDefID][placingUnitDefID]
	 then
		return false
	end

	local existingUnitDef = UnitDefs[existingUnitDefID]
	local placingUnitDef = UnitDefs[placingUnitDefID]
	local evolvingNanoReplacement = replacementPolicy.getEvolvingNanoReplacementDecision(
		existingUnitDef and existingUnitDef.name,
		placingUnitDef and placingUnitDef.name
	)
	if evolvingNanoReplacement == false then
		return false
	end

	-- Never replace: placing unit is in the "never replaces" list (e.g. T2 wind)
	if NEVER_REPLACES_UNITDEF_IDS[placingUnitDefID] then
		return false
	end

	local existingDef = UnitDefs[existingUnitDefID]
	if not existingDef then
		return false
	end

	-- Never replace: non-buildings (moving units)
	if existingDef.canMove then
		return false
	end

	-- Never replace: gates
	if NEVER_RECLAIMABLE_UNITDEF_IDS[existingUnitDefID] then
		return false
	end

	-- Never replace: T3+ shields
	if UnitDefHasShield(existingUnitDefID) and UnitDefTechLevel(existingUnitDefID) >= 3 then
		return false
	end

	-- Never replaces: upgradeable buildings (e.g. T1 to T2)
	if BLOCKED_REPLACEMENT_PAIR_IDS[placingUnitDefID] and BLOCKED_REPLACEMENT_PAIR_IDS[placingUnitDefID][existingUnitDefID] then
		return false
	end

	-- Mode-specific rules
	if mode == MODE_AUTO_REPLACE_OFF then
		if not modifierActive then
			-- Mode 0, no modifier: Never replace
			return false
		else
			-- Mode 0 + modifier: Keep simple for future expansion
			-- For now, keep it off
			return false
		end
	elseif mode == MODE_AUTO_REPLACE_ON then
		if not modifierActive then
			if evolvingNanoReplacement == true then
				return true
			end
			-- Mode 2, no modifier: Replace economical buildings including nanos
			return (ECONOMICAL_UNITDEF_IDS[existingUnitDefID] == true or
				(getReclaimPriority(placingUnitDefID) or 0) < (getReclaimPriority(existingUnitDefID) or 0))
		else
			-- Mode 2 + modifier: Replace almost everything EXCEPT nanos
			if NANO_DEFS[existingUnitDefID] then
				return false
			end
			-- Replace all buildings that aren't shields/gates/nanos
			return true
		end
	end

	return false
end

local function getPipelineSize(unitDefID)
	local unitDef = UnitDefs[unitDefID]
	if not unitDef then
		return DEFAULT_PIPELINE_SIZE
	end

	local footprintArea = (unitDef.xsize or 4) * (unitDef.zsize or 4)

	-- EFUS-sized buildings (16x16 = 256) get pipeline size 3
	-- Smaller buildings get larger pipelines
	if footprintArea >= 256 then
		return DEFAULT_PIPELINE_SIZE
	elseif footprintArea >= 64 then -- 8x8 buildings
		return MEDIUM_PIPELINE_SIZE
	else -- Smaller buildings
		return SMALL_PIPELINE_SIZE
	end
end

local function getBuilderPipeline(builderID)
	if not builderPipelines[builderID] then
		builderPipelines[builderID] = {
			builderID = builderID,
			pendingBuilds = {},
			currentlyProcessing = {},
			buildingsUnderConstruction = {},
			reclaimStarted = {},
			reclaimRetries = {},
			lastReclaimAttempt = {}
		}
	end
	return builderPipelines[builderID]
end

local function updateNanoCache()
	local myTeam = GetMyTeamID()
	nanoCache.turrets = {}
	for _, uid in ipairs(Spring.GetTeamUnits(myTeam)) do
		local buildDist = NANO_DEFS[GetUnitDefID(uid)]
		if buildDist then
			local x, _, z = GetUnitPosition(uid)
			if x then
				nanoCache.turrets[uid] = {x = x, z = z, buildDist = buildDist}
			end
		end
	end
	nanoCache.lastUpdate, nanoCache.needsUpdate = Spring.GetGameFrame(), false
end

local function nanosNearUnit(targetUnitID, excludeSet)
	local tx, _, tz = GetUnitPosition(targetUnitID)
	if not tx then
		return {}
	end
	local unitIDs = {}
	for uid, turret in pairs(nanoCache.turrets) do
		if uid ~= targetUnitID and not (excludeSet and excludeSet[uid]) then
			-- Skip any nano that is part of a paired unit (e.g. legmohoconct).
			-- These units get cascade-destroyed when their pair dies, so using
			-- them as reclaimers creates cross-pair chains that cause explosions.
			local pairedID = GetUnitRulesParam(uid, "pairedUnitID")
			if not pairedID or pairedID == 0 then
				local dx, dz = tx - turret.x, tz - turret.z
				local distance = math.sqrt(dx * dx + dz * dz)
				if turret.buildDist > distance then
					unitIDs[#unitIDs + 1] = uid
				end
			end
		end
	end
	return unitIDs
end

-- Visual indicator functions
local function addVisualIndicator(builderID, x, z, areaX, areaZ)
	visualIndicators[builderID] = visualIndicators[builderID] or {}
	table.insert(visualIndicators[builderID], {x, z, areaX, areaZ})
end

local function removeVisualIndicator(builderID, x, z)
	local indicators = visualIndicators[builderID]
	if not indicators then
		return
	end
	for i = #indicators, 1, -1 do
		local ind = indicators[i]
		if math.abs(ind[1] - x) < 1 and math.abs(ind[2] - z) < 1 then
			table.remove(indicators, i)
		end
	end
	if #indicators == 0 then
		visualIndicators[builderID] = nil
	end
end

local function clearAllVisualIndicators(builderID)
	visualIndicators[builderID] = nil
end

local function findBlockersAtPosition(x, z, xsize, zsize, facing, builderID, placedUnitDefID, modifierActive)
	local blockers = {}
	local areaX, areaZ =
		(facing == 1 or facing == 3) and zsize * 4 or xsize * 4,
		(facing == 1 or facing == 3) and xsize * 4 or zsize * 4

	local mode = AUTO_REPLACE_ENABLED[builderID] or MODE_AUTO_REPLACE_ON

	-- Expand search rect to catch units whose footprint overlaps but center is outside
	local searchX = areaX + MAX_BLOCKER_HALF_FOOTPRINT
	local searchZ = areaZ + MAX_BLOCKER_HALF_FOOTPRINT

	for _, uid in ipairs(GetUnitsInRectangle(x - searchX, z - searchZ, x + searchX, z + searchZ)) do
		if GetUnitTeam(uid) == GetMyTeamID() then
			local unitDefID = GetUnitDefID(uid)

			if canReplaceUnit(unitDefID, placedUnitDefID, mode, modifierActive) then
				local ux, _, uz = GetUnitPosition(uid)
				if ux then
					-- Check actual footprint overlap using existing unit's size and facing
					local existingDef = UnitDefs[unitDefID]
					local exFacing = GetUnitBuildFacing(uid) or 0
					local exHalfX = ((exFacing == 1 or exFacing == 3) and existingDef.zsize or existingDef.xsize) * 4
					local exHalfZ = ((exFacing == 1 or exFacing == 3) and existingDef.xsize or existingDef.zsize) * 4
					if math.abs(ux - x) < (areaX + exHalfX) and math.abs(uz - z) < (areaZ + exHalfZ) then
						blockers[#blockers + 1] = uid
					end
				end
			end
		end
	end
	-- PAIRED UNIT EXPLOSION FIX — Root cause:
	--
	-- legmohoconct is a builder (con turret), so it appears in the nano cache.
	-- When used as a reclaimer, it can be cascade-destroyed by the gadget when
	-- its paired unit (or any other pair's unit) dies. This cascade-destroy triggers
	-- a death explosion (largebuildingexplosiongeneric) that damages nearby units.
	--
	-- Fix: nanosNearUnit() now excludes ALL paired units from the reclaimer list.
	-- Dedup also prefers the harmless sub-unit ("noweapon") as the reclaim target.
	--
	local pairedSeen = nil
	for i = 1, #blockers do
		local pairedID = GetUnitRulesParam(blockers[i], "pairedUnitID")
		if pairedID and pairedID ~= 0 then
			if not pairedSeen then pairedSeen = {} end
			pairedSeen[blockers[i]] = pairedID
		end
	end
	if pairedSeen then
		local filtered = {}
		local skip = {}
		for i = 1, #blockers do
			local uid = blockers[i]
			if not skip[uid] then
				local pairedID = pairedSeen[uid]
				if pairedID then
					-- Skip the paired unit if it's also in the blockers list
					skip[pairedID] = true
					-- Prefer the sub-unit with harmless/no death explosion as reclaim target.
					-- Reclaiming the transportee (legmohoconin) avoids ReleaseTransportees
					-- chain reactions that can cause the transport (legmohoconct) to explode.
					-- "noweapon" counts as harmless even though deathExplosion ~= "".
					local defID = GetUnitDefID(uid)
					local pairedDefID = GetUnitDefID(pairedID)
					local uidExp = defID and UnitDefs[defID].deathExplosion or ""
					local pairedExp = pairedDefID and UnitDefs[pairedDefID].deathExplosion or ""
					local uidDangerous = uidExp ~= "" and uidExp ~= "noweapon"
					local pairedDangerous = pairedExp ~= "" and pairedExp ~= "noweapon"
					if uidDangerous and not pairedDangerous then
						filtered[#filtered + 1] = pairedID
					elseif pairedDangerous and not uidDangerous then
						filtered[#filtered + 1] = uid
					else
						filtered[#filtered + 1] = uid
					end
				else
					filtered[#filtered + 1] = uid
				end
			end
		end
		blockers = filtered
	end

	return blockers, areaX, areaZ
end

local function giveReclaimOrdersFromNanos(targetUnitIDs)
	-- Build exclude set: blockers + their paired units must not be used as reclaimers.
	-- legmohoconct is a builder/nano but must not reclaim its own paired legmohoconin,
	-- or the gadget cascade-destroy triggers a death explosion on the con turret.
	local excludeSet = nil
	for _, uid in ipairs(targetUnitIDs) do
		local pairedID = GetUnitRulesParam(uid, "pairedUnitID")
		if pairedID and pairedID ~= 0 then
			if not excludeSet then excludeSet = {} end
			excludeSet[uid] = true
			excludeSet[pairedID] = true
		end
	end
	local reclaimerCount = 0
	for _, targetUnitID in ipairs(targetUnitIDs) do
		local unitIDs = nanosNearUnit(targetUnitID, excludeSet)
		reclaimerCount = reclaimerCount + #unitIDs
		CMD_CACHE[4] = targetUnitID
		GiveOrderToUnitArray(unitIDs, CMD_INSERT, CMD_CACHE, ALT)
	end
	return reclaimerCount
end

local function checkUnits(update)
	local ids, found = GetSelectedUnits(), false
	for i = 1, #ids do
		local id = ids[i]
		if builderDefs[GetUnitDefID(id)] then
			found = true
			if update then
				local mode = CMD_AUTO_REPLACE_DESCRIPTION.params[1]
				local wasEnabled = (AUTO_REPLACE_ENABLED[id] or MODE_AUTO_REPLACE_ON) ~= MODE_AUTO_REPLACE_OFF
				AUTO_REPLACE_ENABLED[id] = mode

				-- Clear visual indicators when toggling off
				if wasEnabled and mode == MODE_AUTO_REPLACE_OFF then
					clearAllVisualIndicators(id)
				end
			end
		end
	end
	return found
end

local function isAutoReplaceEnabledForSelection()
	for _, id in ipairs(GetSelectedUnits()) do
		if builderDefs[GetUnitDefID(id)] and (AUTO_REPLACE_ENABLED[id] or MODE_AUTO_REPLACE_ON) ~= MODE_AUTO_REPLACE_OFF then
			return true
		end
	end
	return false
end

-- Helper functions for pipeline processing
local function shouldRetryReclaim(pipeline, order, currentFrame)
	local lastAttempt = pipeline.lastReclaimAttempt[order] or 0
	local retries = pipeline.reclaimRetries[order] or 0
	return (currentFrame - lastAttempt) >= RECLAIM_RETRY_DELAY and retries < MAX_RECLAIM_RETRIES
end

-- Determine the reclaim window once per pipeline pass. currentlyProcessing
-- only holds incomplete builds, so the window is simply its first
-- MAX_CONCURRENT_RECLAIMS entries: a build keeps occupying its slot until it
-- completes (not merely until its build order is issued), which is what stops
-- the reclaim front from running ahead of the construction front.
local function getReclaimEligibility(pipeline)
	return pipelinePolicy.getReclaimEligibility(
		pipeline.currentlyProcessing,
		RECLAIM_SEQUENTIAL_MODE,
		MAX_CONCURRENT_RECLAIMS
	)
end

local function isBuildComplete(constructionInfo)
	local wx, wz = constructionInfo.position[1], constructionInfo.position[2]
	local hx, hz = constructionInfo.footprint[1], constructionInfo.footprint[2]
	for _, uid in ipairs(GetUnitsInRectangle(wx - hx, wz - hz, wx + hx, wz + hz)) do
		if GetUnitTeam(uid) == GetMyTeamID() and not GetUnitIsBeingBuilt(uid) then
			local unitDefID = GetUnitDefID(uid)
			if unitDefID == constructionInfo.unitDefID then
				return true
			end
			-- The any-unit fallback exists for units that morph/split on
			-- completion (e.g. legmohocon); it must skip mobile units so a
			-- constructor or passer-by inside the footprint doesn't count as
			-- the finished building
			local uDef = COMPLETION_CHECK_ANY_UNIT and unitDefID and UnitDefs[unitDefID]
			if uDef and not uDef.canMove then
				return true
			end
		end
	end
	return false
end

local function getAliveBuilders(builders)
	local alive = {}
	for _, uid in ipairs(builders) do
		local health = GetUnitHealth(uid)
		if health and health > 0 then
			alive[#alive + 1] = uid
		end
	end
	return alive
end

-- The placed building standing on its position, finished or not
local function findPlacedUnit(build)
	local x, z = build.params[1], build.params[3]
	local unitIDs =
		GetUnitsInRectangle(
		x - BUILD_POS_TOLERANCE,
		z - BUILD_POS_TOLERANCE,
		x + BUILD_POS_TOLERANCE,
		z + BUILD_POS_TOLERANCE,
		GetMyTeamID()
	)
	for _, uid in ipairs(unitIDs) do
		if GetUnitDefID(uid) == -build.cmdID then
			return uid
		end
	end
end

local function hasBuildOrder(builderID, build)
	for _, command in ipairs(Spring.GetUnitCommands(builderID, -1) or {}) do
		if
			command.id == build.cmdID and math.abs(command.params[1] - build.params[1]) <= BUILD_POS_TOLERANCE and
				math.abs(command.params[3] - build.params[3]) <= BUILD_POS_TOLERANCE
		 then
			return true
		end
	end
	return false
end

-- Gives the build order to the builders that do not have it and tells whether a builder is alive.
-- The engine cancels a queued build order that is given a second time (the shift-click toggle),
-- so a builder whose queue holds the order must not get it again.
local function giveBuildOrder(build)
	local aliveBuilders = getAliveBuilders(build.builders)
	local builders = {}
	for _, builderID in ipairs(aliveBuilders) do
		local key = builderID .. ':' .. build.cmdID .. ':' .. build.params[1] .. ':' .. build.params[3]
		if not givenBuildOrders[key] and not hasBuildOrder(builderID, build) then
			givenBuildOrders[key] = true
			builders[#builders + 1] = builderID
		end
	end
	GiveOrderToUnitArray(builders, build.cmdID, build.params, {'shift'})
	return #aliveBuilders > 0
end

local function clearPipelineOrder(pipeline, order)
	pipeline.buildingsUnderConstruction[order] = nil
	pipeline.reclaimStarted[order] = nil
	pipeline.reclaimRetries[order] = nil
	pipeline.lastReclaimAttempt[order] = nil
end

local function cleanupPipelineForBuilder(builderID)
	local pipeline = builderPipelines[builderID]
	if not pipeline then
		return
	end

	-- Clear all visual indicators for this builder
	clearAllVisualIndicators(builderID)

	-- Clean up all tracking
	for order, _ in pairs(pipeline.reclaimStarted) do
		clearPipelineOrder(pipeline, order)
	end

	-- Clear all positions from visual indicators
	for _, p in ipairs(pipeline.pendingBuilds) do
		local bx, bz = p.params[1], p.params[3]
		removeVisualIndicator(builderID, bx, bz)
	end
	for _, p in ipairs(pipeline.currentlyProcessing) do
		local bx, bz = p.params[1], p.params[3]
		removeVisualIndicator(builderID, bx, bz)
	end

	-- Remove the pipeline
	builderPipelines[builderID] = nil
end

-- Moves one build a step forward and tells whether it leaves the pipeline. Each pass reads the
-- state of the build from the world, so a build cannot wait on a state that the world has left.
local function advanceBuild(pipeline, builderID, p, isReclaimEligible, currentFrame)
	local bx, bz = p.params[1], p.params[3]
	local buildingDefIDBeingPlaced = -p.cmdID

	-- Check construction state BEFORE reclaim to avoid reclaiming our own completed buildings
	local constructionInfo = pipeline.buildingsUnderConstruction[p.order]
	if constructionInfo and isBuildComplete(constructionInfo) then
		return true
	end

	if Spring.TestBuildOrder(buildingDefIDBeingPlaced, bx, p.params[2], bz, p.facing) ~= 0 then
		-- Clear ground: the builders get the build order. While no nanoframe stands, a builder
		-- that lost the order gets it again (a destroyed nanoframe ends the order of its builders).
		if constructionInfo and currentFrame - constructionInfo.startFrame <= BUILD_ORDER_RECHECK_DELAY then
			return false
		end
		pipeline.buildingsUnderConstruction[p.order] = {
			position = {bx, bz},
			footprint = {p.xsize * 4, p.zsize * 4},
			unitDefID = buildingDefIDBeingPlaced,
			startFrame = currentFrame
		}
		return not giveBuildOrder(p)
	end

	-- Blocked: only the builds at the front of the queue reclaim what is in their way
	local hasStarted = pipeline.reclaimStarted[p.order]
	if not isReclaimEligible or (hasStarted and not shouldRetryReclaim(pipeline, p.order, currentFrame)) then
		return false
	end
	local blockers = findBlockersAtPosition(bx, bz, p.xsize, p.zsize, p.facing, builderID, buildingDefIDBeingPlaced, p.modifierActive)
	if #blockers > 0 and giveReclaimOrdersFromNanos(blockers) > 0 then
		if hasStarted then
			pipeline.reclaimRetries[p.order] = (pipeline.reclaimRetries[p.order] or 0) + 1
		end
		pipeline.reclaimStarted[p.order] = true
		pipeline.lastReclaimAttempt[p.order] = currentFrame
		p.stuckSince = nil
		return false
	end

	-- The placed building stands here: under construction, or built from a second order for this position
	local placedUnitID = findPlacedUnit(p)
	if placedUnitID then
		p.stuckSince = nil
		return not GetUnitIsBeingBuilt(placedUnitID)
	end

	-- Nothing that Phoenix may reclaim, or no turret that reaches it. The build leaves after a
	-- while, so that it does not hold a reclaim slot for good.
	p.stuckSince = p.stuckSince or currentFrame
	if currentFrame - p.stuckSince < GIVE_UP_DELAY then
		return false
	end
	Spring.Echo('Phoenix Engine: gave up on a replacement that stays blocked')
	return true
end

-- Main game frame processing
function widget:GameFrame(n)
	if nanoCache.needsUpdate or (n - nanoCache.lastUpdate) >= NANO_CACHE_UPDATE_INTERVAL then
		updateNanoCache()
	end
	if n % 30 ~= 0 then
		return
	end
	if next(givenBuildOrders) then
		givenBuildOrders = {}
	end

	local currentFrame = Spring.GetGameFrame()
	for builderID, pipeline in pairs(builderPipelines) do
		if
			(AUTO_REPLACE_ENABLED[builderID] or MODE_AUTO_REPLACE_ON) == MODE_AUTO_REPLACE_OFF or
				(#pipeline.pendingBuilds + #pipeline.currentlyProcessing == 0)
		 then
			builderPipelines[builderID] = nil
		else
			table.sort(
				pipeline.pendingBuilds,
				function(a, b)
					return a.order < b.order
				end
			)

			-- Get pipeline size for the first pending build
			local currentPipelineSize = DEFAULT_PIPELINE_SIZE
			if #pipeline.pendingBuilds > 0 then
				currentPipelineSize = getPipelineSize(-pipeline.pendingBuilds[1].cmdID)
			elseif #pipeline.currentlyProcessing > 0 then
				currentPipelineSize = getPipelineSize(-pipeline.currentlyProcessing[1].cmdID)
			end

			-- Spring.Echo(
			-- 	'currentPipelineSize',
			-- 	currentPipelineSize,
			-- 	'pendingBuilds',
			-- 	#pipeline.pendingBuilds,
			-- 	'currentlyProcessing',
			-- 	#pipeline.currentlyProcessing
			-- )

			while #pipeline.currentlyProcessing < currentPipelineSize and #pipeline.pendingBuilds > 0 do
				pipeline.currentlyProcessing[#pipeline.currentlyProcessing + 1] = table.remove(pipeline.pendingBuilds, 1)
			end

			local reclaimEligibility = getReclaimEligibility(pipeline)
			local i = 1
			while i <= #pipeline.currentlyProcessing do
				local p = pipeline.currentlyProcessing[i]
				if advanceBuild(pipeline, builderID, p, reclaimEligibility[p] == true, currentFrame) then
					clearPipelineOrder(pipeline, p.order)
					removeVisualIndicator(builderID, p.params[1], p.params[3])
					table.remove(pipeline.currentlyProcessing, i)
				else
					i = i + 1
				end
			end
		end
	end
end

-- Command handling
function widget:CommandsChanged()
	local found_mode = MODE_AUTO_REPLACE_ON
	for _, id in ipairs(GetSelectedUnits()) do
		local mode = AUTO_REPLACE_ENABLED[id]
		if mode then
			found_mode = mode
			break
		end
	end
	CMD_AUTO_REPLACE_DESCRIPTION.params[1] = found_mode
	if checkUnits(false) then
		widgetHandler.customCommands[#widgetHandler.customCommands + 1] = CMD_AUTO_REPLACE_DESCRIPTION
	end
end

function widget:CommandNotify(cmdID, cmdParams, cmdOptions)
	if cmdID == CMD_AUTO_REPLACE then
		local mode = CMD_AUTO_REPLACE_DESCRIPTION.params[1]
		-- Spring.Echo('Phoenix Engine: Button clicked, current mode:', mode)
		-- Cycle through modes like holo_place does
		local n_modes = #CMD_AUTO_REPLACE_DESCRIPTION.params - 1
		mode = (mode + 1) % n_modes
		CMD_AUTO_REPLACE_DESCRIPTION.params[1] = mode
		-- Spring.Echo('Phoenix Engine: New mode:', CMD_AUTO_REPLACE_DESCRIPTION.params[1])
		checkUnits(true)
		return true
	end

	-- Handle CMD.STOP - clear pipeline for selected builders
	if cmdID == CMD.STOP then
		for _, builderID in ipairs(GetSelectedUnits()) do
			if builderPipelines[builderID] then
				cleanupPipelineForBuilder(builderID)
			end
		end
		return false -- Let the stop command through
	end

	if type(cmdID) ~= 'number' or cmdID >= 0 or not isAutoReplaceEnabledForSelection() then
		return false
	end

	local buildingDefID = -cmdID
	local bx, by, bz = tonumber(cmdParams[1]), tonumber(cmdParams[2]), tonumber(cmdParams[3])
	if not (bx and by and bz) then
		return false
	end

	local buildingDef = UnitDefs[buildingDefID]
	if not buildingDef or not buildingDef.xsize or not buildingDef.zsize then
		return false
	end
	local xsize, zsize = buildingDef.xsize, buildingDef.zsize
	local facing = cmdParams[4] or 0

	-- Fast pre-check: if the game engine says the position is clear, no need to intercept
	local testResult = Spring.TestBuildOrder(buildingDefID, bx, by, bz, facing)
	if testResult ~= 0 then
		-- Log if there are paired units at the position that we're NOT intercepting
		local hx = ((facing == 1 or facing == 3) and zsize or xsize) * 4
		local hz = ((facing == 1 or facing == 3) and xsize or zsize) * 4
		for _, uid in ipairs(GetUnitsInRectangle(bx - hx, bz - hz, bx + hx, bz + hz)) do
			local pairedID = GetUnitRulesParam(uid, "pairedUnitID")
			if pairedID and pairedID ~= 0 then
				local dID = GetUnitDefID(uid)
				local dName = dID and UnitDefs[dID].name or '?'
				-- Spring.Echo('[PHX_BYPASS] testResult=' .. testResult .. ' unit=' .. uid .. '(' .. dName .. ') at (' .. bx .. ',' .. bz .. ') — build NOT intercepted!')
			end
		end
		return false
	else
		-- Spring.Echo('[PHX] engine might have exploded dangling unit. testResult=0, position is blocked, checking blockers for build at (' .. bx .. ',' .. bz .. ')')
	end

	local assignedBuilderID = nil
	for _, builderID in ipairs(GetSelectedUnits()) do
		if (AUTO_REPLACE_ENABLED[builderID] or MODE_AUTO_REPLACE_ON) ~= MODE_AUTO_REPLACE_OFF then
			assignedBuilderID = builderID
			break
		end
	end
	if not assignedBuilderID then
		return false
	end
	local blockers, buildingAreaX, buildingAreaZ =
		findBlockersAtPosition(bx, bz, xsize, zsize, facing, assignedBuilderID, buildingDefID, F14_MODIFIER_ACTIVE)
	if #blockers == 0 then
		return false
	end
	buildOrderCounter = buildOrderCounter + 1
	local pipeline = getBuilderPipeline(assignedBuilderID)
	pipeline.pendingBuilds[#pipeline.pendingBuilds + 1] = {
		builders = GetSelectedUnits(),
		cmdID = cmdID,
		params = cmdParams,
		xsize = xsize,
		zsize = zsize,
		facing = facing,
		order = buildOrderCounter,
		blockers = blockers,
		modifierActive = F14_MODIFIER_ACTIVE -- the pass reclaims with the modifier of the placement
	}
	addVisualIndicator(assignedBuilderID, bx, bz, buildingAreaX, buildingAreaZ)

	-- Reset F14 modifier after command is processed
	if F14_MODIFIER_ACTIVE then
		F14_MODIFIER_ACTIVE = false
		Spring.Echo('Phoenix Engine Modifier: OFF (auto-reset)')
	end

	return true
end

-- Event handlers
widget.UnitDestroyed = function(_, unitID, unitDefID)
	-- Log ALL unit destructions for debugging explosions
	if unitDefID then
		local defName = UnitDefs[unitDefID] and UnitDefs[unitDefID].name or '?'
		local deathExp = UnitDefs[unitDefID] and UnitDefs[unitDefID].deathExplosion or ''
		local pairedID = GetUnitRulesParam(unitID, "pairedUnitID")
		local ux, uy, uz = GetUnitPosition(unitID)
		local health, maxHealth = Spring.GetUnitHealth(unitID)
		local nanoInfo = ''
		if ux then
			for nanoUID, turret in pairs(nanoCache.turrets) do
				local dx, dz = (ux or 0) - turret.x, (uz or 0) - turret.z
				if math.sqrt(dx * dx + dz * dz) < turret.buildDist then
					local cmds = Spring.GetUnitCommands(nanoUID, 3)
					if cmds and #cmds > 0 then
						local cmdStr = ''
						for ci = 1, math.min(#cmds, 3) do
							local c = cmds[ci]
							cmdStr = cmdStr .. ' cmd' .. ci .. '=' .. c.id
							if c.params and c.params[1] then
								cmdStr = cmdStr .. '(t=' .. c.params[1] .. ')'
							end
						end
						nanoInfo = nanoInfo .. ' nano=' .. nanoUID .. cmdStr .. ';'
					end
				end
			end
		end
		local posStr = ux and string.format(' pos=%.0f,%.0f,%.0f', ux, uy, uz) or ''
		local healthStr = health and string.format(' hp=%.0f/%.0f', health, maxHealth) or ''
		local pairedStr = (pairedID and pairedID ~= 0) and (' paired=' .. pairedID) or ''
		-- Spring.Echo('[PHX_DESTROYED] unit=' .. unitID .. '(' .. defName .. ') exp=' .. deathExp .. pairedStr .. healthStr .. posStr .. ' frame=' .. Spring.GetGameFrame() .. nanoInfo)
	end
	AUTO_REPLACE_ENABLED[unitID] = nil
	if builderPipelines[unitID] then
		cleanupPipelineForBuilder(unitID)
	end
	if nanoCache.turrets[unitID] then
		nanoCache.needsUpdate = true
	end
end
widget.UnitTaken = widget.UnitDestroyed

widget.UnitFinished = function(_, unitID, unitDefID)
	if NANO_DEFS[unitDefID] then
		nanoCache.needsUpdate = true
	end
end

widget.UnitGiven = function(_, unitID, unitDefID)
	if NANO_DEFS[unitDefID] then
		nanoCache.needsUpdate = true
	end
end

function widget:Initialize()
	widgetHandler.actionHandler:AddAction(
		self,
		'auto_replace',
		function()
			checkUnits(true)
		end,
		nil,
		'p'
	)
	nanoCache.needsUpdate = true
end

function widget:Shutdown()
	widgetHandler.actionHandler:RemoveAction(self, 'auto_replace', 'p')
	builderPipelines, buildOrderCounter, AUTO_REPLACE_ENABLED = {}, 0, {}
	visualIndicators = {}
end

-- Visual rendering
function widget:DrawWorld()
	if not next(visualIndicators) then
		return
	end

	local gl = gl
	gl.PushAttrib(GL.ALL_ATTRIB_BITS)
	gl.Color(1, 0.5, 0, 0.8) -- Orange
	gl.DepthTest(true)
	gl.LineWidth(2)

	local HEIGHT_OFFSET = 15
	local CORNER_SIZE = 8

	for builderID, indicators in pairs(visualIndicators) do
		for _, ind in ipairs(indicators) do
			local x, z, areaX, areaZ = ind[1], ind[2], ind[3], ind[4]
			local x1, z1, x2, z2 = x - areaX, z - areaZ, x + areaX, z + areaZ
			local y = Spring.GetGroundHeight(x, z) + HEIGHT_OFFSET
			gl.BeginEnd(
				GL.LINE_LOOP,
				function()
					gl.Vertex(x1, y, z1)
					gl.Vertex(x2, y, z1)
					gl.Vertex(x2, y, z2)
					gl.Vertex(x1, y, z2)
				end
			)
			gl.BeginEnd(
				GL.LINES,
				function()
					gl.Vertex(x1, y, z1)
					gl.Vertex(x1 + CORNER_SIZE, y, z1)
					gl.Vertex(x1, y, z1)
					gl.Vertex(x1, y, z1 + CORNER_SIZE)
					gl.Vertex(x2, y, z1)
					gl.Vertex(x2 - CORNER_SIZE, y, z1)
					gl.Vertex(x2, y, z1)
					gl.Vertex(x2, y, z1 + CORNER_SIZE)
					gl.Vertex(x2, y, z2)
					gl.Vertex(x2 - CORNER_SIZE, y, z2)
					gl.Vertex(x2, y, z2)
					gl.Vertex(x2, y, z2 - CORNER_SIZE)
					gl.Vertex(x1, y, z2)
					gl.Vertex(x1 + CORNER_SIZE, y, z2)
					gl.Vertex(x1, y, z2)
					gl.Vertex(x1, y, z2 - CORNER_SIZE)
				end
			)
		end
	end

	gl.LineWidth(1)
	gl.Color(1, 1, 1, 1)
	gl.PopAttrib()
end

function widget:KeyPress(key, modifier, isRepeat)
	if isRepeat then
		return false
	end
	if key == KEYSYMS.F14 then
		F14_MODIFIER_ACTIVE = not F14_MODIFIER_ACTIVE
		Spring.Echo('Phoenix Engine Modifier: ', F14_MODIFIER_ACTIVE and 'ON' or 'OFF')
		return true
	end
end
