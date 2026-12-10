-- CastCoach leveling: XP per hour, time to level, kills, and where your time
-- goes (fighting, drinking/eating, everything else) for the current session.
--
-- Verified on Forever: UnitXP/UnitXPMax are readable even in combat, kill XP
-- chat lines are readable, and your own buffs (Drink/Food) are readable out
-- of combat.

local ADDON, ns = ...
local isSecret = ns.isSecret

local IDLE_CAP = 300 -- a gap longer than this between actions (AFK) counts as 5 minutes
local MAX_DRINK = 30 -- one drink/food lasts at most this long

-- per-session leveling stats live on the session, so "New session" resets them
local function L()
	local s = ns.DB.session
	s.lvl = s.lvl or { xp = 0, mobXP = 0, kills = 0, active = 0, drink = 0, drinks = 0, fights = 0, combat = 0, mana = 0 }
	return s.lvl
end

-- active time spent on the current level, across sessions
local function progress()
	if not ns.DB.levelProgress then
		ns.DB.levelProgress = { level = UnitLevel("player"), active = 0 }
	end
	return ns.DB.levelProgress
end

local lastActivity
local function activity()
	local now = time()
	if lastActivity then
		local gap = math.min(now - lastActivity, IDLE_CAP)
		if gap > 0 then
			L().active = L().active + gap
			progress().active = progress().active + gap
		end
	end
	lastActivity = now
end

-- ------------------------------------------------------------ XP
local lastXP, lastMax, lastLevel

local function readXP()
	local ok1, xp = pcall(UnitXP, "player")
	local ok2, max = pcall(UnitXPMax, "player")
	local level = UnitLevel("player")
	if not ok1 or not ok2 or isSecret(xp) or isSecret(max) or isSecret(level) then return nil end
	if type(xp) ~= "number" or type(max) ~= "number" then return nil end
	return xp, max, level
end

local function levelUp(old, new)
	local p = progress()
	ns.DB.levels = ns.DB.levels or {}
	if p.level == old then
		ns.DB.levels[old] = { active = p.active, done = time() }
		ns.Print(("Level %d took %s of active play."):format(old, ns.fmtTime(p.active)))
	end
	ns.DB.levelProgress = { level = new, active = 0 }
end

local function onXPUpdate()
	local xp, max, level = readXP()
	if not xp then return end
	if lastXP then
		local gained = 0
		if level > lastLevel then
			gained = (lastMax - lastXP) + xp
			levelUp(lastLevel, level)
		elseif xp > lastXP then
			gained = xp - lastXP
		end
		if gained > 0 then
			L().xp = L().xp + gained
			activity()
		end
	end
	lastXP, lastMax, lastLevel = xp, max, level
	ns.RefreshUI() -- quest XP arrives outside fights too
end

local function onXPChat(msg)
	if isSecret(msg) or type(msg) ~= "string" then return end
	-- "Pridewing Wyvern dies, you gain 109 experience." (quest XP has no "dies")
	if msg:find(" dies") then
		local l = L()
		l.kills = l.kills + 1
		l.mobXP = l.mobXP + (tonumber(msg:match("(%d+) experience")) or 0)
	end
end

-- ------------------------------------------------------------ drinking / eating
local drinkingSince

local function isDrinkName(name)
	return type(name) == "string" and (name:find("Drink") or name:find("Food") or name:find("Refreshment")) ~= nil
end

local function hasDrinkAura()
	if not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return false end
	for i = 1, 40 do
		local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
		if not ok then return true end -- can't tell; keep counting until combat or the cap
		if not aura then return false end
		if isSecret(aura.name) then return true end
		if isDrinkName(aura.name) then return true end
	end
	return false
end

local function stopDrinking()
	if drinkingSince then
		L().drink = L().drink + math.min(GetTime() - drinkingSince, MAX_DRINK)
		drinkingSince = nil
	end
end

-- ------------------------------------------------------------ hooks
table.insert(ns.castListeners, function(c, bucket)
	activity()
	if not bucket and isDrinkName(c.name) then
		stopDrinking()
		drinkingSince = GetTime()
		L().drinks = L().drinks + 1
	end
end)

table.insert(ns.combatStartListeners, function()
	stopDrinking()
	activity()
end)

