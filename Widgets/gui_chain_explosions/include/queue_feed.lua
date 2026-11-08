-- luacheck: globals setmetatable
-- Adapter over BAR's WG.BuilderQueueApi (luaui/Widgets/api_builder_queue.lua):
-- turns own and allied queued build orders into plain node events and
-- forwards promotion and removal.

local QueueFeed = {}
QueueFeed.__index = QueueFeed

function QueueFeed.new(defs, isAlliedTeam, handlers)
	return setmetatable({
		defs = defs,
		isAlliedTeam = isAlliedTeam,
		handlers = handlers,
		api = nil,
		registrations = {},
		attached = false,
	}, QueueFeed)
end

local function accepts(self, entry)
	if not entry or not entry.unitDefId then
		return false
	end
	if not self.isAlliedTeam(entry.teamId) then
		return false
	end
	return self.defs:get(entry.unitDefId) ~= nil
end

local function onAdded(self, commandId, entry)
	if not accepts(self, entry) then
		return
	end
	self.handlers.added(commandId, entry.unitDefId, entry.teamId, entry.positionX, entry.positionY, entry.positionZ, entry.rotation or 0)
end

function QueueFeed:attach(api)
	if api == nil then
		return false
	end
	self:detach()
	self.api = api
	local added = function(commandId, entry) onAdded(self, commandId, entry) end
	local removed = function(commandId) self.handlers.removed(commandId) end
	local created = function(unitID, _, commandId) self.handlers.created(commandId, unitID) end
	self.registrations = {
		api.OnBuildCommandAdded(added),
		api.OnBuildCommandRemoved(removed),
		api.OnUnitCreated(created),
	}
	self.attached = true
	return true
end

function QueueFeed:detach()
	local api = self.api
	if api then
		for _, registration in ipairs(self.registrations) do
			if registration then
				api.UnregisterCallback(registration.eventName, registration.callback)
			end
		end
	end
	self.api = nil
	self.registrations = {}
	self.attached = false
end

function QueueFeed:replay()
	if not self.api then
		return
	end
	self.api.ForEachActiveBuildCommand(function(commandId, entry)
		onAdded(self, commandId, entry)
	end)
end

return QueueFeed
