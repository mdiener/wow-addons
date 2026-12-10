-- CastCoach mana tracker. Your current mana is hidden from addons on Forever,
-- but (verified with the probe) these are readable:
--   * max mana (UnitPowerMax), in and out of combat
--   * regen per second while not casting / while casting (GetManaRegen),
--     out of combat only; it already includes Spirit Tap and drinking
-- Together with the listed cost of every spell you cast, that's enough to
-- rebuild your mana bar and, more importantly for planning, to measure how
-- much mana comes back between pulls and how fast you regen in a fight.

local ADDON, ns = ...
local isSecret = ns.isSecret

local MANA = (Enum.PowerType and Enum.PowerType.Mana) or 0
local FSR = 5            -- the five-second rule: casting regen applies for 5s after spending mana
local MAX_DOWNTIME = 600 -- a longer break isn't "between pulls"

local M = {
	est = nil,           -- estimated current mana (nil until we know you're full once)
	max = nil,           -- max mana
	idle = nil,          -- regen per second while not casting (last readable value)
	cast = nil,          -- regen per second within 5s of spending mana
	lastSpend = -100,    -- GetTime() of your last mana-costing cast
	sinceSpend = 0,      -- regen since then: once it reaches max mana, you're full
	between = 0,         -- regen since the last fight ended
	betweenSecs = 0,
	afterFight = false,  -- false until the first fight this login has ended
}
ns.Mana = M

local function readMax()
	local ok, v = pcall(UnitPowerMax, "player", MANA)
	if ok and not isSecret(v) and type(v) == "number" and v > 0 then M.max = v end
end

local function readRegen()
	if not GetManaRegen then return end
	local ok, idle, casting = pcall(GetManaRegen)
	if ok and not isSecret(idle) and not isSecret(casting) and type(idle) == "number" and type(casting) == "number" then
		M.idle, M.cast = idle, casting
	end
end

local function rate(now)
	if not M.idle then return 0 end
	if now - M.lastSpend < FSR then return M.cast or 0 end
	return M.idle
end

local lastTick
local function tick()
	local now = GetTime()
	local inCombat = InCombatLockdown()
	readMax()
	if not inCombat then readRegen() end -- in combat the last values carry on
	local dt = lastTick and (now - lastTick) or 0
	lastTick = now
	if dt <= 0 or dt > 10 then return end -- loading screens etc.

	local gain = rate(now) * dt
	if not inCombat and M.afterFight then
		M.betweenSecs = M.betweenSecs + dt
		if M.betweenSecs <= MAX_DOWNTIME then M.between = M.between + gain end
	end
	M.sinceSpend = math.min(M.sinceSpend + gain, M.max or math.huge)
	if M.est then M.est = math.min(M.max or math.huge, M.est + gain) end
	-- enough regen since your last spell to fill the whole bar: you're full
	if M.max and M.sinceSpend >= M.max then M.est = M.max end
end

local ticker = CreateFrame("Frame")
local acc = 0
ticker:SetScript("OnUpdate", function(self, elapsed)
	acc = acc + elapsed
	if acc >= 1 then
		acc = 0
		if ns.DB then tick() end
	end
end)

-- ------------------------------------------------------------ hooks
-- The five-second rule, measured: how long regen is actually paused in a
-- fight. Spells cast close together share one pause, so this depends on how
-- you space your casts. Per fight: fsrSecs (paused seconds inside the
-- fight), fsrCasts (mana spells that paused it), fsrPulls.
local fightStart, fightBucket
local function pausedBetween(from, to) -- the pause after a spend at `from`, inside the fight, up to `to`
	if not fightStart then return 0 end
	return math.max(0, math.min(from + FSR, to) - math.max(from, fightStart))
end

table.insert(ns.castListeners, function(c)
	if c.pt == 0 and c.cost and c.cost > 0 then
		tick()
		local now = GetTime()
		if fightBucket then
			local m = fightBucket.mana
			if m then
				m.fsrSecs = (m.fsrSecs or 0) + pausedBetween(M.lastSpend, now)
				m.fsrCasts = (m.fsrCasts or 0) + 1
			end
		end
		M.lastSpend = now
		M.sinceSpend = 0
		if M.est then M.est = math.max(0, M.est - c.cost) end
	end
end)

-- Per fight (merged like everything else):
-- bucket.mana = { pulls, max, idle, cast (sums of the values at the pull),
--                 known, start (pulls with a known mana estimate, its sum),
--                 betweenN, between, betweenSecs (regen in the downtime before pulls) }
local function manaEntry(bucket)
	local m = bucket.mana
	if not m then
		m = { pulls = 0, max = 0, idle = 0, cast = 0, known = 0, start = 0, betweenN = 0, between = 0, betweenSecs = 0 }
		bucket.mana = m
	end
	return m
end

table.insert(ns.combatStartListeners, function(bucket)
	tick()
	if M.max and M.idle then
		local m = manaEntry(bucket)
		m.pulls = m.pulls + 1
		m.max, m.idle, m.cast = m.max + M.max, m.idle + M.idle, m.cast + (M.cast or 0)
		if M.est then
			m.known, m.start = m.known + 1, m.start + M.est
		end
		-- a spell that started the pull (cast just before combat) pauses it too
		fightStart, fightBucket = GetTime(), bucket
		if fightStart - M.lastSpend < FSR then m.fsrCasts = (m.fsrCasts or 0) + 1 end
		if M.afterFight and M.betweenSecs > 0 then
			m.betweenN = m.betweenN + 1
			-- you can't bank more than a full bar between two pulls
			m.between = m.between + math.min(M.max, M.between)
			m.betweenSecs = m.betweenSecs + math.min(M.betweenSecs, MAX_DOWNTIME)
		end
	end
	M.between, M.betweenSecs = 0, 0
end)

table.insert(ns.combatStopListeners, function()
	tick()
	local m = fightBucket and fightBucket.mana
	if m then
		m.fsrSecs = (m.fsrSecs or 0) + pausedBetween(M.lastSpend, GetTime())
		m.fsrPulls = (m.fsrPulls or 0) + 1
	end
	fightStart, fightBucket = nil, nil
	M.afterFight = true
	M.between, M.betweenSecs = 0, 0
end)

table.insert(ns.mergers, function(dst, src)
	if not src.mana then return end
	local d = manaEntry(dst)
	for k, v in pairs(src.mana) do
		if type(v) == "number" then d[k] = (d[k] or 0) + v end
	end
end)

-- Averages for a bucket, or nil without enough tracked pulls.
-- Falls back to the live values for max mana and regen.
function ns.ManaFacts(b, minPulls)
	local m = b.mana
	local f = {}
	if m and m.pulls >= (minPulls or 3) then
		f.pulls = m.pulls
		f.max, f.idle, f.cast = m.max / m.pulls, m.idle / m.pulls, m.cast / m.pulls
		if m.known > 0 then f.start = m.start / m.known end
		if (m.fsrPulls or 0) >= (minPulls or 3) and (m.fsrCasts or 0) > 0 then
			f.pausePer = m.fsrSecs / m.fsrCasts -- seconds of paused regen per mana spell
			f.pausePulls = m.fsrPulls
		end
		if m.betweenN >= (minPulls or 3) then
			f.between, f.betweenSecs = m.between / m.betweenN, m.betweenSecs / m.betweenN
		end
		return f
	end
	readMax()
	if not InCombatLockdown() then readRegen() end
	if M.max and M.idle then
		return { live = true, max = M.max, idle = M.idle, cast = M.cast or 0 }
	end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function()
	readMax()
	readRegen()
	lastTick = GetTime()
end)
