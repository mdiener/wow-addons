-- CastCoach rotation planner: from your own numbers (damage or healing per
-- cast, cost, cast time, cooldowns, how long DoTs/HoTs last) work out the best
-- single-target mix of spells for your average fight, including the wand or
-- auto attacks, and compare it with what you actually cast.
--
-- The math is a small linear program: each spell is "casts per fight", limited
-- by fight time, cooldowns, one DoT/HoT per target at a time, rage/energy and
-- combo points.
--   Damage, Sustained: mana is priced in the time it takes to get it back
--     (drinking or regen), so the plan maximizes damage per second of
--     (fighting + that recovery time).
--   Damage, Burst: mana is ignored, damage per second of fighting.
--   Healing, Sustained: the cheapest mix that still delivers the healing you did.
--   Healing, Burst: the most healing per second.

local ADDON, ns = ...
local isSecret = ns.isSecret

local MIN_FIGHTS = 3
local MIN_CASTS = 2
-- Wand Shoot, bow/gun Shoot, Throw, Auto Shot. The meter credits wand damage to
-- "Auto Shot" while the casts arrive as "Shoot", so all of them are pooled.
local RANGED_AUTO = { [75] = true, [5019] = true, [3018] = true, [2764] = true }
local MELEE_AUTO = 6603
local WAND_CLASSES = { PRIEST = true, MAGE = true, WARLOCK = true }

