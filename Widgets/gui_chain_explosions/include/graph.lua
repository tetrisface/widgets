-- luacheck: globals dofile setmetatable
-- Node registry with explosion edges. Nodes are own and allied immobile units
-- plus queued build orders; an edge v -> u carries the base damage v's death
-- explosion deals to u (falloff and armor type applied, flanking and armored
-- multiple applied at cascade time).

local function sibling(name)
	local path = 'LuaUI/Widgets/gui_chain_explosions/include/' .. name .. '.lua'
	if VFS and VFS.Include then
		return VFS.Include(path)
	end
	return dofile((path:gsub('^LuaUI/', '')))
end

local Volume = sibling('volume')
local Damage = sibling('damage')

local floor, sqrt = math.floor, math.sqrt

local GHOST_KEY = 'ghost'
-- BAR modrules: flankingBonus defaultMin 1, defaultMax 2 (gamedata/modrules.lua:46-50)
local DEFAULT_FLANK_MIN, DEFAULT_FLANK_MAX = 1, 2

local Graph = {}
Graph.__index = Graph

function Graph.new(defs, engine)
	local cellSize = defs:maxReach()
	if cellSize <= 0 then
		cellSize = 1
	end
	return setmetatable({
		defs = defs,
		engine = engine,
		nodes = {},
		cells = {},
		cellSize = cellSize,
		version = 0,
		topologyVersion = 0,
	}, Graph)
end

function Graph:has(key)
	return self.nodes[key] ~= nil
end

local function cellOf(self, x, z)
	return floor(x / self.cellSize) .. ':' .. floor(z / self.cellSize)
end

local function gridAdd(self, node)
	local cell = cellOf(self, node.x, node.z)
	local bucket = self.cells[cell]
	if not bucket then
		bucket = {}
		self.cells[cell] = bucket
	end
	bucket[node.key] = true
	node.cell = cell
end

local function gridRemove(self, node)
	local bucket = self.cells[node.cell]
	if bucket then
		bucket[node.key] = nil
	end
end

