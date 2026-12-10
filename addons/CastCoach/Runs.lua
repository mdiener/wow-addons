-- CastCoach run reports: when you walk out of a dungeon, summarize the run and
-- compare it with your previous run and your bests in the same dungeon.

local ADDON, ns = ...

local MAX_RUNS = 300
local TOP_N = 3

-- ------------------------------------------------------------ data
local function topSpells(rows)
	local out = {}
	for i = 1, math.min(TOP_N, #rows) do
		local r = rows[i]
		out[i] = { name = r.name, id = r.id, amount = r.amount, share = r.share }
	end
	return out
end

-- Build (or update) the run record for a dungeon session.
-- show = true opens the report window afterwards.
function ns.FinalizeRun(session, show)
	local DB = ns.DB
	if not session or not session.instance then return end

	local b, lastT = ns.newBucket(), nil
	for i = #DB.fights, 1, -1 do
		local f = DB.fights[i]
		if f.t < session.start then break end
		if f.ctx == "dungeon" then
			ns.MergeInto(b, f)
			lastT = lastT or f.t
		end
	end
	if b.fights == 0 then return end

	local dmgRows, dmgTotals = ns.BuildRows(b, "dmg")
	local healRows, healTotals = ns.BuildRows(b, "heal")
	local run = {
		id = session.start,
		instance = session.instance,
		level = UnitLevel("player"),
		start = session.start,
		finish = lastT,
		fights = b.fights,
		combat = b.time,
		dmg = dmgTotals.amount,
		heal = healTotals.heal,
		absorb = healTotals.absorb,
		taken = b.surv and b.surv.taken or 0,
		avoid = b.surv and b.surv.avoid or 0,
		deaths = b.surv and b.surv.deaths or 0,
		dispels = b.surv and b.surv.dispels or 0,
		interrupts = b.surv and b.surv.interrupts or 0,
		top = { dmg = topSpells(dmgRows), heal = topSpells(healRows) },
	}

	DB.runs = DB.runs or {}
	local index
	for i = #DB.runs, 1, -1 do
		if DB.runs[i].id == run.id then index = i break end
	end
	if index then
		DB.runs[index] = run
	else
		DB.runs[#DB.runs + 1] = run
		while #DB.runs > MAX_RUNS do table.remove(DB.runs, 1) end
		index = #DB.runs
	end

	if show and DB.settings.runPopup ~= false then ns.ShowRun(index) end
end

local function runTime(r) return math.max(0, (r.finish or r.start) - r.start) end
local function dps(r) return r.combat > 0 and r.dmg / r.combat or 0 end
local function hps(r) return r.combat > 0 and (r.heal + r.absorb) / r.combat or 0 end

local function previousRun(runs, index)
	for i = index - 1, 1, -1 do
		if runs[i].instance == runs[index].instance then return runs[i] end
	end
end

-- Best value among the OTHER runs of the same dungeon. Zero is skipped (an
-- empty value) unless zero is the ideal, like deaths or avoidable damage.
local function bestOther(runs, index, fn, lowerIsBetter, zeroIsBest)
	local best
	for i, r in ipairs(runs) do
		if i ~= index and r.instance == runs[index].instance then
			local v = fn(r)
			if (v > 0 or zeroIsBest) and (not best or (lowerIsBetter and v < best) or (not lowerIsBetter and v > best)) then best = v end
		end
	end
	return best
end

-- ------------------------------------------------------------ window
local WIDTH = 420
local LINE_H = 16
local COL_RIGHT = { 236, 320, 404 } -- right edges (from the window's left) of This run / Last run / Best
local frame, title, subtitle, prevBtn, nextBtn, topText, bestText
local lines = {}
local shownIndex

local METRICS = {
	{ label = "Level",          get = function(r) return r.level end, fmt = tostring },
	{ label = "Run time",       get = runTime, fmt = ns.fmtTime, lowerIsBetter = true, compare = true },
	{ label = "Fights",         get = function(r) return r.fights end, fmt = tostring },
	{ label = "Time in combat", get = function(r) return r.combat end, fmt = ns.fmtTime },
	{ label = "Damage",         get = function(r) return r.dmg end, fmt = ns.fmt },
	{ label = "Damage / sec",   get = dps, fmt = ns.fmt1, compare = true },
	{ label = "Healing",        get = function(r) return r.heal + r.absorb end, fmt = ns.fmt },
	{ label = "  of which absorbed", get = function(r) return r.absorb end, fmt = ns.fmt },
	{ label = "Healing / sec",  get = hps, fmt = ns.fmt1, compare = true },
	{ label = "Damage taken",   get = function(r) return r.taken or 0 end, fmt = ns.fmt },
	{ label = "  avoidable",    get = function(r) return r.avoid or 0 end, fmt = ns.fmt, lowerIsBetter = true, compare = true, zeroIsBest = true },
	{ label = "Deaths",         get = function(r) return r.deaths or 0 end, fmt = tostring, lowerIsBetter = true, compare = true, zeroIsBest = true },
	{ label = "Dispels",        get = function(r) return r.dispels or 0 end, fmt = tostring },
	{ label = "Interrupts",     get = function(r) return r.interrupts or 0 end, fmt = tostring },
}

local function makeText(parent, template, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
	fs:SetJustifyH(justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end

local function createFrame()
	frame = CreateFrame("Frame", "CastCoachRunFrame", UIParent, "BackdropTemplate")
	frame:SetSize(WIDTH, 120 + (#METRICS + 1) * LINE_H + 90)
	frame:SetPoint("CENTER", 0, 120)
	frame:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		tile = true, tileSize = 16, edgeSize = 16,
		insets = { left = 4, right = 4, top = 4, bottom = 4 },
	})
	frame:SetBackdropColor(0.05, 0.05, 0.08, 0.95)
	frame:SetFrameStrata("DIALOG")
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
	tinsert(UISpecialFrames, "CastCoachRunFrame")

	title = makeText(frame, "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 14, -12)
	subtitle = makeText(frame, "GameFontDisableSmall")
	subtitle:SetPoint("TOPLEFT", 14, -34)

	local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -2, -2)

	-- column headers
	local y = -58
	local headers = { "This run", "Last run", "Best before" }
	for i, h in ipairs(headers) do
		local fs = makeText(frame, "GameFontNormalSmall", "RIGHT")
		fs:SetWidth(80)
		fs:SetPoint("TOPRIGHT", frame, "TOPLEFT", COL_RIGHT[i], y)
		fs:SetText(h)
	end
	for i, m in ipairs(METRICS) do
		local ly = y - i * LINE_H
		local line = { label = makeText(frame), cells = {} }
		line.label:SetPoint("TOPLEFT", 14, ly)
		line.label:SetText(m.label)
		for c = 1, 3 do
			local fs = makeText(frame, nil, "RIGHT")
			fs:SetWidth(80)
			fs:SetPoint("TOPRIGHT", frame, "TOPLEFT", COL_RIGHT[c], ly)
			line.cells[c] = fs
		end
		lines[i] = line
	end

	bestText = makeText(frame, "GameFontNormal")
	bestText:SetPoint("TOPLEFT", 14, y - (#METRICS + 1) * LINE_H - 4)

	topText = makeText(frame)
	topText:SetPoint("TOPLEFT", 14, y - (#METRICS + 2) * LINE_H - 8)
	topText:SetWidth(WIDTH - 28)
	topText:SetWordWrap(true)
	topText:SetSpacing(3)

	prevBtn = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	prevBtn:SetSize(90, 20)
	prevBtn:SetPoint("BOTTOMLEFT", 10, 10)
	prevBtn:SetText("< Older")
	prevBtn:SetScript("OnClick", function() ns.ShowRun(shownIndex - 1) end)
	nextBtn = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	nextBtn:SetSize(90, 20)
	nextBtn:SetPoint("LEFT", prevBtn, "RIGHT", 4, 0)
	nextBtn:SetText("Newer >")
	nextBtn:SetScript("OnClick", function() ns.ShowRun(shownIndex + 1) end)
end

local function spellList(list)
	local parts = {}
	for _, s in ipairs(list or {}) do
		parts[#parts + 1] = ("%s %d%%"):format(s.name, math.floor((s.share or 0) * 100 + 0.5))
	end
	return #parts > 0 and table.concat(parts, ", ") or "|cff999999none|r"
end

-- Show run number `index` (defaults to the newest).
function ns.ShowRun(index)
	local runs = ns.DB.runs or {}
	if #runs == 0 then
		ns.Print("No dungeon runs recorded yet. A report appears when you leave a dungeon.")
		return
	end
	index = math.max(1, math.min(index or #runs, #runs))
	if not frame then createFrame() end
	shownIndex = index

	local r = runs[index]
	local last = previousRun(runs, index)
	title:SetText(r.instance)
	subtitle:SetText(("%s · run %d of %d"):format(date("%a %d %b %Y, %H:%M", r.start), index, #runs))

	local newBests = {}
	for i, m in ipairs(METRICS) do
		local cells = lines[i].cells
		local v = m.get(r)
		local text = m.fmt(v)
		if last and m.compare then
			local lv = m.get(last)
			local better = (m.lowerIsBetter and v < lv) or (not m.lowerIsBetter and v > lv)
			local worse = (m.lowerIsBetter and v > lv) or (not m.lowerIsBetter and v < lv)
			if better then text = "|cff55ff55" .. text .. "|r" elseif worse then text = "|cffff7755" .. text .. "|r" end
		end
		cells[1]:SetText(text)
		cells[2]:SetText(last and m.fmt(m.get(last)) or "|cff999999-|r")
		if m.compare then
			local best = bestOther(runs, index, m.get, m.lowerIsBetter, m.zeroIsBest)
			cells[3]:SetText(best and m.fmt(best) or "|cff999999-|r")
			-- "new personal best" only for performance numbers, not for e.g. "0 deaths"
			if best and v > 0 and not m.zeroIsBest and ((m.lowerIsBetter and v < best) or (not m.lowerIsBetter and v > best)) then
				newBests[#newBests + 1] = m.label:lower()
			end
		else
			cells[3]:SetText("")
		end
	end

	if #newBests > 0 then
		bestText:SetText("|cffffd100New personal best:|r " .. table.concat(newBests, ", "))
	elseif not last then
		bestText:SetText("|cff999999First recorded run of this dungeon.|r")
	else
		bestText:SetText("")
	end

	topText:SetText(("|cffffd100Top damage:|r %s\n|cffffd100Top healing:|r %s"):format(
		spellList(r.top and r.top.dmg), spellList(r.top and r.top.heal)))

	prevBtn:SetEnabled(index > 1)
	nextBtn:SetEnabled(index < #runs)
	frame:Show()
end
