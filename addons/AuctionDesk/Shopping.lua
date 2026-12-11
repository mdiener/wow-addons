-- Shopping list window: what to buy at this auction house, from
-- ShoppingList.lua (written by your own price tool). Opens with the
-- AH when the list for that house has items. Click a name to select it for
-- Ctrl+C; Find opens it in the Buy tab with the list's price cap.

local ADDON, ns = ...
local Money = ns.Money

local WIDTH, ROWS, ROW_H = 320, 14, 18
local frame, rowFrames, offset = nil, {}, 0
local house, entries = nil, {}

-- ------------------------------------------------------------ data
local function listFor(h)
	local d = AuctionDeskShopping
	local l = d and d.houses and d.houses[h]
	if l and type(l.items) == "table" and #l.items > 0 then return l end
end

-- "61s87" -> 6187, "8g82s09", "1g24" (gold, then silver), "75s", "40c"
local function parseMoney(s)
	local g, sv, c = s:match("^(%d+)g(%d+)s(%d+)c?$")
	if g then return g * 10000 + sv * 100 + c end
	g, sv = s:match("^(%d+)g(%d+)s?$")
	if g then return g * 10000 + sv * 100 end
	g = s:match("^(%d+)g$")
	if g then return g * 10000 end
	sv, c = s:match("^(%d+)s(%d+)c?$")
	if sv then return sv * 100 + c end
	sv = s:match("^(%d+)s$")
	if sv then return sv * 100 end
	c = s:match("^(%d+)c$")
	if c then return tonumber(c) end
end

-- The price the list plans for posting this item at this house: postHouse and
-- postPrice, or else "Post <house> at <price>" in the note (older lists).
-- Returns copper per unit, or nil.
function ns.PlannedPost(itemID, house)
	local d = AuctionDeskShopping
	if not (itemID and house and d and type(d.houses) == "table") then return nil end
	for _, l in pairs(d.houses) do
		for _, it in ipairs(type(l) == "table" and type(l.items) == "table" and l.items or {}) do
			if it.itemID == itemID then
				if it.postHouse == house and type(it.postPrice) == "number" then return it.postPrice end
				if it.postHouse == nil and type(it.note) == "string" then
					local h, m = it.note:match("[Pp]ost (%d+) at ([%dgsc]+)")
					if h and tonumber(h) == house then
						local price = parseMoney(m)
						if price then return price end
					end
				end
			end
		end
	end
end

-- bought counts reset whenever the list file is rewritten
local function boughtTable(h)
	local gen = AuctionDeskShopping and AuctionDeskShopping.generated or 0
	local s = ns.DB.shopping
	if not s or s.generated ~= gen then
		s = { generated = gen, bought = {} }
		ns.DB.shopping = s
	end
	s.bought[h] = s.bought[h] or {}
	return s.bought[h]
end

local recordPurchase = ns.RecordPurchase
ns.RecordPurchase = function(itemID, qty, copper)
	recordPurchase(itemID, qty, copper)
	if itemID and qty and listFor(ns.CurrentHouse()) then
		local b = boughtTable(ns.CurrentHouse())
		b[itemID] = (b[itemID] or 0) + qty
		if frame and frame:IsShown() then ns.RefreshShopping() end
	end
end

-- ------------------------------------------------------------ rows
local function copyBox(parent)
	local e = CreateFrame("EditBox", nil, parent)
	e:SetSize(150, ROW_H)
	e:SetFontObject("GameFontHighlightSmall")
	e:SetAutoFocus(false)
	e:SetTextInsets(2, 2, 0, 0)
	e:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
	e:SetScript("OnEditFocusLost", function(self) self:HighlightText(0, 0) end)
	-- read-only: typing puts the name back
	e:SetScript("OnTextChanged", function(self, user)
		if user then self:SetText(self.value or ""); self:HighlightText() end
	end)
	e:SetScript("OnEscapePressed", e.ClearFocus)
	e:SetScript("OnEnterPressed", e.ClearFocus)
	return e
end

local function rowTooltip(r)
	local it = r.item
	if not it then return end
	GameTooltip:SetOwner(r, "ANCHOR_RIGHT")
	if it.itemID then GameTooltip:SetItemByID(it.itemID) else GameTooltip:SetText(it.name or "?") end
	GameTooltip:AddLine(" ")
	if it.note then GameTooltip:AddLine(it.note, 0.8, 0.9, 1, true) end
	if it.maxPrice then GameTooltip:AddDoubleLine("Pay at most", Money(it.maxPrice), 1, 1, 1, 1, 1, 1) end
	if it.qty then GameTooltip:AddDoubleLine("Buy", ("%d (bought %d)"):format(it.qty, it.bought or 0), 1, 1, 1, 1, 1, 1) end
	GameTooltip:AddLine("Click the name, Ctrl+C, then Ctrl+V in the auction house search.", 0.6, 0.6, 0.6, true)
	GameTooltip:Show()
