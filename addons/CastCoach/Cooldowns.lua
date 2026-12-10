-- CastCoach cooldowns: for spells with a long cooldown, how often you used them
-- and how long they sat ready but unused while you were in combat.
--
-- Live cooldown timers are secret in combat on Forever, but each spell's base
-- cooldown is readable, so readiness is worked out from your own cast times.
-- A spell is tracked from the first time you cast it (then remembered).

local ADDON, ns = ...
local isSecret = ns.isSecret

local MIN_COOLDOWN = 20 -- seconds; shorter ones are rotation spells, not cooldowns

local readyAt = {}  -- [spell name] = GetTime() when it's ready again (0 = ready)
local combatStart   -- GetTime() when the current fight started

local function baseCooldown(id)
	if not GetSpellBaseCooldown then return nil end
	local ok, ms = pcall(GetSpellBaseCooldown, id)
	if ok and not isSecret(ms) and type(ms) == "number" and ms > 0 then return ms / 1000 end
end

local function known()
	ns.DB.cdSpells = ns.DB.cdSpells or {}
	return ns.DB.cdSpells
end

-- bucket.cds[name] = { id, cd, casts, ready = seconds ready-but-unused in combat }
local function entry(bucket, name, info)
	bucket.cds = bucket.cds or {}
	local e = bucket.cds[name]
	if not e then
		e = { id = info.id, cd = info.cd, casts = 0, ready = 0 }
		bucket.cds[name] = e
	end
	return e
end

-- Add the time `name` was ready (and unused) between the fight start and `now`.
local function addReadyTime(bucket, name, info, now)
	local from = math.max(combatStart or now, readyAt[name] or 0)
	if now > from then
		local e = entry(bucket, name, info)
		e.ready = e.ready + (now - from)
	end
end

table.insert(ns.castListeners, function(c, bucket)
	local cd = baseCooldown(c.id)
	if cd and cd >= MIN_COOLDOWN then
		known()[c.name] = { id = c.id, cd = cd }
	end
	local info = known()[c.name]
	if not info then return end
	local now = GetTime()
	if bucket then
		addReadyTime(bucket, c.name, info, now)
		local e = entry(bucket, c.name, info)
		e.casts = e.casts + 1
	end
	readyAt[c.name] = now + info.cd
end)

table.insert(ns.combatStartListeners, function()
	combatStart = GetTime()
end)

table.insert(ns.combatStopListeners, function(bucket)
	local now = GetTime()
	for name, info in pairs(known()) do
		addReadyTime(bucket, name, info, now)
	end
	combatStart = nil
end)

table.insert(ns.mergers, function(dst, src)
	for name, c in pairs(src.cds or {}) do
		local e = entry(dst, name, c)
		e.casts = e.casts + c.casts
		e.ready = e.ready + c.ready
		e.cd = c.cd
	end
end)

-- ------------------------------------------------------------ view
function ns.CooldownRows(b)
	local rows = {}
	for name, c in pairs(b.cds or {}) do
		local missed = math.floor(c.ready / c.cd)
		local possible = c.casts + missed
		rows[#rows + 1] = {
			name = name, id = c.id, c = c.casts, cd = c.cd, ready = c.ready, missed = missed,
			usage = possible > 0 and c.casts / possible or 0,
		}
	end
	table.sort(rows, function(a, b2)
		if a.missed ~= b2.missed then return a.missed > b2.missed end
		return a.name < b2.name
	end)
	for _, r in ipairs(rows) do r.share = r.usage end -- bar shows usage
	return rows
end

function ns.CooldownTips(b, rows)
	if #rows == 0 then
		return { "No cooldowns tracked yet. A spell with a cooldown of 20 seconds or more is tracked from the first time you cast it." }
	end
	local tips = {}
	local worst = rows[1]
	if worst.missed >= 1 then
		tips[#tips + 1] = ("%s sat ready for %s of combat: about %d more use%s. Some cooldowns are situational (fears, escapes), but damage and healing cooldowns usually pay off when used on cooldown."):format(
			worst.name, ns.fmtTime(worst.ready), worst.missed, worst.missed == 1 and "" or "s")
	end
	local good = {}
	for _, r in ipairs(rows) do
		if r.c >= 2 and r.usage >= 0.8 then good[#good + 1] = r.name end
	end
	if #good > 0 then
		tips[#tips + 1] = "Used well: " .. table.concat(good, ", ") .. "."
	end
	tips[#tips + 1] = "|cff888888Uses each spell's base cooldown; talents that shorten it aren't counted.|r"
	return tips
end
