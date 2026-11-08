-- luacheck: globals setmetatable
-- Importance filter for allied placements and the beacons it raises.
-- Pact: the new building and a major building of mine doom each other, in
-- either direction; reported every time. Loss: it newly dooms lesser
-- buildings of mine; reported once per (ally team, their def, my def).

local Notify = {}
Notify.__index = Notify

function Notify.new(config, myTeam, defs)
	return setmetatable({
		config = config,
		myTeam = myTeam,
		defs = defs,
		seen = {},
		list = {},
	}, Notify)
end

local function collectMine(self, keys, nodes, tier, out)
	for _, key in ipairs(keys) do
		local victim = nodes[key]
		if victim and victim.team == self.myTeam then
			out[#out + 1] = { key = key, node = victim, tier = tier }
		end
	end
end

local function buildDecision(level, colour, node, victims)
	local keys, tiers, certainCount = {}, {}, 0
	for _, victim in ipairs(victims) do
		keys[#keys + 1] = victim.key
		tiers[victim.key] = victim.tier
		if victim.tier == 'certain' then
			certainCount = certainCount + 1
		end
	end
	return {
		level = level,
		colour = colour,
		victims = keys,
		tiers = tiers,
		certainCount = certainCount,
		key = node.key,
		x = node.x, y = node.y, z = node.z,
		defID = node.defID,
		team = node.team,
	}
end

local function pactColour(self, node, result, nodes, victims)
	local majorCost = self.config.majorCost
	local colour
	for _, victim in ipairs(victims) do
		if self.defs:isMajor(victim.node.defID, majorCost) then
			if victim.tier == 'certain' then
				return 'red'
			end
			colour = 'orange'
		end
	end
	if colour or not result.doomed or not self.defs:isMajor(node.defID, majorCost) then
		return colour
	end
	for _, key in ipairs(result.triggerMembers) do
		local member = nodes[key]
		if member and member.team == self.myTeam and self.defs:isMajor(member.defID, majorCost) then
			return result.doomedCertain and 'red' or 'orange'
		end
	end
	return nil
end

local function unseenLoss(self, node, victims)
	local kept, unseen = {}, false
	for _, victim in ipairs(victims) do
		if not self.defs:isLowTierDefence(victim.node.defID) then
			kept[#kept + 1] = victim
			local pattern = node.team .. ':' .. node.defID .. ':' .. victim.node.defID
			if not self.seen[pattern] then
				self.seen[pattern] = true
				unseen = true
			end
		end
	end
	if unseen then
		return kept
	end
	return nil
end

function Notify:decide(node, result, nodes)
	if node.team == self.myTeam then
		return nil
	end
	local victims = {}
	collectMine(self, result.certain, nodes, 'certain', victims)
	collectMine(self, result.possible, nodes, 'possible', victims)
	local colour = pactColour(self, node, result, nodes, victims)
	if colour then
		return buildDecision('pact', colour, node, victims)
	end
	local kept = unseenLoss(self, node, victims)
	if kept then
		return buildDecision('loss', 'yellow', node, kept)
	end
	return nil
end

function Notify:retract(key)
	for i = #self.list, 1, -1 do
		if self.list[i].decision.key == key then
			table.remove(self.list, i)
		end
	end
end

function Notify:rekey(oldKey, newKey)
	for _, beacon in ipairs(self.list) do
		if beacon.decision.key == oldKey then
			beacon.decision.key = newKey
		end
	end
end

function Notify:raise(decision, now)
	self:retract(decision.key)
	self.list[#self.list + 1] = { decision = decision, raisedAt = now, seenFor = 0 }
end

function Notify:tick(now, dt, isOnScreen)
	for i = #self.list, 1, -1 do
		local beacon = self.list[i]
		local d = beacon.decision
		if isOnScreen(d.x, d.y, d.z) then
			beacon.seenFor = beacon.seenFor + dt
		end
		if now - beacon.raisedAt >= self.config.beaconSeconds or beacon.seenFor >= self.config.seenSeconds then
			table.remove(self.list, i)
		end
	end
end

function Notify:beacons()
	return self.list
end

function Notify:newest()
	return self.list[#self.list]
end

function Notify.shareIntents(_, beacon, nodes)
	local d = beacon.decision
	local intents = { { kind = 'point', x = d.x, y = d.y, z = d.z, text = tostring(d.certainCount) } }
	for _, key in ipairs(d.victims) do
		local victim = nodes[key]
		if victim then
			intents[#intents + 1] = { kind = 'line', x1 = d.x, y1 = d.y, z1 = d.z, x2 = victim.x, y2 = victim.y, z2 = victim.z }
		end
	end
	return intents
end

function Notify.eraseIntents(_, intents)
	local erase = {}
	for _, intent in ipairs(intents) do
		if intent.kind == 'point' then
			erase[#erase + 1] = { kind = 'erase', x = intent.x, y = intent.y, z = intent.z }
		else
			erase[#erase + 1] = { kind = 'erase', x = intent.x1, y = intent.y1, z = intent.z1 }
			erase[#erase + 1] = { kind = 'erase', x = intent.x2, y = intent.y2, z = intent.z2 }
		end
	end
	return erase
end

return Notify
