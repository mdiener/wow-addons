-- TEMPORARY diagnostics for the next features (survival stats, leveling,
-- cooldowns). Records what this client lets addons read into CastCoachDB.probe.
-- Read-only; safe to delete together with its line in CastCoach.toc.

local ADDON, ns = ...
local isSecret = ns.isSecret
local DM = C_DamageMeter

local function dump(v, depth)
	depth = depth or 0
	if isSecret(v) then return "<secret>" end
	local t = type(v)
	if t == "table" then
		if depth > 6 then return "{...}" end
		local out, n = {}, 0
		local ok = pcall(function()
			for k, val in pairs(v) do
				n = n + 1
				if n > 30 then out["~truncated"] = true break end
				out[isSecret(k) and ("<secretkey" .. n .. ">") or tostring(k)] = dump(val, depth + 1)
			end
		end)
		return ok and out or "<not iterable>"
	elseif t == "function" or t == "userdata" or t == "thread" then
		return "<" .. t .. ">"
	end
	return v
end

local function call(fn, ...)
	if type(fn) ~= "function" then return "missing" end
	local res = { pcall(fn, ...) }
	return { ok = res[1], result = dump({ select(2, unpack(res)) }) }
end

local function keysOf(tbl)
	local list = {}
	if type(tbl) == "table" then
		for k in pairs(tbl) do list[#list + 1] = tostring(k) end
		table.sort(list)
	end
	return list
end

local function P()
	local DB = ns.DB
	DB.probe = DB.probe or { solo = {}, dungeon = {}, xp = {}, xpChat = {}, cooldowns = {}, auras = {}, events = { xpUpdate = 0 } }
	DB.probe.mana = DB.probe.mana or {}
	return DB.probe
end

local function push(list, item, cap)
	list[#list + 1] = item
	while #list > cap do table.remove(list, 1) end
end

-- ------------------------------------------------ survival meter types
local function meterTypes()
	local T = Enum.DamageMeterType or {}
	return {
		DamageTaken = T.DamageTaken or 7,
		AvoidableDamageTaken = T.AvoidableDamageTaken or 8,
		Deaths = T.Deaths or 9,
		Interrupts = T.Interrupts or 5,
		Dispels = T.Dispels or 6,
		EnemyDamageTaken = T.EnemyDamageTaken or 10,
	}
end

local function onFight(fight, sessionIDs)
	if not DM or not sessionIDs or #sessionIDs == 0 then return end
	local sid = sessionIDs[#sessionIDs]
	local me = UnitGUID("player")
	local snap = { fight = fight.name, ctx = fight.ctx, sessionID = sid, group = IsInGroup() }
	for name, tval in pairs(meterTypes()) do
		snap[name] = {
			everyone = call(DM.GetCombatSessionFromID, sid, tval),
			me = call(DM.GetCombatSessionSourceFromID, sid, tval, me),
		}
	end
	-- death recap, if the meter hands out recap IDs
	snap.deathRecapAPI = C_DeathRecap and keysOf(C_DeathRecap) or false
	local deaths = snap.Deaths and snap.Deaths.everyone
	if C_DeathRecap and type(deaths) == "table" and deaths.ok then
		local ok, session = pcall(DM.GetCombatSessionFromID, sid, meterTypes().Deaths)
		if ok and type(session) == "table" then
			snap.recaps = {}
			for _, src in pairs(session.combatSources or {}) do
				local rid = type(src) == "table" and src.deathRecapID
				if rid and not isSecret(rid) and rid ~= 0 then
					snap.recaps[tostring(rid)] = {
						events = call(C_DeathRecap.GetRecapEvents, rid),
						maxHealth = call(C_DeathRecap.GetRecapMaxHealth, rid),
					}
				end
			end
		end
	end
	push(fight.ctx == "dungeon" and P().dungeon or P().solo, snap, 5)
end
table.insert(ns.fightListeners, onFight)

-- ------------------------------------------------ XP
local function xpSample(label)
	push(P().xp, {
		label = label,
		inCombat = InCombatLockdown(),
		level = call(UnitLevel, "player"),
		xp = call(UnitXP, "player"),
		xpMax = call(UnitXPMax, "player"),
		rested = call(GetXPExhaustion),
		deadOrGhost = call(UnitIsDeadOrGhost, "player"),
		time = time(),
	}, 12)
end

-- ------------------------------------------------ cooldowns
local seenSpells, cdCount = {}, 0
local function cooldownSample(spellID, label)
	local entry = {
		label = label,
		spellID = spellID,
		name = ns.spellName(spellID),
		inCombat = InCombatLockdown(),
		baseCooldown = call(GetSpellBaseCooldown, spellID),
		spellCooldown = call(C_Spell and C_Spell.GetSpellCooldown, spellID),
		secrecy = call(C_Secrets and C_Secrets.GetSpellCooldownSecrecy, spellID),
	}
	push(P().cooldowns, entry, 40)
end

-- ------------------------------------------------ auras (drinking/eating detection)
local function auraSample(label)
	local list = {}
	if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
		for i = 1, 20 do
			local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
			if not ok then list[i] = "error" break end
			if not aura then break end
			list[i] = { name = dump(aura.name), spellId = dump(aura.spellId), duration = dump(aura.duration), expirationTime = dump(aura.expirationTime) }
		end
	end
	push(P().auras, { label = label, inCombat = InCombatLockdown(), auras = list }, 8)
end

-- ------------------------------------------------ mana & regen
-- Current mana is known to be secret; is max mana, the regen rate or Spirit?
local MANA = (Enum.PowerType and Enum.PowerType.Mana) or 0
local function manaSample(label)
	local S = C_Secrets or {}
	push(P().mana, {
		label = label,
		inCombat = InCombatLockdown(),
		time = GetTime(),
		power = call(UnitPower, "player", MANA),
		powerMax = call(UnitPowerMax, "player", MANA),
		powerMaxDefault = call(UnitPowerMax, "player"),
		manaRegen = call(GetManaRegen),                      -- base (not casting), while casting
		powerRegen = call(GetPowerRegen),                    -- inactive, active
		powerRegenMana = call(GetPowerRegenForPowerType, MANA),
		spirit = call(UnitStat, "player", 5),                -- base, effective, plus, minus
		intellect = call(UnitStat, "player", 4),
		secretPower = call(S.ShouldUnitPowerBeSecret, "player"),
		secretPowerMax = call(S.ShouldUnitPowerMaxBeSecret, "player"),
		secretStats = call(S.ShouldUnitStatsBeSecret, "player"),
	}, 16)
end

-- ------------------------------------------------ events
local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("PLAYER_REGEN_DISABLED")
f:RegisterEvent("PLAYER_REGEN_ENABLED")
f:RegisterEvent("PLAYER_XP_UPDATE")
f:RegisterEvent("CHAT_MSG_COMBAT_XP_GAIN")
f:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
f:SetScript("OnEvent", function(self, event, ...)
	if not ns.DB then return end
	if event == "PLAYER_LOGIN" then
		P().api = {
			C_DeathRecap = C_DeathRecap and keysOf(C_DeathRecap) or false,
			GetSpellBaseCooldown = GetSpellBaseCooldown ~= nil,
			GetXPExhaustion = GetXPExhaustion ~= nil,
		}
		xpSample("login")
		C_Timer.After(2, function() manaSample("login") end)
	elseif event == "PLAYER_REGEN_DISABLED" then
		C_Timer.After(0.5, function() xpSample("in combat") end)
		C_Timer.After(0.5, function() manaSample("in combat") end)
		self.castSampled = false
		self.cdInCombat = {}
	elseif event == "PLAYER_REGEN_ENABLED" then
		C_Timer.After(1, function()
			xpSample("after combat")
			manaSample("1s after combat")
			for id in pairs(self.cdInCombat or {}) do cooldownSample(id, "after combat") end
		end)
		C_Timer.After(8, function() manaSample("8s after combat (five-second rule over)") end)
		C_Timer.After(20, function() if not InCombatLockdown() then manaSample("20s after combat (Spirit Tap over)") end end)
	elseif event == "PLAYER_XP_UPDATE" then
		P().events.xpUpdate = P().events.xpUpdate + 1
	elseif event == "CHAT_MSG_COMBAT_XP_GAIN" then
		push(P().xpChat, dump({ ... }), 5)
	elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
		local _, _, spellID = ...
		if not spellID or isSecret(spellID) then return end
		if not seenSpells[spellID] and cdCount < 15 then
			seenSpells[spellID] = true
			cdCount = cdCount + 1
			cooldownSample(spellID, "right after cast")
			if InCombatLockdown() and self.cdInCombat then self.cdInCombat[spellID] = true end
		end
		if InCombatLockdown() and not self.castSampled then
			self.castSampled = true
			C_Timer.After(0.2, function() manaSample("in combat, right after a cast") end)
		end
		local name = ns.spellName(spellID)
		if name == "Drink" or name == "Food" or name:find("Drink") then
			C_Timer.After(1, function() auraSample("1s after " .. name) end)
			C_Timer.After(3, function() manaSample("drinking") end)
		end
	end
end)