end

local function buildRow(i)
	local r = CreateFrame("Frame", nil, frame)
	r:SetSize(WIDTH - 20, ROW_H)
	r:SetPoint("TOPLEFT", 10, -62 - (i - 1) * ROW_H)
	r:EnableMouse(true)
	r:SetScript("OnEnter", rowTooltip)
	r:SetScript("OnLeave", function() GameTooltip:Hide() end)

	r.name = copyBox(r)
	r.name:SetPoint("LEFT", 0, 0)
	r.name:HookScript("OnEnter", function() rowTooltip(r) end)
	r.name:HookScript("OnLeave", function() GameTooltip:Hide() end)

	r.qty = ns.Text(r, nil, "RIGHT")
	r.qty:SetWidth(52)
	r.qty:SetPoint("LEFT", r.name, "RIGHT", 2, 0)
	r.qty:SetWordWrap(false)

	r.max = ns.Text(r, nil, "RIGHT")
	r.max:SetWidth(56)
	r.max:SetPoint("LEFT", r.qty, "RIGHT", 4, 0)
	r.max:SetWordWrap(false)

	r.find = ns.Button(r, "Find", 44, 18)
	r.find:SetPoint("RIGHT", 0, 0)
	r.find:SetScript("OnClick", function()
		local it = r.item
		if not it then return end
		local left = it.qty and math.max(0, it.qty - (it.bought or 0)) or nil
		ns.BuyFind(it.name, it.itemID, it.maxPrice, left)
	end)
	ns.Tip(r.find, "Find", "Opens this item in AuctionDesk's Buy tab, with the list's price cap and the quantity still to buy.")
	return r
end

