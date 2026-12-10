-- CastCoach survival & utility: damage you took (by ability and mob, flagged
-- avoidable/deadly), deaths, interrupts and dispels. In a group it also keeps
-- what each member took, so a healer can see who stood in bad stuff.
--
-- Verified solo on Forever: damage taken per ability incl. mob name and the
-- avoidable/deadly flags. Group data, avoidable totals and deaths use the same
-- meter API but are still unconfirmed until a dungeon run.

local ADDON, ns = ...
local isSecret = ns.isSecret
local DM = C_DamageMeter

local T = Enum.DamageMeterType or {}
local TAKEN = T.DamageTaken or 7
local AVOIDABLE = T.AvoidableDamageTaken or 8
local DEATHS = T.Deaths or 9
local INTERRUPTS = T.Interrupts or 5
local DISPELS = T.Dispels or 6

local MAX_HITS_PER_FIGHT = 12

local function num(v) return (not isSecret(v) and type(v) == "number") and v or 0 end
local function str(v) return (not isSecret(v) and type(v) == "string" and v ~= "") and v or nil end
local function flag(v) return not isSecret(v) and v == true end

local function emptySurv()
	return { taken = 0, avoid = 0, deaths = 0, interrupts = 0, dispels = 0, hits = {}, group = {} }
end

-- ------------------------------------------------------------ merging
local function mergeSurv(dst, src)
	if not src.surv then return end
	dst.surv = dst.surv or emptySurv()
	local d, s = dst.surv, src.surv
	for _, k in ipairs({ "taken", "avoid", "deaths", "interrupts", "dispels" }) do
		d[k] = d[k] + (s[k] or 0)
	end
	for key, h in pairs(s.hits or {}) do
		local x = d.hits[key]
		if not x then
			x = { id = h.id, name = h.name, mob = h.mob, amount = 0 }
			d.hits[key] = x
		end
		x.amount = x.amount + h.amount
		x.avoid = x.avoid or h.avoid
		x.deadly = x.deadly or h.deadly
	end
	for name, g in pairs(s.group or {}) do
		local x = d.group[name]
		if not x then
			x = { class = g.class, taken = 0, avoid = 0, deaths = 0, me = g.me }
			d.group[name] = x
		end
		x.taken, x.avoid, x.deaths = x.taken + g.taken, x.avoid + g.avoid, x.deaths + g.deaths
	end
end
table.insert(ns.mergers, mergeSurv)