function Graph:neighbours(x, z)
	local cx, cz = floor(x / self.cellSize), floor(z / self.cellSize)
	local list = {}
	for dx = -1, 1 do
		for dz = -1, 1 do
			local bucket = self.cells[(cx + dx) .. ':' .. (cz + dz)]
			if bucket then
				for key in pairs(bucket) do
					list[#list + 1] = self.nodes[key]
				end
			end
		end
	end
	local i = 0
	return function()
		i = i + 1
		return list[i]
	end
end

local function unitVector(fromNode, toNode)
	local dx, dy, dz = toNode.x - fromNode.x, toNode.y - fromNode.y, toNode.z - fromNode.z
	local len = sqrt(dx * dx + dy * dy + dz * dz)
	if len == 0 then
		return { x = 0, y = 0, z = 1 }
	end
	return { x = dx / len, y = dy / len, z = dz / len }
end

-- Damage source deals to victim when it dies, or nil when out of reach.
local function edgeWeight(source, victim)
	local explosion = source.explosion
	if not explosion then
		return nil
	end
	-- surface distance >= centre distance - bounding radius, so this rejects cheaply and exactly
	local dx, dy, dz = victim.cx - source.x, victim.cy - source.y, victim.cz - source.z
	local reach = explosion.R + victim.shape.bound
	if dx * dx + dy * dy + dz * dz > reach * reach then
		return nil
	end
	local d = Volume.surfaceDistance(victim.shape, victim.frame, victim.cx, victim.cy, victim.cz, source.x, source.y, source.z)
	if d > explosion.R then
		return nil
	end
	local w = Damage.edgeWeight(explosion, victim.armorType, d)
	if w <= 0 then
		return nil
	end
	return w
end

local function buildNode(key, info, team, state, x, y, z, mx, my, mz, facing, shape, health)
	local frame = Volume.frame(facing)
	local cx, cy, cz = Volume.centre(shape, frame, mx, my, mz)
	return {
		key = key,
		defID = info.id,
		team = team,
		state = state,
		x = x, y = y, z = z,
		cx = cx, cy = cy, cz = cz,
		frame = frame,
		shape = shape,
		health = health,
		maxHealth = info.maxHealth,
		armorType = info.armorType,
		armorMultiple = 1,
		flank = { min = DEFAULT_FLANK_MIN, max = DEFAULT_FLANK_MAX },
		fx = 0, fy = 0, fz = 1,
		fresh = false,
		explosion = info.explosion,
		footRadius = info.footRadius,
		out = {},
		inn = {},
		dir = {},
	}
end

-- Fills node.out / node.inn / node.dir against the registered neighbours;
-- mirrors into the neighbours only when asked (a ghost stays one-sided).
local function connect(self, node, mirror)
	for other in self:neighbours(node.x, node.z) do
		if other.key ~= node.key then
			local w = edgeWeight(node, other)
			if w then
				node.out[other.key] = w
				if mirror then
					other.inn[node.key] = w
					other.dir[node.key] = unitVector(other, node)
				end
			end
			local back = edgeWeight(other, node)
			if back then
				node.inn[other.key] = back
				node.dir[other.key] = unitVector(node, other)
				if mirror then
					other.out[node.key] = back
				end
			end
		end
	end
end

local function disconnect(self, node)
	local key = node.key
	for otherKey in pairs(node.out) do
		local other = self.nodes[otherKey]
		if other then
			other.inn[key] = nil
			other.dir[key] = nil
		end
	end
	for otherKey in pairs(node.inn) do
		local other = self.nodes[otherKey]
		if other then
			other.out[key] = nil
		end
	end
end

-- Health changes smaller than this share of max health do not count as a graph change.
local HEALTH_VERSION_STEP = 0.02

-- Returns true when the node changed enough to invalidate cached results.
-- Health is always tracked, but an unfinished building's health grows every
-- frame (and planned mode ignores it), and a finished building only counts a
-- change beyond a small step, so the health sweep does not churn the version.
local function readLive(self, node)
	local engine = self.engine
	local unitID = node.unitID
	local oldHealth, oldArmor = node.health, node.armorMultiple
	local oldFx, oldFy, oldFz = node.fx, node.fy, node.fz
	local oldMin, oldMax = node.flank.min, node.flank.max
	local health = engine.unitHealth(unitID)
	if health then
		node.health = health
	end
	local armored, multiple = engine.unitArmored(unitID)
	node.armorMultiple = (armored and multiple) or 1
	local mode, dx, dy, dz, flankMin, flankMax = engine.unitFlanking(unitID)
	if mode then
		local flank = node.flank
		if mode <= 0 then
			flank.min, flank.max = 1, 1
		else
			flank.min, flank.max = flankMin, flankMax
			node.fx, node.fy, node.fz = dx, dy, dz
		end
	end
	local healthChanged = node.state == 'finished' and math.abs(node.health - oldHealth) >= node.maxHealth * HEALTH_VERSION_STEP
	return healthChanged or node.armorMultiple ~= oldArmor
		or node.fx ~= oldFx or node.fy ~= oldFy or node.fz ~= oldFz
		or node.flank.min ~= oldMin or node.flank.max ~= oldMax
end

local function liveShape(self, unitID, info)
	local sx, sy, sz, ox, oy, oz, volumeType, _, primaryAxis = self.engine.unitColVol(unitID)
	if sx == nil then
		return info.shape
	end
	return Volume.fromLive(sx, sy, sz, ox, oy, oz, volumeType, primaryAxis)
end

-- version counts every change, topologyVersion only structural ones (nodes
-- added, removed, promoted or finished); live values move version alone.
local function bumpStructural(self)
	self.version = self.version + 1
	self.topologyVersion = self.topologyVersion + 1
end

local function register(self, node)
	self.nodes[node.key] = node
	gridAdd(self, node)
	connect(self, node, true)
	bumpStructural(self)
end

function Graph:addUnit(unitID, finished)
	local existing = self.nodes[unitID]
	if existing then
		return existing
	end
	local engine = self.engine
	local defID = engine.unitDefID(unitID)
	local info = defID and self.defs:get(defID)
	if not info then
		return nil
	end
	local team = engine.unitTeam(unitID)
	if team == nil or not engine.isAlliedTeam(team) then
		return nil
	end
	local x, y, z, mx, my, mz = engine.unitPosition(unitID)
	local health = engine.unitHealth(unitID)
	if not x or not health then
		return nil
	end
	local shape = liveShape(self, unitID, info)
	local facing = engine.unitBuildFacing(unitID) or 0
	local node = buildNode(unitID, info, team, finished and 'finished' or 'building', x, y, z, mx, my, mz, facing, shape, health)
	node.unitID = unitID
	node.fresh = not finished
	readLive(self, node)
	register(self, node)
	return node
end

local function defMidPos(info, frame, x, y, z)
	return x + frame.rx * info.midx + frame.fx * info.midz,
		y + info.midy,
		z + frame.rz * info.midx + frame.fz * info.midz
end

local function plannedNode(self, key, defID, team, x, y, z, facing)
	local info = self.defs:get(defID)
	if not info then
		return nil
	end
	local frame = Volume.frame(facing)
	local mx, my, mz = defMidPos(info, frame, x, y, z)
	local node = buildNode(key, info, team, 'queued', x, y, z, mx, my, mz, facing, info.shape, info.maxHealth)
	node.fresh = true
	return node
end

function Graph:addQueued(key, defID, team, x, y, z, facing)
	local existing = self.nodes[key]
	if existing then
		return existing
	end
	if team == nil or not self.engine.isAlliedTeam(team) then
		return nil
	end
	local node = plannedNode(self, key, defID, team, x, y, z, facing)
	if not node then
		return nil
	end
	register(self, node)
	return node
end

function Graph:promote(queuedKey, unitID)
	local node = self.nodes[queuedKey]
	if not node or self.nodes[unitID] then
		return nil
	end
	self.nodes[queuedKey] = nil
	gridRemove(self, node)
	node.key = unitID
	node.unitID = unitID
	node.state = 'building'
	self.nodes[unitID] = node
	gridAdd(self, node)
	for otherKey in pairs(node.out) do
		local other = self.nodes[otherKey]
		other.inn[unitID] = other.inn[queuedKey]
		other.dir[unitID] = other.dir[queuedKey]
		other.inn[queuedKey] = nil
		other.dir[queuedKey] = nil
	end
	for otherKey in pairs(node.inn) do
		local other = self.nodes[otherKey]
		other.out[unitID] = other.out[queuedKey]
		other.out[queuedKey] = nil
	end
	readLive(self, node)
	bumpStructural(self)
	return node
end

function Graph:remove(key)
	local node = self.nodes[key]
	if not node then
		return
	end
	disconnect(self, node)
	gridRemove(self, node)
	self.nodes[key] = nil
	bumpStructural(self)
end

function Graph:setFinished(key)
	local node = self.nodes[key]
	if not node or node.state == 'finished' then
		return
	end
	node.state = 'finished'
	if node.unitID then
		readLive(self, node)
	end
	bumpStructural(self)
end

function Graph:refresh(key)
	local node = self.nodes[key]
	if not node or not node.unitID then
		return
	end
	if readLive(self, node) then
		self.version = self.version + 1
	end
end

function Graph:onHit(key)
	local node = self.nodes[key]
	if not node then
		return
	end
	local wasFresh = node.fresh
	node.fresh = false
	if node.unitID then
		local changed = readLive(self, node)
		if changed or wasFresh then
			self.version = self.version + 1
		end
	end
end

function Graph:ghost(defID, x, y, z, facing, team)
	local node = plannedNode(self, GHOST_KEY, defID, team, x, y, z, facing)
	if not node then
		return nil
	end
	connect(self, node, false)
	return node
end

function Graph:attachGhost(ghost)
	local key = ghost.key
	for otherKey, w in pairs(ghost.out) do
		local other = self.nodes[otherKey]
		other.inn[key] = w
		other.dir[key] = unitVector(other, ghost)
	end
	for otherKey, w in pairs(ghost.inn) do
		self.nodes[otherKey].out[key] = w
	end
	self.nodes[key] = ghost
end

function Graph:detachGhost(ghost)
	self.nodes[ghost.key] = nil
	disconnect(self, ghost)
end

return Graph
