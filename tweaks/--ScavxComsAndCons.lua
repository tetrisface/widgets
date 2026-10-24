--ScavxComsAndCons
-- Commanders inherit XP and can build every scavx unit the Epic Construction Turret builds
-- Commander and constructor wrecks are non-reclaimable
-- Author: tetrisface
-- Append after the scavx tweakdefs: it reads the turret's final build list.

do
	local xpTypes = 'TURRET MOBILEBUILT'
	local xpRateMultiplier = 0.8
	local creationXpMultiplier = 0.2

	-- keeps types a commander already has, e.g. Legion's DRONE BOTCANNON
	local function withTypes(current, types)
		local result = current or ''
		for t in types:gmatch('%S+') do
			if not result:find(t, 1, true) then
				result = result == '' and t or (result .. ' ' .. t)
			end
		end
		return result
	end

	-- scavx units are tweak clones named through i18n customparams, which vanilla units lack
	local epicOptions = {}
	local turret = UnitDefs.t3builder
	for _, name in ipairs(turret and turret.buildoptions or {}) do
		local def = UnitDefs[name]
		if def and def.customparams and def.customparams.i18n_en_humanname then
			epicOptions[#epicOptions + 1] = name
		end
	end

	for _, def in pairs(UnitDefs) do
		local cp = def.customparams
		if cp and cp.iscommander then
			cp.inheritxpratemultiplier = xpRateMultiplier
			cp.inheritcreationxpmultiplier = creationXpMultiplier
			cp.parentsinheritxp = withTypes(cp.parentsinheritxp, xpTypes)
			cp.childreninheritxp = withTypes(cp.childreninheritxp, xpTypes)

			-- build lists can have holes (corcomlvl2 skips index 19), so append after the highest index
			def.buildoptions = def.buildoptions or {}
			local has, last = {}, 0
			for i, name in pairs(def.buildoptions) do
				has[name] = true
				if type(i) == 'number' and i > last then
					last = i
				end
			end
			for _, name in ipairs(epicOptions) do
				if not has[name] then
					last = last + 1
					def.buildoptions[last] = name
				end
			end
		end
	end

	-- con and com wrecks: the engine never checks reclaimable on resurrect, so only reclaim is blocked.
	-- Builders can no longer clear them either, so they block building until destroyed.
	for _, def in pairs(UnitDefs) do
		local isCon = def.builder and (tonumber(def.speed) or 0) > 0 and next(def.buildoptions or {}) ~= nil
		local isCom = def.customparams and def.customparams.iscommander
		if (isCon or isCom) and def.featuredefs then
			for _, feature in pairs(def.featuredefs) do
				feature.reclaimable = false
			end
		end
	end
end
