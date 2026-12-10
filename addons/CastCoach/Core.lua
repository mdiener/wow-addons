-- CastCoach core: collects per-fight stats and turns them into rows and tips.
--
-- Data sources on WoW Forever (verified with CastCoachProbe):
--   * The combat log is closed to addons, and health/mana/damage amounts are
--     "secret" values that addon code can't read.
--   * Your own casts (UNIT_SPELLCAST_SUCCEEDED spell IDs) ARE readable.
--   * Blizzard's built-in damage meter (C_DamageMeter) keeps one session per
--     fight. Its per-spell totals are secret during combat but readable after.
-- So: count casts live, then read the meter's per-spell totals once combat ends.

local ADDON, ns = ...

local PREFIX = "|cff66ccffCastCoach|r"
function ns.Print(...) print(PREFIX, ...) end

local function isSecret(v) return issecretvalue ~= nil and issecretvalue(v) or false end
ns.isSecret = isSecret

local DM = C_DamageMeter
local METER_DAMAGE = Enum.DamageMeterType and Enum.DamageMeterType.DamageDone or 0
-- HealingDone already includes shield absorbs (the meter stores them as
-- "HealingAndAbsorbs"), so pure healing = HealingDone - Absorbs, per spell.
local METER_HEALING = Enum.DamageMeterType and Enum.DamageMeterType.HealingDone or 2
local METER_ABSORBS = Enum.DamageMeterType and Enum.DamageMeterType.Absorbs or 4

local MAX_FIGHTS = 1500         -- fight history kept for "last fight" and "session" views
local PRE_PULL_WINDOW = 3       -- casts this many seconds before combat count toward the fight
local SESSION_IDLE_GAP = 3600   -- a fight this long after the previous one starts a new session
local LEFT_INSTANCE_GAP = 300   -- a non-dungeon fight this long after the last dungeon fight ends the run
local REENTER_GAP = 1800        -- re-entering the same dungeon after this long counts as a new run
local GCD = 1.5

-- ------------------------------------------------------------ class knowledge
-- Main resource per class (Enum.PowerType values); anything not listed uses mana.
local CLASS_POWER = { WARRIOR = 1, ROGUE = 3 }
local POWER_NAMES = { [0] = "mana", [1] = "rage", [2] = "focus", [3] = "energy" }
ns.POWER_NAMES = POWER_NAMES
-- Auto-repeat attacks (Auto Shot, wand Shoot, bow/gun Shoot, Throw, Auto Attack).
-- Their damage counts, but they aren't abilities you choose to press, so they're
-- left out of "active time" and the most-cast tip.
local AUTO_ATTACK_IDS = { 75, 5019, 3018, 2764, 6603 }
local AUTO_ATTACK = {}      -- [spellID] = true
local AUTO_ATTACK_NAME = {} -- [localized name] = true, filled at login

function ns.MainPower()
	return CLASS_POWER[ns.class] or 0
end

local DB
local playerGUID
local lastSeenSession = 0
local fightContext, fightZone

-- ------------------------------------------------------------ formatting
function ns.fmt(n)
	n = n or 0
	if n >= 1e6 then return ("%.2fM"):format(n / 1e6) end
	if n >= 1e4 then return ("%.1fk"):format(n / 1e3) end
	return tostring(math.floor(n + 0.5))
end

function ns.fmt1(n)
	if n >= 100 then return tostring(math.floor(n + 0.5)) end
	return ("%.1f"):format(n)
end

function ns.fmtTime(s)
	s = math.floor((s or 0) + 0.5)
	if s >= 3600 then return ("%dh %dm"):format(s / 3600, (s % 3600) / 60) end
	if s >= 60 then return ("%dm %ds"):format(s / 60, s % 60) end
	return ("%ds"):format(s)
end

-- ------------------------------------------------------------ spell info
local function spellName(id)
	local name
	if C_Spell and C_Spell.GetSpellName then
		name = C_Spell.GetSpellName(id)
	elseif GetSpellInfo then
		name = GetSpellInfo(id)
	end
	if not name or isSecret(name) then return "Spell " .. tostring(id) end
	return name
end
ns.spellName = spellName

function ns.spellIcon(id)
	local icon
	if C_Spell and C_Spell.GetSpellTexture then
		icon = C_Spell.GetSpellTexture(id)
	elseif GetSpellTexture then
		icon = GetSpellTexture(id)
	end
	if isSecret(icon) then return nil end
	return icon
end

