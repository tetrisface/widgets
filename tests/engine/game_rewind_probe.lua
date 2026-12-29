-- luacheck: ignore
-- Appended to a copy of gui_game_rewind.lua by run_game_rewind.ps1 (a line that sets PROBE comes
-- first), so it shares the widget's locals. It plays a replay forward, then prints what recording
-- cost and how far the rewind is from the game, and with graphics it saves pictures of the rewind.
-- Lines are marked GAME_REWIND in the infolog.

local probe = { phase = 'wait', settle = 0, frames = 0, ms = 0, worstMs = 0, slow = 0, slowest = {}, truth = {}, truthCount = 0, startFrame = 0 }

local function say(...)
	Spring.Echo('GAME_REWIND', ...)
end

-- Spring.GetTimer counts whole milliseconds; the other one counts microseconds.
local clock = Spring.GetTimerMicros or Spring.GetTimer
local function since(start)
	return Spring.DiffTimers(clock(), start, true, Spring.GetTimerMicros ~= nil)
end

local recordFrame = widget.GameFrame
function widget:GameFrame(n)
	local start = clock()
	recordFrame(self, n)
	local ms = since(start)
	if probe.phase == 'skip' then
		probe.frames, probe.ms, probe.worstMs = probe.frames + 1, probe.ms + ms, math.max(probe.worstMs, ms)
		if ms > 1 then
			-- The slow frames, and where in their chunk they are: frame 0 of a chunk is its keyframe.
			probe.slow = probe.slow + 1
			if #probe.slowest < 12 then
				probe.slowest[#probe.slowest + 1] = string.format('%d(+%d): %.1f', n, n % history.chunkFrames, ms)
			end
		end
		-- Where a few units are now, to compare with the rewind later.
		if n % 61 == 0 then
			local mobile = recorder.mobile
			for _ = 1, math.min(6, #mobile) do
				local id = mobile[math.random(#mobile)]
				local x, _, z = Spring.GetUnitPosition(id)
				if x then
					probe.truthCount = probe.truthCount % 900 + 1
					probe.truth[probe.truthCount] = { frame = n, id = id, x = x, z = z }
				end
			end
		end
	end
	if probe.phase == 'wait' and n >= 60 then
		if PROBE.playerView then
			-- See the game as a player of the watched team does: units come in and go out of sight.
			Spring.SendCommands('specfullview 0')
		end
		say('skip to second', PROBE.seconds, PROBE.playerView and 'as a player sees it' or 'with every unit in sight')
		Spring.SendCommands('skip ' .. PROBE.seconds)
		if not stage then
			-- Without graphics the engine does not skip: play as fast as it can instead.
			Spring.SendCommands('setmaxspeed 100', 'setspeed 100')
		end
		probe.phase, probe.startFrame = 'skip', n
	elseif probe.phase == 'skip' and n >= PROBE.seconds * 30 + 90 then
		probe.phase = 'report'
	end
end

-- A stage that only keeps the segments, and places a unit as the vertex shader does.
local function keeper()
	local ax, az, af, bx, bz, bf = {}, {}, {}, {}, {}, {}
	return {
		clear = function()
			for id in pairs(af) do
				af[id] = nil
			end
		end,
		unit = function(id, _, _, _, _, x1, _, z1, _, f1, x2, _, z2, _, f2)
			ax[id], az[id], af[id], bx[id], bz[id], bf[id] = x1, z1, f1, x2, z2, f2
		end,
		unitGone = function(id) af[id] = nil end,
		shots = function() end,
		orders = function() end,
		pose = function(id, frame)
			if not af[id] then
				return nil
			end
			local t = bf[id] > af[id] and math.max(0, math.min(1, (frame - af[id]) / (bf[id] - af[id]))) or 1
			return ax[id] + (bx[id] - ax[id]) * t, az[id] + (bz[id] - az[id]) * t
		end,
	}
end

local function report()
	recorder:flush()
	local counts = recorder.counts
	local first, last = history:range()
	local minutes = (last - probe.startFrame) / 1800
	say(string.format('units %d, mobile %d, sample interval %d frames', #recorder.all, #recorder.mobile, recorder.interval))
	say(string.format('recorder %.4f ms per frame, worst frame %.2f ms, %d frames over 1 ms, over %d frames', probe.ms / math.max(1, probe.frames), probe.worstMs, probe.slow, probe.frames))
	say('slow frames: ' .. table.concat(probe.slowest, ', '))
	say(string.format('history %.2f MB for frames %d to %d: %.2f MB per game minute, %d chunks', history:size() / 1048576, first, last, history:size() / 1048576 / minutes, history.tail - history.head + 1))
	say(string.format('records: %d moves, %d life, %d health, %d shots, %d orders, %d samples', counts.seg, counts.life, counts.hp, counts.shot, counts.order, counts.sample))
	local types = 0
	for _ in pairs(poses.first) do
		types = types + 1
	end
	say(string.format('poses: %d types read, %d pieces', types, poses.count))
	say(string.format('features: %d on the map, %d events kept', #Spring.GetAllFeatures(), features and features:size() or -1))
	probe.stand = keeper()
	probe.check = View.new(history, codec, probe.stand)
	probe.errors, probe.missing, probe.seekMs, probe.worstSeek, probe.seeks, probe.at, probe.garbage = {}, 0, 0, 0, 0, 1, 0
end

-- A few seeks per call: the game's memory guard counts what one call-in allocates.
local function accuracy()
	local first, last = history:range()
	for _ = 1, 15 do
		local sample = probe.truth[probe.at]
		if not sample then
			break
		end
		probe.at = probe.at + 1
		if sample.frame >= first and sample.frame <= last - 40 then
			local before = collectgarbage('count')
			local start = clock()
			local found = probe.check:seek(sample.frame)
			local ms = since(start)
			probe.garbage = probe.garbage + collectgarbage('count') - before
			probe.seekMs, probe.worstSeek, probe.seeks = probe.seekMs + ms, math.max(probe.worstSeek, ms), probe.seeks + 1
			local x, z = probe.stand.pose(sample.id, sample.frame)
			if found and x then
				probe.errors[#probe.errors + 1] = math.sqrt((x - sample.x) ^ 2 + (z - sample.z) ^ 2)
			else
				probe.missing = probe.missing + 1
			end
		end
	end
	if probe.truth[probe.at] then
		return false
	end
	local errors = probe.errors
	table.sort(errors)
	local sum = 0
	for i = 1, #errors do
		sum = sum + errors[i]
	end
	if #errors > 0 then
		say(string.format('accuracy over %d samples: mean %.2f, median %.2f, 95%% %.2f, worst %.2f elmos; %d not found', #errors, sum / #errors, errors[math.ceil(#errors / 2)], errors[math.ceil(#errors * 0.95)], errors[#errors], probe.missing))
	else
		say('accuracy: no samples', probe.missing)
	end
	say(string.format('seek %.2f ms on average, worst %.2f ms, %.0f kB allocated per seek, over %d seeks', probe.seekMs / math.max(1, probe.seeks), probe.worstSeek, probe.garbage / math.max(1, probe.seeks), probe.seeks))
	return true
end

-- The place with the most units around, to point the camera at.
local function busiestSpot()
	local units = Spring.GetAllUnits()
	local best, bestScore = nil, -1
	for i = 1, #units, math.max(1, math.floor(#units / 300)) do
		local x, y, z = Spring.GetUnitPosition(units[i])
		if x then
			local near, mobile = Spring.GetUnitsInCylinder(x, z, 500), 0
			for j = 1, #near do
				if mobileDef[Spring.GetUnitDefID(near[j]) or 0] then
					mobile = mobile + 1
				end
			end
			local score = math.min(#near, 60) + 2 * math.min(mobile, 30)
			if score > bestScore then
				best, bestScore = { x, y, z }, score
			end
		end
	end
	return best
end

-- The newest record of a stream that `wanted` accepts: its frame and its values.
local function newest(stream, wanted)
	local stride = history.STRIDE[stream]
	for index = history.tail, history.head, -1 do
		local chunk = history:read(index)
		local data = chunk.data[stream]
		for at = chunk.n[stream] - stride + 1, 1, -stride do
			if wanted(data, at) then
				return data[at] - history.BIAS + chunk.first, data, at
			end
		end
	end
end

-- One change of the camera: a target set first is not in the state that is read back at once.
--- @param low boolean|nil look from the side, not from above: legs and slopes show
local function look(distance, x, y, z, low)
	local state = Spring.GetCameraState()
	if x then
		state.px, state.py, state.pz = x, y, z
	end
	state.dist, state.height = distance, distance
	if state.rx then
		probe.fromAbove = probe.fromAbove or state.rx
		state.rx = low and 2.0 or probe.fromAbove
	end
	Spring.SetCameraState(state, 0)
end

local function save(name)
	local viewX, viewY, left, bottom = Spring.GetViewGeometry()
	local ok = gl.SaveImage(left, bottom, viewX, viewY, 'LuaUI/Widgets/' .. name, { alpha = false })
	say('picture', name, tostring(ok), 'units on stage', stage and stage:count() or -1, 'playhead', timeline.playhead, 'game frame', Spring.GetGameFrame())
end

local function seekTo(frame)
	local first, head = range()
	timeline.playing = false
	timeline:seek(frame, first, head)
end

-- The first unit of a list that `wanted` accepts.
local function find(list, wanted)
	for i = 1, #list do
		if wanted(list[i]) then
			return list[i]
		end
	end
end

local function lookAt(unitID, distance, low)
	local x, y, z = Spring.GetUnitPosition(unitID)
	if x then
		look(distance, x, y, z, low)
	end
end

local function nameOf(unitID)
	local def = UnitDefs[Spring.GetUnitDefID(unitID) or 0]
	return def and def.name or '?'
end

-- How often the game called the widget between the ground and the units, for the late picture of the ground.
local lateCopy = widget.DrawUnitsPostDeferred
probe.late = 0
function widget:DrawUnitsPostDeferred()
	probe.late = probe.late + 1
	return lateCopy(self)
end

-- What to do, one step per picture; each step waits for the screen to settle before the next.
local STEPS = {
	function()
		local spot = busiestSpot()
		if spot then
			look(1500, spot[1], spot[2], spot[3])
		end
		Spring.SendCommands('pause 1')
	end,
	function() save('rewind_1_live.png') enter() end,
	function() save('rewind_2_head.png') step(-20) end,
	function() save('rewind_3_back_20s.png') step(-100) end,
	function() save('rewind_3b_back_120s.png') step(-180) end,
	function()
		save('rewind_3c_back_300s.png')
		-- A shell in the air: the newest shot with a flight of half a second or more.
		local frame, data, at = newest('shot', function(d, i) return d[i + 1] >= 15 and d[i + 1] <= 200 end)
		if frame then
			local flight = data[at + 1]
			look(1300, (codec.unX(data[at + 4]) + codec.unX(data[at + 7])) / 2, codec.unY(data[at + 8]), (codec.unZ(data[at + 6]) + codec.unZ(data[at + 9])) / 2)
			seekTo(frame - flight * 0.4)
			probe.impact = frame
			say('shot: impact frame', frame, 'flight', flight, 'weapon', WeaponDefs[data[at + 2]] and WeaponDefs[data[at + 2]].name)
		else
			say('no shot with a flight in the history')
		end
	end,
	function() save('rewind_4_shot_in_flight.png') if probe.impact then seekTo(probe.impact + 4) end end,
	function()
		save('rewind_5_impact.png')
		local frame, data, at = newest('order', function() return true end)
		if frame then
			look(1500, codec.unX(data[at + 2]), codec.unY(data[at + 3]), codec.unZ(data[at + 4]))
			seekTo(frame + 20)
			say('order: frame', frame, 'kind', data[at + 1])
		else
			say('no order in the history')
		end
	end,
	function()
		save('rewind_6_order.png')
		local _, head = range()
		seekTo(head - 1800)
		timeline.playing = true
		look(5000)
	end,
	function() save('rewind_7_far_playing.png') leave() look(1500) end,
	function()
		save('rewind_8_live_again.png')
		-- A building that is planned now: the game's own preview of it, then the rewind's.
		local count, plan = 0, nil
		for _, one in pairs(plans) do
			count, plan = count + 1, plan or one
		end
		say('plans now', count)
		if plan then
			say('plan', UnitDefs[plan[5]].name, plan[1], plan[2], plan[3], 'heading', plan[4], 'team', plan[6])
			look(900, plan[1], plan[2], plan[3])
		end
	end,
	function() save('plan_1_live.png') enter() end,
	function()
		save('plan_2_rewind.png')
		leave()
		-- A unit that walks now: the game's picture of it, then the rewind's of a second and of one and a half before.
		local with, without = 0, 0
		for _, walk in pairs(poses.walk) do
			with, without = with + (walk and 1 or 0), without + (walk and 0 or 1)
		end
		say('walks: types with a walk', with, 'types without one', without, 'calls for the late ground picture', probe.late)
		local walker = find(recorder.mobile, function(id)
			local _, _, _, speed = Spring.GetUnitVelocity(id)
			return poses.walk[Spring.GetUnitDefID(id)] and speed and speed > 0.5
		end)
		if walker then
			local walk = poses.walk[Spring.GetUnitDefID(walker)]
			local state = Spring.GetCameraState()
			say('walker', nameOf(walker), 'frames kept', walk.frames, 'pieces', walk.pieces, 'elmos per cycle', walk.stride, 'camera', state.name, state.rx)
			lookAt(walker, 220, true)
		end
	end,
	function() save('walk_1_live.png') enter() end,
	function() save('walk_2_rewind.png') step(-0.2) end,
	function() save('walk_3_a_bit_back.png') step(-0.2) end,
	function()
		save('walk_4_more_back.png')
		leave()
		-- A unit that leans: on a slope, or a plane in a turn.
		local leaning, most = 0, nil
		for i = 1, #recorder.mobile do
			local id = recorder.mobile[i]
			local lean = math.abs(recorder.klx[id]) + math.abs(recorder.klz[id])
			if lean > 0.1 then
				leaning = leaning + 1
				if not most or lean > math.abs(recorder.klx[most]) + math.abs(recorder.klz[most]) then
					most = id
				end
			end
		end
		say('units that lean', leaning, 'of', #recorder.mobile)
		if most then
			say('leans most', nameOf(most), recorder.klx[most], recorder.klz[most])
			lookAt(most, 260, true)
		end
	end,
	function() save('lean_1_live.png') enter() end,
	function()
		save('lean_2_rewind.png')
		leave()
		look(1500)
		local hurt = find(recorder.all, function(id) return recorder.hp[id] < 220 and recorder.build[id] >= 254 and not plans[id] end)
		if hurt then
			say('hurt unit', nameOf(hurt), 'health of 255', recorder.hp[hurt])
			lookAt(hurt, 500)
		end
	end,
	function() save('bars_1_live.png') enter() end,
	function()
		save('bars_2_rewind.png')
		leave()
		local growing = recorder.nano[1]
		if growing then
			say('unit under construction', nameOf(growing), 'progress of 253', recorder.build[growing])
			lookAt(growing, 500)
		end
	end,
	function() save('bars_3_build_live.png') enter() end,
	function()
		save('bars_4_build_rewind.png')
		leave()
		local idle, working = 0, 0
		for i = 1, #recorder.all do
			local id = recorder.all[i]
			if factoryDef[recorder.def[id]] and not plans[id] then
				idle, working = idle + (recorder.build[id] == 254 and 1 or 0), working + (recorder.build[id] == 255 and 1 or 0)
			end
		end
		say('factories: idle', idle, 'at work', working)
		-- A factory with a long build list: a lab, not a building that only counts as a factory.
		local waiting = find(recorder.all, function(id)
			local def = recorder.def[id]
			return factoryDef[def] and recorder.build[id] == 254 and not plans[id] and #UnitDefs[def].buildOptions > 5
		end)
		if waiting then
			say('idle factory', nameOf(waiting))
			lookAt(waiting, 600)
		end
	end,
	function() save('factory_idle_1_live.png') enter() end,
	function()
		save('factory_idle_2_rewind.png')
		leave()
		-- The newest wreck that came 20 seconds ago or more and still lies there.
		local events, first = features.events, range()
		for event = features.count, 1, -1 do
			local at = (event - 1) * 12
			local frame = events[at + 1]
			if events[at + 3] == 1 and features.madeAt[events[at + 2]] == event and frame < Spring.GetGameFrame() - 600 and frame > first + 60 then
				probe.wreckFrame = frame
				say('wreck', FeatureDefs[events[at + 4]].name, 'made at frame', frame, 'up direction', events[at + 10], events[at + 11], events[at + 12])
				look(500, events[at + 5], events[at + 6], events[at + 7])
				break
			end
		end
	end,
	function()
		save('wreck_1_live.png')
		enter()
		if probe.wreckFrame then
			seekTo(probe.wreckFrame - 45)
		end
	end,
	function()
		save('wreck_2_before_it_came.png')
		if probe.wreckFrame then
			seekTo(probe.wreckFrame + 45)
		end
	end,
	function()
		save('wreck_3_after_it_came.png')
		-- The bar under the mouse: a press in the middle of the track goes to the middle of the history.
		local track = currentLayout().track
		local x, y = (track[1] + track[3]) / 2, (track[2] + track[4]) / 2
		local first, head = range()
		local above, taken = widget:IsAbove(x, y), widget:MousePress(x, y, 1)
		say('mouse: over the track', tostring(above), 'press taken', tostring(taken), 'playhead', timeline.playhead, 'middle of the history', (first + head) / 2)
		widget:MouseMove(track[1] + (track[3] - track[1]) / 4, y)
		say('mouse: dragged to a quarter', timeline.playhead, 'a quarter of the history', first + (head - first) / 4)
		widget:MouseRelease(x, y, 1)
		local play = currentLayout().play
		widget:MousePress((play[1] + play[3]) / 2, (play[2] + play[4]) / 2, 1)
		say('mouse: playing after a press on play', tostring(timeline.playing))
		say('mouse: a press beside the bar is taken', tostring(widget:MousePress(5, 5, 1)))
		local live = currentLayout().live
		widget:MousePress((live[1] + live[3]) / 2, (live[2] + live[4]) / 2, 1)
		say('mouse: rewinding after a press on live', tostring(timeline.rewinding))
	end,
}

function widget:DrawScreenPost()
	if probe.phase == 'report' then
		local ok, problem = pcall(report)
		if not ok then
			say('report failed', problem)
		end
		probe.phase = ok and 'accuracy' or 'quit'
	elseif probe.phase == 'accuracy' then
		local ok, done = pcall(accuracy)
		if not ok then
			say('accuracy failed', done)
		end
		if done or not ok then
			probe.phase, probe.step, probe.settle = PROBE.pictures and stage and 'pictures' or 'quit', 1, 0
		end
	elseif probe.phase == 'pictures' then
		-- The camera glides to a new place: a picture waits until it stands still.
		local x, y, z = Spring.GetCameraPosition()
		local dx, dy, dz = Spring.GetCameraDirection()
		local at = probe.camera or { x, y, z, dx, dy, dz }
		local moved = math.abs(x - at[1]) + math.abs(y - at[2]) + math.abs(z - at[3]) + 1000 * (math.abs(dx - at[4]) + math.abs(dy - at[5]) + math.abs(dz - at[6]))
		at[1], at[2], at[3], at[4], at[5], at[6] = x, y, z, dx, dy, dz
		probe.camera, probe.still = at, moved < 0.01 and (probe.still or 0) + 1 or 0
		probe.waited = (probe.waited or 0) + 1
		if probe.settle > 0 then
			probe.settle = probe.settle - 1
			return
		end
		if probe.still < 20 and probe.waited < 900 then
			return
		end
		probe.waited = 0
		local run = STEPS[probe.step]
		if not run then
			probe.phase = 'quit'
			return
		end
		local ok, problem = pcall(run)
		if not ok then
			say('step failed', probe.step, problem)
		end
		probe.step, probe.settle = probe.step + 1, 60
	elseif probe.phase == 'quit' then
		probe.phase = 'done'
		Spring.SendCommands('quitforce')
	end
end

-- Without graphics no screen is drawn: the report runs from the update instead.
local updateRewind = widget.Update
function widget:Update(seconds)
	updateRewind(self, seconds)
	if not stage and (probe.phase == 'report' or probe.phase == 'accuracy' or probe.phase == 'quit') then
		widget:DrawScreenPost()
	end
end
