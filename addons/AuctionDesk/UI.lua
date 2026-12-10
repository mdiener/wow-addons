-- AuctionDesk window: docks beside the auction house, three tabs
-- (My Auctions, Post, Buy), plus small widget helpers the tabs share.

local ADDON, ns = ...

local WIDTH, HEIGHT = 420, 480
local frame
local tabs, tabButtons, activeTab = {}, {}, nil

-- ------------------------------------------------------------ widgets
function ns.Button(parent, text, w, h)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(w or 100, h or 22)
	b:SetText(text)
	return b
end

function ns.Text(parent, font, justify)
	local t = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
	t:SetJustifyH(justify or "LEFT")
	t:SetWordWrap(true)
	return t
end

-- Tooltip on hover for any frame: lines is a string or a function returning lines.
function ns.Tip(f, title, lines)
	f:HookScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(title, 1, 1, 1)
		local l = type(lines) == "function" and lines(self) or lines
		if type(l) == "string" then l = { l } end
		for _, line in ipairs(l or {}) do GameTooltip:AddLine(line, nil, nil, nil, true) end
		GameTooltip:Show()
	end)
	f:HookScript("OnLeave", function() GameTooltip:Hide() end)
end

local function numBox(parent, w, maxLetters)
	local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	e:SetSize(w, 18)
	e:SetAutoFocus(false)
	e:SetNumeric(true)
	e:SetMaxLetters(maxLetters)
	e:SetJustifyH("RIGHT")
	e:SetScript("OnEnterPressed", e.ClearFocus)
	e:SetScript("OnEscapePressed", e.ClearFocus)
	return e
end

function ns.NumberBox(parent, w, maxLetters)
	return numBox(parent, w or 40, maxLetters or 5)
end

-- Gold / silver / copper input. box:Get() -> copper or nil; box:Set(copper).
-- box.onChange(copper) runs when you type.
function ns.MoneyBox(parent)
	local f = CreateFrame("Frame", nil, parent)
	f:SetSize(160, 20)
	local g, s, c = numBox(f, 52, 6), numBox(f, 24, 2), numBox(f, 24, 2)
	g:SetPoint("LEFT", 6, 0)
	local gl = ns.Text(f); gl:SetText("|cffffd700g|r"); gl:SetPoint("LEFT", g, "RIGHT", 2, 0)
	s:SetPoint("LEFT", gl, "RIGHT", 8, 0)
	local sl = ns.Text(f); sl:SetText("|cffc7c7cfs|r"); sl:SetPoint("LEFT", s, "RIGHT", 2, 0)
	c:SetPoint("LEFT", sl, "RIGHT", 8, 0)
	local cl = ns.Text(f); cl:SetText("|cffeda55fc|r"); cl:SetPoint("LEFT", c, "RIGHT", 2, 0)
	local setting = false
	function f:Get()
		local gv, sv, cv = tonumber(g:GetText()), tonumber(s:GetText()), tonumber(c:GetText())
		if not (gv or sv or cv) then return nil end
		return (gv or 0) * 10000 + (sv or 0) * 100 + (cv or 0)
	end
	function f:Set(copper)
		setting = true
		if not copper then
			g:SetText(""); s:SetText(""); c:SetText("")
		else
			copper = math.floor(copper + 0.5)
			g:SetText(tostring(math.floor(copper / 10000)))
			s:SetText(tostring(math.floor(copper / 100) % 100))
			c:SetText(tostring(copper % 100))
		end
		setting = false
	end
	for _, e in ipairs({ g, s, c }) do
		e:SetScript("OnTextChanged", function(_, user)
			if user and not setting and f.onChange then f.onChange(f:Get()) end
		end)
	end
	return f
end

