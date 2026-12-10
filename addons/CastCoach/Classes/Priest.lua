-- CastCoach priest profiles. General rules come from how the class plays;
-- every number in the guide comes from your own fights.

local ADDON, ns = ...
local fmt, fmt1 = ns.fmt, ns.fmt1

local SHADOWFORM = 28

-- Guides get info (built by the planner, all per fight):
--   info.spell(name) -> { you, plan, perCast, cost, use, role, overAmount, castTime, cd } or nil
--   info.wand        -> { perSec, speed } or nil
--   info.backlash(name) -> total self-damage per fight from that spell, or 0
--   info.selfHeal    -> { taken, healed, rest, mana, healName } or nil
--   info.form        -> dominant form ID in these fights, or nil
--   info.sustain     -> true in the sustained plan
--   info.fights      -> the stored fights in view (per-fight numbers)

local function pct(x) return math.floor(x * 100 + 0.5) end
local function add(g, line) if line then g[#g + 1] = line end end

-- ------------------------------------------------------------ shared lines
-- Shadow Word: Pain: does it get to finish?
local function swpLine(info)
	local swp = info.spell("Shadow Word: Pain")
	if not (swp and swp.overAmount and swp.overAmount > 0) then return nil end
	local share = swp.perCast / swp.overAmount
	if share < 0.8 then
		return ("Shadow Word: Pain averages %s of its full %s (%d%%): mobs die before it finishes. On a mob that's already low, skip it and wand."):format(
			fmt(swp.perCast), fmt(swp.overAmount), pct(share))
	end
	return ("Shadow Word: Pain gets %d%% of its full damage: keep it up on every mob."):format(pct(math.min(1, share)))
end

-- Shadow Word: Death: finisher only
local function swdLine(info)
	if not info.spell("Shadow Word: Death") then return nil end
	local back = info.backlash("Shadow Word: Death")
	local line = "Shadow Word: Death only as the killing blow: if the mob survives it, you take the same damage."
	if back > 0 then line = line .. (" You took about %s a fight from it."):format(fmt(back)) end
	return line
end

-- a cast-time filler (Mind Flay, Smite) against the wand
local function fillerLine(info, name)
	local sp, wand = info.spell(name), info.wand
	if not sp then return nil end
	if not (wand and wand.perSec > 0) then return nil end
	local secs = math.max(sp.castTime or 1.5, 1.5)
	local extra = sp.perCast - wand.perSec * secs
	if extra <= 0 then
		return ("Filler: wand. %s does %s, but wanding those %.1fs does %s, so it isn't worth its mana."):format(
			name, fmt(sp.perCast), secs, fmt(wand.perSec * secs))
	elseif (sp.plan or 0) < 0.5 and info.sustain then
		return ("Filler: wand. %s adds %s over the wand per cast, for %s mana; only cast it when you have mana to spare (e.g. right after a kill)."):format(
			name, fmt(extra), fmt(sp.use or sp.cost))
	elseif (sp.plan or 0) < 0.5 then
		return ("Filler: wand. %s adds only %s over wanding the same %.1fs; your other spells are a better use of the time."):format(name, fmt(extra), secs)
	end
	return ("Filler: %s (adds %s over the wand per cast); wand when you're low on mana. Plan: about %s a fight."):format(name, fmt(extra), fmt1(sp.plan))
end

-- slow kills cost mana too
local function selfHealLine(info)
	local sh = info.selfHeal
	if info.sustain and sh and sh.rest > 0 and sh.mana > 0 then
		return ("You take about %s a fight beyond what you heal during it; healing that back with %s costs about %s mana, so killing faster saves mana too (the plan counts it)."):format(
			fmt(sh.rest), sh.healName, fmt(sh.mana))
	end
end

-- ------------------------------------------------------------ shadow
local function shadowGuide(info)
	local g = {}
	local mb, swp = info.spell("Mind Blast"), info.spell("Shadow Word: Pain")
	local mf = info.spell("Mind Flay")
	local pws = info.spell("Power Word: Shield")

	-- opener
	if mb and swp then
		g[#g + 1] = "Open with Mind Blast while the mob runs to you (it has a cast time and is your biggest hit), then Shadow Word: Pain."
	elseif swp then
		g[#g + 1] = "Open with Shadow Word: Pain so it ticks for the whole fight."
	end

	add(g, swpLine(info))
	add(g, swdLine(info))
	if mf then
		add(g, fillerLine(info, "Mind Flay"))
	elseif info.wand and info.wand.perSec > 0 then
		g[#g + 1] = "Between spells, wand: it's free and doesn't stop your mana regen."
	end

	if pws then
		g[#g + 1] = "Shield yourself before the pull: it soaks the first hits and stops them pushing back Mind Blast and Mind Flay."
	end

	add(g, selfHealLine(info))

	if info.form == SHADOWFORM then
		g[#g + 1] = "In Shadowform you can't cast Holy spells (Smite, Holy Fire, heals), so the plan leaves them out."
	end
	return g
end

local HOLY_DAMAGE = { "Smite", "Holy Fire" }

local shadowSpells = {
	["Shadow Word: Death"] = { finisher = true, note = "Only as the killing blow: if the target survives, you take the same damage yourself." },
	["Mind Flay"] = { note = "A channel: once the mob is dead you can cut it short." },
	["Devouring Plague"] = { note = "Pays off on long fights: it heals you as it ticks." },
	["Power Word: Shield"] = { utility = "dmg" },
	["Psychic Scream"] = { utility = true },
	["Fade"] = { utility = true },
}
for _, name in ipairs(HOLY_DAMAGE) do shadowSpells[name] = { notInForm = SHADOWFORM } end

-- ------------------------------------------------------------ discipline
local HEALS = { "Power Word: Shield", "Penance", "Flash Heal", "Heal", "Greater Heal", "Lesser Heal", "Renew" }

-- Damage and healing per spell over the fights in view, from each fight's
-- own numbers; a spell is counted as a heal or as damage by what it did more
-- of in that fight (Penance goes on the mob or on you).
local function fightSums(info)
	local sums, F, taken = {}, 0, 0
	for _, f in ipairs(info.fights or {}) do
		F = F + 1
		taken = taken + ((f.surv and f.surv.taken) or 0)
		for name, s in pairs(f.spells or {}) do
			local c = s.c or 0
			if c > 0 and not s.pet then
				local e = sums[name] or { c = 0, m = 0, h = 0, d = 0, hc = 0, hm = 0, dc = 0, hf = 0, df = 0 }
				sums[name] = e
				e.c, e.m, e.h, e.d = e.c + c, e.m + (s.m or 0), e.h + (s.h or 0), e.d + (s.d or 0)
				if (s.h or 0) > (s.d or 0) then
					e.hc, e.hm, e.hf = e.hc + c, e.hm + (s.m or 0), e.hf + 1
				elseif (s.d or 0) > 0 then
					e.dc, e.df = e.dc + c, e.df + 1
				end
			end
		end
	end
	return sums, F, taken
end

local function discGuide(info)
	local g = {}
	local sums, F, taken = fightSums(info)
	local mb, hf, smite = info.spell("Mind Blast"), info.spell("Holy Fire"), info.spell("Smite")

	-- opener: the biggest cast-time spell goes out while the mob runs to you
	local opener
	for _, sp in ipairs({ { "Holy Fire", hf }, { "Mind Blast", mb }, { "Smite", smite } }) do
		if sp[2] and (sp[2].castTime or 0) > 0 and (not opener or sp[2].perCast > opener[2].perCast) then opener = sp end
	end
	if opener then
		g[#g + 1] = ("Open with %s while the mob runs to you: your biggest cast (about %s), and its cast time costs nothing before the mob reaches you."):format(
			opener[1], fmt(opener[2].perCast))
	end
	add(g, swpLine(info))
	if mb and mb.cost and mb.cost > 0 then
		g[#g + 1] = ("Mind Blast whenever it's ready: about %s for %s mana."):format(fmt(mb.perCast), fmt(mb.cost))
	end
	add(g, swdLine(info))
	if smite then
		add(g, fillerLine(info, "Smite"))
	elseif info.wand and info.wand.perSec > 0 then
		g[#g + 1] = "Between spells, wand: it's free and doesn't stop your mana regen."
	end

	-- Penance: damage on the mob, or a heal on you?
	local pen = sums["Penance"]
	local penInfo = info.spell("Penance")
	local penCost = penInfo and penInfo.cost
	if pen and penCost and penCost > 0 then
		local parts = {}
		if pen.dc > 0 then
			local per = pen.d / pen.dc
			local vs = (mb and mb.cost and mb.cost > 0) and ("; Mind Blast gets %s"):format(fmt1(mb.perCast / mb.cost)) or ""
			parts[#parts + 1] = ("on a mob it does about %s for %s mana (%s per mana%s)"):format(fmt(per), fmt(penCost), fmt1(per / penCost), vs)
		end
		if pen.hc > 0 then
			local per = pen.h / pen.hc
			parts[#parts + 1] = ("on you it heals about %s (%s per mana)"):format(fmt(per), fmt1(per / penCost))
		end
		if #parts > 0 then
			local line = "Penance: " .. table.concat(parts, ", and ") .. "."
			if pen.dc > 0 and pen.hc > 0 and (pen.h / pen.hc) > 2 * (pen.d / pen.dc) then
				line = line .. (" It's a heal that can also hurt: use it on yourself when you need healing, not for damage (you aimed it at the mob in %d of the %d fights you used it)."):format(
					pen.df, pen.df + pen.hf)
			end
			g[#g + 1] = line
		end
	end

	-- Power Word: Shield
	local pws = sums["Power Word: Shield"]
	if pws and pws.c > 0 and pws.h > 0 then
		local line = ("Shield yourself before the pull: it soaks about %s"):format(fmt(pws.h / pws.c))
		if F > 0 and taken > 0 then line = line .. (" of the %s you take a fight"):format(fmt(taken / F)) end
		g[#g + 1] = line .. ", and hits on it don't push back your casts. Weakened Soul allows one every 15 seconds."
	end

	-- heals, by healing per mana
	local heals = {}
	for _, name in ipairs(HEALS) do
		local e = sums[name]
		if e then
			local c, m = e.c, e.m
			if name == "Penance" then c, m = e.hc, e.hm end
			if c >= 3 and m > 0 and e.h > 0 then heals[#heals + 1] = { name = name, hpm = e.h / m } end
		end
	end
	if #heals >= 2 then
		table.sort(heals, function(a, b) return a.hpm > b.hpm end)
		local list = {}
		for _, h in ipairs(heals) do list[#list + 1] = ("%s %s"):format(h.name, fmt1(h.hpm)) end
		g[#g + 1] = ("Healing per mana: %s. When you have to heal, the first ones get the most from your mana."):format(table.concat(list, ", "))
	end

	add(g, selfHealLine(info))
	return g
end

local discSpells = {
	["Shadow Word: Death"] = { finisher = true, note = "Only as the killing blow: if the target survives, you take the same damage yourself." },
	["Penance"] = { split = true, note = "Damage on a mob or a heal on you: this plan only counts the casts of its kind (by what it hit in each fight)." },
	["Holy Fire"] = { note = "A good opener: cast it while the mob runs to you." },
	["Power Word: Shield"] = { utility = "dmg" },
	["Psychic Scream"] = { utility = true },
	["Fade"] = { utility = true },
}

ns.RegisterSpecs("PRIEST", {
	{
		key = "shadow", name = "Shadow", title = "Shadow priest",
		profile = {
			spells = shadowSpells,
			damageTaken = "heal",
			guide = shadowGuide,
		},
	},
	{
		key = "disc", name = "Discipline", title = "Discipline priest",
		profile = {
			spells = discSpells,
			damageTaken = "heal",
			guide = discGuide,
		},
	},
})
