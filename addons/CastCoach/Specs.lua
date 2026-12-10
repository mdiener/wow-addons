-- CastCoach specs: you tell CastCoach what you're playing ("now I'm a shadow
-- priest") with the Spec button, and the coach uses that class profile:
-- spell rules the tooltips can't express, how to weigh mana vs kill speed,
-- and a short guide whose numbers come from your own fights.
--
-- It's a switch, not a filter: every fight still counts for every spec.
-- Class files (Classes/*.lua) register their specs with ns.RegisterSpecs.

local ADDON, ns = ...

local SPECS = {} -- [classFile] = { { key, name, profile }, ... }

-- profile fields (all optional):
--   spells[name] = {
--     finisher = true,   only as the killing blow: at most one per fight
--     note = "...",      shown in the plan row's tooltip
--     notInForm = id,    blocked while that form is active (Shadowform: Holy spells)
--     utility = true,    not a damage/heal choice: kept as you did it
--   }
--   damageTaken = "heal" damage you take is healed back with your own mana,
--                        so slow kills cost mana too (sustained plan)
--   guide(ctx) -> { lines }  general rules, filled in with your numbers
function ns.RegisterSpecs(class, list)
	SPECS[class] = list
end

function ns.SpecChoices()
	return SPECS[ns.class]
end

-- The spec you switched to, or nil for the general (class-less) coach.
function ns.CurrentSpec()
	local list = SPECS[ns.class]
	local key = ns.DB and ns.DB.settings and ns.DB.settings.spec
	if not list or not key then return nil end
	for _, s in ipairs(list) do
		if s.key == key then return s end
	end
end

function ns.CurrentProfile()
	local s = ns.CurrentSpec()
	return s and s.profile
end

-- Next spec in the list, then back to "General".
function ns.CycleSpec()
	local list = SPECS[ns.class]
	if not list then return end
	local S = ns.DB.settings
	local nextKey
	if not S.spec then
		nextKey = list[1].key
	else
		for i, s in ipairs(list) do
			if s.key == S.spec then nextKey = list[i + 1] and list[i + 1].key break end
		end
	end
	S.spec = nextKey
end

-- "Name Surname" on Forever (how the damage meter names you), else your name.
function ns.PlayerFullName()
	local name, surname
	if UnitNameUnmodified then name, surname = UnitNameUnmodified("player") end
	if not name then name, surname = UnitName("player") end
	if ns.isSecret(name) then return nil end
	if surname and not ns.isSecret(surname) and surname ~= "" then return name .. " " .. surname end
	return name
end