-- A list of fixed rows with mouse-wheel scrolling.
-- cols = { { key, header, width, justify }, ... }; data rows are tables whose
-- fields match the keys (strings shown as-is). opts.check adds a checkbox
-- column (row.checked), opts.onClick(row), opts.onEnter(row, rowFrame).
function ns.List(parent, rows, rowH, cols, opts)
	opts = opts or {}
	local l = CreateFrame("Frame", nil, parent)
	l.rows, l.data, l.offset = {}, {}, 0
	local width = parent:GetWidth() - 20
	l:SetSize(width, rows * rowH + 16)

	local x = opts.check and 22 or 4
	local headX = x
	for _, col in ipairs(cols) do
		local h = ns.Text(l, "GameFontNormalSmall", col.justify)
		h:SetWidth(col.width)
		h:SetPoint("TOPLEFT", headX, 0)
		h:SetText(col.header or "")
		headX = headX + col.width + 4
	end

	for i = 1, rows do
		local r = CreateFrame("Button", nil, l)
		r:SetSize(width, rowH)
		r:SetPoint("TOPLEFT", 0, -14 - (i - 1) * rowH)
		r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
		local sel = r:CreateTexture(nil, "BACKGROUND")
		sel:SetAllPoints()
		sel:SetColorTexture(0.9, 0.7, 0.1, 0.18)
		sel:Hide()
		r.sel = sel
		if opts.check then
			local cb = CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate")
			cb:SetSize(18, 18)
			cb:SetPoint("LEFT", 2, 0)
			cb:SetScript("OnClick", function(self)
				if r.row then r.row.checked = self:GetChecked() and true or false end
				if opts.onCheck then opts.onCheck(r.row) end
			end)
			r.check = cb
		end
		r.cells = {}
		local cx = x
		for _, col in ipairs(cols) do
			local t = ns.Text(r, nil, col.justify)
			t:SetWordWrap(false)
			t:SetWidth(col.width)
			t:SetPoint("LEFT", cx, 0)
			r.cells[col.key] = t
			cx = cx + col.width + 4
		end
		r:SetScript("OnClick", function(self, button)
			if self.row and opts.onClick then opts.onClick(self.row, button) end
		end)
		r:SetScript("OnEnter", function(self)
			if self.row and opts.onEnter then opts.onEnter(self.row, self) end
		end)
		r:SetScript("OnLeave", function() GameTooltip:Hide() end)
		l.rows[i] = r
	end

	local empty = ns.Text(l, "GameFontDisableSmall", "CENTER")
	empty:SetPoint("TOP", 0, -40)
	empty:SetWidth(width - 20)
	l.empty = empty

	function l:Refresh()
		local n = #self.data
		self.offset = math.max(0, math.min(self.offset, n - rows))
		for i, r in ipairs(self.rows) do
			local row = self.data[i + self.offset]
			r.row = row
			if row then
				for _, col in ipairs(cols) do r.cells[col.key]:SetText(row[col.key] or "") end
				if r.check then r.check:SetChecked(row.checked and true or false); r.check:SetShown(row.checkable ~= false) end
				r.sel:SetShown(row.selected and true or false)
				r:Show()
			else
				r:Hide()
			end
		end
		self.empty:SetShown(n == 0 and self.emptyText ~= nil)
		self.empty:SetText(self.emptyText or "")
	end
	function l:SetData(data, emptyText)
		self.data, self.emptyText = data or {}, emptyText
		self:Refresh()
	end
	l:EnableMouseWheel(true)
	l:SetScript("OnMouseWheel", function(self, delta)
		self.offset = self.offset - delta * 3
		self:Refresh()
	end)
	return l
end

-- ------------------------------------------------------------ tabs
-- ns.AddTab{ key, label, build(panel), show(panel) }
local pendingTabs = {}
function ns.AddTab(def)
	pendingTabs[#pendingTabs + 1] = def
end

local function selectTab(key)
	activeTab = key
	ns.DB.settings.tab = key
	for k, t in pairs(tabs) do
		local on = k == key
		t.panel:SetShown(on)
		tabButtons[k]:SetEnabled(not on)
		if on and t.def.show then t.def.show(t.panel) end
	end
end
ns.SelectTab = selectTab

function ns.ActiveTab() return frame and frame:IsShown() and activeTab end

local function dock()
	if not frame then return end
	if ns.DB.settings.dock ~= false and AuctionHouseFrame and AuctionHouseFrame:IsShown() then
		frame:ClearAllPoints()
		frame:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 4, 0)
	else
		local p = ns.DB.pos
		frame:ClearAllPoints()
		if p.point then
			frame:SetPoint(p.point, UIParent, p.rel or p.point, p.x or 0, p.y or 0)
		else
			frame:SetPoint("CENTER")
		end
	end
end

local function build()
	frame = CreateFrame("Frame", "AuctionDeskFrame", UIParent, "BackdropTemplate")
	frame:SetSize(WIDTH, HEIGHT)
	frame:SetFrameStrata("HIGH")
	frame:SetBackdrop({
		bgFile = "Interface\\Buttons\\WHITE8X8",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		edgeSize = 14,
		insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	frame:SetBackdropColor(0.05, 0.05, 0.08, 0.94)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", function(self)
		if IsShiftKeyDown() then
			ns.DB.settings.dock = false
			self:StartMoving()
		end
	end)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local point, _, rel, x, y = self:GetPoint()
		ns.DB.pos = { point = point, rel = rel, x = x, y = y }
	end)
	frame:SetClampedToScreen(true)
	tinsert(UISpecialFrames, "AuctionDeskFrame")

	local title = ns.Text(frame, "GameFontNormal")
	title:SetPoint("TOPLEFT", 12, -10)
	title:SetText("AuctionDesk")
	frame.title = title

	local sub = ns.Text(frame, "GameFontDisableSmall", "RIGHT")
	sub:SetPoint("TOPRIGHT", -32, -12)
	sub:SetWidth(240)
	frame.sub = sub

	local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 2, 2)

	local x = 10
	for _, def in ipairs(pendingTabs) do
		local b = ns.Button(frame, def.label, 90, 22)
		b:SetPoint("TOPLEFT", x, -30)
		b:SetScript("OnClick", function() selectTab(def.key) end)
		x = x + 94
		tabButtons[def.key] = b

		local panel = CreateFrame("Frame", nil, frame)
		panel:SetPoint("TOPLEFT", 10, -58)
		panel:SetPoint("BOTTOMRIGHT", -10, 10)
		panel:SetSize(WIDTH - 20, HEIGHT - 68)
		panel:Hide()
		tabs[def.key] = { def = def, panel = panel }
		def.build(panel)
	end

	frame:SetScript("OnShow", function() ns.UpdateHeader() end)
	frame:Hide()