table.insert(ns.fightListeners, function(fight)
	local l = L()
	l.fights = l.fights + 1
	l.combat = l.combat + (fight.time or 0)
	for _, s in pairs(fight.spells) do
		-- mana only (older fights stored mana without a resource type)
		if s.pt == 0 or (s.pt == nil and (s.m or 0) > 0) then l.mana = l.mana + (s.m or 0) end
	end
	activity()
end)

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("PLAYER_XP_UPDATE")
f:RegisterEvent("CHAT_MSG_COMBAT_XP_GAIN")
f:RegisterUnitEvent("UNIT_AURA", "player")
f:SetScript("OnEvent", function(self, event, ...)
	if not ns.DB then return end
	if event == "PLAYER_LOGIN" then
		lastXP, lastMax, lastLevel = readXP()
		lastActivity = time()
		progress()
	elseif event == "PLAYER_XP_UPDATE" then
		onXPUpdate()
	elseif event == "CHAT_MSG_COMBAT_XP_GAIN" then
		onXPChat(...)
	elseif event == "UNIT_AURA" then
		if drinkingSince and not InCombatLockdown() and not hasDrinkAura() then stopDrinking() end
	end
end)

-- ------------------------------------------------------------ view
local function pct(x, of) return of > 0 and ("%d%%"):format(math.floor(x / of * 100 + 0.5)) or "-" end

-- Returns rows ({ name, value }), a summary string and tips.
function ns.LevelingView()
	local l = L()
	local xp, max, level = readXP()
	local rows = {}
	local function add(label, value) rows[#rows + 1] = { name = label, value = value } end

	local xph = (l.active >= 120 and l.xp > 0) and l.xp / (l.active / 3600) or nil
	local toGo = (xp and max and max > 0) and (max - xp) or nil

	add(("Level %s progress"):format(level or "?"), toGo and ("%d%%  (%s XP to go)"):format(math.floor(xp / max * 100), ns.fmt(toGo)) or "-")
	add("XP this session", ns.fmt(l.xp))
	add("XP per hour", xph and ns.fmt(xph) or "-")
	add("Time to level", (xph and toGo) and ns.fmtTime(toGo / xph * 3600) or "-")
	add("Kills", l.kills > 0 and ("%d  (%s XP each)"):format(l.kills, ns.fmt(l.mobXP / l.kills)) or "0")
	add("Quest & other XP", ns.fmt(math.max(0, l.xp - l.mobXP)))
	add("Active time", ns.fmtTime(l.active))
	add("In combat", ("%s  (%s)"):format(pct(l.combat, l.active), ns.fmtTime(l.combat)))
	add("Drinking / eating", ("%s  (%d time%s)"):format(pct(l.drink, l.active), l.drinks, l.drinks == 1 and "" or "s"))
	add("Everything else", pct(math.max(0, l.active - l.combat - l.drink), l.active) .. "  (travel, looting, quests)")
	add("Mana per kill (est.)", (l.kills > 0 and l.mana > 0) and ns.fmt(l.mana / l.kills) or "-")
	add("Fights per drink", l.drinks > 0 and ns.fmt1(l.fights / l.drinks) or "-")

	local extra = {}
	local prev = level and ns.DB.levels and ns.DB.levels[level - 1]
	if prev then extra[#extra + 1] = ("level %d took %s"):format(level - 1, ns.fmtTime(prev.active)) end
	local ok, rested = pcall(GetXPExhaustion)
	if ok and not isSecret(rested) and type(rested) == "number" and rested > 0 then
		extra[#extra + 1] = "rested XP: " .. ns.fmt(rested)
	end
	local summary = "Leveling · this session" .. (#extra > 0 and ("\n" .. table.concat(extra, " · ")) or "")

	local tips = {}
	if l.active < 300 then
		tips[#tips + 1] = "Leveling numbers settle after a few minutes of play this session."
	else
		local drinkShare = l.drink / l.active
		local otherShare = math.max(0, l.active - l.combat - l.drink) / l.active
		if drinkShare >= 0.25 then
			tips[#tips + 1] = ("You spent %d%% of your time drinking or eating. Spells with more damage per mana (Damage tab) or more wand use mean fewer stops."):format(math.floor(drinkShare * 100 + 0.5))
		end
		if otherShare >= 0.5 then
			tips[#tips + 1] = "Over half your time went to travel, looting or questing between fights. Pulling the next mob sooner is often the quickest XP-per-hour gain."
		end
		if xph and toGo and level then
			tips[#tips + 1] = ("At this pace you reach level %d in about %s of play."):format(level + 1, ns.fmtTime(toGo / xph * 3600))
		end
	end
	tips[#tips + 1] = "|cff888888Leveling always covers this session. 'New session' starts a fresh count; time away (5+ minutes idle) isn't counted.|r"
	return rows, summary, tips
end
