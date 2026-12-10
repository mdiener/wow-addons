-- CastCoach window: six tabs (Damage, Healing, Survival, Cooldowns, Leveling, Rotation),
-- scope and context filters, a table and tips. Works for every class: the
-- efficiency column follows the resource (mana, rage, energy, focus) spells cost.

local ADDON, ns = ...

local WIDTH = 520
local ROWS = 12
local ROW_H = 18
local ROW_W = WIDTH - 20
local ROWS_TOP = -130

local TABS = {
	{ key = "dmg",  label = "Damage" },
	{ key = "heal", label = "Healing" },
	{ key = "surv", label = "Survival" },
	{ key = "cd",   label = "Cooldowns" },
	{ key = "lvl",  label = "Leveling" },
	{ key = "rot",  label = "Rotation" },
}

-- Every cell that can appear in a row.
local CELL_KEYS = { "c", "heal", "absorb", "amount", "share", "perCast", "perCost", "flag", "cdlen", "idle", "missed", "usage", "value", "role", "you", "ideal", "density" }

-- Column layout per tab: key, header, right edge (from the row's left), width.
local LAYOUTS = {
	dmg = {
		{ key = "c",       header = "Casts",    right = 278, width = 36 },
		{ key = "amount",  header = "Total",    right = 340, width = 54 },
		{ key = "share",   header = "Share",    right = 382, width = 40 },
		{ key = "perCast", header = "Per cast", right = 438, width = 52 },
		{ key = "perCost", header = "Per mana", right = 496, width = 54 },
	},
	heal = {
		{ key = "c",       header = "Casts",    right = 182, width = 36 },
		{ key = "heal",    header = "Heal",     right = 234, width = 48 },
		{ key = "absorb",  header = "Absorb",   right = 288, width = 50 },
		{ key = "amount",  header = "Total",    right = 340, width = 50 },
		{ key = "share",   header = "Share",    right = 382, width = 40 },
		{ key = "perCast", header = "Per cast", right = 438, width = 52 },
		{ key = "perCost", header = "Per mana", right = 496, width = 54 },
	},
	surv = {
		{ key = "amount", header = "Taken", right = 380, width = 60 },
		{ key = "share",  header = "Share", right = 426, width = 44 },
		{ key = "flag",   header = "",      right = 496, width = 66 },
	},
	cd = {
		{ key = "c",      header = "Uses",          right = 246, width = 40 },
		{ key = "cdlen",  header = "Cooldown",      right = 306, width = 56 },
		{ key = "idle",   header = "Ready, unused", right = 390, width = 80 },
		{ key = "missed", header = "Missed",        right = 444, width = 50 },
		{ key = "usage",  header = "Usage",         right = 496, width = 48 },
	},
	lvl = {
		{ key = "value", header = "", right = 496, width = 270 },
	},
	rot = {
		{ key = "role",    header = "Plan",     right = 288, width = 58 },
		{ key = "you",     header = "You/min",  right = 342, width = 48 },
		{ key = "ideal",   header = "Plan/min", right = 400, width = 52 },
		{ key = "perCast", header = "Per cast", right = 450, width = 46 },
		{ key = "density", header = "Per sec",  right = 496, width = 42 },
	},
}

local SCOPES = {
	{ key = "fight",   label = "Last fight" },
	{ key = "session", label = "This session" },
	{ key = "all",     label = "All time" },
}
local CONTEXTS = {
	{ key = "all",     label = "Everywhere" },
	{ key = "solo",    label = "Solo" },
	{ key = "group",   label = "Group (outdoors)" },
	{ key = "dungeon", label = "Dungeons" },
}
local COLORS = {
	dmg = { 0.9, 0.4, 0.2 }, heal = { 0.2, 0.8, 0.3 }, absorb = { 0.3, 0.6, 1.0 },
	taken = { 0.55, 0.55, 0.7 }, avoid = { 1.0, 0.6, 0.2 }, deadly = { 1.0, 0.25, 0.25 },
	good = { 0.2, 0.8, 0.3 }, ok = { 0.9, 0.8, 0.2 }, bad = { 0.9, 0.3, 0.2 },
}
local POWER_TAG = { [0] = "m", [1] = "r", [2] = "f", [3] = "e" }
local ROLE_COLOR = { ["keep up"] = "|cff55ff55", ["on CD"] = "|cff55ff55", ["when usable"] = "|cff55ff55", finisher = "|cff55ff55", filler = "|cffffffff", skip = "|cff999999", ["always on"] = "|cff99ccff" }
local NONE = "|cff999999-|r"

local frame, scopeBtn, ctxBtn, rotViewBtn, rotModeBtn, formBtn, specBtn, summary, tipsText
local tabButtons, rows, headerCells = {}, {}, {}
local currentLayout

local function cycle(list, current)
	for i, e in ipairs(list) do
		if e.key == current then return list[i % #list + 1].key end
	end
	return list[1].key
end

local function labelOf(list, key)
	for _, e in ipairs(list) do if e.key == key then return e.label end end
	return key
end

local function makeButton(parent, text, width, onClick)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 20)
	b:SetText(text)
	b:SetScript("OnClick", onClick)
	return b
end

local function makeText(parent, template, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
	fs:SetJustifyH(justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end

local function pct(x) return ("%d%%"):format(math.floor((x or 0) * 100 + 0.5)) end

-- ------------------------------------------------------------ tooltips
local function white(label, value) GameTooltip:AddDoubleLine(label, value, 1, 1, 1, 1, 1, 1) end
local function note(text) GameTooltip:AddLine(text, 0.6, 0.6, 0.6, true) end

local function rowOnEnter(self)
	local d, view = self.data, self.view
	if not d or view == "lvl" then return end
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	if d.id then GameTooltip:SetSpellByID(d.id) else GameTooltip:SetText(d.name) end
	GameTooltip:AddLine(" ")

	if view == "surv" then
		white("Damage taken", ns.fmt(d.amount))
		if d.perSec then white("Per second", ns.fmt1(d.perSec)) end
		if d.deadly then note("The game flags this ability as deadly.") end
		if d.avoid then note("Avoidable: usually something you can step out of or away from.") end
	elseif view == "rot" then
		for _, line in ipairs(d.tip or {}) do white(line[1], line[2]) end
		for _, text in pairs(d.notes or {}) do note(text) end
	elseif view == "cd" then
		white("Uses", d.c)
		white("Cooldown", ns.fmtTime(d.cd))
		white("Ready but unused in combat", ns.fmtTime(d.ready))
		note("'Missed' is how many more times it could have been cast in that ready time.")
	else
		if d.heal then
			white("Healed", ns.fmt(d.heal))
			white("Absorbed by shields", ns.fmt(d.absorb))
		end
		white("Total", ns.fmt(d.amount))
		if d.perSec then white("Per second", ns.fmt1(d.perSec)) end
		white("Casts", d.c)
		if d.perCost and d.pt then
			white("Per point of " .. (ns.POWER_NAMES[d.pt] or "resource"), ns.fmt1(d.perCost))
		end
		if d.pet then
			note("Done by your pet, so there are no casts or costs of yours to count.")
		elseif d.auto then
			note("Auto attack: counted in your totals, but not in active time or the tips.")
		elseif d.c == 0 then
			note("No casts tracked: this comes from auto attacks, a proc, a rune or another effect.")
		end
		if not d.primary then
			note("Mostly a spell for the other tab, so its per-cast and per-resource numbers here only count this side effect.")
		end
	end
	GameTooltip:Show()
end

-- ------------------------------------------------------------ rows
local function createRow(i)
	local r = CreateFrame("Frame", nil, frame)
	r:SetSize(ROW_W, ROW_H)
	r:SetPoint("TOPLEFT", 10, ROWS_TOP - (i - 1) * ROW_H)
	r:EnableMouse(true)
	r:SetScript("OnEnter", rowOnEnter)
	r:SetScript("OnLeave", function() GameTooltip:Hide() end)

	-- bar: a main part plus, in the Healing tab, an absorb part after it
	r.bar = r:CreateTexture(nil, "BACKGROUND")
	r.bar:SetPoint("TOPLEFT", 0, -1)
	r.bar:SetHeight(ROW_H - 2)
	r.bar2 = r:CreateTexture(nil, "BACKGROUND")
	r.bar2:SetHeight(ROW_H - 2)

	r.icon = r:CreateTexture(nil, "ARTWORK")
	r.icon:SetSize(ROW_H - 2, ROW_H - 2)
	r.icon:SetPoint("LEFT", 1, 0)
	r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

	r.name = makeText(r)
	r.cells = {}
	for _, key in ipairs(CELL_KEYS) do r.cells[key] = makeText(r, nil, "RIGHT") end
	return r
end

-- Position the header and every row's cells for the given tab.
local function applyLayout(view)
	if currentLayout == view then return end
	currentLayout = view
	local layout = LAYOUTS[view]
	local iconSpace = view == "lvl" and 0 or ROW_H + 3
	local nameWidth = layout[1].right - layout[1].width - iconSpace - 8
	for _, fs in pairs(headerCells) do fs:Hide() end
	headerCells.spell:SetText(view == "surv" and "Hit by" or view == "lvl" and "" or "Spell")
	headerCells.spell:Show()
	for _, r in ipairs(rows) do
		for _, fs in pairs(r.cells) do fs:Hide() end
		r.name:ClearAllPoints()
		r.name:SetPoint("LEFT", iconSpace, 0)
		r.name:SetWidth(nameWidth)
		r.icon:SetShown(view ~= "lvl")
	end
	for _, col in ipairs(layout) do
		local h = headerCells[col.key]
		h:ClearAllPoints()
		h:SetWidth(col.width + 14)
		h:SetPoint("RIGHT", h:GetParent(), "LEFT", col.right, 0)
		h:SetText(col.header)
		h:Show()
		for _, r in ipairs(rows) do
			local fs = r.cells[col.key]
			fs:ClearAllPoints()
			fs:SetWidth(col.width)
			fs:SetPoint("RIGHT", r, "LEFT", col.right, 0)
			fs:Show()
		end
	end
end

local function setBar(r, share, color, share2, color2)
	local w1 = ROW_W * (share or 0)
	r.bar:SetColorTexture(color[1], color[2], color[3], 0.28)
	r.bar:SetWidth(math.max(1, w1))
	r.bar:SetShown(w1 >= 0.5)
	local w2 = ROW_W * (share2 or 0)
	r.bar2:ClearAllPoints()
	r.bar2:SetPoint("TOPLEFT", math.max(0, w1), -1)
	r.bar2:SetWidth(math.max(1, w2))
	if color2 then r.bar2:SetColorTexture(color2[1], color2[2], color2[3], 0.32) end
	r.bar2:SetShown(w2 >= 0.5)
end

local function fillSpellRow(r, d, view, mixedCost)
	local absorbShare = (view == "heal" and d.amount > 0) and d.share * (d.absorb / d.amount) or 0
	setBar(r, d.share - absorbShare, COLORS[view], absorbShare, COLORS.absorb)
	local dim = d.primary and "" or "|cff999999"
	r.name:SetText(dim .. d.name)
	r.cells.c:SetText(d.c > 0 and d.c or NONE)
	if view == "heal" then
		r.cells.heal:SetText(d.heal > 0 and ns.fmt(d.heal) or NONE)
		r.cells.absorb:SetText(d.absorb > 0 and ns.fmt(d.absorb) or NONE)
	end
	r.cells.amount:SetText(ns.fmt(d.amount))
	r.cells.share:SetText(pct(d.share))
	r.cells.perCast:SetText(d.perCast and (dim .. ns.fmt1(d.perCast)) or NONE)
	if d.perCost then
		local tag = mixedCost and ("|cff999999" .. (POWER_TAG[d.pt] or "") .. "|r") or ""
		r.cells.perCost:SetText(dim .. ns.fmt1(d.perCost) .. tag)
	elseif d.free then
		r.cells.perCost:SetText("|cff999999free|r")
	else
		r.cells.perCost:SetText(NONE)
	end
end

local function fillSurvivalRow(r, d)
	setBar(r, d.share, d.deadly and COLORS.deadly or d.avoid and COLORS.avoid or COLORS.taken)
	r.name:SetText(d.name)
	r.cells.amount:SetText(ns.fmt(d.amount))
	r.cells.share:SetText(pct(d.share))
	r.cells.flag:SetText(d.deadly and "|cffff4444deadly|r" or d.avoid and "|cffff9933avoidable|r" or "")
end

local function fillCooldownRow(r, d)
	setBar(r, d.usage, d.usage >= 0.8 and COLORS.good or d.usage >= 0.5 and COLORS.ok or COLORS.bad)
	r.name:SetText(d.name)
	r.cells.c:SetText(d.c)
	r.cells.cdlen:SetText(ns.fmtTime(d.cd))
	r.cells.idle:SetText(ns.fmtTime(d.ready))
	r.cells.missed:SetText(d.missed > 0 and d.missed or "|cff55ff550|r")
	r.cells.usage:SetText(pct(d.usage))
end

local function fillRotationRow(r, d)
	setBar(r, d.share, ns.DB.settings.rotView == "heal" and COLORS.heal or COLORS.dmg)
	r.name:SetText((d.role == "skip" and "|cff999999" or "") .. d.name)
	r.cells.role:SetText((ROLE_COLOR[d.role] or "") .. d.role .. "|r")
	r.cells.you:SetText(d.you and ns.fmt1(d.you) or NONE)
	r.cells.ideal:SetText(d.ideal and ns.fmt1(d.ideal) or NONE)
	r.cells.perCast:SetText(d.perCast and ns.fmt1(d.perCast) or NONE)
	r.cells.density:SetText(d.density and d.density > 0 and ns.fmt1(d.density) or NONE)
end

local function fillLevelingRow(r, d)
	setBar(r, 0, COLORS.taken)
	r.name:SetText(d.name)
	r.cells.value:SetText("|cffffffff" .. d.value .. "|r")
end

local function fillRow(r, d, view, mixedCost)
	r.data, r.view = d, view
	if not d then r:Hide() return end
	if view ~= "lvl" then
		r.icon:SetTexture((d.id and ns.spellIcon(d.id)) or "Interface\\Icons\\INV_Misc_QuestionMark")
	end
	if view == "surv" then fillSurvivalRow(r, d)
	elseif view == "cd" then fillCooldownRow(r, d)
	elseif view == "lvl" then fillLevelingRow(r, d)
	elseif view == "rot" then fillRotationRow(r, d)
	else fillSpellRow(r, d, view, mixedCost) end
	r:Show()
end

-- ------------------------------------------------------------ frame
local function savePosition()
	local point, _, relPoint, x, y = frame:GetPoint()
	ns.DB.settings.point = { point, relPoint, x, y }
end

function ns.CreateUI()
	if frame then return end
	local S = ns.DB.settings

	frame = CreateFrame("Frame", "CastCoachFrame", UIParent, "BackdropTemplate")
	frame:SetSize(WIDTH, 420)
	if S.point then
		frame:SetPoint(S.point[1], UIParent, S.point[2], S.point[3], S.point[4])
	else
		frame:SetPoint("CENTER", UIParent, "CENTER", 300, 0)
	end
	frame:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		tile = true, tileSize = 16, edgeSize = 16,
		insets = { left = 4, right = 4, top = 4, bottom = 4 },
	})
	frame:SetBackdropColor(0.05, 0.05, 0.08, 0.92)
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); savePosition() end)
	frame:Hide()
	tinsert(UISpecialFrames, "CastCoachFrame") -- Escape closes it

	local title = makeText(frame, "GameFontNormal")
	title:SetPoint("TOPLEFT", 12, -10)
	title:SetText("CastCoach")

	local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -2, -2)

	-- form / stance filter (druids, warriors, Shadowform): only shown once
	-- fights in two or more forms are recorded
	formBtn = makeButton(frame, "", 130, function()
		local s = ns.DB.settings
		local choices = ns.FormChoices and ns.FormChoices() or {}
		local list = { { key = "all" } }
		for _, c in ipairs(choices) do list[#list + 1] = c end
		s.form = cycle(list, s.form or "all")
		ns.RefreshUI()
	end)
	formBtn:SetPoint("RIGHT", close, "LEFT", -2, 0)
	formBtn:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Form filter")
		GameTooltip:AddLine("Shows only fights you spent at least 80% of in one form or stance, so each form gets its own numbers and its own rotation plan. Fights with a lot of shifting only count under All forms.", 1, 1, 1, true)
		GameTooltip:Show()
	end)
	formBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
	close:SetScript("OnClick", function() ns.ToggleUI(false) end)

	-- spec switch: "now I'm a shadow priest" (picks the class profile; it
	-- doesn't filter fights)
	specBtn = makeButton(frame, "", 150, function()
		ns.CycleSpec()
		ns.RefreshUI()
	end)
	specBtn:SetPoint("LEFT", title, "RIGHT", 12, 0)
	specBtn:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Spec")
		GameTooltip:AddLine("Tell CastCoach what you're playing. The rotation plan then follows that spec's rules (e.g. Shadow Word: Death only as a killing blow) and shows a short guide filled in with your own numbers.", 1, 1, 1, true)
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine("It's a switch, not a filter: all your fights still count. General = no class rules.", 1, 1, 1, true)
		GameTooltip:Show()
	end)
	specBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

	-- tab row
	local prev
	for _, tab in ipairs(TABS) do
		local b = makeButton(frame, tab.label, 80, function() ns.DB.settings.view = tab.key; ns.RefreshUI() end)
		if prev then b:SetPoint("LEFT", prev, "RIGHT", 2, 0) else b:SetPoint("TOPLEFT", 10, -30) end
		tabButtons[tab.key] = b
		prev = b
	end

	-- filter row
	scopeBtn = makeButton(frame, "", 110, function() local s = ns.DB.settings; s.scope = cycle(SCOPES, s.scope); ns.RefreshUI() end)
	scopeBtn:SetPoint("TOPLEFT", 10, -54)
	ctxBtn = makeButton(frame, "", 130, function() local s = ns.DB.settings; s.ctx = cycle(CONTEXTS, s.ctx); ns.RefreshUI() end)
	ctxBtn:SetPoint("LEFT", scopeBtn, "RIGHT", 2, 0)
	rotViewBtn = makeButton(frame, "", 110, function()
		local s = ns.DB.settings
		s.rotView = s.rotView == "heal" and "dmg" or "heal"
		ns.RefreshUI()
	end)
	rotViewBtn:SetPoint("LEFT", ctxBtn, "RIGHT", 6, 0)
	rotModeBtn = makeButton(frame, "", 124, function()
		local s = ns.DB.settings
		local nextMode = { sustain = "balanced", balanced = "burst", burst = "sustain" }
		s.rotMode = nextMode[s.rotMode or "sustain"] or "sustain"
		ns.RefreshUI()
	end)
	rotModeBtn:SetPoint("LEFT", rotViewBtn, "RIGHT", 2, 0)
	rotModeBtn:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText("Plan mode")
		GameTooltip:AddLine("Sustained: mana counts. For damage, every point of mana has to come back later (drinking or regen between pulls), so the plan maximizes damage per second including that time. For healing, it finds the cheapest mix that still heals as much as you did.", 1, 1, 1, true)
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine("Balanced (damage): a mana budget halfway between Sustained and Burst, spent on the spells that do the most per mana first. More casting and faster kills than Sustained, for some extra drinking; the plan shows how much. For healing it's the same as Sustained.", 1, 1, 1, true)
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine("Burst: mana is ignored. The most damage or healing per second, for short fights where your mana bar is full anyway.", 1, 1, 1, true)
		GameTooltip:Show()
	end)
	rotModeBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

	summary = makeText(frame)
	summary:SetPoint("TOPLEFT", 12, -82)
	summary:SetWidth(WIDTH - 24)
	summary:SetWordWrap(true)
	summary:SetSpacing(2)

	-- column headers
	local header = CreateFrame("Frame", nil, frame)
	header:SetSize(ROW_W, ROW_H)
	header:SetPoint("TOPLEFT", 10, ROWS_TOP + ROW_H)
	headerCells.spell = makeText(header, "GameFontNormalSmall")
	headerCells.spell:SetPoint("LEFT", ROW_H + 3, 0)
	for _, key in ipairs(CELL_KEYS) do headerCells[key] = makeText(header, "GameFontNormalSmall", "RIGHT") end

	for i = 1, ROWS do rows[i] = createRow(i) end

	tipsText = makeText(frame)
	tipsText:SetPoint("TOPLEFT", 12, ROWS_TOP - ROWS * ROW_H - 8)
	tipsText:SetWidth(WIDTH - 24)
	tipsText:SetWordWrap(true)
	tipsText:SetSpacing(3)

	local newBtn = makeButton(frame, "New session", 100, function() ns.NewSession() end)
	newBtn:SetPoint("BOTTOMLEFT", 10, 10)
	local runsBtn = makeButton(frame, "Dungeon runs", 110, function() ns.ShowRun() end)
	runsBtn:SetPoint("LEFT", newBtn, "RIGHT", 4, 0)
	local foot = makeText(frame, "GameFontDisableSmall", "RIGHT")
	foot:SetPoint("BOTTOMRIGHT", -12, 15)
	foot:SetText("Numbers update right after each fight")