function ns.RefreshShopping()
	if not frame then return end
	local l = listFor(house)
	entries = {}
	local bought = boughtTable(house)
	for _, it in ipairs(l and l.items or {}) do
		if type(it) == "table" and (it.name or it.itemID) then
			local e = {}
			for k, v in pairs(it) do e[k] = v end
			e.name = e.name or (e.itemID and C_Item.GetItemInfo(e.itemID)) or ("item " .. tostring(e.itemID))
			e.bought = e.itemID and bought[e.itemID] or 0
			e.done = e.qty and e.bought >= e.qty
			entries[#entries + 1] = e
		end
	end
	offset = math.max(0, math.min(offset, #entries - ROWS))

	frame.title:SetText(("Shopping list · %s"):format(ns.HouseName(house)))
	local gen = AuctionDeskShopping and AuctionDeskShopping.generated
	local sub = gen and ("written " .. ns.Age(time() - gen)) or ""
	frame.sub:SetText(sub)
	frame.note:SetText(l and l.note or "")

	local open, total = 0, #entries
	for _, e in ipairs(entries) do if not e.done then open = open + 1 end end
	frame.count:SetText(("%d of %d still to buy"):format(open, total))

	-- text view: the whole list as one block of plain, selectable text
	local textView = ns.DB.settings.shopText
	local lines = {}
	for _, e in ipairs(entries) do
		if not e.done then lines[#lines + 1] = e.name end
	end
	for _, e in ipairs(entries) do
		if e.done then lines[#lines + 1] = e.name end
	end
	frame.textValue = table.concat(lines, "\n")
	frame.textBox:SetText(frame.textValue)
	frame.textScroll:SetShown(textView)
	frame.header:SetShown(not textView)
	frame.viewBtn:SetText(textView and "List view" or "Text view")

	for i, r in ipairs(rowFrames) do
		local e = (not textView) and entries[i + offset] or nil
		r.item = e
		if e then
			local color = e.done and "|cff777777" or (e.itemID and ns.QualityColor(e.itemID)) or "|cffffffff"
			r.name.value = e.name
			r.name:SetText(e.name)
			r.name:SetTextColor(1, 1, 1)
			if e.done then r.name:SetTextColor(0.5, 0.5, 0.5) end
			if e.qty then
				r.qty:SetText((e.done and "|cff20ff20" or "") .. ("%d/%d"):format(math.min(e.bought, e.qty), e.qty) .. (e.done and "|r" or ""))
			else
				r.qty:SetText(e.bought > 0 and ("%d"):format(e.bought) or "")
			end
			r.max:SetText(e.maxPrice and Money(e.maxPrice) or "")
			r.find:SetEnabled(ns.ahOpen and not e.done)
			r:Show()
		else
			r:Hide()
		end
	end
end

-- ------------------------------------------------------------ window
local function place()
	frame:ClearAllPoints()
	local p = ns.DB.shopPos
	if p and p.point then
		frame:SetPoint(p.point, UIParent, p.rel or p.point, p.x or 0, p.y or 0)
		return
	end
	local desk = ns.Frame()
	if desk and desk:IsShown() then
		frame:SetPoint("TOPLEFT", desk, "TOPRIGHT", 4, 0)
	elseif AuctionHouseFrame and AuctionHouseFrame:IsShown() then
		frame:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 4, 0)
	else
		frame:SetPoint("CENTER", 200, 0)
	end
end

local function build()
	frame = CreateFrame("Frame", "AuctionDeskShoppingFrame", UIParent, "BackdropTemplate")
	frame:SetSize(WIDTH, 98 + ROWS * ROW_H)
	frame:SetFrameStrata("HIGH")
	frame:SetBackdrop({
		bgFile = "Interface\\Buttons\\WHITE8X8",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		edgeSize = 14,
		insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	frame:SetBackdropColor(0.05, 0.05, 0.08, 0.94)
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", function(self) if IsShiftKeyDown() then self:StartMoving() end end)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local point, _, rel, x, y = self:GetPoint()
		ns.DB.shopPos = { point = point, rel = rel, x = x, y = y }
	end)
	frame:EnableMouseWheel(true)
	frame:SetScript("OnMouseWheel", function(_, delta)
		offset = offset - delta * 3
		ns.RefreshShopping()
	end)

	frame.title = ns.Text(frame, "GameFontNormal")
	frame.title:SetPoint("TOPLEFT", 12, -10)
	frame.sub = ns.Text(frame, "GameFontDisableSmall", "RIGHT")
	frame.sub:SetPoint("TOPRIGHT", -30, -12)
	frame.note = ns.Text(frame)
	frame.note:SetPoint("TOPLEFT", 12, -28)
	frame.note:SetWidth(WIDTH - 24)
	frame.note:SetTextColor(0.8, 0.9, 1)

	local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 2, 2)

	local header = CreateFrame("Frame", nil, frame)
	header:SetPoint("TOPLEFT", 0, -46)
	header:SetSize(WIDTH, 14)
	frame.header = header
	local h1 = ns.Text(header, "GameFontNormalSmall")
	h1:SetPoint("TOPLEFT", 12, -2); h1:SetText("Item (click to copy)")
	local h2 = ns.Text(header, "GameFontNormalSmall", "RIGHT")
	h2:SetPoint("TOPLEFT", 10 + 152, -2); h2:SetWidth(52); h2:SetText("Bought")
	local h3 = ns.Text(header, "GameFontNormalSmall", "RIGHT")
	h3:SetPoint("TOPLEFT", 10 + 152 + 56, -2); h3:SetWidth(56); h3:SetText("Max each")

	-- text view: a read-only multi-line box; highlight any part, Ctrl+A for all
	local sf = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
	sf:SetPoint("TOPLEFT", 12, -48)
	sf:SetPoint("BOTTOMRIGHT", -30, 34)
	local tb = CreateFrame("EditBox", nil, sf)
	tb:SetMultiLine(true)
	tb:SetAutoFocus(false)
	tb:SetFontObject("ChatFontNormal")
	tb:SetWidth(WIDTH - 50)
	tb:SetScript("OnTextChanged", function(self, user)
		if user then self:SetText(frame.textValue or "") end
	end)
	tb:SetScript("OnEscapePressed", tb.ClearFocus)
	sf:SetScrollChild(tb)
	sf:Hide()
	frame.textScroll, frame.textBox = sf, tb
	ns.Tip(tb, "Shopping list as text", "One item per line, still-to-buy first. Highlight a name (or Ctrl+A for all), Ctrl+C, then Ctrl+V in the auction house search.")

	local view = ns.Button(frame, "Text view", 90, 20)
	view:SetPoint("BOTTOMRIGHT", -10, 8)
	view:SetScript("OnClick", function()
		ns.DB.settings.shopText = not ns.DB.settings.shopText
		ns.RefreshShopping()
	end)
	frame.viewBtn = view

	for i = 1, ROWS do rowFrames[i] = buildRow(i) end

	frame.count = ns.Text(frame, "GameFontDisableSmall")
	frame.count:SetPoint("BOTTOMLEFT", 12, 12)
	frame:Hide()
end

function ns.ShowShopping(h)
	house = h or ns.CurrentHouse()
	if not frame then build() end
	place()
	frame:Show()
	ns.RefreshShopping()
end

function ns.ToggleShopping()
	if frame and frame:IsShown() then frame:Hide() else ns.ShowShopping() end
end

function ns.HasShoppingList(h) return listFor(h or ns.CurrentHouse()) ~= nil end

ns.On("AUCTION_HOUSE_SHOW", function()
	if not ns.IsOn("shopping") then return end
	-- after the desk panel has opened and docked
	C_Timer.After(0.05, function()
		local h = ns.CurrentHouse()
		if listFor(h) then ns.ShowShopping(h) end
	end)
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
	if frame then frame:Hide() end
end)
