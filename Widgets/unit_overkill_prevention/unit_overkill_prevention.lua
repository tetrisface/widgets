-- luacheck: globals GameCMD
-- luacheck: no self
function widget:GetInfo()
	return {
		name = 'Overkill Prevention',
		desc = 'Units with a long range or a slow shot, and fighters, stop firing at targets that the shots already on their way kill. They get another target: a set target, or for a fighter an attack order. Attack orders and set targets from the player are left alone.',
		author = 'tetrisface',
		date = '2026',
		license = 'GNU GPL, v2 or later',
		layer = 0,
		enabled = true,
	}
end

-- The widget wires the modules to the engine. What is decided lives in include/: profile (which
-- weapon of a unit is directed and how long its shots fly), ledger (the damage on its way to each
-- target) and director (who gets another target, and when). tests/unit_overkill_prevention_sim.lua
-- fights the same modules in a battle model; the numbers below come from its sweeps.
-- include() hands the module this widget's environment; BAR's sandbox runs a VFS.Include without
-- one in an empty environment.
local INCLUDE = 'Widgets/unit_overkill_prevention/include/'
local Profile = include(INCLUDE .. 'profile.lua')
local Ledger = include(INCLUDE .. 'ledger.lua')
local Director = include(INCLUDE .. 'director.lua')

local GAME_SPEED = 30

local Config = {
	-- A weapon is directed when an order can arrive between two of its shots, and it has a long
	-- range or a slow shot (Profile.fromDefs). A fighter knows its target before it is in range:
	-- a shorter reload is enough, and its other target may be planeReach weapon ranges away.
	minReloadFrames = 45,
	minPlaneReloadFrames = 15,
	planeReach = 2,
	minRange = 600,
	minFlightFrames = 20,
	gravity = Game.gravity / (GAME_SPEED * GAME_SPEED),
	-- Director.new explains these.
	leadFrames = 30,
	pollFrames = 8,
	idleFrames = 30,
	settleFrames = 20,
	stuckFrames = 90,
	graceFrames = 10,
	searchRadius = 300,
	ordersPerSecond = 20,
	-- Orders shown with a spotlight on the unit and its new target, at most this many a second.
	indicatorsPerSecond = 3,
}

-- A short, wide glow that fades in a second: eco cons marks its builders with tall, thin yellow,
-- green and blue beams.
local INDICATOR = { duration = 1, radiusCoefficient = 1.2, height = 60 }
local SHOOTER_COLOUR = { 1, 0.45, 0.05, 0.8 }
local TARGET_COLOUR = { 1, 0.1, 0.6, 0.8 }

local spGetUnitDefID = Spring.GetUnitDefID
local spGetUnitWeaponState = Spring.GetUnitWeaponState
local spGetUnitWeaponTarget = Spring.GetUnitWeaponTarget
local spGetUnitCurrentCommand = Spring.GetUnitCurrentCommand
local spGetUnitRulesParam = Spring.GetUnitRulesParam
local spGetUnitPosition = Spring.GetUnitPosition
local spGetGroundHeight = Spring.GetGroundHeight
local spGetUnitHealth = Spring.GetUnitHealth
local spGetUnitsInCylinder = Spring.GetUnitsInCylinder
local spGetUnitsInBox = Spring.GetUnitsInBox
local spGetUnitWeaponTryTarget = Spring.GetUnitWeaponTryTarget
local spGetUnitWeaponTestTarget = Spring.GetUnitWeaponTestTarget
local spGiveOrderToUnit = Spring.GiveOrderToUnit
local spGetGameFrame = Spring.GetGameFrame

local ENEMY_UNITS = Spring.ENEMY_UNITS
local TARGET_UNIT = 1
local CMD_ATTACK, CMD_AREA_ATTACK, CMD_MANUALFIRE = CMD.ATTACK, CMD.AREA_ATTACK, CMD.MANUALFIRE
local CMD_FIGHT, CMD_INSERT, CMD_REMOVE = CMD.FIGHT, CMD.INSERT, CMD.REMOVE
local OPT_INTERNAL, OPT_ALT = CMD.OPT_INTERNAL, CMD.OPT_ALT
local CMD_SET_TARGET, CMD_CANCEL_TARGET = GameCMD.UNIT_SET_TARGET, GameCMD.UNIT_CANCEL_TARGET
-- Commands of the player that set (true) or end (false) a unit's set target.
local PLAYER_TARGET = {
	[GameCMD.UNIT_SET_TARGET] = true,
	[GameCMD.UNIT_SET_TARGET_NO_GROUND] = true,
	[GameCMD.UNIT_SET_TARGET_RECTANGLE] = true,
	[GameCMD.UNIT_CANCEL_TARGET] = false,
	[CMD.STOP] = false,
}
local NO_PARAMS = {}
-- A fighter looks for its targets from this far above the ground up.
local AIRBORNE_HEIGHT, SKY = 50, 1e6

