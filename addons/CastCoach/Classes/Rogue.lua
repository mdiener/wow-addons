-- CastCoach rogue profile. General rules come from how the class plays;
-- every number in the guide comes from your own fights.
--
-- One profile for now: before level 10 there are no talents, and what
-- changes the play is the weapon (a dagger means Backstab). Talent specs
-- (Combat, Assassination, Subtlety) can split off later.

local ADDON, ns = ...
local fmt, fmt1 = ns.fmt, ns.fmt1

local DAGGER = 15 -- weapon subclass

-- combo point builders and finishers, for the per-fight patterns
local BUILDERS = { "Sinister Strike", "Backstab", "Gouge", "Hemorrhage", "Ghostly Strike", "Ambush", "Garrote", "Cheap Shot" }
local FINISHERS = { "Eviscerate", "Slice and Dice", "Rupture", "Kidney Shot", "Expose Armor" }

-- true / false, or nil if the game won't say
local function mainHandIsDagger()
	if not GetInventoryItemID or not C_Item or not C_Item.GetItemInfoInstant then return nil end
	local okID, id = pcall(GetInventoryItemID, "player", 16)
	if not okID or not id or ns.isSecret(id) then return nil end
	local ok, _, _, _, _, _, classID, subclassID = pcall(C_Item.GetItemInfoInstant, id)
	if not ok or ns.isSecret(classID) or ns.isSecret(subclassID) or classID ~= 2 then return nil end
	return subclassID == DAGGER
end

local function casts(f, names)
	local n = 0
	for _, name in ipairs(names) do
		local s = f.spells and f.spells[name]
		if s then n = n + (s.c or 0) end
	end
	return n
end

local function pct(x) return math.floor(x * 100 + 0.5) end

