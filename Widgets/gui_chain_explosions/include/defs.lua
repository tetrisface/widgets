-- luacheck: globals dofile setmetatable
-- Static per-def data for node defs: explosion, collision shape, model midpoint,
-- cost and tier. Built lazily so models are only loaded for defs that appear.

local function sibling(name)
	local path = 'LuaUI/Widgets/gui_chain_explosions/include/' .. name .. '.lua'
	if VFS and VFS.Include then
		return VFS.Include(path)
	end
	return dofile((path:gsub('^LuaUI/', '')))
end

local Volume = sibling('volume')

local Defs = {}
Defs.__index = Defs

local function isNodeDef(unitDef)
	if not unitDef.isImmobile then
		return false
	end
	local params = unitDef.customParams
	return not (params and params.decoration)
end

local function explosionOf(unitDef, weaponDefNames)
	local name = unitDef.deathExplosion
	if not name or name == '' then
		return nil
	end
	local weaponDef = weaponDefNames[name] or weaponDefNames[string.lower(name)]
	if not weaponDef then
		return nil
	end
	local R = weaponDef.damageAreaOfEffect or 0
	local damages = weaponDef.damages or {}
	if R <= 0 or (damages[0] or 0) <= 0 then
		return nil
	end
	return { R = R, edge = weaponDef.edgeEffectiveness or 0, damages = damages }
end

function Defs.new(unitDefs, weaponDefNames, defDimensions)
	return setmetatable({
		unitDefs = unitDefs,
		weaponDefNames = weaponDefNames,
		defDimensions = defDimensions,
		cache = {},
		reach = nil,
	}, Defs)
end

function Defs:get(defID)
	local cached = self.cache[defID]
	if cached ~= nil then
		return cached or nil
	end
	local unitDef = self.unitDefs[defID]
	if not unitDef or not isNodeDef(unitDef) then
		self.cache[defID] = false
		return nil
	end
	local dims = self.defDimensions(defID) or { radius = unitDef.radius or 0, height = unitDef.height or 0, midx = 0, midy = 0, midz = 0 }
	local params = unitDef.customParams or {}
	local xsize, zsize = unitDef.xsize or 0, unitDef.zsize or 0
	local info = {
		id = defID,
		name = unitDef.name,
		maxHealth = unitDef.health,
		armorType = unitDef.armorType or 0,
		explosion = explosionOf(unitDef, self.weaponDefNames),
		shape = Volume.fromDef(unitDef.collisionVolume, dims, xsize, zsize),
		midx = dims.midx or 0,
		midy = dims.midy or 0,
		midz = dims.midz or 0,
		xsize = xsize,
		zsize = zsize,
		cost = (unitDef.metalCost or 0) + (unitDef.energyCost or 0) / 60,
		isDefence = #(unitDef.weapons or {}) > 0,
		techLevel = tonumber(params.techlevel) or 1,
		footRadius = math.max(xsize, zsize) * 4,
	}
	self.cache[defID] = info
	return info
end

function Defs:maxReach()
	if self.reach then
		return self.reach
	end
	local maxR, maxBound = 0, 0
	for _, unitDef in pairs(self.unitDefs) do
		if isNodeDef(unitDef) then
			local explosion = explosionOf(unitDef, self.weaponDefNames)
			if explosion and explosion.R > maxR then
				maxR = explosion.R
			end
			local colVol = unitDef.collisionVolume
			local bound = (colVol and colVol.boundingRadius) or unitDef.radius or 0
			if bound > maxBound then
				maxBound = bound
			end
		end
	end
	self.reach = maxR + maxBound
	return self.reach
end

function Defs:isMajor(defID, majorCost)
	local info = self:get(defID)
	return info ~= nil and info.cost >= majorCost
end

function Defs:isLowTierDefence(defID)
	local info = self:get(defID)
	return info ~= nil and info.isDefence and info.techLevel <= 1
end

return Defs