local myTeamID
local director
local profileOf = {} -- unitDefID -> Profile, or false for a unit that is not directed
local armorTypeOf, powerOf, healthOf = {}, {}, {} -- unitDefID -> what a shot at such a unit needs to know
-- Directed plane -> the target of the Attack order the widget gave it, or false. A plane flies at
-- its target, so its other target comes as an Attack order in front of its queue.
local orderOf = {}
local nextIndicatorFrame = 0

--- Shows an order on the unit and its target, through BAR's Object Spotlight API.
local function indicate(unitID, targetID)
	local spotlight = WG.ObjectSpotlight
	local frame = spGetGameFrame()
	if not spotlight or frame < nextIndicatorFrame then
		return
	end
	nextIndicatorFrame = frame + GAME_SPEED / Config.indicatorsPerSecond
	spotlight.addSpotlight('unit', 'overkill_prevention', unitID, SHOOTER_COLOUR, INDICATOR)
	spotlight.addSpotlight('unit', 'overkill_prevention', targetID, TARGET_COLOUR, INDICATOR)
end

--- The unit the Attack command in front of a unit's queue is for, and the command's tag.
local function attackTarget(unitID)
	local cmdID, _, tag, target, more = spGetUnitCurrentCommand(unitID)
	if cmdID == CMD_ATTACK and not more then
		return target, tag
	end
end

--- Takes the Attack order the widget gave a plane out of its queue, when it is still in front.
local function withdrawAttack(unitID)
	local target, tag = attackTarget(unitID)
	if target and target == orderOf[unitID] then
		spGiveOrderToUnit(unitID, CMD_REMOVE, tag, 0)
	end
	orderOf[unitID] = false
end

--- The type a shooter takes an enemy for. A plane takes a radar dot for a plane like itself: a
--- fighter fires before it sees its target, so its targets are told apart before that.
local function typeFor(unitID, shooterID)
	local unitDefID = spGetUnitDefID(unitID)
	if unitDefID or orderOf[shooterID] == nil then
		return unitDefID
	end
	return spGetUnitPosition(unitID) and spGetUnitDefID(shooterID) or nil
end

--- Fills the caches of a unit type. Returns false for no type.
local function known(unitDefID)
	if not unitDefID then
		return false
	end
	if not armorTypeOf[unitDefID] then
		local unitDef = UnitDefs[unitDefID]
		armorTypeOf[unitDefID], powerOf[unitDefID], healthOf[unitDefID] = unitDef.armorType, unitDef.power, unitDef.health
	end
	return true
end