-- Listed cost of a spell in whatever resource it uses (mana, rage, energy...).
-- Returns cost, powerType. Free spells return 0, nil; unknown returns nil, nil.
local function spellCost(id)
	local fn = (C_Spell and C_Spell.GetSpellPowerCost) or GetSpellPowerCost
	if not fn then return nil end
	local ok, cost, powerType = pcall(function()
		local costs = fn(id)
		if type(costs) ~= "table" or isSecret(costs) then return nil end
		for _, c in ipairs(costs) do
			if type(c) == "table" and not isSecret(c.type) and not isSecret(c.cost)
				and type(c.cost) == "number" and c.cost > 0 then
				return c.cost, c.type
			end
		end
		return 0, nil
	end)
	if not ok then return nil end
	return cost, powerType
end
ns.SpellCost = spellCost

-- Time a cast occupies you: its cast time, but at least one global cooldown.
local function busySeconds(id)
	local secs = 0
	if C_Spell and C_Spell.GetSpellInfo then
		local ok, info = pcall(C_Spell.GetSpellInfo, id)
		if ok and type(info) == "table" and not isSecret(info.castTime) and type(info.castTime) == "number" then
			secs = info.castTime / 1000
		end
	end
	return math.max(secs, GCD)
end

-- ------------------------------------------------------------ buckets
-- A bucket holds stats for one fight or an aggregate of many.
-- spells[name] = { id, c = casts, m = resource spent, pt = resource type,
--                  mu = casts with unknown cost, h = healing incl. absorbs,
--                  a = absorbs, d = damage, auto = auto attack, pet = done by pet }
local function newBucket() return { time = 0, busy = 0, fights = 0, spells = {} } end
ns.newBucket = newBucket

local function spellEntry(bucket, name, id)
	local s = bucket.spells[name]
	if not s then
		s = { id = id, c = 0, m = 0, mu = 0, h = 0, a = 0, d = 0 }
		bucket.spells[name] = s
	end
	return s
end

-- Split a spell's meter healing into pure heal + absorb. The meter's healing
-- number already contains the absorbs; clamp in case a spell ever reports
-- absorbs outside it.
local function healParts(s)
	local absorb = s.a or 0
	local heal = math.max(0, s.h - absorb)
	return heal, absorb, heal + absorb
end

-- Extension points for the feature files (Survival, Cooldowns, Leveling, Runs):
ns.fightListeners = {}       -- fn(fight, sessionIDs): a fight was stored
ns.castListeners = {}        -- fn(cast, bucket): you cast something; bucket = current fight's bucket, nil out of combat
ns.combatStartListeners = {} -- fn(bucket): combat started
ns.combatStopListeners = {}  -- fn(bucket): combat ended (before the meter is read)
ns.mergers = {}              -- fn(dst, src): merge a feature's extra bucket fields
ns.extraReaders = {}         -- { read = fn(sessionID) -> data | false (still secret), apply = fn(fight, data) }

local function notify(list, ...)
	for _, fn in ipairs(list) do
		local ok, err = pcall(fn, ...)
		if not ok then ns.Print("|cffff5555internal error:|r " .. tostring(err)) end
	end
end
ns.notify = notify

-- Per-rank stats inside a merged spell entry: ranks[id] = { c, m, mu, d, h, a }.
-- A stored fight's entry is one rank (its id); merged buckets carry ranks.
-- Totals saved before ranks were tracked simply have none for those fights.
local RANK_FIELDS = { "c", "m", "mu", "d", "h", "a" }
local function addRanks(d, s)
	local function add(id, from)
		if not id then return end
		d.ranks = d.ranks or {}
		local r = d.ranks[id]
		if not r then r = {}; d.ranks[id] = r end
		for _, k in ipairs(RANK_FIELDS) do r[k] = (r[k] or 0) + (from[k] or 0) end
	end
	if s.ranks then
		for id, r in pairs(s.ranks) do add(id, r) end
	elseif s.id and not s.auto and not s.pet then
		add(s.id, s)
	end
end

-- withRanks: src is a stored fight or a merged bucket (keep per-rank stats);
-- not for the cast tracker's pending bucket, whose casts aren't a whole fight.
local function mergeInto(dst, src, withRanks)
	dst.time = dst.time + (src.time or 0)
	dst.busy = dst.busy + (src.busy or 0)
	dst.fights = dst.fights + (src.fights or 0)
	for name, s in pairs(src.spells) do
		local d = spellEntry(dst, name, s.id)
		if withRanks then addRanks(d, s) end
		d.c = d.c + (s.c or 0)
		d.m = d.m + (s.m or 0)
		d.mu = d.mu + (s.mu or 0)
		d.h = d.h + (s.h or 0)
		d.a = d.a + (s.a or 0)
		d.d = d.d + (s.d or 0)
		d.pt = d.pt or s.pt
		d.auto = d.auto or s.auto
		d.pet = d.pet or s.pet
	end
	for _, fn in ipairs(ns.mergers) do fn(dst, src) end