end

-- ------------------------------------------------------------ refresh
local function whereText(b, scope)
	if b.fights == 0 then return nil end
	local where
	if scope == "fight" then
		where = ("Last fight: |cffffffff%s|r (%s)"):format(b.label or "?", ns.CONTEXT_LABEL[b.ctx] or "?")
	elseif scope == "session" then
		where = "This session" .. (b.sessionInstance and (": |cffffffff" .. b.sessionInstance .. "|r") or "")
	else
		where = "All time"
	end
	local S = ns.DB.settings
	if S.form and S.form ~= "all" and ns.FormName then where = where .. " · " .. ns.FormName(S.form) end
	return ("%s · %d fight%s · %s in combat"):format(where, b.fights, b.fights == 1 and "" or "s", ns.fmtTime(b.time))
end

local function spellSummary(b, view, totals, where)
	local total = totals.amount
	local amountText
	if view == "heal" then
		amountText = ("|cffffffff%s|r healed + |cffffffff%s|r absorbed = |cffffffff%s|r"):format(
			ns.fmt(totals.heal), ns.fmt(totals.absorb), ns.fmt(total))
	else
		amountText = ("|cffffffff%s|r damage"):format(ns.fmt(total))
	end
	local active = ns.ActiveFraction(b)
	local activeWord = ns.MainPower() == 0 and "casting" or "using abilities"
	return ("%s\n%s (|cffffffff%s|r per second)%s"):format(where, amountText,
		ns.fmt1(b.time > 0 and total / b.time or 0),
		active and (" · %s ~%d%% of the time"):format(activeWord, math.floor(active * 100 + 0.5)) or "")
