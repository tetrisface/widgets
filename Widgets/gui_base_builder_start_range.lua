function widget:GetInfo()
	return {
		name = 'Base Builder Start Range',
		desc = 'Before the game starts, shows the reach of the Base Builder around your start position. Bright ring: always in reach. Faint ring: the farthest possible reach.',
		author = 'tetrisface',
		date = 'Dec, 2026',
		license = 'GNU GPL, v2 or later',
		layer = 0,
		enabled = true,
	}
end

-- The game puts the Base Builder on a random free spot near the commander
-- (luarules/gadgets/game_commander_builder.lua). On open, flat ground 99% of the spots are within this distance.
local MAX_SPAWN_DISTANCE = 200
local RING_SEGMENTS = 128

local myTeamID = Spring.GetMyTeamID()
local startDefID, buildDistance

local function getBaseBuilderBuildDistance(commanderDefID)
	local commander = UnitDefs[commanderDefID]
	if commander and commander.name == 'dummycom' then
		-- The random faction has no Base Builder of its own
		commander = UnitDefNames.armcom
	end
	local baseBuilderName = commander and commander.customParams.spawnpad_unit
	local baseBuilder = baseBuilderName and UnitDefNames[baseBuilderName]
	return baseBuilder and baseBuilder.buildDistance
end

function widget:Initialize()
	local hasBaseBuilder = Spring.GetModOptions().commanderbuildersenabled == 'enabled'
	if not hasBaseBuilder or Spring.GetSpectatingState() or Spring.GetGameFrame() > 0 then
		widgetHandler:RemoveWidget()
	end
end

function widget:GameStart()
	widgetHandler:RemoveWidget()
end

function widget:DrawWorldPreUnit()
	local currentDefID = Spring.GetTeamRulesParam(myTeamID, 'startUnit')
	if currentDefID ~= startDefID then
		startDefID = currentDefID
		buildDistance = getBaseBuilderBuildDistance(currentDefID)
	end

	local x, y, z, isChosen = Spring.GetTeamStartPosition(myTeamID)
	if not (buildDistance and isChosen) then
		return
	end

	-- The game's Start Boxes widget leaves the map's depth texture on, which tints the rings
	gl.Texture(false)
	gl.DepthTest(false)
	gl.LineWidth(2)
	gl.Color(0.3, 0.8, 1, 0.8)
	gl.DrawGroundCircle(x, y, z, buildDistance - MAX_SPAWN_DISTANCE, RING_SEGMENTS)
	gl.Color(0.3, 0.8, 1, 0.3)
	gl.DrawGroundCircle(x, y, z, buildDistance + MAX_SPAWN_DISTANCE, RING_SEGMENTS)
	gl.LineWidth(1)
	gl.Color(1, 1, 1, 1)
end