end
ns.MergeInto = mergeInto

-- ------------------------------------------------------------ context & sessions
local function currentContext()
	local inInstance, instanceType = IsInInstance()
	if inInstance and (instanceType == "party" or instanceType == "raid") then return "dungeon" end
	if IsInGroup() then return "group" end
	return "solo"
end

local function currentInstanceName()
	local inInstance, instanceType = IsInInstance()
	if inInstance and (instanceType == "party" or instanceType == "raid") then
		return (GetInstanceInfo())
	end
end

local function startSession(instance)
	-- A dungeon session that's being replaced is a finished run: save its report.
	if DB.session and DB.session.instance and ns.FinalizeRun then
		ns.FinalizeRun(DB.session, false)
	end
	DB.session = { start = time(), last = time(), instance = instance }
end

function ns.NewSession()
	startSession(currentInstanceName())
	ns.Print("Started a new session.")
	ns.RefreshUI()
end

local function isGhost()
	local ok, dead = pcall(UnitIsDeadOrGhost, "player")
	return ok and not isSecret(dead) and dead or false
end

local function onEnteringWorld()
	local instance = currentInstanceName()
	local s = DB.session
	if instance and (instance ~= s.instance or time() - s.last > REENTER_GAP) then
		startSession(instance)
	elseif instance and instance == s.instance then
		s.reported = nil -- back in the same run (e.g. after a ghost run); report again on the way out
	elseif not instance and s.instance and not s.reported and not isGhost() then
		-- Walked out of a dungeon alive: show the run report. The session stays
		-- open, so coming back in soon continues the same run.
		s.reported = true
		if ns.FinalizeRun then ns.FinalizeRun(s, true) end
	end
end

-- ------------------------------------------------------------ cast tracking
local pending = newBucket() -- casts since the last processed meter session
local preCombat = {}        -- recent out-of-combat casts, so a pull cast counts
local fightPets = {}        -- GUIDs of pets you had out during the pending fight(s)
local fightPetNames = {}    -- their names: the meter tags your pet's attacks with it

local function addCast(bucket, c)
	local s = spellEntry(bucket, c.name, c.id)
	s.c = s.c + 1
	if c.cost then
		s.m = s.m + c.cost
		s.pt = s.pt or c.pt
	else
		s.mu = s.mu + 1
	end
	if AUTO_ATTACK[c.id] or AUTO_ATTACK_NAME[c.name] then
		s.auto = true
	else
		bucket.busy = bucket.busy + c.busy
	end
end

-- Some channels (Penance) report a "cast succeeded" for every bolt, with
-- the same spell ID. Only the first one in a channel is a cast.
local channel    -- { id, counted, ended } for the channel in progress (or just ended)
local recentCast -- { id, t } the last counted cast

local function onChannelStart(spellID)
	if not spellID or isSecret(spellID) then return end
	local now = GetTime()
	channel = { id = spellID, counted = recentCast ~= nil and recentCast.id == spellID and now - recentCast.t < 0.5 }
end

local function onChannelStop(spellID)
	if channel and channel.id == spellID then channel.ended = GetTime() end
end

local function isChannelTick(spellID)
	if not channel or channel.id ~= spellID then return false end
	if channel.ended and GetTime() - channel.ended > 0.3 then channel = nil return false end
	if channel.counted then return true end
	channel.counted = true
	return false
end