local engine = {
	reloadFrame = function(unitID, weaponNum)
		return spGetUnitWeaponState(unitID, weaponNum, 'reloadFrame')
	end,
	-- A plane's weapon aims at nothing until a target is in range: its next shot is for the unit
	-- the plane flies at.
	weaponTarget = function(unitID, weaponNum)
		local kind, _, target = spGetUnitWeaponTarget(unitID, weaponNum)
		if kind == TARGET_UNIT then
			return target
		end
		return orderOf[unitID] ~= nil and attackTarget(unitID) or nil
	end,
	-- An attack that a Fight order or the unit itself made carries the internal option. Not so for
	-- a plane: there the attack of the player is the one that is neither the widget's nor
	-- followed by a Fight order. A plane on another order than Fight keeps its course too: an
	-- attack order would take it off.
	playerAttack = function(unitID)
		local cmdID, options, _, target = spGetUnitCurrentCommand(unitID)
		local ordered = orderOf[unitID]
		if cmdID ~= CMD_ATTACK then
			return cmdID == CMD_MANUALFIRE or cmdID == CMD_AREA_ATTACK or (ordered ~= nil and cmdID ~= CMD_FIGHT)
		end
		if options % (2 * OPT_INTERNAL) >= OPT_INTERNAL then
			return false
		end
		return ordered == nil or not (ordered == target or spGetUnitCurrentCommand(unitID, 2) == CMD_FIGHT)
	end,
	hasTarget = function(unitID)
		return spGetUnitRulesParam(unitID, 'hasPriorityTarget') ~= nil
	end,
	-- A plane with its Fight order in front attacks the nearest enemy plane it sees.
	seeking = function(unitID)
		return orderOf[unitID] ~= nil and spGetUnitCurrentCommand(unitID) == CMD_FIGHT
	end,
	position = function(unitID)
		local x, _, z = spGetUnitPosition(unitID)
		return x, z
	end,
	-- The health of an enemy outside line of sight is not known: nil. A plane takes it for whole.
	health = function(unitID, shooterID)
		local health = spGetUnitHealth(unitID)
		if health or orderOf[shooterID] == nil then
			return health
		end
		local unitDefID = typeFor(unitID, shooterID)
		return known(unitDefID) and healthOf[unitDefID] or nil
	end,
	-- Nil for a radar dot: its type is not known.
	traits = function(unitID, shooterID)
		local unitDefID = typeFor(unitID, shooterID)
		if not known(unitDefID) then
			return nil
		end
		return armorTypeOf[unitDefID], powerOf[unitDefID]
	end,
	-- A plane looks at what is in the air only: the armies below it are not its targets, and
	-- would fill the list.
	enemiesIn = function(x, z, radius, shooterID)
		if orderOf[shooterID] ~= nil then
			return spGetUnitsInBox(x - radius, spGetGroundHeight(x, z) + AIRBORNE_HEIGHT, z - radius, x + radius, SKY, z + radius, ENEMY_UNITS)
		end
		return spGetUnitsInCylinder(x, z, radius, ENEMY_UNITS)
	end,
	-- A plane whose weapon aims at nothing flies to its other target: that one only has to be a
	-- unit the weapon may fire at.
	canHit = function(unitID, weaponNum, targetID)
		if orderOf[unitID] ~= nil and spGetUnitWeaponTarget(unitID, weaponNum) ~= TARGET_UNIT then
			return spGetUnitWeaponTestTarget(unitID, weaponNum, targetID) == true
		end
		return spGetUnitWeaponTryTarget(unitID, weaponNum, targetID) == true
	end,
	setTarget = function(unitID, targetID)
		if orderOf[unitID] == nil then
			spGiveOrderToUnit(unitID, CMD_SET_TARGET, targetID, 0)
		else
			withdrawAttack(unitID)
			spGiveOrderToUnit(unitID, CMD_INSERT, { 0, CMD_ATTACK, 0, targetID }, OPT_ALT)
			orderOf[unitID] = targetID
		end
		indicate(unitID, targetID)
	end,
	cancelTarget = function(unitID)
		if orderOf[unitID] == nil then
			spGiveOrderToUnit(unitID, CMD_CANCEL_TARGET, NO_PARAMS, 0)
		else
			withdrawAttack(unitID)
		end
	end,
}

local function adopt(unitID, unitDefID, unitTeam)
	if unitTeam ~= myTeamID then
		return
	end
	local profile = profileOf[unitDefID]
	if profile == nil then
		profile = Profile.fromDefs(UnitDefs[unitDefID], WeaponDefs, Config) or false
		profileOf[unitDefID] = profile
	end
	if profile then
		director:add(unitID, profile)
		if profile.plane then
			orderOf[unitID] = false
		end
	end
end

function widget:Initialize()
	if Spring.GetSpectatingState() or Spring.IsReplay() then
		widgetHandler:RemoveWidget()
		return
	end
	if widget.canControlUnits == false then
		Spring.Echo('Overkill Prevention: this game does not allow widgets that give orders')
		widgetHandler:RemoveWidget()
		return
	end
	myTeamID = Spring.GetMyTeamID()
	director = Director.new(engine, Ledger.new(), Config)
	local units = Spring.GetTeamUnits(myTeamID)
	for i = 1, #units do
		adopt(units[i], spGetUnitDefID(units[i]), myTeamID)
	end
end

function widget:PlayerChanged()
	if Spring.GetSpectatingState() then
		widgetHandler:RemoveWidget()
	end
end

function widget:UnitFinished(unitID, unitDefID, unitTeam)
	adopt(unitID, unitDefID, unitTeam)
end

function widget:UnitGiven(unitID, unitDefID, newTeam)
	adopt(unitID, unitDefID, newTeam)
end

function widget:UnitTaken(unitID)
	director:remove(unitID)
	orderOf[unitID] = nil
end

function widget:UnitDestroyed(unitID)
	director:remove(unitID)
	orderOf[unitID] = nil
end

function widget:GameFrame(frame)
	director:tick(frame)
end

--- The player's own set target wins over the widget's, and ending it ends the widget's too. An
--- order of the player to a plane makes an attack on the target the widget gave it the player's.
function widget:CommandNotify(cmdID)
	local sets = PLAYER_TARGET[cmdID]
	local frame = sets and Spring.GetGameFrame() or nil
	local selected = Spring.GetSelectedUnits()
	for i = 1, #selected do
		local unitID = selected[i]
		if orderOf[unitID] then
			orderOf[unitID] = false
		end
		if sets ~= nil then
			director:playerTarget(unitID, frame)
		end
	end
	return false
end