-- info: see Classes/Priest.lua; also info.fights (stored fights in the
-- view), info.melee and info.perFight (damage per fight), info.fightLength.
local function rogueGuide(info)
	local g = {}
	local ss, bs = info.spell("Sinister Strike"), info.spell("Backstab")
	local gouge, evis = info.spell("Gouge"), info.spell("Eviscerate")
	local dagger = mainHandIsDagger()
	if dagger == nil then dagger = bs ~= nil end

	-- combo points: builders per finisher, and what one point is worth
	local fights, built, wasted, builders, finishers = info.fights or {}, 0, 0, 0, 0
	for _, f in ipairs(fights) do
		local nb, nf = casts(f, BUILDERS), casts(f, FINISHERS)
		builders, finishers = builders + nb, finishers + nf
		if nb > 0 then
			built = built + 1
			if nf == 0 then wasted = wasted + 1 end
		end
	end
	local k = (finishers > 0 and builders > 0) and builders / finishers or nil
	local cp = (evis and k) and evis.perCast / k or 0 -- damage a combo point turns into

	-- opener
	if info.spell("Pick Pocket") then
		g[#g + 1] = "Pick Pocket humanoids before you open: it's free money."
	end
	if dagger and bs then
		local line = "Open from Stealth with Backstab from behind"
		if ss and bs.perCast > ss.perCast then
			line = line .. (": it's your biggest hit (about %s vs %s for Sinister Strike)"):format(fmt(bs.perCast), fmt(ss.perCast))
		end
		g[#g + 1] = line .. "."
	elseif dagger == false and bs then
		g[#g + 1] = "Your main hand isn't a dagger, so no Backstab: open with Sinister Strike."
	end

	-- builder: Sinister Strike is the one you can always use
	if ss and ss.cost and ss.cost > 0 then
		local limits = {}
		if bs and dagger then limits[#limits + 1] = "Backstab needs you behind the mob" end
		if gouge then
			limits[#limits + 1] = gouge.cd and ("Gouge has a %s cooldown"):format(ns.fmtTime(gouge.cd)) or "Gouge has a cooldown"
		end
		local line = "Builder: Sinister Strike, the one you can always use"
		if #limits > 0 then line = line .. " (" .. table.concat(limits, ", and ") .. ")" end
		line = line .. (". Each hit is about %s"):format(fmt(ss.perCast))
		if cp > 0 then line = line .. (", plus a combo point worth about %s through Eviscerate"):format(fmt(cp)) end
		g[#g + 1] = line .. (". Energy is the limit, not the spell: whenever you have %s energy and aren't finishing, Sinister Strike."):format(fmt(ss.cost))
	end

	-- Gouge -> Backstab, against the two Sinister Strikes that give the same points
	if dagger and gouge and bs and ss and ss.cost and ss.cost > 0 and gouge.cost and bs.cost then
		local pair, two = gouge.perCast + bs.perCast, 2 * ss.perCast
		local extra = gouge.cost + bs.cost - 2 * ss.cost -- energy past two Sinister Strikes
		local extraWorth = extra * (ss.perCast + cp) / ss.cost
		-- auto attack is off from Gouge until Backstab: at least one global cooldown
		local swings = (info.melee and info.fightLength and info.fightLength > 0) and info.melee / info.fightLength or 0
		local gain = pair - two - extraWorth - swings
		local head = ("Gouge, step behind, Backstab: about %s for 2 combo points, vs %s for two Sinister Strikes"):format(fmt(pair), fmt(two))
		local costs = ("%s more energy (worth about %s)"):format(fmt(extra), fmt(extraWorth))
		if swings > 0 then costs = costs .. (" and at least a second without auto attack (about %s)"):format(fmt(swings)) end
		local cdText = gouge.cd and (" Gouge's %s cooldown makes it an extra, not your builder."):format(ns.fmtTime(gouge.cd)) or ""
		if gain > 0.05 * pair then
			g[#g + 1] = ("%s. After %s, it's about %s ahead: do it when Gouge is ready.%s"):format(head, costs, fmt(gain), cdText)
		elseif gain < -0.05 * pair then
			g[#g + 1] = ("%s. After %s, it's about %s behind: as damage, Sinister Strike wins. Gouge is for a few seconds of not getting hit, or stopping a cast."):format(head, costs, fmt(-gain))
		else
			g[#g + 1] = ("%s. After %s, it's about even as damage. Use Gouge for what it's for: a few seconds of not getting hit, or stopping a cast.%s"):format(head, costs, cdText)
		end
	elseif gouge and not bs then
		g[#g + 1] = "Gouge is for stopping the mob's hits or a cast, not for damage: it turns off your auto attack."
	end

	-- finisher: Eviscerate, and combo points left on dead mobs
	if evis then
		local line = ("Finisher: Eviscerate, about %s a cast"):format(fmt(evis.perCast))
		if k then
			line = line .. (" after about %s builders (roughly %s per combo point)"):format(fmt1(k), fmt(cp))
		end
		g[#g + 1] = line .. ". On a mob that's nearly dead, finish now instead of building another point: combo points die with the mob."
	end
	if built >= 5 and wasted / built >= 0.1 then
		g[#g + 1] = ("In %d of %d fights (%d%%) you built combo points and never spent them: the mob died first. Eviscerate earlier, even at 2-3 points, when it's low."):format(
			wasted, built, pct(wasted / built))
	end

	-- white damage
	if info.melee and info.perFight and info.perFight > 0 then
		local share = info.melee / info.perFight
		if share >= 0.25 then
			g[#g + 1] = ("Auto attack is %d%% of your damage: stay in melee and keep swinging. Anything that stops it (Gouge, Throw, chasing) costs you."):format(pct(share))
		end
	end

	-- Throw
	if info.spell("Throw") then
		g[#g + 1] = "Throw is for pulling (one mob out of a group, or a runner), not for damage: in melee it stops your swings."
	end
	return g
end

local rogueSpells = {
	-- a control tool first: kept as you use it; the guide weighs Gouge -> Backstab
	["Gouge"] = { utility = true },
	["Sinister Strike"] = { note = "Your builder: 1 combo point a hit." },
	["Backstab"] = { note = "From behind with a dagger: your opener, or after Gouge." },
	["Eviscerate"] = { note = "Combo points die with the mob: spend them before it does." },
	["Pick Pocket"] = { utility = true },
	["Sap"] = { utility = true },
	["Kick"] = { utility = true },
	["Sprint"] = { utility = true },
	["Evasion"] = { utility = true },
	["Vanish"] = { utility = true },
	["Distract"] = { utility = true },
}

ns.RegisterSpecs("ROGUE", {
	{
		key = "rogue", name = "Rogue", title = "Rogue",
		profile = {
			spells = rogueSpells,
			guide = rogueGuide,
		},
	},
})