-- ------------------------------------------------------------ linear program
-- Maximize obj . x subject to cons (each { a = {[j] = coef}, op = "<=" | ">=",
-- b = rhs >= 0 }) and x >= 0. Tableau simplex, Big-M for ">=" rows, Bland's
-- rule so it can't cycle. Returns x, infeasible.
local function solveLP(obj, cons, nv)
	local m = #cons
	local nArt = 0
	for _, k in ipairs(cons) do if k.op == ">=" then nArt = nArt + 1 end end
	local cols = nv + m + nArt
	local RHS = cols + 1
	local BIG = 1e6
	local T, basis = {}, {}
	local art = nv + m
	for i, k in ipairs(cons) do
		local row = {}
		for j = 1, RHS do row[j] = 0 end
		for j = 1, nv do row[j] = k.a[j] or 0 end
		row[RHS] = math.max(0, k.b)
		if k.op == ">=" then
			row[nv + i] = -1
			art = art + 1
			row[art] = 1
			basis[i] = art
		else
			row[nv + i] = 1
			basis[i] = nv + i
		end
		T[i] = row
	end
	local z = {}
	for j = 1, RHS do z[j] = 0 end
	for j = 1, nv do z[j] = -(obj[j] or 0) end
	for j = nv + m + 1, cols do z[j] = BIG end
	for i = 1, m do
		if basis[i] > nv + m then
			for j = 1, RHS do z[j] = z[j] - BIG * T[i][j] end
		end
	end

	for _ = 1, 500 do
		local enter
		for j = 1, cols do
			if z[j] < -1e-9 then enter = j break end
		end
		if not enter then break end
		local leave, ratio
		for i = 1, m do
			local a = T[i][enter]
			if a > 1e-12 then
				local r = T[i][RHS] / a
				if not ratio or r < ratio - 1e-12 or (math.abs(r - ratio) <= 1e-12 and basis[i] < basis[leave]) then
					ratio, leave = r, i
				end
			end
		end
		if not leave then return nil end -- unbounded (can't happen with a time limit)
		local pr = T[leave]
		local p = pr[enter]
		for j = 1, RHS do pr[j] = pr[j] / p end
		for i = 1, m do
			if i ~= leave then
				local row = T[i]
				local f = row[enter]
				if f ~= 0 then
					for j = 1, RHS do row[j] = row[j] - f * pr[j] end
				end
			end
		end
		local f = z[enter]
		if f ~= 0 then
			for j = 1, RHS do z[j] = z[j] - f * pr[j] end
		end
		basis[leave] = enter
	end

	local x, infeasible = {}, false
	for j = 1, nv do x[j] = 0 end
	for i = 1, m do
		local v = basis[i]
		if v <= nv then
			x[v] = math.max(0, T[i][RHS])
		elseif v > nv + m and T[i][RHS] > 1e-6 then
			infeasible = true
		end
	end
	return x, infeasible
end
ns.SolveLP = solveLP

-- ------------------------------------------------------------ spell knowledge
local textCache = {}

-- The spell's tooltip text (static, so readable), or nil if not loaded yet.
local function spellText(id)
	if not id then return nil end
	local cached = textCache[id]
	if cached ~= nil then return cached or nil end
	local fn = (C_Spell and C_Spell.GetSpellDescription) or GetSpellDescription
	if not fn then textCache[id] = false return nil end
	local ok, text = pcall(fn, id)
	if ok and not isSecret(text) and type(text) == "string" and text ~= "" then
		textCache[id] = text
		return text
	end
	if C_Spell and C_Spell.RequestLoadSpellData then pcall(C_Spell.RequestLoadSpellData, id) end
	return nil -- try again next time
end

-- What the tooltip says about limits: periodic duration ("over 18 sec"),
-- direct + periodic ("an additional ... over"), per-target lockouts
-- ("cannot be shielded again for 15 sec"), combo points.
local function traits(id)
	local text = spellText(id)
	if not text then return {} end
	local s = (text:lower():gsub(",", ""))
	local t = {}
	t.over = tonumber(s:match("over (%d+%.?%d*) sec"))
	t.overAmount = tonumber(s:match("(%d+) %a+ damage over %d+%.?%d* sec"))
	-- hits several targets (Multi-Shot, Arcane Explosion...): its per-cast
	-- average counts every target, so a one-target plan can't use it
	t.aoe = (s:find("%d+ targets") or s:find("all enemies", 1, true) or s:find("nearby enemies", 1, true)
		or s:find("enemies within", 1, true) or s:find("up to %d+ enemies") or s:find("additional targets", 1, true)) ~= nil
	local split = not t.aoe and (s:find("additional", 1, true) or s:find("another", 1, true))
	t.hybrid = split and true or false
	if split then
		-- direct part + periodic part, e.g. Holy Fire "102 to 128 ... and an
		-- additional 21 ... over 10 sec": recasting early overwrites the periodic part
		local pre, post = s:sub(1, split - 1), s:sub(split)
		local lo, hi = pre:match("(%d+) to (%d+)")
		local direct = lo and (tonumber(lo) + tonumber(hi)) / 2 or tonumber(pre:match("(%d+)"))
		local dot = tonumber(post:match("(%d+)"))
		if direct and dot and direct + dot > 0 then t.dotShare = dot / (direct + dot) end
	end
	t.lockout = tonumber(s:match("again for (%d+%.?%d*) sec"))
	-- only usable after something happens (a dodge, a block...): Mongoose Bite, Overpower, Riposte
	t.reactive = (s:find("only be used after", 1, true) or s:find("usable only after", 1, true)
		or s:find("only usable after", 1, true)) ~= nil
	-- positional (Backstab, Ambush, Shred, Ravage): solo, the mob faces you
	t.behind = s:find("behind the target", 1, true) ~= nil
	t.finisher = s:find("finishing move", 1, true) ~= nil
	t.generator = not t.finisher and s:find("combo point", 1, true) ~= nil
	return t
end

local function listedCastSeconds(id)
	local ms
	if C_Spell and C_Spell.GetSpellInfo then
		local ok, info = pcall(C_Spell.GetSpellInfo, id)
		if ok and type(info) == "table" and not isSecret(info.castTime) then ms = info.castTime end
	elseif GetSpellInfo then
		local ok, _, _, _, ct = pcall(GetSpellInfo, id)
		if ok and not isSecret(ct) then ms = ct end
	end
	return (type(ms) == "number" and ms > 0) and ms / 1000 or 0
end

local MIN_CAST_SAMPLES = 3

-- Seconds one cast really costs you. Measured from your own casts when
-- possible: start to finish (pushback included), plus the time lost to
-- interrupted casts spread over the ones that landed. Channels are measured
-- too. Returns seconds, isChannel, listed seconds, measured?, lost per cast.
local function castSeconds(id, name)
	local listed = listedCastSeconds(id)
	local ch = ns.DB.channels and ns.DB.channels[name]
	if ch then return ch, true, listed, true, 0 end
	local m = ns.DB.castTimes and ns.DB.castTimes[name]
	if m and m.n >= MIN_CAST_SAMPLES then
		local lostPer = (m.lost or 0) / m.n
		return m.sum / m.n + lostPer, false, listed, true, lostPer
	end
	return listed, false, listed, false, 0
end

-- The rank of a spell you know now (asking by name gives your highest rank).
local function currentRankID(name, fallbackID)
	if C_Spell and C_Spell.GetSpellInfo then
		local ok, info = pcall(C_Spell.GetSpellInfo, name)
		if ok and type(info) == "table" and not isSecret(info.spellID) and type(info.spellID) == "number" then return info.spellID end
	end
	return fallbackID
end

local MIN_RANK_CASTS = 3

-- Per-cast numbers for the rank you know now. After a trainer visit, older
-- ranks would drag the average down (or their cheaper cost would flatter
-- it), so once the new rank has a few casts only those count. Returns
-- amount, casts, healing (all for the casts used) and a note, or nil to
-- use every cast.
local function rankStats(s, rankID, healView)
	local r = s.ranks and s.ranks[rankID]
	if r and r.c >= s.c then return nil end -- every cast is this rank anyway
	if r and r.c >= MIN_RANK_CASTS then
		return healView and r.h or r.d, r.c, r.h,
			("Per cast from your %d casts of the rank you know now (older ranks left out)."):format(r.c)
	end
	if r or s.ranks then
		return nil, nil, nil, ("Only %d casts of the rank you know now, so per cast averages all ranks for now."):format(r and r.c or 0)
	end
end

local function baseCooldown(id)
	if not GetSpellBaseCooldown then return nil end
	local ok, ms = pcall(GetSpellBaseCooldown, id)
	if ok and not isSecret(ms) and type(ms) == "number" and ms > 0 then return ms / 1000 end
end

local MIN_SHOT_SAMPLES = 5

-- The equipped wand/ranged weapon's listed speed and average hit, if readable.
local function listedWeapon()
	if not UnitRangedDamage then return nil end
	local ok, speed, lo, hi = pcall(UnitRangedDamage, "player")
	if not ok or isSecret(speed) or type(speed) ~= "number" or speed <= 0 then return nil end
	local avg
	if not isSecret(lo) and not isSecret(hi) and type(lo) == "number" and type(hi) == "number" and hi > 0 then
		avg = (lo + hi) / 2
	end
	return speed, avg
end

-- Shot timings recorded for a different weapon don't count.
local function sameWeapon(listed)
	local w = ns.DB.autoWeapon
	return not listed or not w or math.abs(listed - w) < 0.01
end

-- Time between wand shots and the wand's average hit. The measured gap
-- between your own back-to-back shots is what counts (haste, talents, GCD
-- and all); the listed speed is only a stand-in until that's measured.
-- Returns speed, average hit (listed), source, number of measured shots.
local function rangedWeapon()
	local apiSpeed, avg = listedWeapon()
	local samples = ns.DB.autoIntervals
	if samples and not sameWeapon(apiSpeed) then samples = nil end
	if samples and #samples >= MIN_SHOT_SAMPLES then
		local sorted = {}
		for i, v in ipairs(samples) do sorted[i] = v end
		table.sort(sorted)
		-- the median of back-to-back gaps: pauses for casts are already excluded
		return sorted[math.ceil(#sorted / 2)], avg, "measured"
	end
	if apiSpeed then return apiSpeed, avg, "listed", samples and #samples or 0 end
	return nil, nil, nil, samples and #samples or 0
end

-- Mana per second of drinking, from the drink's tooltip ("Restores 835 mana over 24 sec.").
local function learnDrink(id)
	local text = spellText(id)
	if not text then return false end
	local mana, secs = text:match("([%d,]+) mana over (%d+%.?%d*) sec")
	mana, secs = tonumber(mana and (mana:gsub(",", ""))), tonumber(secs)
	if mana and secs and secs > 0 then
		ns.DB.drink = { rate = mana / secs, name = ns.spellName(id) }
	end
	return true
end

local FSR = 5 -- the five-second rule

-- Out-of-combat mana regen per second from the game, if it's readable.
local function regenRate()
	if not GetManaRegen then return nil end
	local ok, base = pcall(GetManaRegen)
	if ok and not isSecret(base) and type(base) == "number" and base > 0.5 then return base end
end

-- Before the mana tracker has data: a rougher estimate from drinking and
-- this session's totals. Returns price, free, label.
local function legacyManaModel(L, cycle, yourMana)
	local l = ns.DB.session and ns.DB.session.lvl
	local d = ns.DB.drink
	local drinks = l and (l.drinks or 0) or 0
	if l and (l.drink or 0) >= 60 and (l.mana or 0) >= 1500 then
		return l.drink / l.mana, 0, ("your drinking this session (%s mana per second of drinking)"):format(ns.fmt1(l.mana / l.drink))
	end
	if d and d.rate and d.rate > 0 and drinks > 0 then
		return 1 / d.rate, 0, ("your drink (%s mana per second)"):format(ns.fmt1(d.rate))
	end
	local regen = regenRate()
	if not regen and l and (l.mana or 0) >= 1500 then
		local outside = (l.active or 0) - (l.combat or 0) - (l.drink or 0)
		if outside >= 300 then regen = l.mana / outside end
	end
	if regen then
		local free = (l and drinks == 0 and (l.fights or 0) >= 3) and yourMana or 0
		return 1 / regen, free, ("estimated: about %s mana a fight comes back between pulls, beyond that waiting at %s mana per second"):format(ns.fmt(free), ns.fmt1(regen))
	end
	if d and d.rate and d.rate > 0 then
		return 1 / d.rate, 0, ("your drink (%s mana per second)"):format(ns.fmt1(d.rate))
	end
end

-- What mana costs you, for the fights in a bucket. Fields:
--   free      mana per fight you get without losing any time: what regenerates
--             between pulls, plus what regenerates in the fight while not casting
--   price     seconds of downtime per point of mana beyond that (drink or wait)
--   cap       the most one fight can use: a full bar plus in-fight regen
--   lostRegen mana a spell costs on top of its listed cost: it switches you to
--             casting regen for five seconds
--   measured  true when "between pulls" comes from the mana tracker
local function manaModel(b, L, cycle, yourMana)
	local f = ns.ManaFacts and ns.ManaFacts(b)
	local d = ns.DB.drink
	if not f then
		local price, free, label = legacyManaModel(L, cycle, yourMana)
		return { price = price, free = free or 0, lostRegen = 0, priceLabel = label, legacy = true }
	end
	local mm = { idle = f.idle, cast = f.cast or 0, max = f.max, start = f.start, pausePer = f.pausePer }
	-- The share of regen that goes on while casting is a talent (Meditation)
	-- or gear, so take it from your latest fight, not an average that
	-- includes fights from before you had it.
	local fights = ns.DB.fights
	for i = #(fights or {}), math.max(1, #(fights or {}) - 10), -1 do
		local m = fights[i].mana
		if m and (m.pulls or 0) > 0 and (m.idle or 0) > 0 then
			mm.castShare = math.min(1, (m.cast or 0) / m.idle)
			mm.cast = f.idle * mm.castShare
			break
		end
	end
	mm.lostRegen = math.max(0, f.idle - mm.cast) * FSR
	mm.cap = f.max + f.idle * L
	if f.between then
		mm.between, mm.measured = f.between, true
	else -- not enough tracked pulls yet: your regen over your usual gap between pulls
		mm.between = math.min(f.max, f.idle * math.max(0, cycle - L))
	end
	mm.free = mm.between + f.idle * L
	if d and d.rate and d.rate > 0 then
		mm.price = 1 / (d.rate + f.idle) -- you regen while drinking, too
		mm.priceLabel = ("drinking (%s mana per second with regen)"):format(ns.fmt1(d.rate + f.idle))
	else
		mm.price = 1 / math.max(f.idle, 1)
		mm.priceLabel = ("waiting at %s mana per second"):format(ns.fmt1(f.idle))
	end
	return mm
end

-- Typical time from one pull to the next, so long cooldowns that recharge
-- between fights are counted right.
local function fightCycle(ctx, L)
	local gaps, last = {}, nil
	local fights = ns.DB.fights
	for i = #fights, math.max(1, #fights - 60), -1 do
		local f = fights[i]
		if ctx == "all" or f.ctx == ctx then
			if last then
				local g = last - f.t
				if g > 0 and g < 900 then gaps[#gaps + 1] = g end
			end
			last = f.t
		end
	end
	if #gaps < 3 then return math.max(2 * L, 60) end
	table.sort(gaps)
	return math.max(gaps[math.ceil(#gaps / 2)], L)
end

-- ------------------------------------------------------------ live tracking
local lastShot
table.insert(ns.castListeners, function(c, bucket)
	if RANGED_AUTO[c.id] then
		if lastShot and c.t - lastShot < 4 then
			local listed = listedWeapon()
			if not sameWeapon(listed) then ns.DB.autoIntervals = nil end -- new wand: measure again
			ns.DB.autoWeapon = listed or ns.DB.autoWeapon
			local list = ns.DB.autoIntervals or {}
			ns.DB.autoIntervals = list
			list[#list + 1] = c.t - lastShot
			while #list > 40 do table.remove(list, 1) end
		end
		lastShot = c.t
	else
		lastShot = nil
	end
	if not bucket and type(c.name) == "string" and (c.name:find("Drink") or c.name:find("Refreshment")) then
		if not learnDrink(c.id) then C_Timer.After(1, function() learnDrink(c.id) end) end
	end
end)

-- Cast times are measured: start to finish for casts that land, start to
-- interrupt for the ones that don't. Channel lengths (Mind Flay, Drain
-- Life...) too, since the API reports channels as instant.
local chanStart, casting = {}, {}

local function recordCast(name, secs, landed)
	local all = ns.DB.castTimes or {}
	ns.DB.castTimes = all
	local m = all[name] or { n = 0, sum = 0, lostN = 0, lost = 0 }
	all[name] = m
	if landed then
		m.n, m.sum = m.n + 1, m.sum + secs
	else
		m.lostN, m.lost = m.lostN + 1, m.lost + secs
	end
	if m.n >= 60 then -- keep it recent: halve the history
		m.n, m.sum, m.lostN, m.lost = m.n / 2, m.sum / 2, m.lostN / 2, m.lost / 2
	end
end

local ev = CreateFrame("Frame")
ev:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_START", "player")
ev:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_STOP", "player")
ev:RegisterUnitEvent("UNIT_SPELLCAST_START", "player")
ev:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
ev:RegisterUnitEvent("UNIT_SPELLCAST_INTERRUPTED", "player")
ev:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "player")
ev:SetScript("OnEvent", function(self, event, unit, castGUID, spellID)
	if not ns.DB or not spellID or isSecret(spellID) then return end
	local key = (castGUID and not isSecret(castGUID)) and castGUID or spellID
	if event == "UNIT_SPELLCAST_START" then
		casting[key] = GetTime()
	elseif event == "UNIT_SPELLCAST_SUCCEEDED" or event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_FAILED" then
		local started = casting[key]
		if started then
			casting[key] = nil
			local secs = GetTime() - started
			if secs > 0 and secs < 15 then recordCast(ns.spellName(spellID), secs, event == "UNIT_SPELLCAST_SUCCEEDED") end
		end
	elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
		chanStart[spellID] = GetTime()
	elseif chanStart[spellID] then
		local dur = GetTime() - chanStart[spellID]
		chanStart[spellID] = nil
		if dur >= 0.5 and dur <= 15 then
			ns.DB.channels = ns.DB.channels or {}
			local name = ns.spellName(spellID)
			ns.DB.channels[name] = math.max(ns.DB.channels[name] or 0, dur)
		end
	end
end)

-- ------------------------------------------------------------ the plan
local ROLE_ORDER = { ["always on"] = 1, ["keep up"] = 2, ["on CD"] = 3, ["when usable"] = 3, finisher = 3, filler = 4, skip = 5 }

local function limitText(c)
	if c.why == "cd" then
		return ("Cooldown %s: at most %s per fight."):format(ns.fmtTime(c.len), ns.fmt1(c.cap))
	elseif c.why == "lockout" then
		return ("Can't go on the same target again for %s."):format(ns.fmtTime(c.len))
	elseif c.why == "dot" then
		return ("Lasts %s on the target, so one cast per %s keeps it up."):format(ns.fmtTime(c.len), ns.fmtTime(c.len))
	elseif c.why == "finisher" then
		return "Only as the killing blow, so at most one per fight."
	elseif c.why == "reactive" then
		return ("Only usable after something happens (e.g. a dodge), so the plan allows it as often as you got the chance: %s per fight."):format(ns.fmt1(c.cap))
	elseif c.why == "behind" then
		return ("Only from behind, and a mob you fight alone faces you: the plan allows it as often as you got behind it (%s per fight)."):format(ns.fmt1(c.cap))
	end
end

local function change(a, b2, lowerIsBetter)
	if b2 <= 0 then return "" end
	local p = math.floor((a / b2 - 1) * 100 + 0.5)
	local good = lowerIsBetter and p < 0 or (not lowerIsBetter and p > 0)
	local color = p == 0 and "|cffffffff" or good and "|cff55ff55" or "|cffff7755"
	return ("%s%s%d%%|r"):format(color, p > 0 and "+" or "", p)
end

-- A spell you use two ways (Penance: damage on a mob, a heal on yourself)
-- is cast on one or the other in a fight. Split its casts and mana by the
-- fights it did damage or healing in: the part this view plans, and the
-- rest (kept as you did it). Returns s unchanged if there's nothing to split.
local function splitUse(s, name, heal, list)
	if not list or #list == 0 or (s.c or 0) <= 0 then return s end
	local mine, all, mineM, allM = 0, 0, 0, 0
	for _, f in ipairs(list) do
		local fs = f.spells and f.spells[name]
		if fs and (fs.c or 0) > 0 then
			local dd, hh = fs.d or 0, fs.h or 0
			all, allM = all + fs.c, allM + (fs.m or 0)
			if (heal and hh > dd) or (not heal and dd > hh) then
				mine, mineM = mine + fs.c, mineM + (fs.m or 0)
			end
		end
	end
	if all == 0 or mine == all then return s end
	local function part(share, mShare)
		local out = {}
		for k, v in pairs(s) do out[k] = v end
		out.c, out.mu, out.m = s.c * share, (s.mu or 0) * share, (s.m or 0) * mShare
		out.ranks = nil -- per-rank numbers mix both uses
		return out
	end
	local mS = allM > 0 and mineM / allM or mine / all
	return part(mine / all, mS), part(1 - mine / all, 1 - mS)
end

-- Returns rows, a one-line summary, tips, and the header for the last column.
function ns.RotationView(b, view, mode, ctx)
	local heal = view == "heal"
	local burst = mode == "burst"
	-- Balanced: a mana budget halfway between what Sustained and Burst use,
	-- spent for the most damage (healing plans treat it like Sustained)
	local balanced = mode == "balanced" and not heal
	local modeLabel = burst and "" or balanced and " in Balanced" or " in Sustained"
	local noun = heal and "healing" or "damage"
	if b.fights < MIN_FIGHTS or b.time < 20 then
		return {}, nil, { "The planner works from your own averages, so it needs at least 3 fights in this view. Try 'This session' or 'All time'." }
	end

	local L = b.time / b.fights -- average fight length
	local F = b.fights
	local gcd = ns.class == "ROGUE" and 1.0 or 1.5
	local hunter = ns.class == "HUNTER"
	-- the spec you switched to (Spec button): spell rules and a guide
	local spec = ns.CurrentSpec and ns.CurrentSpec()
	local profile = spec and spec.profile or {}
	local rules = profile.spells or {}
	local form = ns.FightForm and ns.FightForm(b)
	local viewRows, totals = ns.BuildRows(b, view)
	local byName = {}
	for _, r in ipairs(viewRows) do byName[r.name] = r end
	local cycle = fightCycle(ctx, L)
	local function usesPer(cd)
		return (math.floor(L / cd) + 1) * math.min(1, cycle / cd)
	end

	-- sort every spell into: plan candidate, wand/auto attack, or fixed overhead
	local cands = {}
	local bg, ohTime, ohSpend, spend = 0, 0, {}, {}
	local ohManaCasts, yourManaCasts = 0, 0
	local wand = { dmg = 0, shots = 0 }
	local melee, autoShot, petDmg = 0, 0, 0
	for name, s0 in pairs(b.spells) do
		local r = byName[name]
		local amount = r and r.amount or 0
		local pt = s0.pt or ((s0.m or 0) > 0 and 0 or nil)
		if pt then spend[pt] = (spend[pt] or 0) + s0.m end
		if pt == 0 and (s0.m or 0) > 0 then yourManaCasts = yourManaCasts + s0.c end
		-- a two-way spell: plan the casts of this view's kind, keep the rest
		local s, other = s0, nil
		if rules[name] and rules[name].split then s, other = splitUse(s0, name, heal, b.list) end
		local ranged, isMelee = RANGED_AUTO[s.id], s.id == MELEE_AUTO
		if (ranged or isMelee or s.auto) and not s.pet then -- (your pet's melee has the same spell ID)
			if not heal then
				if isMelee then
					melee = melee + amount
				elseif hunter and s.id == 75 then
					autoShot = autoShot + amount
				elseif not WAND_CLASSES[ns.class] then
					-- a rogue's or warrior's Throw / bow: a pull, not something
					-- to fill the fight with (it stops your melee); kept as you did it
					bg = bg + amount
				else
					wand.dmg = wand.dmg + amount
					wand.shots = wand.shots + s.c
					if s.c > 0 then wand.id, wand.name = s.id, name end
				end
			end
		elseif r and (r.primary or (rules[name] and rules[name].split)) and not s.pet and s.c >= MIN_CASTS and not traits(s.id).aoe
			and not (rules[name] and ((rules[name].utility == true or (rules[name].utility == "dmg" and not heal))
				or (rules[name].notInForm and rules[name].notInForm == form))) then
			local rule = rules[name] or {}
			local known = s.c - (s.mu or 0)
			local rankID = currentRankID(name, s.id)
			local rAmount, rCasts, rHeal, rankNote = rankStats(s, rankID, heal)
			local ct, channel, listed, measured, lostPer = castSeconds(rankID, name)
			local tr = traits(rankID)
			-- cost: what your current rank costs now; else what you paid on average
			local cost = known > 0 and s.m / known or 0
			local listedCost, listedType
			if ns.SpellCost then listedCost, listedType = ns.SpellCost(rankID) end
			if listedCost and listedCost > 0 and pt and listedType == pt then cost = listedCost end
			local c = {
				name = name, id = rankID, c = s.c, ct = ct, t = math.max(ct, gcd),
				a = rAmount and rAmount / rCasts or amount / s.c,
				listed = listed, measured = measured, lostPer = lostPer,
				pt = pt, cost = cost, tr = tr, rankNote = rankNote,
				-- healing on you per cast (Devouring Plague)
				h = rAmount and (rHeal or 0) / rCasts or (s.h or 0) / s.c,
			}
			local cd = baseCooldown(rankID)
			if cd and cd > gcd then c.cap, c.why, c.len = usesPer(cd), "cd", cd end
			if tr.lockout then
				local u = usesPer(tr.lockout)
				if not c.cap or u < c.cap then c.cap, c.why, c.len = u, "lockout", tr.lockout end
			end
			if tr.over and not tr.hybrid and not channel then
				local u = math.max(1, math.ceil(L / tr.over - 1e-9))
				if not c.cap or u < c.cap then c.cap, c.why, c.len = u, "dot", tr.over end
			end
			-- direct + DoT spells: the DoT part only counts once per duration
			if tr.hybrid and tr.dotShare and tr.over and not channel then
				c.aDot = c.a * tr.dotShare
				c.dotCap = math.max(1, math.ceil(L / tr.over - 1e-9))
			end
			-- reactive abilities: at most as often as the chance came up for you
			if tr.reactive then
				local u = s.c / F
				if not c.cap or u < c.cap then c.cap, c.why, c.len = u, "reactive", nil end
			end
			-- from behind only (Backstab): alone, the mob faces you, so only as
			-- often as you managed it (opener, after Gouge); in a group the tank holds it
			if (tr.behind or rule.behind) and ctx ~= "group" and ctx ~= "dungeon" then
				local u = s.c / F
				if not c.cap or u < c.cap then c.cap, c.why, c.len = u, "behind", nil end
			end
			-- finishers (Shadow Word: Death): one killing blow per fight
			if rule.finisher and (not c.cap or c.cap > 1) then c.cap, c.why, c.len = 1, "finisher", nil end
			c.note = rule.note
			c.aMain = c.a - (c.aDot or 0)
			cands[#cands + 1] = c
			if other and other.c > 0 then -- the other use: its time and mana stay as you did them
				ohTime = ohTime + other.c * math.max(ct, gcd)
				if pt then ohSpend[pt] = (ohSpend[pt] or 0) + other.m end
				if pt == 0 and other.m > 0 then ohManaCasts = ohManaCasts + other.c end
			end
		else
			s = s0
			-- procs, pets, rarely-cast spells and the other tab's spells: kept
			-- exactly as you did them, in your numbers and in the plan's
			bg = bg + amount
			if s.pet and not heal then petDmg = petDmg + amount end
			if s.c > 0 and not s.pet then
				ohTime = ohTime + s.c * math.max((castSeconds(s.id, name)), gcd)
				if pt then ohSpend[pt] = (ohSpend[pt] or 0) + s.m end
				if pt == 0 and (s.m or 0) > 0 then ohManaCasts = ohManaCasts + s.c end
			end
		end
	end
	bg, ohTime = bg / F, ohTime / F
	for k, v in pairs(ohSpend) do ohSpend[k] = v / F end

	-- auto attacks: melee and a hunter's Auto Shot run alongside your casts
	-- (cast-time spells pause them); the wand only fires when you aren't casting
	-- (a wand user only meleees when not wanding: count that as background)
	if WAND_CLASSES[ns.class] and wand.shots > 0 then
		bg, melee = bg + melee / F, 0
	end
	local P = heal and 0 or (melee + autoShot) / b.time
	local W, speed, wandEstimated, speedSource, shotSamples
	if not heal and not hunter then
		local apiSpeed, apiAvg
		apiSpeed, apiAvg, speedSource, shotSamples = rangedWeapon()
		if wand.shots > 0 and wand.dmg > 0 then
			speed = apiSpeed
			if not speed then -- last resort: the fight time you weren't casting, per shot
				speed, speedSource = math.max(1, (b.time - b.busy) / wand.shots), "estimated"
			end
			W = wand.dmg / wand.shots / speed
		elseif WAND_CLASSES[ns.class] and apiSpeed and apiAvg then
			speed, W, wandEstimated = apiSpeed, apiAvg / apiSpeed, true
		end
	end

	-- ---- variables: casts per fight of each spell, wand seconds, DoT parts kept
	local N = #cands
	local nv = N
	local wandVar
	if W and W > 0 then nv = nv + 1; wandVar = nv end
	for _, c in ipairs(cands) do
		if c.aDot then nv = nv + 1; c.dotVar = nv end
	end
	if N == 0 and not wandVar then
		return {}, nil, { ("No %s spells with at least %d casts in this view yet."):format(noun, MIN_CASTS) }
	end

	-- ---- mana: what a cast really costs (listed cost + regen it pauses)
	local yourMana = (spend[0] or 0) / F
	local mm = manaModel(b, L, cycle, yourMana)
	local price = (not burst) and mm.price or nil
	local free = mm.free or 0
	-- Each mana spell pauses regen for up to 5 seconds, but spells cast close
	-- together share the same pause: with n mana spells in a fight, each one
	-- pauses at most L / n seconds (the fight can't pause more than its own
	-- length). How much they really share depends on how you space them:
	-- measured per fight (mm.pausePer); L / n is the most it can be.
	local lossRate = (mm.lostRegen or 0) / FSR
	local function pauseFor(castsPerFight)
		return lossRate * math.min(FSR, L / math.max(1, castsPerFight), mm.pausePer or FSR)
	end
	local lost, ohUse
	local function setPause(castsPerFight)
		lost = pauseFor(castsPerFight)
		for _, c in ipairs(cands) do
			c.use = c.cost + ((c.pt == 0 and c.cost > 0) and lost or 0)
		end
		ohUse = (ohSpend[0] or 0) + lost * ohManaCasts / F
	end
	setPause(yourManaCasts / F)
	-- Damage you take that isn't healed during the fight has to be healed
	-- after it, with mana (spec profile: damageTaken = "heal"). Longer fights
	-- mean more of it, so kill speed is worth mana too. Solo only: in a group
	-- the healer pays for it.
	-- A damage spell that also heals you (Devouring Plague) saves some of
	-- that mana: hpBase is the healing bill without the plan's spells' own
	-- healing, and each cast takes healBack mana off it.
	local hpMana, hpBase, selfHeal = 0, 0, nil
	if profile.damageTaken == "heal" and not heal and price and ctx ~= "group" and ctx ~= "dungeon" and b.surv then
		local function bestHeal(spells)
			local found
			for hn, hs in pairs(spells) do
				-- a two-way spell's healing per mana counts only its heal casts
				if rules[hn] and rules[hn].split and spells == b.spells then hs = splitUse(hs, hn, true, b.list) end
				if not hs.pet and (hs.h or 0) > 0 and (hs.m or 0) > 0 and (hs.c or 0) >= 3 and (hs.pt or 0) == 0 then
					local hpm = hs.h / hs.m
					if not found or hpm > found.hpm then found = { name = hn, hpm = hpm } end
				end
			end
			return found
		end
		local taken, healed = (b.surv.taken or 0) / F, 0
		for _, hs in pairs(b.spells) do
			if not hs.pet then healed = healed + (hs.h or 0) end
		end
		healed = healed / F
		local best = bestHeal(b.spells) or (ns.DB.totals.solo and bestHeal(ns.DB.totals.solo.spells))
		local candHeal = 0
		for _, c in ipairs(cands) do candHeal = candHeal + c.h * c.c / F end
		local rest = math.max(0, taken - healed)
		local restBase = math.max(0, taken - (healed - candHeal))
		if best and restBase > 0 then
			hpMana, hpBase = rest / best.hpm, restBase / best.hpm
			selfHeal = { taken = taken, healed = healed, rest = rest, mana = hpMana, healName = best.name }
			for _, c in ipairs(cands) do
				if c.h > 0 then -- can't heal back more than you took
					c.healBack = math.min(c.h, restBase / math.max(1, c.cap or 1)) / best.hpm
				end
			end
		end
	end
	local yourUse = yourMana + lost * yourManaCasts / F + hpMana
	local usesMana = false
	for _, c in ipairs(cands) do if c.pt == 0 and c.cost > 0 then usesMana = true end end
	local perManaView = (heal and not burst) or (price ~= nil and usesMana)

	-- ---- limits
	local cons = {}
	local timeRow = {}
	for i, c in ipairs(cands) do timeRow[i] = c.t end
	if wandVar then timeRow[wandVar] = 1 end
	cons[1] = { a = timeRow, op = "<=", b = L - ohTime }
	for i, c in ipairs(cands) do
		if c.cap then cons[#cons + 1] = { a = { [i] = 1 }, op = "<=", b = c.cap } end
		if c.dotVar then
			cons[#cons + 1] = { a = { [c.dotVar] = 1, [i] = -1 }, op = "<=", b = 0 } -- only on casts you make
			cons[#cons + 1] = { a = { [c.dotVar] = 1 }, op = "<=", b = c.dotCap }    -- one per duration
		end
	end
	for _, p in ipairs({ 1, 3 }) do -- rage: what you had; energy: a full bar plus 10 per second
		local row, any = {}, false
		for i, c in ipairs(cands) do
			if c.pt == p and c.cost > 0 then row[i], any = c.cost, true end
		end
		if any then
			local budget = p == 3 and (100 + 10 * L) or ((spend[1] or 0) / F)
			cons[#cons + 1] = { a = row, op = "<=", b = budget - (ohSpend[p] or 0) }
		end
	end
	local finCasts, genCasts = 0, 0
	for _, c in ipairs(cands) do
		if c.tr.finisher then finCasts = finCasts + c.c end
		if c.tr.generator then genCasts = genCasts + c.c end
	end
	-- combo points from builders the plan keeps as you used them (Gouge)
	local fixedGen, isCand = 0, {}
	for _, c in ipairs(cands) do isCand[c.name] = true end
	for name, s in pairs(b.spells) do
		if not isCand[name] and not s.pet and not s.auto and (s.c or 0) > 0 and traits(s.id).generator then
			fixedGen = fixedGen + s.c
		end
	end
	local comboK -- builders per finisher, when there's a combo point cycle
	if finCasts > 0 and genCasts > 0 then -- finishers need the combo points you built per finisher
		local row, k = {}, (genCasts + fixedGen) / finCasts
		comboK = k
		for i, c in ipairs(cands) do
			if c.tr.finisher then row[i] = k elseif c.tr.generator then row[i] = -1 end
		end
		cons[#cons + 1] = { a = row, op = "<=", b = fixedGen / F }
	end
	local manaRow = {}
	local capCon
	if mm.cap and usesMana then -- even starting full, one fight can't use more than the bar plus regen
		capCon = { a = manaRow, op = "<=" }
		cons[#cons + 1] = capCon
	end

	-- Sustained damage adds one more variable: mana used beyond the free
	-- budget ("paid"), which costs recovery time.
	local paidVar = nv + 1
	local consPaid = {}
	for i, k in ipairs(cons) do consPaid[i] = k end
	local paidRow = { [paidVar] = -1 }
	local paidCon = { a = paidRow, op = "<=" }
	consPaid[#consPaid + 1] = paidCon

	-- (re)fill the mana rows after the regen pause per spell changes
	local function setManaRows()
		for i, c in ipairs(cands) do
			local v = (c.pt == 0 and c.use > 0) and c.use or nil
			manaRow[i] = v
			paidRow[i] = v and math.max(0, v - (c.healBack or 0))
		end
		if capCon then capCon.b = mm.cap - ohUse end
		paidCon.b = math.max(0, free - ohUse - hpBase)
	end
	setManaRows()

	local function evaluate(x)
		local D, use, block = bg, ohUse + hpBase, 0
		for i, c in ipairs(cands) do
			D = D + x[i] * c.aMain + (c.dotVar and x[c.dotVar] * c.aDot or 0)
			block = block + x[i] * c.ct
			if c.pt == 0 then use = use + x[i] * math.max(0, c.use - (c.healBack or 0)) end
		end
		if wandVar then
			D = D + x[wandVar] * W
			block = block + x[wandVar]
		end
		D = D + P * math.max(0, L - block)
		local paid = math.max(0, use - free)
		return D, L + (price and paid * price or 0), use, block
	end

	local function throughputObj(lambda)
		local obj = {}
		for i, c in ipairs(cands) do
			obj[i] = c.aMain - P * c.ct
			if c.dotVar then obj[c.dotVar] = c.aDot end
		end
		if wandVar then obj[wandVar] = W - P end
		if lambda then obj[paidVar] = -lambda * price end
		return obj
	end

	-- ---- solve
	local balInfo -- Balanced: the Sustained and Burst plans it sits between
	local yourPlanned = 0
	for _, c in ipairs(cands) do yourPlanned = yourPlanned + c.a * c.c / F end
	local function solveOnce()
		local x, notMatched
		if heal and not burst then
			local obj, row, cons2 = {}, {}, {}
			for i, c in ipairs(cands) do
				obj[i] = -((c.pt == 0 and c.use or 0) + 0.001 * c.t)
				row[i] = c.aMain
				if c.dotVar then row[c.dotVar] = c.aDot end
			end
			for i, k in ipairs(cons) do cons2[i] = k end
			cons2[#cons2 + 1] = { a = row, op = ">=", b = yourPlanned * 0.999 }
			local infeasible
			x, infeasible = solveLP(obj, cons2, nv)
			if not x or infeasible then x, notMatched = nil, true end
		end
		if not x then
			if heal or burst or not price then
				x = solveLP(throughputObj(nil), cons, nv)
			else
				-- maximize damage / (fight + mana recovery): Dinkelbach's method, a few LPs
				local lambda = 0
				for _ = 1, 25 do
					local nx = solveLP(throughputObj(lambda), consPaid, nv + 1)
					if not nx then break end
					x = nx
					local D, T = evaluate(x)
					local nl = D / T
					if math.abs(nl - lambda) <= 1e-7 * math.max(1, nl) then break end
					lambda = nl
				end
				-- Balanced: the most damage for the mana halfway between this
				-- and Burst. The first extra mana goes to the best spells per
				-- mana, so half the mana buys more than half of Burst's gain.
				balInfo = nil
				local xb = balanced and x and solveLP(throughputObj(nil), cons, nv)
				if xb then
					local DS, TS, useS = evaluate(x)
					local DB, _, useB = evaluate(xb)
					if useB > useS + 1 and DB > DS then
						local budget = (useS + useB) / 2
						local row, cons3 = {}, {}
						for i, c in ipairs(cands) do
							if c.pt == 0 and c.use > 0 then row[i] = math.max(0, c.use - (c.healBack or 0)) end
						end
						for i, k in ipairs(cons) do cons3[i] = k end
						cons3[#cons3 + 1] = { a = row, op = "<=", b = math.max(0, budget - ohUse - hpBase) }
						local xm = solveLP(throughputObj(nil), cons3, nv)
						if xm then
							balInfo = { DS = DS, TS = TS, useS = useS, DB = DB, useB = useB }
							x = xm
						end
					end
				end
			end
		end
		return x, notMatched
	end

	-- The regen pause per spell depends on how many mana spells the plan
	-- casts, so solve, recount, and solve again until it settles.
	local x, notMatched = solveOnce()
	local casts = yourManaCasts / F
	for _ = 1, 8 do
		if not x then break end
		local planned = ohManaCasts / F
		for i, c in ipairs(cands) do
			if c.pt == 0 and c.cost > 0 then planned = planned + x[i] end
		end
		if math.abs(planned - casts) < 0.05 then break end
		casts = planned
		setPause(casts)
		setManaRows()
		local nx, nm = solveOnce()
		if not nx then break end
		x, notMatched = nx, nm
	end
	if not x then
		return {}, nil, { "Couldn't work out a plan from this data." }
	end

	local D, T, use, block = evaluate(x)
	local yourD = totals.amount / F
	local yourT = L + (price and math.max(0, yourUse - free) * price or 0)

	-- damage your own spell did to you (Shadow Word: Death on a mob that lived)
	local me = ns.PlayerFullName and ns.PlayerFullName()
	local function backlash(spellName)
		local sum = 0
		for _, h in pairs(b.surv and b.surv.hits or {}) do
			if h.name == spellName and me and h.mob == me then sum = sum + h.amount end
		end
		return sum / F
	end

	-- Energy and combo points: a builder's worth is its hit plus its share of
	-- the finisher it feeds, and a finisher's is its hit plus the builders it
	-- needs. Per second (per global cooldown) means nothing when energy is
	-- the limit, so these show damage per 10 energy for the whole package.
	local energyView, mainGen, mainFin = false, nil, nil
	for i, c in ipairs(cands) do
		if c.pt == 3 and c.cost > 0 then energyView = true end
		if comboK and c.cost > 0 then
			if c.tr.generator and not c.cap and (not mainGen or x[i] > mainGen.n) then mainGen = { c = c, n = x[i] } end
			if c.tr.finisher and (not mainFin or x[i] > mainFin.n) then mainFin = { c = c, n = x[i] } end
		end
	end
	if mainGen and mainGen.n < 1e-6 then mainGen = nil end
	if mainFin and mainFin.n < 1e-6 then mainFin = nil end
	local function perEnergy(c)
		if c.pt ~= 3 or c.cost <= 0 then return nil end
		local dmg, energy, with = c.a, c.cost, nil
		if c.tr.generator and mainFin then
			local f = mainFin.c
			dmg, energy = dmg + f.a / comboK, energy + f.cost / comboK
			with = ("with its share of %s (one per %s builders)"):format(f.name, ns.fmt1(comboK))
		elseif c.tr.finisher and mainGen then
			local g = mainGen.c
			dmg, energy = dmg + comboK * g.a, energy + comboK * g.cost
			with = ("with the %s %ss that build its points"):format(ns.fmt1(comboK), g.name)
		end
		return dmg / energy * 10, with
	end

	-- ---- rows
	local list = {}
	for i, c in ipairs(cands) do
		local n = x[i]
		local role
		if c.cap and n > 1e-6 and n >= c.cap * 0.95 then
			role = c.why == "dot" and "keep up" or (c.why == "reactive" or c.why == "behind") and "when usable"
				or c.why == "finisher" and "finisher" or "on CD"
		elseif n < 0.03 then
			role = "skip"
		else
			role = "filler"
		end
		local planned = n * c.aMain + (c.dotVar and x[c.dotVar] * c.aDot or 0)
		local use = (c.pt == 0 and c.use > 0) and math.max(0, c.use - (c.healBack or 0)) or nil
		if use and use <= 0 then use = nil end
		local d = {
			kind = "spell", name = c.name, id = c.id, role = role,
			you = c.c / b.time * 60, ideal = n / L * 60, youFight = c.c / F, idealFight = n,
			perCast = c.a, raw = c.a / c.t, ct = c.ct, t = c.t, use = use, dot = c.tr.over ~= nil,
			cost = c.cost, lost = (c.pt == 0 and c.cost > 0) and lost or nil, healBack = c.healBack,
			perMana = use and c.a / use or nil,
			-- what it adds over the wand/autos it displaces (an instant only takes the GCD)
			netDmg = c.a - (W or 0) * c.t - P * c.ct,
			share = D > 0 and planned / D or 0,
		}
		d.gain = use and d.netDmg / use or nil
		d.density = perManaView and (d.perMana or 0) or d.raw
		local pe, peWith
		if energyView then
			pe, peWith = perEnergy(c)
			d.density, d.perEnergy = pe or 0, pe
		end
		-- sustained: mana past what regenerates for free has to be drunk back,
		-- and that time costs everything you'd do in it (autos and pet too)
		if price and use and T > 0 then
			d.drinkSecs = use * price
			d.drinkDmg = d.drinkSecs * D / T
		end
		d.tip = { { "Per cast", ns.fmt1(c.a) } }
		local timeText = ("%.1fs"):format(c.t)
		if c.measured and c.listed > 0 then
			timeText = ("%.1fs (measured; listed %.1fs)"):format(c.t, c.listed)
		elseif c.listed > 0 then
			timeText = ("%.1fs (listed, not measured yet)"):format(c.t)
		end
		d.tip[#d.tip + 1] = { "Time per cast", timeText }
		if c.lostPer and c.lostPer >= 0.05 then d.tip[#d.tip + 1] = { "  of which lost to interrupts", ("%.1fs"):format(c.lostPer) } end
		if c.cost > 0 then d.tip[#d.tip + 1] = { "Cost", ns.fmt(c.cost) .. " " .. (ns.POWER_NAMES[c.pt] or "") } end
		if c.pt == 0 and c.cost > 0 and lost > 0 then d.tip[#d.tip + 1] = { "+ regen paused (5-second rule)", ns.fmt(lost) } end
		if c.healBack and c.healBack > 0 then
			d.tip[#d.tip + 1] = { "- heals you, saving", ("%s mana of healing (%s healed)"):format(ns.fmt(c.healBack), ns.fmt(c.h)) }
		end
		if pe then
			d.tip[#d.tip + 1] = { "Per 10 energy", ns.fmt1(pe) .. (peWith and (" (" .. peWith .. ")") or "") }
		else
			d.tip[#d.tip + 1] = { "Per second of casting", ns.fmt1(d.raw) }
		end
		if d.perMana then d.tip[#d.tip + 1] = { c.healBack and "Per mana (net)" or "Per mana (incl. paused regen)", ns.fmt1(d.perMana) } end
		if d.drinkSecs then
			d.tip[#d.tip + 1] = { "Mana past free regen costs", ("%.1fs drinking, ~%s damage"):format(d.drinkSecs, ns.fmt(d.drinkDmg)) }
		end
		d.tip[#d.tip + 1] = { "Per fight: you / plan", ("%s / %s"):format(ns.fmt1(d.youFight), ns.fmt1(n)) }
		d.notes = { limitText(c) }
		if c.note then d.notes[#d.notes + 1] = c.note end
		if c.rankNote then d.notes[#d.notes + 1] = c.rankNote end
		if c.why == "finisher" then
			local back = backlash(c.name)
			if back > 0 then d.tip[#d.tip + 1] = { "Hit yourself (mob survived)", ns.fmt(back) .. " a fight" } end
		end
		if c.aDot then
			d.notes[#d.notes + 1] = ("About %d%% of it is damage over time, which a recast before it ends overwrites."):format(math.floor(c.tr.dotShare * 100 + 0.5))
		end
		list[#list + 1] = d
	end
	if wandVar or wand.shots > 0 then
		local w = wandVar and x[wandVar] or 0
		local yourWand = speed and wand.shots * speed or 0
		local label = WAND_CLASSES[ns.class] and "Wand" or (wand.name or "Shoot")
		local d = {
			kind = "wand", name = label, id = wand.id or 5019, role = w > 0.5 and "filler" or "skip",
			you = speed and wand.shots / b.time * 60 or nil, ideal = speed and (w / speed) / L * 60 or nil,
			youPct = yourWand / b.time, idealPct = w / L,
			perCast = wand.shots > 0 and wand.dmg / wand.shots or (W and speed and W * speed) or nil,
			density = perManaView and 0 or (W or 0), raw = W or 0, share = (D > 0 and W) and W * w / D or 0,
		}
		d.tip = {
			{ "Per shot", d.perCast and ns.fmt1(d.perCast) or "-" },
			{ "Shot every", speed and ("%.1fs%s"):format(speed, speedSource == "measured" and " (measured)" or speedSource == "listed" and " (listed, not measured)" or " (estimated)") or "-" },
			{ "Per second", ns.fmt1(W or 0) },
			{ "Share of fight: you / plan", ("%d%% / %d%%"):format(math.floor(d.youPct * 100 + 0.5), math.floor(d.idealPct * 100 + 0.5)) },
		}
		d.notes = { "Free damage while you aren't casting, and your mana keeps regenerating at full speed. A spell is only worth it if it beats the wand for the time it takes, counting the mana and regen it costs." }
		if wandEstimated then d.notes[2] = "No wand shots recorded yet, so this is estimated from the wand's listed damage." end
		list[#list + 1] = d
	end
	-- one row each for Auto Shot and melee (a hunter does both, depending on range)
	if P > 0 then
		local autos = {
			{ name = "Auto Shot", id = 75, amount = autoShot,
				note = "Fires while you're at range; spells with a cast time pause it." },
			{ name = "Auto Attack", id = MELEE_AUTO, amount = melee,
				note = hunter and "Melee swings while the target is next to you (Auto Shot can't fire then)."
					or "Runs alongside your abilities; spells with a cast time pause it." },
		}
		for _, a in ipairs(autos) do
			local p = a.amount / b.time
			if p > 0 then
				local d = {
					kind = "auto", name = a.name, id = a.id,
					role = "always on", density = not energyView and p or nil, raw = p, share = D > 0 and p * math.max(0, L - block) / D or 0,
				}
				d.tip = { { "Per second", ns.fmt1(p) } }
				d.notes = { a.note }
				list[#list + 1] = d
			end
		end
	end
	-- your pet: kept exactly as it did (its damage is part of the background)
	if petDmg > 0 then
		local p = petDmg / b.time
		local d = {
			kind = "auto", name = "Pet", id = 883,
			role = "always on", density = p, raw = p, share = D > 0 and petDmg / F / D or 0,
		}
		d.tip = { { "Per second", ns.fmt1(p) } }
		d.notes = { "Your pet's attacks and abilities, counted as it did them in your fights. Not planned: the plan keeps them the same." }
		list[#list + 1] = d
	end
	table.sort(list, function(a, b2)
		if a.role ~= b2.role then return ROLE_ORDER[a.role] < ROLE_ORDER[b2.role] end
		if (a.kind == "wand") ~= (b2.kind == "wand") then return b2.kind == "wand" end -- the wand fills what's left
		return a.share > b2.share
	end)

	-- ---- summary line
	local summary
	if heal and not burst and not notMatched then
		-- compare only the mana used by the healing spells being planned
		local planHeal, yourHeal = use - ohUse, 0
		for _, c in ipairs(cands) do
			if c.pt == 0 then yourHeal = yourHeal + c.use * c.c / F end
		end
		summary = ("Plan: same healing as you (%s a fight) for |cffffffff%s|r mana instead of |cffffffff%s|r (%s)"):format(
			ns.fmt(yourPlanned), ns.fmt(planHeal), ns.fmt(yourHeal), change(planHeal, yourHeal, true))
	elseif heal then
		summary = ("Plan: most healing on one target, |cffffffff%s|r per second · you: %s (%s)"):format(
			ns.fmt1(D / L), ns.fmt1(yourD / L), change(D, yourD))
	elseif balanced and balInfo then
		summary = ("Plan: |cffffffff%s|r damage per second while fighting (%s counting drinking) · you: %s (%s)"):format(
			ns.fmt1(D / L), ns.fmt1(D / T), ns.fmt1(yourD / L), change(D, yourD))
	elseif price and usesMana then
		summary =("Plan: |cffffffff%s|r damage per second counting mana recovery · you: %s (%s)"):format(
			ns.fmt1(D / T), ns.fmt1(yourD / yourT), change(D / T, yourD / yourT))
	else
		summary = ("Plan: |cffffffff%s|r damage per second · you: %s (%s)"):format(ns.fmt1(D / L), ns.fmt1(yourD / L), change(D, yourD))
	end

	-- ---- tips
	local tips = {}
	if notMatched and not burst then
		tips[#tips + 1] = "Your healing per fight can't be matched on one target within these limits (you probably healed several people), so this shows the most healing possible instead."
	end
	local prio = {}
	-- combo points: spend them at the count you build to, otherwise build
	local finName
	if mainFin and mainGen then
		finName = mainFin.c.name
		local lo, hi = math.max(1, math.floor(comboK)), math.min(5, math.ceil(comboK))
		local pts = lo == hi and tostring(lo) or (lo .. "-" .. hi)
		prio[1] = ("%s (at %s combo points, sooner if the mob is nearly dead)"):format(finName, pts)
	end
	for _, d in ipairs(list) do
		if d.name == finName then -- already first
		elseif d.role == "keep up" then prio[#prio + 1] = d.name .. " (keep it up)"
		elseif d.role == "on CD" then prio[#prio + 1] = d.name .. " (on cooldown)"
		elseif d.role == "when usable" then prio[#prio + 1] = d.name .. " (when usable)"
		elseif d.role == "finisher" then prio[#prio + 1] = d.name .. " (killing blow)"
		elseif d.role == "filler" then prio[#prio + 1] = d.name end
	end
	if #prio > 0 then
		tips[#tips + 1] = "|cffffffffPriority:|r " .. table.concat(prio, " > ") .. (P > 0 and "; auto attacks keep going" or "")
	end
	if balanced and balInfo then
		local more = math.max(0, T - balInfo.TS)
		tips[#tips + 1] = ("|cffffffffBalanced:|r %s mana a fight (Sustained %s, Burst %s) for %s damage per second while fighting (Sustained %s, Burst %s). That's about %.0fs more drinking per fight than Sustained."):format(
			ns.fmt(use), ns.fmt(balInfo.useS), ns.fmt(balInfo.useB),
			ns.fmt1(D / L), ns.fmt1(balInfo.DS / L), ns.fmt1(balInfo.DB / L), more)
	elseif balanced and price then
		tips[#tips + 1] = "Balanced is the same as Sustained here: Burst wouldn't do more damage with extra mana."
	end

	-- what the plan still fills time with, to explain skips
	local marginal
	for _, d in ipairs(list) do
		if d.role == "filler" and (d.kind == "spell" or d.kind == "wand") and (not marginal or d.raw < marginal.raw) then marginal = d end
	end
	local bestPerMana, bestGain
	for _, d in ipairs(list) do
		if d.role ~= "skip" and d.perMana and (not bestPerMana or d.perMana > bestPerMana.perMana) then bestPerMana = d end
		if d.role ~= "skip" and d.gain and (not bestGain or d.gain > bestGain.gain) then bestGain = d end
	end
	local changes = {}
	for _, d in ipairs(list) do
		if d.kind == "spell" then
			local diff = d.idealFight - d.youFight
			if math.abs(d.ideal - d.you) >= 0.3 then
				changes[#changes + 1] = { d = d, diff = diff, impact = math.abs(diff) * d.perCast }
			end
		elseif d.kind == "wand" then
			local diffSecs = (d.idealPct - d.youPct) * L
			if math.abs(d.idealPct - d.youPct) >= 0.08 then
				changes[#changes + 1] = { d = d, diff = diffSecs, impact = math.abs(diffSecs) * d.raw }
			end
		end
	end
	table.sort(changes, function(a, b2) return a.impact > b2.impact end)
	-- what a cast displaces: an instant (DoTs included: they tick on their
	-- own) only takes the global cooldown; a cast or channel takes its time
	local other = W and "wanding" or "auto attacks"
	local function timeWhy(d)
		local lostDmg = (W or 0) * d.t + P * d.ct
		if d.ct < 0.1 then
			local what = d.dot and "It's instant and ticks on its own while you do other things" or "It's instant"
			if lostDmg < 0.5 then return what .. ": it costs no time." end
			return ("%s, so its only cost in time is one global cooldown (%.1fs) of %s, about %s damage. It adds about %s a cast."):format(
				what, d.t, other, ns.fmt(lostDmg), ns.fmt(math.max(0, d.netDmg)))
		end
		return ("Its %.1fs could otherwise go to %s (about %s damage), so it adds about %s a cast."):format(
			d.t, other, ns.fmt(lostDmg), ns.fmt(math.max(0, d.netDmg)))
	end
	-- why a mana spell gets cut back in the sustained plan
	local function drinkWhy(d)
		if balanced then return "" end
		if not d.drinkSecs or d.drinkDmg <= d.netDmg then return "" end
		local extra = ""
		if d.lost and d.lost >= 1 then extra = (", plus about %s of regen it pauses"):format(ns.fmt(d.lost)) end
		if d.healBack and d.healBack >= 1 then extra = extra .. (", minus about %s its healing saves"):format(ns.fmt(d.healBack)) end
		return (" But it costs %s mana%s, past what regenerates for free: about %.1fs more drinking, which costs about %s damage at your pace.")
			:format(ns.fmt(d.cost), extra, d.drinkSecs, ns.fmt(d.drinkDmg))
	end
	for i = 1, math.min(3, #changes) do
		local ch, d = changes[i], changes[i].d
		if ch.impact < 0.02 * math.max(D, 1) then break end
		if d.kind == "wand" then
			tips[#tips + 1] = ("%s %s: about %d%% of each fight instead of %d%%."):format(d.name, ch.diff > 0 and "more" or "less",
				math.floor(d.idealPct * 100 + 0.5), math.floor(d.youPct * 100 + 0.5))
		elseif ch.diff > 0 then
			tips[#tips + 1] = ("%s: cast it more, about %s a minute instead of %s.%s"):format(d.name, ns.fmt1(d.ideal), ns.fmt1(d.you),
				d.role == "on CD" and " Use it whenever it's ready." or d.role == "keep up" and " Reapply it when it runs out." or "")
		elseif d.role == "skip" then
			if heal and not burst and bestPerMana and d.perMana and bestPerMana ~= d then
				tips[#tips + 1] = ("%s: the plan doesn't need it on one target; %s heals more per mana (%s vs %s)."):format(
					d.name, bestPerMana.name, ns.fmt1(bestPerMana.perMana), ns.fmt1(d.perMana))
			elseif perManaView and d.gain then
				local why = drinkWhy(d)
				if why == "" and bestGain and bestGain ~= d then -- the mana is better spent elsewhere
					why = (" Per mana that's %s; %s gets %s, so the mana goes there%s."):format(
						ns.fmt1(math.max(0, d.gain)), bestGain.name, ns.fmt1(bestGain.gain), balanced and " (Balanced has a mana budget)" or "")
				end
				tips[#tips + 1] = ("%s: skip it%s. %s%s"):format(d.name, modeLabel, timeWhy(d), why)
			elseif marginal then
				tips[#tips + 1] = ("%s: skip it on a single target. It does %s per second; %s does %s."):format(
					d.name, ns.fmt1(d.raw), marginal.name, ns.fmt1(marginal.raw))
			else
				tips[#tips + 1] = ("%s: the plan leaves it out."):format(d.name)
			end
		else
			local why = drinkWhy(d)
			if why ~= "" then why = " " .. timeWhy(d) .. why end
			tips[#tips + 1] = ("%s: a bit less, about %s a minute instead of %s.%s"):format(d.name, ns.fmt1(d.ideal), ns.fmt1(d.you), why)
		end
	end

	if W and speedSource ~= "measured" then
		tips[#tips + 1] = ("Wand speed isn't measured yet (%d of %d back-to-back shots), so the plan uses %s. Shoot a few times in a row without casting in between."):format(
			math.min(shotSamples or 0, MIN_SHOT_SAMPLES - 1), MIN_SHOT_SAMPLES,
			speedSource == "listed" and ("the listed %.1fs"):format(speed) or ("an estimate of %.1fs"):format(speed))
	end
	if usesMana and not heal then
		if not mm.price then
			tips[#tips + 1] = "CastCoach can't tell yet how fast you get mana back, so Sustained ignores mana like Burst for now. A few minutes of play fixes that."
		elseif burst then
			if mm.max then
				tips[#tips + 1] = ("Burst plan uses %s mana a fight, counting paused regen (you: %s); a full bar is %s."):format(ns.fmt(use), ns.fmt(yourUse), ns.fmt(mm.max))
			end
		elseif mm.legacy then
			tips[#tips + 1] = ("Mana is %s. Measured numbers replace this after a few fights."):format(mm.priceLabel)
		else
			local pauseText
			local keep = (mm.castShare and mm.castShare >= 0.05)
				and (" You keep %d%% of your regen while casting (Meditation and the like), so a pause costs about %s mana per second."):format(
					math.floor(mm.castShare * 100 + 0.5), ns.fmt1(mm.idle - mm.cast))
				or ""
			if mm.pausePer then
				pauseText = ("Each mana spell also pauses regen for about %.1fs (measured: spells cast close together share the 5 seconds), about %s mana."):format(
					math.min(mm.pausePer, FSR), ns.fmt(lost))
			else
				pauseText = ("Each mana spell also pauses about %s of regen (5-second rule, estimated as if your casts were evenly spread until a few fights are tracked)."):format(ns.fmt(lost))
			end
			tips[#tips + 1] = ("Mana per fight: about %s comes back between pulls%s, plus %s in the fight while you aren't casting. %s Using more means %s."):format(
				ns.fmt(mm.between), mm.measured and " (measured)" or " (estimated until a few pulls are tracked)",
				ns.fmt(mm.idle * L), pauseText .. keep, mm.priceLabel)
		end
		if mm.start and mm.max and mm.max > 0 then
			tips[#tips + 1] = ("You start pulls with about %d%% mana."):format(math.floor(mm.start / mm.max * 100 + 0.5))
		end
	end
	tips[#tips + 1] = ("|cff888888One target, your average fight (%s), your own per-cast averages (misses, partial DoT ticks and overhealing included). Procs and AoE aren't modeled.|r"):format(ns.fmtTime(L))

	-- the spec's guide: general rules, filled in with these numbers
	-- (tooltip numbers from the rank you know now, not an older one in the data)
	local function currentTraits(spellName, fallbackID)
		return traits(currentRankID(spellName, fallbackID))
	end
	if profile.guide and not heal then
		local byCand, rowOf = {}, {}
		for i, c in ipairs(cands) do byCand[c.name] = { c = c, n = x[i] } end
		for _, d in ipairs(list) do rowOf[d.name] = d end
		local info = {
			sustain = price ~= nil, form = form, selfHeal = selfHeal, backlash = backlash,
			wand = (W and W > 0) and { perSec = W, speed = speed } or nil,
			fightLength = L, perFight = yourD, melee = melee / F,
			fights = b.list or {}, -- the stored fights in this view (for per-fight patterns)
		}
		function info.spell(spellName)
			local e = byCand[spellName]
			if e then
				local c = e.c
				return { you = c.c / F, plan = e.n, perCast = c.a, cost = c.cost, use = c.use, castTime = c.ct,
					role = rowOf[spellName] and rowOf[spellName].role, overAmount = currentTraits(spellName, c.id).overAmount,
					cd = baseCooldown(c.id) }
			end
			local s = b.spells[spellName]
			if s and (s.c or 0) > 0 then
				return { you = s.c / F, plan = s.c / F, perCast = (s.d or 0) / s.c, cost = (s.m or 0) / s.c,
					castTime = (castSeconds(s.id, spellName)), overAmount = currentTraits(spellName, s.id).overAmount,
					cd = baseCooldown(currentRankID(spellName, s.id)) }
			end
		end
		local ok, lines = pcall(profile.guide, info)
		if ok and type(lines) == "table" and #lines > 0 then
			local out = { ("|cff99ccff%s:|r"):format(spec.title or spec.name) }
			for _, l in ipairs(lines) do out[#out + 1] = "|cff99ccff" .. l .. "|r" end
			for _, t in ipairs(tips) do out[#out + 1] = t end
			tips = out
		elseif not ok then
			tips[#tips + 1] = "|cffff5555Guide error:|r " .. tostring(lines)
		end
	end

	local header = perManaView and "Per mana" or energyView and "/10 en." or "Per sec"
	return list, summary, tips, header
end