local function trimHits(surv)
	local list = {}
	for key, h in pairs(surv.hits) do list[#list + 1] = { key = key, amount = h.amount } end
	if #list <= MAX_HITS_PER_FIGHT then return end
	table.sort(list, function(a, b) return a.amount > b.amount end)
	for i = MAX_HITS_PER_FIGHT + 1, #list do surv.hits[list[i].key] = nil end
end

-- ------------------------------------------------------------ reading the meter
-- Your own source for a meter type: table, nil if none, false while secret.
local function mine(sid, meterType)
	local ok, src = pcall(DM.GetCombatSessionSourceFromID, sid, meterType, UnitGUID("player"))
	if not ok or type(src) ~= "table" then return nil end
	if isSecret(src.totalAmount) then return false end
	return src
end

-- The whole session (all sources) for a meter type.
local function everyone(sid, meterType)
	local ok, session = pcall(DM.GetCombatSessionFromID, sid, meterType)
	if not ok or type(session) ~= "table" then return nil end
	if isSecret(session.totalAmount) then return false end
	return session
end

local function read(sid)
	if not DM then return nil end
	local taken, avoid = mine(sid, TAKEN), mine(sid, AVOIDABLE)
	local deaths, interrupts, dispels = mine(sid, DEATHS), mine(sid, INTERRUPTS), mine(sid, DISPELS)
	if taken == false or avoid == false or deaths == false or interrupts == false or dispels == false then return false end

	local d = emptySurv()
	d.taken = taken and num(taken.totalAmount) or 0
	d.avoid = avoid and num(avoid.totalAmount) or 0
	d.deaths = deaths and num(deaths.totalAmount) or 0
	d.interrupts = interrupts and num(interrupts.totalAmount) or 0
	d.dispels = dispels and num(dispels.totalAmount) or 0

	-- what hit you, by ability + mob
	for _, sp in pairs(taken and taken.combatSpells or {}) do
		if type(sp) == "table" and not isSecret(sp.spellID) and type(sp.spellID) == "number" then
			local amount = num(sp.totalAmount)
			if amount > 0 then
				local details = type(sp.combatSpellDetails) == "table" and sp.combatSpellDetails or {}
				local mob = str(details.unitName) or str(sp.creatureName) or "Unknown"
				local name = ns.spellName(sp.spellID)
				local key = name .. "|" .. mob
				local h = d.hits[key] or { id = sp.spellID, name = name, mob = mob, amount = 0 }
				h.amount = h.amount + amount
				h.avoid = h.avoid or flag(sp.isAvoidable)
				h.deadly = h.deadly or flag(sp.isDeadly)
				d.hits[key] = h
			end
		end
	end

	-- every group member's damage taken, avoidable damage and deaths
	if IsInGroup() then
		for field, meterType in pairs({ taken = TAKEN, avoid = AVOIDABLE, deaths = DEATHS }) do
			local session = everyone(sid, meterType)
			if session == false then return false end
			for _, src in pairs(session and session.combatSources or {}) do
				local name, class = type(src) == "table" and str(src.name), type(src) == "table" and str(src.classFilename)
				if name and class then -- players only
					local g = d.group[name] or { class = class, taken = 0, avoid = 0, deaths = 0, me = flag(src.isLocalPlayer) }
					g[field] = g[field] + num(src.totalAmount)
					d.group[name] = g
				end
			end
		end
	end
	return d
end

local function apply(fight, data)
	local holder = { surv = data }
	mergeSurv(fight, holder)
	trimHits(fight.surv)
end
table.insert(ns.extraReaders, { read = read, apply = apply })

-- ------------------------------------------------------------ view
function ns.SurvivalRows(b)
	local rows = {}
	local s = b.surv
	if not s or s.taken <= 0 then return rows, s or emptySurv() end
	for _, h in pairs(s.hits) do
		rows[#rows + 1] = {
			name = h.mob .. " - " .. h.name, id = h.id, amount = h.amount,
			share = h.amount / s.taken, avoid = h.avoid, deadly = h.deadly,
			perSec = b.time > 0 and h.amount / b.time or nil,
		}
	end
	table.sort(rows, function(a, c) return a.amount > c.amount end)
	return rows, s
end

local function pct(x) return math.floor(x * 100 + 0.5) end

function ns.SurvivalTips(b, rows, s)
	local tips = {}
	if s.taken <= 0 then
		return { "No damage taken recorded in this view yet. It appears a moment after each fight ends." }
	end

	if s.avoid > 0 then
		local worst
		for _, r in ipairs(rows) do if r.avoid then worst = r break end end
		tips[#tips + 1] = ("%d%% of your damage taken was avoidable%s. Moving out of it saves your health and your healer's mana."):format(
			pct(s.avoid / s.taken), worst and (", mostly " .. worst.name) or "")
	end

	if s.deaths > 0 then
		local deadly
		for _, r in ipairs(rows) do if r.deadly then deadly = r break end end
		tips[#tips + 1] = ("You died %d time%s here.%s"):format(s.deaths, s.deaths == 1 and "" or "s",
			deadly and (" Watch for " .. deadly.name .. ": the game flags it as deadly.") or "")
	end

	if rows[1] and rows[1].share >= 0.5 and not rows[1].avoid then
		tips[#tips + 1] = ("Biggest single source: %s (%d%% of the damage you took)."):format(rows[1].name, pct(rows[1].share))
	end

	-- group view: who took the hits
	local members, total = {}, 0
	for name, g in pairs(s.group or {}) do
		members[#members + 1] = { name = name, g = g }
		total = total + g.taken
	end
	if #members > 1 and total > 0 then
		table.sort(members, function(a, c) return a.g.taken > c.g.taken end)
		tips[#tips + 1] = ("Group: %s took the most damage (%d%%)."):format(members[1].name, pct(members[1].g.taken / total))
		table.sort(members, function(a, c) return a.g.avoid > c.g.avoid end)
		if members[1].g.avoid > 0 then
			tips[#tips + 1] = ("%s took the most avoidable damage (%s)."):format(members[1].name, ns.fmt(members[1].g.avoid))
		end
		local dead = {}
		for _, m in ipairs(members) do
			if m.g.deaths > 0 then dead[#dead + 1] = ("%s (%d)"):format(m.name, m.g.deaths) end
		end
		if #dead > 0 then tips[#tips + 1] = "Deaths: " .. table.concat(dead, ", ") .. "." end
	end
	return tips
end