local function onCast(spellID)
	if not spellID or isSecret(spellID) then return end
	if isChannelTick(spellID) then return end
	recentCast = { id = spellID, t = GetTime() }
	local cost, pt = spellCost(spellID)
	local c = { t = GetTime(), name = spellName(spellID), id = spellID, cost = cost, pt = pt, busy = busySeconds(spellID) }
	local inCombat = InCombatLockdown()
	if inCombat then
		addCast(pending, c)
	else
		preCombat[#preCombat + 1] = c
		if #preCombat > 6 then table.remove(preCombat, 1) end
	end
	notify(ns.castListeners, c, inCombat and pending or nil)
end

local function notePet()
	local guid = UnitGUID("pet")
	if guid and not isSecret(guid) then fightPets[guid] = true end
	local name = UnitName("pet")
	if name and not isSecret(name) and name ~= "" and name ~= UNKNOWNOBJECT then fightPetNames[name] = true end
end

local function onCombatStart()
	if not fightContext then
		fightContext, fightZone = currentContext(), GetRealZoneText()
	end
	notePet()
	local now = GetTime()
	for _, c in ipairs(preCombat) do
		if now - c.t <= PRE_PULL_WINDOW then addCast(pending, c) end
	end
	wipe(preCombat)
	notify(ns.combatStartListeners, pending)
end

local function onCombatStop()
	notify(ns.combatStopListeners, pending)
	C_Timer.After(1.5, function() ns.ProcessSessions(0) end)
end

-- ------------------------------------------------------------ damage meter
local function sessionList()
	if not DM then return nil end
	local ok, sessions = pcall(DM.GetAvailableCombatSessions)
	if ok and type(sessions) == "table" then return sessions end
end

local function newestSessionID()
	local best = 0
	for _, s in pairs(sessionList() or {}) do
		if type(s) == "table" and not isSecret(s.sessionID) and type(s.sessionID) == "number" and s.sessionID > best then
			best = s.sessionID
		end
	end
	return best
end

local function str(v) return (not isSecret(v) and type(v) == "string" and v ~= "") and v or nil end

-- Returns { [spellID] = amount } for one source (you or your pet), or false
-- if the numbers are still secret. A second table holds the entries the meter
-- tags with your pet's name (its melee has the same spell ID as yours).
-- sample (optional) collects the raw tags, so the pet split can be checked.
local function readSpells(sessionID, meterType, guid, sample)
	local ok, src = pcall(DM.GetCombatSessionSourceFromID, sessionID, meterType, guid or playerGUID)
	if not ok or type(src) ~= "table" then return {}, {} end
	if isSecret(src.totalAmount) then return false end
	local out, petOut = {}, {}
	for _, sp in pairs(src.combatSpells or {}) do
		if type(sp) == "table" then
			local id, amount = sp.spellID, sp.totalAmount
			if isSecret(id) or isSecret(amount) then return false end
			if type(id) == "number" and type(amount) == "number" and amount > 0 then
				local details = type(sp.combatSpellDetails) == "table" and sp.combatSpellDetails or {}
				local who = str(sp.creatureName) or str(details.unitName)
				local dst = (not guid and who and fightPetNames[who]) and petOut or out
				dst[id] = (dst[id] or 0) + amount
				if sample and #sample < 20 then
					sample[#sample + 1] = { id = id, amount = amount, creatureName = str(sp.creatureName), unitName = str(details.unitName) }
				end
			end
		end
	end
	return out, petOut
end

local CONTEXT_LABEL = { solo = "solo", group = "group", dungeon = "dungeon" }
ns.CONTEXT_LABEL = CONTEXT_LABEL

local function storeFight(fight, sessionIDs)
	local now = time()
	local s = DB.session
	if now - s.last > SESSION_IDLE_GAP
		or (s.instance and fight.ctx ~= "dungeon" and now - s.last > LEFT_INSTANCE_GAP) then
		startSession(currentInstanceName())
	end
	DB.session.last = now

	DB.fights[#DB.fights + 1] = fight
	while #DB.fights > MAX_FIGHTS do table.remove(DB.fights, 1) end
	mergeInto(DB.totals[fight.ctx], fight, true)

	if DB.settings.chat then
		local heal, absorb, dmg = 0, 0, 0
		for _, sp in pairs(fight.spells) do
			local h, a = healParts(sp)
			heal, absorb, dmg = heal + h, absorb + a, dmg + sp.d
		end
		local dur = math.max(fight.time, 1)
		local parts = {}
		if dmg > 0 then
			parts[#parts + 1] = ("damage %s (%s/s)"):format(ns.fmt(dmg), ns.fmt1(dmg / dur))
		end
		if heal + absorb > 0 then
			local healText = absorb > 0 and ("%s + %s absorbed"):format(ns.fmt(heal), ns.fmt(absorb)) or ns.fmt(heal)
			parts[#parts + 1] = ("healing %s (%s/s)"):format(healText, ns.fmt1((heal + absorb) / dur))
		end
		if #parts > 0 then
			ns.Print(("%s (%s, %s): %s"):format(fight.name, ns.fmtTime(fight.time), CONTEXT_LABEL[fight.ctx], table.concat(parts, " · ")))
		end
	end
	notify(ns.fightListeners, fight, sessionIDs)
	ns.RefreshUI()
end

-- Read every meter session that finished since the last one we processed.
-- Retries while the numbers are still secret (e.g. your group is still fighting).
function ns.ProcessSessions(attempt)
	attempt = attempt or 0
	if not DM or InCombatLockdown() then return end

	local new = {}
	for _, s in pairs(sessionList() or {}) do
		if type(s) == "table" and not isSecret(s.sessionID) and type(s.sessionID) == "number" and s.sessionID > lastSeenSession then
			new[#new + 1] = s
		end
	end
	if #new == 0 then
		if attempt < 3 then
			C_Timer.After(2, function() ns.ProcessSessions(attempt + 1) end)
		else
			-- no meter session for these casts; don't let them leak into the next fight
			pending = newBucket()
			wipe(fightPets)
			wipe(fightPetNames)
		end
		return
	end
	table.sort(new, function(a, b) return a.sessionID < b.sessionID end)

	notePet()
	local pets = {}
	for guid in pairs(fightPets) do
		if guid ~= playerGUID then pets[#pets + 1] = guid end
	end

	-- Read everything first; only commit once all of it is readable.
	local reads = {}
	for i, s in ipairs(new) do
		local sample = next(fightPetNames) and {} or nil
		local heal, petHeal = readSpells(s.sessionID, METER_HEALING)
		local dmg, petDmg = readSpells(s.sessionID, METER_DAMAGE, nil, sample)
		local absorb = readSpells(s.sessionID, METER_ABSORBS)
		if sample then
			local names = {}
			for n in pairs(fightPetNames) do names[#names + 1] = n end
			DB.meterSample = { pets = names, spells = sample }
		end
		local notReady = heal == false or dmg == false or absorb == false or isSecret(s.durationSeconds)
		local petReads = {}
		if not notReady then
			for _, guid in ipairs(pets) do
				local ph, pd = readSpells(s.sessionID, METER_HEALING, guid), readSpells(s.sessionID, METER_DAMAGE, guid)
				if ph == false or pd == false then notReady = true break end
				petReads[#petReads + 1] = { heal = ph, dmg = pd }
			end
			-- your pet's attacks listed inside your own entry
			-- (when the meter does that, a read by the pet's GUID would only repeat it)
			if petDmg and (next(petDmg) or next(petHeal)) then
				petReads = { { heal = petHeal, dmg = petDmg, tagged = true } }
			end
		end
		local extras = {}
		if not notReady then
			for k, reader in ipairs(ns.extraReaders) do
				local ok, data = pcall(reader.read, s.sessionID)
				if ok and data == false then notReady = true break end
				extras[k] = ok and data or nil
			end
		end
		if notReady then
			if attempt < 10 then C_Timer.After(3, function() ns.ProcessSessions(attempt + 1) end) end
			return
		end
		reads[i] = { heal = heal, absorb = absorb, dmg = dmg, pets = petReads, extras = extras, duration = tonumber(s.durationSeconds) or 0, name = s.name }
	end

	local fight = newBucket()
	for _, r in ipairs(reads) do
		fight.time = fight.time + r.duration
		for id, amount in pairs(r.heal) do local e = spellEntry(fight, spellName(id), id); e.h = e.h + amount end
		for id, amount in pairs(r.absorb) do local e = spellEntry(fight, spellName(id), id); e.a = e.a + amount end
		for id, amount in pairs(r.dmg) do local e = spellEntry(fight, spellName(id), id); e.d = e.d + amount end
		-- Pet spells. If the meter already credits a pet spell to you, the same
		-- spell and amount shows up in your own list too; skip those so nothing
		-- counts twice.
		for _, p in ipairs(r.pets) do
			for id, amount in pairs(p.dmg) do
				if p.tagged or r.dmg[id] ~= amount then
					local e = spellEntry(fight, spellName(id) .. " (pet)", id)
					e.d, e.pet = e.d + amount, true
				end
			end
			for id, amount in pairs(p.heal) do
				if p.tagged or r.heal[id] ~= amount then
					local e = spellEntry(fight, spellName(id) .. " (pet)", id)
					e.h, e.pet = e.h + amount, true
				end
			end
		end
		for k, reader in ipairs(ns.extraReaders) do
			if r.extras[k] ~= nil then
				local ok, err = pcall(reader.apply, fight, r.extras[k])
				if not ok then ns.Print("|cffff5555internal error:|r " .. tostring(err)) end
			end
		end
	end
	mergeInto(fight, pending)
	fight.fights = #reads
	local lastName = reads[#reads].name
	fight.name = (#reads > 1 and (#reads .. " fights, last: ") or "") .. ((not isSecret(lastName) and type(lastName) == "string" and lastName ~= "") and lastName or "Fight")
	fight.ctx = fightContext or currentContext()
	fight.zone = fightZone
	fight.t = time()

	lastSeenSession = new[#new].sessionID
	pending = newBucket()
	wipe(fightPets)
	wipe(fightPetNames)
	fightContext, fightZone = nil, nil

	if next(fight.spells) or (fight.surv and fight.surv.taken > 0) then
		local ids = {}
		for i, s in ipairs(new) do ids[i] = s.sessionID end
		storeFight(fight, ids)
	end
end

-- ------------------------------------------------------------ views
-- scope: "fight" | "session" | "all";  ctx: "all" | "solo" | "group" | "dungeon"
-- form: nil/"all", or a form ID (only fights spent mostly in that form)
-- b.list: the stored fights behind the view (for the totals, the stored
-- ones that match), for guides that look at per-fight patterns.
function ns.BuildBucket(scope, ctx, form)
	local b = newBucket()
	b.list = {}
	local byForm = form ~= nil and form ~= "all" and ns.FightForm ~= nil
	local function matches(f)
		return (ctx == "all" or f.ctx == ctx) and (not byForm or ns.FightForm(f) == form)
	end
	local function add(f)
		mergeInto(b, f, true)
		b.list[#b.list + 1] = f
	end
	if scope == "all" and byForm then
		-- the running totals don't know forms, so add up the stored fights
		for _, f in ipairs(DB.fights) do
			if matches(f) then add(f) end
		end
		return b
	end
	if scope == "fight" then
		for i = #DB.fights, 1, -1 do
			local f = DB.fights[i]
			if matches(f) then
				add(f)
				b.label, b.ctx = f.name, f.ctx
				break
			end
		end
	elseif scope == "session" then
		for i = #DB.fights, 1, -1 do
			local f = DB.fights[i]
			if f.t < DB.session.start then break end
			if matches(f) then add(f) end
		end
		b.sessionInstance = DB.session.instance
	else
		for key, t in pairs(DB.totals) do
			if ctx == "all" or key == ctx then mergeInto(b, t, true) end
		end
		for _, f in ipairs(DB.fights) do
			if matches(f) then b.list[#b.list + 1] = f end
		end
	end
	return b
end

-- view: "heal" | "dmg". Returns rows sorted by amount, and totals
-- { amount, heal, absorb, costType, mixedCost }. In the heal view,
-- amount = heal + absorb. costType is the single resource every costed row
-- uses (mana, rage...), or nil with mixedCost = true (e.g. a druid in forms).
function ns.BuildRows(b, view)
	local rows = {}
	local totals = { amount = 0, heal = 0, absorb = 0 }
	local costTypes = {}
	for name, s in pairs(b.spells) do
		local heal, absorb, healTotal = healParts(s)
		-- Fights saved before resource types were tracked only counted mana.
		local pt = s.pt or (s.m > 0 and 0 or nil)
		local amount, otherSide
		if view == "heal" then amount, otherSide = healTotal, s.d else amount, otherSide = s.d, healTotal end
		if amount > 0 then
			totals.amount = totals.amount + amount
			local row = {
				name = name, id = s.id, c = s.c, amount = amount,
				primary = amount >= otherSide, -- false for e.g. Devouring Plague's self-heal
				perSec = b.time > 0 and amount / b.time or nil,
				pt = pt, pet = s.pet or false,
				auto = s.auto or AUTO_ATTACK_NAME[name] or AUTO_ATTACK[s.id] or false,
			}
			if view == "heal" then
				row.heal, row.absorb = heal, absorb
				totals.heal, totals.absorb = totals.heal + heal, totals.absorb + absorb
			end
			if s.c > 0 then
				row.perCast = amount / s.c
				if s.m > 0 then
					row.perCost = amount / s.m
					costTypes[pt] = true
				elseif s.mu == 0 then
					row.free = true
				end
			end
			rows[#rows + 1] = row
		end
	end
	local n, only = 0, nil
	for t in pairs(costTypes) do n, only = n + 1, t end
	totals.mixedCost = n > 1
	totals.costType = (n == 1) and only or nil
	for _, r in ipairs(rows) do r.share = totals.amount > 0 and r.amount / totals.amount or 0 end
	table.sort(rows, function(a, b2) return a.amount > b2.amount end)
	return rows, totals
end

function ns.ActiveFraction(b)
	if b.time <= 0 then return nil end
	return math.min(1, b.busy / b.time)
end

-- A few data-driven tips. Deliberately generic: they compare your own spells
-- against each other rather than hard-coding a rotation.
function ns.BuildTips(b, view, rows)
	local noun = view == "heal" and "healing" or "damage"
	local tips = {}
	if #rows == 0 then
		return { ("No %s recorded in this view yet. Stats appear a moment after each fight ends."):format(noun) }
	end

	-- Only compare spells that pay the same resource: pick the resource that
	-- produced the most of this view's output (matters for druids in forms).
	local outputByType = {}
	for _, r in ipairs(rows) do
		if r.primary and not r.pet and r.perCost and r.pt then
			outputByType[r.pt] = (outputByType[r.pt] or 0) + r.amount
		end
	end
	local pt, topOutput
	for t, amount in pairs(outputByType) do
		if not topOutput or amount > topOutput then pt, topOutput = t, amount end
	end
	local res = POWER_NAMES[pt] or "cost"

	-- Auto attacks and pet spells aren't choices you make, so leave them out.
	local mostCast, best, worst
	for _, r in ipairs(rows) do
		if r.primary and not r.auto and not r.pet and r.c > 0 then
			if not mostCast or r.c > mostCast.c then mostCast = r end
			if r.perCost and r.pt == pt then
				if not best or r.perCost > best.perCost then best = r end
				if r.share >= 0.10 and (not worst or r.perCost < worst.perCost) then worst = r end
			end
		end
	end

	if mostCast and best and mostCast ~= best and mostCast.perCost and mostCast.pt == pt
		and best.perCost > mostCast.perCost * 1.25 then
		tips[#tips + 1] = ("%s is your most-used %s ability (%d casts, %s per %s), but %s gives %s per %s (%d%% more). Lean on it where it fits."):format(
			mostCast.name, noun, mostCast.c, ns.fmt1(mostCast.perCost), res, best.name, ns.fmt1(best.perCost), res,
			math.floor((best.perCost / mostCast.perCost - 1) * 100 + 0.5))
	elseif best and best.c >= 3 then
		tips[#tips + 1] = ("Most %s-efficient %s: %s at %s per %s."):format(res, noun, best.name, ns.fmt1(best.perCost), res)
	end

	if worst and best and worst ~= best and best.perCost > worst.perCost * 1.5 then
		tips[#tips + 1] = ("%s is %d%% of your %s but the least efficient (%s per %s). Good in emergencies, costly as a default."):format(
			worst.name, math.floor(worst.share * 100 + 0.5), noun, ns.fmt1(worst.perCost), res)
	end

	if view == "dmg" then
		local petShare = 0
		for _, r in ipairs(rows) do if r.pet then petShare = petShare + r.share end end
		if petShare > 0 then
			tips[#tips + 1] = ("Your pet did %d%% of your damage."):format(math.floor(petShare * 100 + 0.5))
		end
	end

	local active = ns.ActiveFraction(b)
	if view == "dmg" and active and b.time >= 20 and active < 0.5 then
		local pct = math.floor(active * 100 + 0.5)
		local mainPower = ns.MainPower()
		if mainPower == 0 then
			tips[#tips + 1] = ("You spent about %d%% of fight time casting (auto attacks and wand don't count). If your mana allows, filling the gaps raises damage."):format(pct)
		else
			tips[#tips + 1] = ("You used abilities about %d%% of fight time. Long gaps usually mean %s going unused."):format(pct, POWER_NAMES[mainPower])
		end
	end

	tips[#tips + 1] = view == "heal"
		and "|cff888888Efficiency uses each spell's listed cost. Overhealing isn't available on Forever.|r"
		or "|cff888888Efficiency uses each spell's listed cost.|r"
	return tips
end

-- ------------------------------------------------------------ setup
-- view: every class starts on Damage; after that the last tab you clicked is
-- remembered (the buttons write settings.view, which is saved per character).
local DEFAULTS = { view = "dmg", scope = "session", ctx = "all", chat = true, shown = true }

-- Before channel ticks were filtered out, every Penance bolt counted as a
-- cast (the bolts have no cost, so they're the "cost unknown" ones). Take
-- them out of stored data once, with the busy time they added.
local TICKING_CHANNELS = { ["Penance"] = true }
local function fixChannelTicks(t, seen)
	if type(t) ~= "table" or seen[t] then return end
	seen[t] = true
	if type(t.spells) == "table" then
		for name in pairs(TICKING_CHANNELS) do
			local s = t.spells[name]
			if type(s) == "table" and type(s.c) == "number" and (s.mu or 0) > 0 and s.c - s.mu > 0 then
				local ticks = s.mu
				s.c, s.mu = s.c - ticks, 0
				if type(t.busy) == "number" then t.busy = math.max(0, t.busy - ticks * GCD) end
				for _, r in pairs(s.ranks or {}) do
					if type(r) == "table" and (r.mu or 0) > 0 and r.c - r.mu > 0 then r.c, r.mu = r.c - r.mu, 0 end
				end
			end
		end
	end
	for _, v in pairs(t) do fixChannelTicks(v, seen) end
end

local function initDB()
	CastCoachDB = CastCoachDB or {}
	DB = CastCoachDB
	ns.DB = DB
	DB.version = 1
	DB.settings = DB.settings or {}
	for k, v in pairs(DEFAULTS) do
		if DB.settings[k] == nil then DB.settings[k] = v end
	end
	DB.fights = DB.fights or {}
	DB.totals = DB.totals or {}
	for ctx in pairs(CONTEXT_LABEL) do DB.totals[ctx] = DB.totals[ctx] or newBucket() end
	if not DB.session then startSession(nil) end
	DB.fixes = DB.fixes or {}
	if not DB.fixes.channelTicks then
		fixChannelTicks(DB, {})
		DB.fixes.channelTicks = true
	end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_REGEN_DISABLED")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
frame:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_START", "player")
frame:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_STOP", "player")
frame:RegisterUnitEvent("UNIT_PET", "player")

frame:SetScript("OnEvent", function(self, event, ...)
	if event == "ADDON_LOADED" then
		if ... == ADDON then initDB() end
	elseif event == "PLAYER_LOGIN" then
		playerGUID = UnitGUID("player")
		ns.class = select(2, UnitClass("player"))
		for _, id in ipairs(AUTO_ATTACK_IDS) do
			AUTO_ATTACK[id] = true
			local name = spellName(id)
			if not name:find("^Spell ") then AUTO_ATTACK_NAME[name] = true end
		end
		-- Older meter sessions have no cast data from us, so start after them.
		lastSeenSession = newestSessionID()
		if not DM then
			ns.Print("Blizzard's damage meter API is missing on this client, so only cast counts can be tracked.")
		end
		ns.ToggleUI(DB.settings.shown)
	elseif event == "PLAYER_ENTERING_WORLD" then
		onEnteringWorld()
	elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
		local _, _, spellID = ...
		onCast(spellID)
	elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
		local _, _, spellID = ...
		onChannelStart(spellID)
	elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
		local _, _, spellID = ...
		onChannelStop(spellID)
	elseif event == "UNIT_PET" then
		-- a pet summoned mid-fight still needs its damage read afterwards
		if InCombatLockdown() then notePet() end
	elseif event == "PLAYER_REGEN_DISABLED" then
		onCombatStart()
	elseif event == "PLAYER_REGEN_ENABLED" then
		onCombatStop()
	end
end)

-- ------------------------------------------------------------ slash commands
SLASH_CASTCOACH1 = "/castcoach"
SLASH_CASTCOACH2 = "/cc"
SlashCmdList.CASTCOACH = function(msg)
	msg = strtrim((msg or ""):lower())
	if msg == "" then
		ns.ToggleUI()
	elseif msg == "new" then
		ns.NewSession()
	elseif msg == "runs" then
		ns.ShowRun()
	elseif msg == "popup" then
		DB.settings.runPopup = DB.settings.runPopup == false
		ns.Print("Run report when leaving a dungeon " .. (DB.settings.runPopup and "on." or "off."))
	elseif msg == "chat" then
		DB.settings.chat = not DB.settings.chat
		ns.Print("After-fight chat summary " .. (DB.settings.chat and "on." or "off."))
	elseif msg == "reset confirm" then
		CastCoachDB = nil
		initDB()
		ns.Print("All CastCoach data for this character was deleted.")
		ns.RefreshUI()
	elseif msg == "reset" then
		ns.Print("This deletes ALL stats for this character. Type |cffffff00/cc reset confirm|r to do it.")
	else
		ns.Print("/cc  show or hide the window")
		ns.Print("/cc new  start a new session")
		ns.Print("/cc runs  open your dungeon run reports")
		ns.Print("/cc popup  toggle the report when leaving a dungeon")
		ns.Print("/cc chat  toggle the after-fight chat line")
		ns.Print("/cc reset  delete all stats for this character")
	end
end
