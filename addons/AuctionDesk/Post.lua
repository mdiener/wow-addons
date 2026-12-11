-- Post tab: what's in your bags that sells, what to ask for it, one click per post.
--
-- Price rule (the user's own): match the lowest price, never undercut. If the
-- lowest is under your break-even, match the cheapest listing at or above
-- break-even; with none, use the usual price if that's above break-even;
-- otherwise hold.

local ADDON, ns = ...
local AH = C_AuctionHouse
local Money = ns.Money

local ROWS, ROW_H = 8, 18

local list, detail
local bagItems = {}
local sel            -- selected bag entry
local market         -- { results, floor, at } for sel
local pendingPost    -- args waiting for a confirm click

-- ------------------------------------------------------------ bags
local function itemLocation(bag, slot)
	return ItemLocation:CreateFromBagAndSlot(bag, slot)
end

-- Sorted by worth, but while you post the selected item the order holds:
-- rows don't slide around under the mouse as its stack shrinks. New items go
-- last; the list re-sorts once that item is all posted (or the AH closes).
local function scanBags()
	local hold = {}
	if sel then for i, g in ipairs(bagItems) do hold[g.gk] = i end end
	local groups, order = {}, {}
	for bag = 0, (NUM_BAG_SLOTS or 4) do
		for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
			local info = C_Container.GetContainerItemInfo(bag, slot)
			if info and info.itemID and not info.isBound then
				local loc = itemLocation(bag, slot)
				if AH.IsSellItemValid(loc, false) then
					local commodity = AH.GetItemCommodityStatus(loc) == ((Enum and Enum.ItemCommodityStatus and Enum.ItemCommodityStatus.Commodity) or 2)
					-- commodities group by item; gear by its exact link
					local gk = commodity and ("c" .. info.itemID) or (info.hyperlink or ("i" .. info.itemID))
					local g = groups[gk]
					if not g then
						g = { itemID = info.itemID, link = info.hyperlink, commodity = commodity, count = 0, bag = bag, slot = slot, gk = gk }
						groups[gk] = g
						order[#order + 1] = g
					end
					g.count = g.count + (info.stackCount or 1)
				end
			end
		end
	end
	for _, g in ipairs(order) do
		local p = ns.Price(g.itemID)
		g.usual = p and p.usual
		g.value = (g.usual or 0) * g.count
		g.name = ns.ItemName(nil, g.link) or "?"
	end
	table.sort(order, function(a, b)
		local ha, hb = hold[a.gk], hold[b.gk]
		if ha and hb then return ha < hb end
		if ha or hb then return ha ~= nil end
		if a.value ~= b.value then return a.value > b.value end
		return a.name < b.name
	end)
	bagItems = order
end

local function refreshList()
	if not list then return end
	local rows = {}
	local house = ns.CurrentHouse()
	for _, g in ipairs(bagItems) do
		local p = ns.Price(g.itemID)
		-- the shopping list planned another price than the lowest we know of: "!"
		g.plan = ns.PlannedPost(g.itemID, house)
		local lv = g.plan and ns.LiveByKey(g.commodity and ("c" .. g.itemID) or ("i%d:0:0"):format(g.itemID))
		local low = lv and lv.floor or (p and p.min)
		g.planDiffers = g.plan and ns.PricesDiffer(g.plan, low) or false
		rows[#rows + 1] = {
			g = g, selected = sel and sel.gk == g.gk,
			name = (g.planDiffers and "|cffffd100!|r " or "") .. ns.QualityColor(g.itemID) .. g.name .. "|r",
			count = tostring(g.count),
			usual = g.usual and Money(g.usual) or "-",
			spd = p and p.spd and (p.spd >= 10 and ("%.0f"):format(p.spd) or ("%.1f"):format(p.spd)) or "-",
			value = g.usual and Money(g.value) or "",
		}
	end
	list:SetData(rows, "Nothing in your bags that can go on the auction house.")
end

-- ------------------------------------------------------------ pricing
local function durationIndex() return ns.DB.settings.duration or 2 end

local function durationLabel(i)
	local s = ({ AUCTION_DURATION_ONE, AUCTION_DURATION_TWO, AUCTION_DURATION_THREE })[i]
	return s or ({ "Short", "Medium", "Long" })[i]
end

local function roundPrice(c)
	if not c then return nil end
	c = math.floor(c + 0.5)
	if AH.SupportsCopperValues and not AH.SupportsCopperValues() then
		c = math.ceil(c / 100) * 100
	end
	return math.max(1, c)
end

local function deposit(g, qty)
	local d = durationIndex()
	if g.commodity then
		return AH.CalculateCommodityDeposit(g.itemID, d, qty) or 0
	end
	return AH.CalculateItemDeposit(itemLocation(g.bag, g.slot), d, qty) or 0
end

-- The suggested price per unit and why.
local function suggest(g, qty)
	local p = ns.Price(g.itemID)
	local be, beWhy = ns.BreakEven(g.itemID, nil)
	local results = market and market.results
	local floor = market and market.floor
	if market and results then
		if floor and (not be or floor >= be) then
			local why = "Matches the lowest price (don't undercut: at the same price the newest listing sells first)."
			if p and p.usual and floor < p.usual * 0.7 then
				why = why .. (" |cffffd100That's well under the usual %s: someone may be dumping. Holding is an option.|r"):format(Money(p.usual))
			end
			return floor, why, be, beWhy
		end
		if floor and be then
			-- the cheapest listing at or above break-even
			for _, r in ipairs(results) do
				if r.qty > (r.ownQty or 0) and r.unit >= be then
					return r.unit, ("The lowest (%s) is under your break-even, so this matches the next listing up that pays."):format(Money(floor)), be, beWhy
				end
			end
		end
		local fallback = p and (p.usual or p.avg)
		if fallback and (not be or fallback >= be) then
			local why = floor and ("Every listing is under your break-even; this is the usual price.") or "Nobody else is selling this; this is the usual price."
			return fallback, why, be, beWhy
		end
		if be then
			return be, "|cffff6060Nothing pays above break-even right now: hold, or post at break-even.|r", be, beWhy
		end
		return nil, "No market price known for this item.", be, beWhy
	end
	-- not searched yet: the tracker's snapshot
	if p and p.min and (not be or p.min >= be) then
		return p.min, "Lowest at the last snapshot (checking the live price...).", be, beWhy
	end
	if p and p.usual then return p.usual, "Usual price (checking the live price...).", be, beWhy end
	return nil, "Checking the live price...", be, beWhy
end

-- ------------------------------------------------------------ detail panel
local function updateTotals()
	local d = detail
	if not sel then return end
	local qty = tonumber(d.qty:GetText()) or 1
	local unit = d.price:Get()
	local dep = deposit(sel, qty)
	d.duration:SetText(durationLabel(durationIndex()))
	local cut = ns.Cut(ns.CurrentHouse())
	if unit then
		local gross = unit * qty
		d.totals:SetText(("Deposit %s (back if it sells) · sells for %s · you get %s after the %d%% cut"):format(
			Money(dep), Money(gross), Money(gross * (1 - cut)), cut * 100 + 0.5))
	else
		d.totals:SetText(("Deposit %s"):format(Money(dep)))
	end
	if pendingPost then
		d.post:SetText("Confirm post")
	else
		d.post:SetText(sel.commodity and ("Post %d"):format(qty) or (qty > 1 and ("Post %d auctions"):format(qty) or "Post"))
	end
	d.post:SetEnabled(ns.ahOpen and unit ~= nil and qty >= 1 and qty <= sel.count)
end

local function updateDetail(resetPrice)
	local d = detail
	if not sel then
		d:Hide()
		return
	end
	d:Show()
	local p = ns.Price(sel.itemID)
	d.title:SetText(("%s%s|r · %d in bags"):format(ns.QualityColor(sel.itemID), sel.name, sel.count))
	local qty = tonumber(d.qty:GetText()) or sel.count
	local price, why, be, beWhy = suggest(sel, qty)
	local plan = ns.PlannedPost(sel.itemID, ns.CurrentHouse())
	d.plan = plan
	d.usePlan:SetShown(plan ~= nil)
	if plan and price and ns.PricesDiffer(plan, price) then
		why = (why or "") .. ("\n|cffffd100The shopping list planned %s here, %s than this. Check which is right; \"List price\" uses it.|r"):format(
			Money(plan, nil, true), plan > price and "higher" or "lower")
	end

	local lines = {}
	if market and market.results then
		local floor, nextUp, n = ns.Floor(market.results)
		if floor then
			lines[#lines + 1] = ("|cff80ff80Live|r lowest %s (%d by others)%s · checked %s"):format(
				Money(floor), n, nextUp and (" · next " .. Money(nextUp)) or "", ns.Age(GetTime() - market.at))
		else
			lines[#lines + 1] = ("|cff80ff80Live|r: nobody else is selling this · checked %s"):format(ns.Age(GetTime() - market.at))
		end
	elseif p and p.min then
		lines[#lines + 1] = ("|cffaaaaaaSnapshot|r lowest %s · checking the live price..."):format(Money(p.min))
	end
	local facts = {}
	if p and p.usual then facts[#facts + 1] = "usual " .. Money(p.usual) end
	if p and p.avg then facts[#facts + 1] = "sells for " .. Money(p.avg) .. " on avg" end
	if #facts > 0 then lines[#lines + 1] = table.concat(facts, " · ") end
	local cost = ns.CostLine(sel.itemID)
	if cost then lines[#lines + 1] = cost end
	if plan then lines[#lines + 1] = "shopping list: post at " .. Money(plan, nil, true) end
	if be then
		lines[#lines + 1] = ("break-even %s after the %d%% cut (%s)"):format(Money(be), ns.Cut(ns.CurrentHouse()) * 100 + 0.5,
			beWhy == "paid" and "from what you paid" or "a vendor pays more than that")
	end
	d.facts:SetText(table.concat(lines, "\n"))
	d.why:SetText(why or "")

	if resetPrice then
		d.price:Set(roundPrice(price))
	end
	updateTotals()
end

local function searchSelected()
	if not (sel and ns.ahOpen) then return end
	local g = sel
	local done = function(results)
		if sel ~= g then return end
		market = { results = results or {}, floor = ns.Floor(results), at = GetTime() }
		updateDetail(not detail.price.userSet)
		refreshList() -- the row's "!" follows the live price
	end
	if g.commodity then
		ns.Search({ itemID = g.itemID, commodity = true, cb = done })
	else
		local key = AH.GetItemKeyFromItem(itemLocation(g.bag, g.slot))
		key.itemLevel, key.itemSuffix = 0, 0
		ns.Search({ itemKey = key, sell = true, cb = done })
	end
end

-- A live search of this item from another tab, as this tab's starting point
-- (Post searches the same way: commodities by item, items with level and suffix cleared).
local function knownMarket(g)
	local ks = g.commodity and ("c" .. g.itemID) or ("i%d:0:0"):format(g.itemID)
	local lv = ns.LiveByKey(ks)
	if not lv then return nil end
	return { results = lv.results, floor = lv.floor, at = GetTime() - (time() - lv.at) }
end

local function selectItem(g)
	sel, market, pendingPost = g, knownMarket(g), nil
	-- start at the most you can post; the box stays editable
	local max = g.count
	if AH.GetAvailablePostCount then
		local ok, n = pcall(AH.GetAvailablePostCount, itemLocation(g.bag, g.slot))
		if ok and type(n) == "number" and n > 0 then max = math.min(max, n) end
	end
	detail.qty:SetText(tostring(max))
	detail.price.userSet = false
	refreshList()
	updateDetail(true)
	searchSelected()
end

-- the click: post, or confirm a post the game asked about
local function doPost()
	if not sel then return end
	if pendingPost then
		local a = pendingPost
		pendingPost = nil
		if a.commodity then
			AH.ConfirmPostCommodity(a.loc, a.duration, a.qty, a.unit)
		else
			AH.ConfirmPostItem(a.loc, a.duration, a.qty, nil, a.unit)
		end
		updateTotals()
		return
	end
	local qty = tonumber(detail.qty:GetText()) or 1
	local unit = roundPrice(detail.price:Get())
	if not unit or qty < 1 then return end
	local loc = itemLocation(sel.bag, sel.slot)
	if not C_Item.DoesItemExist(loc) then
		ns.Print("that item moved; pick it again.")
		scanBags(); refreshList()
		return
	end
	local a = { loc = loc, duration = durationIndex(), qty = qty, unit = unit, commodity = sel.commodity }
	local needs
	if sel.commodity then
		needs = AH.PostCommodity(loc, a.duration, qty, unit)
	else
		-- per auction; quantity N makes N auctions of one
		needs = AH.PostItem(loc, a.duration, qty, nil, unit)
	end
	if needs then
		pendingPost = a
		ns.Print("the game asks to confirm this post: click Confirm post.")
	end
	updateTotals()
end

local function buildDetail(panel)
	local d = CreateFrame("Frame", nil, panel)
	d:SetPoint("TOPLEFT", list, "BOTTOMLEFT", 0, -6)
	d:SetPoint("BOTTOMRIGHT", 0, 0)
	detail = d

	d.title = ns.Text(d, "GameFontNormal")
	d.title:SetPoint("TOPLEFT", 4, 0)
	d.title:SetWidth(390)

	d.facts = ns.Text(d)
	d.facts:SetPoint("TOPLEFT", d.title, "BOTTOMLEFT", 0, -4)
	d.facts:SetWidth(390)

	d.why = ns.Text(d)
	d.why:SetPoint("TOPLEFT", d.facts, "BOTTOMLEFT", 0, -4)
	d.why:SetWidth(390)
	d.why:SetTextColor(0.8, 0.9, 1)

	local pl = ns.Text(d, "GameFontNormalSmall")
	pl:SetText("Price each")
	-- the controls follow the text above, however many lines it takes
	pl:SetPoint("TOPLEFT", d.why, "BOTTOMLEFT", 0, -14)
	d.price = ns.MoneyBox(d)
	d.price:SetPoint("LEFT", pl, "RIGHT", 4, 0)
	d.price.onChange = function() d.price.userSet = true; pendingPost = nil; updateTotals() end

	local reset = ns.Button(d, "Suggested", 76, 20)
	reset:SetPoint("LEFT", d.price, "RIGHT", 8, 0)
	reset:SetScript("OnClick", function() d.price.userSet = false; pendingPost = nil; updateDetail(true) end)

	d.usePlan = ns.Button(d, "List price", 70, 20)
	d.usePlan:SetPoint("LEFT", reset, "RIGHT", 4, 0)
	d.usePlan:SetScript("OnClick", function()
		if not d.plan then return end
		d.price:Set(roundPrice(d.plan))
		d.price.userSet = true -- a new price check won't replace it
		pendingPost = nil
		updateTotals()
	end)
	ns.Tip(d.usePlan, "List price", "Uses the price your shopping list planned for this item at this auction house.")
	d.usePlan:Hide()

	local ql = ns.Text(d, "GameFontNormalSmall")
	ql:SetText("Quantity")
	ql:SetPoint("TOPLEFT", pl, "BOTTOMLEFT", 0, -16)
	d.qty = ns.NumberBox(d, 44, 5)
	d.qty:SetPoint("LEFT", ql, "RIGHT", 10, 0)
	d.qty:SetScript("OnTextChanged", function(_, user)
		if user then pendingPost = nil; updateTotals() end
	end)

	local dl = ns.Text(d, "GameFontNormalSmall")
	dl:SetText("Duration")
	dl:SetPoint("LEFT", d.qty, "RIGHT", 16, 0)
	d.duration = ns.Button(d, "", 90, 20)
	d.duration:SetPoint("LEFT", dl, "RIGHT", 6, 0)
	d.duration:SetScript("OnClick", function()
		ns.DB.settings.duration = durationIndex() % 3 + 1
		pendingPost = nil
		updateTotals()
	end)
	ns.Tip(d.duration, "Duration", "Click to switch. Longer costs a bigger deposit, which you lose if it doesn't sell.")

	d.totals = ns.Text(d)
	d.totals:SetPoint("TOPLEFT", ql, "BOTTOMLEFT", 0, -14)
	d.totals:SetWidth(390)

	d.post = ns.Button(d, "Post", 150, 24)
	d.post:SetPoint("BOTTOMRIGHT", 0, 4)
	d.post:SetScript("OnClick", doPost)
	ns.Tip(d.post, "Post", "One click posts once. If the game asks to confirm (e.g. a price far under the market), click again.")

	local refresh = ns.Button(d, "Check price", 100, 24)
	refresh:SetPoint("BOTTOMLEFT", 0, 4)
	refresh:SetScript("OnClick", function()
		-- an explicit check replaces a typed price with the fresh suggestion
		detail.price.userSet = false
		searchSelected()
	end)
	ns.Tip(refresh, "Check price", "Searches the auction house now for the live price and resets the price box to the new suggestion.")

	d:Hide()
end

ns.AddTab({
	key = "post", label = "Post",
	build = function(panel)
		list = ns.List(panel, ROWS, ROW_H, {
			{ key = "name",  header = "In your bags", width = 160 },
			{ key = "count", header = "Qty",          width = 34, justify = "RIGHT" },
			{ key = "usual", header = "Usual",        width = 58, justify = "RIGHT" },
			{ key = "spd",   header = "Sold/day",     width = 52, justify = "RIGHT" },
			{ key = "value", header = "Worth",        width = 60, justify = "RIGHT" },
		}, {
			onClick = function(row)
				if IsModifiedClick() and row.g.link then HandleModifiedItemClick(row.g.link); return end
				selectItem(row.g)
			end,
			onEnter = function(row, f)
				GameTooltip:SetOwner(f, "ANCHOR_RIGHT")
				GameTooltip:SetBagItem(row.g.bag, row.g.slot)
				if row.g.plan then
					GameTooltip:AddLine(" ")
					GameTooltip:AddDoubleLine("Shopping list: post at", Money(row.g.plan, nil, true), 1, 0.82, 0, 1, 1, 1)
					if row.g.planDiffers then
						GameTooltip:AddLine("That's not the lowest price listed (\"!\"): check which is right before you post.", 1, 0.82, 0, true)
					end
				end
				GameTooltip:Show()
			end,
		})
		list:SetPoint("TOPLEFT", 0, 0)
		buildDetail(panel)
	end,
	show = function()
		scanBags()
		if sel then
			-- keep the selection if it's still there
			local keep
			for _, g in ipairs(bagItems) do if g.gk == sel.gk then keep = g end end
			sel = keep
			if not sel then scanBags() end -- it's gone: back to sorted by worth
		end
		refreshList()
		updateDetail(false)
	end,
})

local function bagsChanged()
	if ns.ActiveTab() ~= "post" then return end
	scanBags()
	if sel then
		local keep
		for _, g in ipairs(bagItems) do if g.gk == sel.gk then keep = g end end
		if keep then
			sel = keep
			local q = tonumber(detail.qty:GetText()) or 0
			if q > keep.count then detail.qty:SetText(tostring(keep.count)) end
		else
			sel, market = nil, nil
			scanBags() -- that item is done: back to sorted by worth
		end
	end
	refreshList()
	updateDetail(false)
end

ns.On("BAG_UPDATE_DELAYED", bagsChanged)

ns.On("AUCTION_HOUSE_AUCTION_CREATED", function()
	pendingPost = nil
	if sel and ns.ActiveTab() == "post" then
		C_Timer.After(0.5, searchSelected)
	end
end)

-- next visit starts fresh: no stale selection, list sorted by worth
ns.On("AUCTION_HOUSE_CLOSED", function()
	sel, market, pendingPost = nil, nil, nil
end)

ns.On("AUCTION_HOUSE_POST_ERROR", function()
	pendingPost = nil
	if detail and detail:IsShown() then updateTotals() end
end)
