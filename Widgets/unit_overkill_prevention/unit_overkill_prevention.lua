-- luacheck: globals GameCMD
-- luacheck: no self
function widget:GetInfo()
	return {
		name = 'Overkill Prevention',
		desc = 'Units with a long range or a slow shot stop firing at targets that the shots already on their way kill. They get another target (set target). Attack orders and set targets from the player are left alone.',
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
	-- range or a slow shot (Profile.fromDefs).
	minReloadFrames = 45,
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
local spGetUnitHealth = Spring.GetUnitHealth
local spGetUnitsInCylinder = Spring.GetUnitsInCylinder
local spGetUnitWeaponTryTarget = Spring.GetUnitWeaponTryTarget
local spGiveOrderToUnit = Spring.GiveOrderToUnit
local spGetGameFrame = Spring.GetGameFrame

local ENEMY_UNITS = Spring.ENEMY_UNITS
local TARGET_UNIT = 1
local CMD_ATTACK, CMD_AREA_ATTACK, CMD_MANUALFIRE = CMD.ATTACK, CMD.AREA_ATTACK, CMD.MANUALFIRE
local OPT_INTERNAL = CMD.OPT_INTERNAL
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

local myTeamID
local director
local profileOf = {} -- unitDefID -> Profile, or false for a unit that is not directed
local armorTypeOf, powerOf = {}, {} -- unitDefID -> what a shot at such a unit needs to know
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

local engine = {
	reloadFrame = function(unitID, weaponNum)
		return spGetUnitWeaponState(unitID, weaponNum, 'reloadFrame')
	end,
	weaponTarget = function(unitID, weaponNum)
		local kind, _, target = spGetUnitWeaponTarget(unitID, weaponNum)
		return kind == TARGET_UNIT and target or nil
	end,
	-- An attack that a Fight order or the unit itself made carries the internal option.
	playerAttack = function(unitID)
		local cmdID, options = spGetUnitCurrentCommand(unitID)
		if cmdID == CMD_ATTACK then
			return options % (2 * OPT_INTERNAL) < OPT_INTERNAL
		end
		return cmdID == CMD_MANUALFIRE or cmdID == CMD_AREA_ATTACK
	end,
	hasTarget = function(unitID)
		return spGetUnitRulesParam(unitID, 'hasPriorityTarget') ~= nil
	end,
	position = function(unitID)
		local x, _, z = spGetUnitPosition(unitID)
		return x, z
	end,
	-- Nil for an enemy outside line of sight: its health is not known.
	health = function(unitID)
		return (spGetUnitHealth(unitID))
	end,
	-- Nil for a radar dot: its type is not known.
	traits = function(unitID)
		local unitDefID = spGetUnitDefID(unitID)
		if not unitDefID then
			return nil
		end
		local armorType = armorTypeOf[unitDefID]
		if not armorType then
			local unitDef = UnitDefs[unitDefID]
			armorType = unitDef.armorType
			armorTypeOf[unitDefID], powerOf[unitDefID] = armorType, unitDef.power
		end
		return armorType, powerOf[unitDefID]
	end,
	enemiesIn = function(x, z, radius)
		return spGetUnitsInCylinder(x, z, radius, ENEMY_UNITS)
	end,
	canHit = function(unitID, weaponNum, targetID)
		return spGetUnitWeaponTryTarget(unitID, weaponNum, targetID) == true
	end,
	setTarget = function(unitID, targetID)
		spGiveOrderToUnit(unitID, CMD_SET_TARGET, targetID, 0)
		indicate(unitID, targetID)
	end,
	cancelTarget = function(unitID)
		spGiveOrderToUnit(unitID, CMD_CANCEL_TARGET, NO_PARAMS, 0)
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
end

function widget:UnitDestroyed(unitID)
	director:remove(unitID)
end

function widget:GameFrame(frame)
	director:tick(frame)
end

--- The player's own set target wins over the widget's, and ending it ends the widget's too.
function widget:CommandNotify(cmdID)
	local sets = PLAYER_TARGET[cmdID]
	if sets == nil then
		return false
	end
	local frame = sets and Spring.GetGameFrame() or nil
	local selected = Spring.GetSelectedUnits()
	for i = 1, #selected do
		director:playerTarget(selected[i], frame)
	end
	return false
end
