-- CastCoach forms: for classes whose spells depend on a form or stance
-- (druid forms, warrior stances, Shadowform), record how long each fight was
-- spent in each form, so every tab can be filtered to one form. A fight
-- belongs to a form when at least 80% of it was spent in that form; fights
-- with a lot of shifting only show under "All forms".
--
-- Your form is read with GetShapeshiftFormID / GetShapeshiftForm. If those
-- turn out to be hidden in combat on Forever, the last value read out of
-- combat carries on, updated by your own form spell casts (always readable).

local ADDON, ns = ...
local isSecret = ns.isSecret

local FORM_CLASSES = { DRUID = true, WARRIOR = true, PRIEST = true }
local DOMINANT = 0.8
local NO_FORM = 0

-- Names for form IDs, used until the stance bar gives us the real name.
local DEFAULT_NAMES = {
	[0] = "No form", [1] = "Cat Form", [2] = "Tree of Life", [3] = "Travel Form", [4] = "Aquatic Form",
	[5] = "Bear Form", [8] = "Dire Bear Form", [17] = "Battle Stance", [18] = "Defensive Stance",
	[19] = "Berserker Stance", [28] = "Shadowform", [31] = "Moonkin Form",
}

local current          -- form ID right now (0 = none), nil if unknown
local since            -- GetTime() when that form started counting
local fightBucket      -- the pending bucket while in combat

local function names()
	ns.DB.formNames = ns.DB.formNames or {}
	return ns.DB.formNames
end

function ns.FormName(key)
	if key == NO_FORM and ns.class == "DRUID" then return "Caster form" end
	return names()[key] or DEFAULT_NAMES[key] or ("Form " .. tostring(key))
end

-- Read the current form. Returns the form ID (0 = none), or nil if hidden.
local function readForm()
	if GetShapeshiftFormID then
		local ok, id = pcall(GetShapeshiftFormID)
		if ok and not isSecret(id) then
			id = type(id) == "number" and id or NO_FORM
			-- remember the real (localized) name from the stance bar
			if id ~= NO_FORM and GetShapeshiftForm and GetShapeshiftFormInfo then
				local ok2, index = pcall(GetShapeshiftForm)
				if ok2 and not isSecret(index) and type(index) == "number" and index > 0 then
					local ok3, _, _, _, spellID = pcall(GetShapeshiftFormInfo, index)
					if ok3 and not isSecret(spellID) and type(spellID) == "number" then
						names()[id] = ns.spellName(spellID)
						names()["spell" .. spellID] = id
					end
				end
			end
			return id
		end
	end
	return nil
end

local function addTime(now)
	if fightBucket and current and since and now > since then
		fightBucket.formTime = fightBucket.formTime or {}
		fightBucket.formTime[current] = (fightBucket.formTime[current] or 0) + (now - since)
	end
	since = now
end

local function setForm(id)
	if id == nil or id == current then return end
	addTime(GetTime())
	current = id
end

-- ------------------------------------------------------------ hooks
table.insert(ns.combatStartListeners, function(bucket)
	if not FORM_CLASSES[ns.class] then return end
	setForm(readForm())
	fightBucket, since = bucket, GetTime()
end)

table.insert(ns.combatStopListeners, function()
	if not fightBucket then return end
	addTime(GetTime())
	fightBucket = nil
end)

-- your own cast of a form/stance spell is readable even if the form isn't
table.insert(ns.castListeners, function(c)
	if not FORM_CLASSES[ns.class] then return end
	local id = readForm()
	if id == nil then id = names()["spell" .. tostring(c.id)] end
	setForm(id)
end)

table.insert(ns.mergers, function(dst, src)
	if not src.formTime then return end
	dst.formTime = dst.formTime or {}
	for k, v in pairs(src.formTime) do dst.formTime[k] = (dst.formTime[k] or 0) + v end
end)

-- The form a fight belongs to: the one it spent at least 80% in, else nil.
function ns.FightForm(f)
	local t = f.formTime
	if not t then return nil end
	local total, best, bestTime = 0, nil, 0
	for k, v in pairs(t) do
		total = total + v
		if v > bestTime then best, bestTime = k, v end
	end
	if total > 0 and bestTime / total >= DOMINANT then return best end
	return nil
end

-- Forms you've fought in (most combat time first), or nil if the filter
-- isn't useful for this character (fewer than two forms seen).
function ns.FormChoices()
	if not FORM_CLASSES[ns.class] then return nil end
	local time = {}
	for _, f in ipairs(ns.DB.fights) do
		local key = ns.FightForm(f)
		if key ~= nil then time[key] = (time[key] or 0) + (f.time or 0) end
	end
	local list = {}
	for key, secs in pairs(time) do list[#list + 1] = { key = key, secs = secs } end
	if #list < 2 then return nil end
	table.sort(list, function(a, b) return a.secs > b.secs end)
	return list
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("UPDATE_SHAPESHIFT_FORM")
ev:SetScript("OnEvent", function()
	if not ns.DB or not FORM_CLASSES[ns.class] then return end
	setForm(readForm())
end)