end

function ns.UpdateHeader()
	if not frame then return end
	local house = ns.CurrentHouse()
	local age = ns.DataAge(house)
	if age then
		frame.sub:SetText(("%s prices from %s"):format(ns.HouseName(house), ns.Age(age)))
	else
		frame.sub:SetText("|cffff6060No price data for this house: run the tracker export|r")
	end
end

function ns.Show(tab)
	if not frame then build() end
	dock()
	frame:Show()
	selectTab(tab or activeTab or ns.DB.settings.tab or "auctions")
end

function ns.Toggle()
	if frame and frame:IsShown() then frame:Hide() else ns.Show() end
end

function ns.Frame() return frame end

ns.On("AUCTION_HOUSE_SHOW", function()
	if ns.DB.settings.autoOpen ~= false then
		-- the default AH frame is created on its first show; dock after it
		C_Timer.After(0, function() ns.Show() end)
	end
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
	if frame and ns.DB.settings.dock ~= false then frame:Hide() end
end)

function AuctionDesk_OnAddonCompartmentClick() ns.Toggle() end

-- ------------------------------------------------------------ settings and commands
-- On/off settings, shared by /ad and the minimap menu. A setting is on unless
-- it's stored as false.
ns.SETTINGS = {
	{ key = "tooltip",  label = "Prices in tooltips",            cmd = "tooltip" },
	{ key = "spread",   label = "Other house's price in tooltips", cmd = "spread" },
	{ key = "autoOpen", label = "Open with the auction house",   cmd = "auto" },
	{ key = "dock",     label = "Dock beside the auction house", cmd = "dock" },
	{ key = "shopping", label = "Open the shopping list with the AH", cmd = "shopauto" },
}

function ns.IsOn(key) return ns.DB.settings[key] ~= false end

function ns.SetSetting(key, on)
	ns.DB.settings[key] = on and true or false
	if key == "dock" then
		dock()
		if on then ns.DB.shopPos = nil end
	end
	for _, def in ipairs(ns.SETTINGS) do
		if def.key == key then ns.Print("%s: %s.", def.label, on and "on" or "off") end
	end
end

function ns.PrintDataInfo()
	local here = ns.CurrentHouse()
	ns.Print("you're at: %s (%d)%s, cut %d%%.", ns.HouseName(here), here,
		ns.ahOpen and "" or " (AH closed: your faction's house unless you're in a neutral town)", ns.Cut(here) * 100 + 0.5)
	local d = AuctionDeskData
	if not (d and d.houses and next(d.houses)) then
		ns.Print("no price data loaded. Run the tracker export, then /reload.")
		return
	end
	for id, h in pairs(d.houses) do
		local n = 0
		for _ in pairs(h.items or {}) do n = n + 1 end
		ns.Print("%s (%d): %d items, snapshot %s.", h.name or "?", id, n, ns.Age(h.snapshot and time() - h.snapshot))
	end
end

SLASH_AUCTIONDESK1 = "/ad"
SLASH_AUCTIONDESK2 = "/auctiondesk"
SlashCmdList.AUCTIONDESK = function(msg)
	msg = (msg or ""):lower():match("^%s*(.-)%s*$")
	if msg == "" then ns.Toggle(); return end
	for _, def in ipairs(ns.SETTINGS) do
		if msg == def.cmd then
			-- /ad dock always docks; the others switch
			ns.SetSetting(def.key, def.key == "dock" or not ns.IsOn(def.key))
			return
		end
	end
	if msg == "data" then
		ns.PrintDataInfo()
	elseif msg == "shop" or msg == "shopping" then
		ns.ToggleShopping()
	elseif msg == "minimap" and ns.ToggleMinimapButton then
		ns.ToggleMinimapButton()
	elseif msg == "auctions" or msg == "post" or msg == "buy" then
		ns.Show(msg)
	else
		ns.Print("/ad - open or close · /ad auctions | post | buy · /ad tooltip · /ad spread · /ad auto · /ad dock · /ad data · /ad minimap · /ad shop · /ad shopauto")
	end
end