end

function ns.RefreshUI()
	if not frame or not frame:IsShown() then return end
	local S = ns.DB.settings
	local view = LAYOUTS[S.view] and S.view or "dmg"

	for key, b in pairs(tabButtons) do
		if key == view then b:LockHighlight() else b:UnlockHighlight() end
	end
	local usesFilters = view ~= "lvl"
	local formChoices = ns.FormChoices and ns.FormChoices()
	if not formChoices then
		S.form = "all"
	else
		local valid = S.form == "all"
		for _, c in ipairs(formChoices) do if c.key == S.form then valid = true end end
		if not valid then S.form = "all" end
	end
	S.form = S.form or "all"
	formBtn:SetShown(usesFilters and formChoices ~= nil)
	formBtn:SetText(S.form == "all" and "All forms" or ns.FormName(S.form))
	local specChoices = ns.SpecChoices and ns.SpecChoices()
	specBtn:SetShown(specChoices ~= nil)
	local spec = ns.CurrentSpec and ns.CurrentSpec()
	specBtn:SetText(spec and ("Spec: " .. spec.name) or "Spec: General")
	scopeBtn:SetShown(usesFilters)
	ctxBtn:SetShown(usesFilters)
	rotViewBtn:SetShown(view == "rot")
	rotModeBtn:SetShown(view == "rot")
	rotViewBtn:SetText(S.rotView == "heal" and "Plan: Healing" or "Plan: Damage")
	rotModeBtn:SetText(S.rotMode == "burst" and "Mode: Burst" or S.rotMode == "balanced" and "Mode: Balanced" or "Mode: Sustained")
	scopeBtn:SetText(labelOf(SCOPES, S.scope))
	ctxBtn:SetText(labelOf(CONTEXTS, S.ctx))
	applyLayout(view)

	local list, tips, summaryText, mixedCost = {}, {}, nil, false
	if view == "lvl" then
		list, summaryText, tips = ns.LevelingView()
	else
		local b = ns.BuildBucket(S.scope, S.ctx, S.form)
		local where = whereText(b, S.scope)
		if view == "surv" then
			local s
			list, s = ns.SurvivalRows(b)
			tips = ns.SurvivalTips(b, list, s)
			summaryText = where and ("%s\n|cffffffff%s|r damage taken (%s per second) · avoidable |cffffffff%s|r · deaths |cffffffff%d|r · interrupts |cffffffff%d|r · dispels |cffffffff%d|r"):format(
				where, ns.fmt(s.taken), ns.fmt1(b.time > 0 and s.taken / b.time or 0), ns.fmt(s.avoid), s.deaths, s.interrupts, s.dispels)
		elseif view == "rot" then
			local plan, densityHeader
			list, plan, tips, densityHeader = ns.RotationView(b, S.rotView or "dmg", S.rotMode or "sustain", S.ctx)
			summaryText = where and (plan and (where .. "\n" .. plan) or where)
			headerCells.density:SetText(densityHeader or "Per sec")
		elseif view == "cd" then
			list = ns.CooldownRows(b)
			tips = ns.CooldownTips(b, list)
			summaryText = where and ("%s\n%d cooldown%s tracked"):format(where, #list, #list == 1 and "" or "s")
		else
			local totals
			list, totals = ns.BuildRows(b, view)
			tips = ns.BuildTips(b, view, list)
			mixedCost = totals.mixedCost
			summaryText = where and spellSummary(b, view, totals, where)
			-- efficiency column header follows the resource your spells actually cost
			local costType = totals.costType or (not totals.mixedCost and ns.MainPower()) or nil
			headerCells.perCost:SetText(costType and ("Per " .. (ns.POWER_NAMES[costType] or "cost")) or "Per cost")
		end
	end
	summary:SetText(summaryText or "|cff999999No fights recorded for this filter yet.|r")

	for i = 1, ROWS do fillRow(rows[i], list[i], view, mixedCost) end

	if #list > ROWS then
		table.insert(tips, 1, ("|cff999999%d more not shown.|r"):format(#list - ROWS))
	end
	for i, t in ipairs(tips) do tips[i] = "|cffffd100-|r " .. t end
	tipsText:SetText(table.concat(tips, "\n"))
	-- grow or shrink the window so the tips always fit
	frame:SetHeight(-ROWS_TOP + ROWS * ROW_H + 8 + tipsText:GetStringHeight() + 42)
end

function ns.ToggleUI(show)
	if not frame then ns.CreateUI() end
	if show == nil then show = not frame:IsShown() end
	frame:SetShown(show)
	ns.DB.settings.shown = show
	if show then ns.RefreshUI() end
end

function CastCoach_OnAddonCompartmentClick()
	ns.ToggleUI()
end
