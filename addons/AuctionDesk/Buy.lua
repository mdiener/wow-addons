-- Buy tab: find an item, then buy several. Stackables (commodities) buy any
-- quantity with one confirm click, filled from the cheapest sellers; gear and
-- other single items buy one auction per click, cheapest first, never above
-- your price cap.

local ADDON, ns = ...
local AH = C_AuctionHouse
local Money = ns.Money

local list, offers, detail, searchBox
local browse = {}          -- browse results shown
local waitingBrowse = false
local pick                 -- { key, itemID, commodity, name }
local results              -- search results for pick (cheapest first)
local quote                -- { itemID, qty, unit, total, expires }
local waitingBuy           -- auctionID being bought
local autoPick             -- { itemID, cap, qty } from the shopping list's Find
local choose, updateButtons

local function priceSort()
	local order = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0
	return { { sortOrder = order, reverseSort = false } }
end

local function pctOfUsual(unit, itemID)
	local p = ns.Price(itemID)
	if not (p and p.usual and p.usual > 0 and unit) then return "" end
	local pct = unit / p.usual * 100
	local color = pct <= 80 and "|cff20ff20" or pct <= 105 and "|cffffffff" or "|cffff6060"
	return ("%s%.0f%%|r"):format(color, pct)
end

-- ------------------------------------------------------------ browse
local function showBrowse()
	local rows = {}
	for _, b in ipairs(browse) do
		local key = b.itemKey
		local name = ns.ItemName(key)
		local p = ns.Price(key.itemID)
		rows[#rows + 1] = {
			b = b, selected = pick and pick.key and pick.key.itemID == key.itemID
				and (pick.key.itemLevel or 0) == (key.itemLevel or 0) and (pick.key.itemSuffix or 0) == (key.itemSuffix or 0),
			name = ns.QualityColor(key.itemID) .. name .. ((key.itemLevel or 0) > 0 and (" |cff999999(%d)|r"):format(key.itemLevel) or "") .. "|r",
			avail = tostring(b.totalQuantity or 0),
			lowest = Money(b.minPrice),
			usual = p and p.usual and Money(p.usual) or "-",
			pct = pctOfUsual(b.minPrice, key.itemID),
		}
	end
	list:SetData(rows, waitingBrowse and "Searching..." or "Type a name and press Enter, or shift-click an item into the box.")
end

local function sendBrowse()
	local text = searchBox:GetText()
	if not ns.ahOpen or text == "" then return end
	if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
		waitingBrowse = "queued"
		showBrowse()
		return
	end
	waitingBrowse = true
	wipe(browse)
	showBrowse()
	AH.SendBrowseQuery({ searchString = text, sorts = priceSort(), filters = {}, itemClassFilters = {} })
end

ns.On("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", function()
	if waitingBrowse == "queued" then sendBrowse() end
end)

local function readBrowse()
	if not waitingBrowse then return end
	browse = AH.GetBrowseResults() or {}
	if #browse > 0 or (AH.HasFullBrowseResults and AH.HasFullBrowseResults()) then waitingBrowse = false end
	showBrowse()
	-- Find from the shopping list: open the listed item straight away
	if autoPick and #browse > 0 then
		local want = autoPick
		autoPick = nil
		for _, b in ipairs(browse) do
			if b.itemKey and b.itemKey.itemID == want.itemID then
				choose(b)
				if want.cap then detail.cap:Set(want.cap); detail.cap.userSet = true end
				if want.qty and want.qty > 0 and pick.commodity then detail.qty:SetText(tostring(want.qty)) end
				updateButtons()
				break
			end
		end
	end
end
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", readBrowse)
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", readBrowse)
ns.On("AUCTION_HOUSE_BROWSE_FAILURE", function()
	if waitingBrowse then waitingBrowse = false; showBrowse() end
end)
ns.On("ITEM_KEY_ITEM_INFO_RECEIVED", function()
	if list and list:IsVisible() then showBrowse() end
end)

-- ------------------------------------------------------------ offers
local function cap() return detail.cap:Get() end

local function clearQuote()
	if quote then
		quote = nil
		pcall(AH.CancelCommoditiesPurchase)
	end
end

updateButtons = function()
	local d = detail
	if not pick then d:Hide(); return end
	d:Show()
	local c = cap()
	local p = ns.Price(pick.itemID)
	if pick.commodity then
		d.qtyLabel:Show(); d.qty:Show()
		local want = tonumber(d.qty:GetText()) or 0
		-- what that quantity costs from the cheapest offers, and how many are under the cap
		local left, total, top, under = want, 0, nil, 0
		for _, r in ipairs(results or {}) do
			local avail = r.qty - (r.ownQty or 0)
			if avail > 0 then
				if not c or r.unit <= c then under = under + avail end
				if left > 0 then
					local take = math.min(left, avail)
					total, left, top = total + take * r.unit, left - take, r.unit
				end
			end
		end
		local lines = {}
		if results then
			lines[#lines + 1] = ("%d for sale at or under your cap."):format(under)
			if want > 0 and left == 0 then
				lines[#lines + 1] = ("%d cost about %s (%s each on average, %s of usual); the dearest is %s."):format(
					want, Money(total), Money(total / want), pctOfUsual(total / want, pick.itemID), Money(top))
				if c and top and top > c then
					lines[#lines + 1] = ("|cffff6060Some of those are above your cap. %d stay under it.|r"):format(under)
				end
			elseif want > 0 then
				lines[#lines + 1] = "|cffff6060Not that many for sale.|r"
			end
		end
		if quote then
			lines[#lines + 1] = ("|cffffffffQuote: %d for %s (%s each). Valid for %ds.|r"):format(
				quote.qty, Money(quote.total), Money(quote.unit), math.max(0, math.floor((quote.expires or 0) - GetTime())))
		end
		d.info:SetText(table.concat(lines, "\n"))
		if quote and quote.total then
			d.buy:SetText(("Buy %d for %s"):format(quote.qty, Money(quote.total, true)))
			d.buy:SetEnabled(true)
		else
			d.buy:SetText(want > 0 and ("Get price for %d"):format(want) or "Get price")
			d.buy:SetEnabled(ns.ahOpen and want > 0 and not (quote and not quote.total))
		end
	else
		d.qtyLabel:Hide(); d.qty:Hide()
		local nextA
		for _, r in ipairs(results or {}) do
			if (r.ownQty or 0) == 0 and r.auctionID ~= waitingBuy and (not c or r.unit <= c) then nextA = r; break end
		end
		local n = 0
		for _, r in ipairs(results or {}) do
			if (r.ownQty or 0) == 0 and (not c or r.unit <= c) then n = n + r.qty end
		end
		d.info:SetText(results and ("%d auctions at or under your cap. One click buys the cheapest."):format(n) or "Searching...")
		if waitingBuy then
			d.buy:SetText("Buying...")
			d.buy:Disable()
		elseif nextA then
			d.buy:SetText(("Buy next for %s"):format(Money(nextA.buyout, true)))
			d.buy:SetEnabled(ns.ahOpen)
			d.buy.target = nextA
		else
			d.buy:SetText("Nothing under your cap")
			d.buy:Disable()
			d.buy.target = nil
		end
	end
	if p and p.usual then
		-- once this item has been searched here, the live lowest replaces the snapshot's
		local lv = ns.LivePrice(pick.itemID)
		local lowest = lv and (lv.floor and ("lowest now " .. Money(lv.floor)) or "nobody else selling")
			or ("lowest at snapshot " .. (p.min and Money(p.min) or "-"))
		d.usual:SetText(("Usual %s · %s · sells %s a day"):format(
			Money(p.usual), lowest, p.spd and ("%.0f"):format(p.spd) or "?"))
	else
		d.usual:SetText("No tracker data for this item.")
	end
end

local function showOffers()
	local rows, cum = {}, 0
	for _, r in ipairs(results or {}) do
		local avail = r.qty - (r.ownQty or 0)
		if avail > 0 then
			cum = cum + avail
			rows[#rows + 1] = {
				r = r,
				price = Money(r.unit),
				qty = tostring(avail),
				cum = pick.commodity and tostring(cum) or (r.timeLeft and SecondsToTime(r.timeLeft, true) or ""),
				pct = pctOfUsual(r.unit, pick.itemID),
			}
		end
	end
	offers:SetData(rows, results and "Nobody else is selling this." or "Searching...")
	updateButtons()
end

local function searchPick()
	if not pick then return end
	local mine = pick
	local done = function(res)
		if pick ~= mine then return end
		results = res or {}
		if not detail.cap.userSet then
			local p = ns.Price(pick.itemID)
			detail.cap:Set(p and p.usual or (results[1] and results[1].unit))
		end
		showOffers()
	end
	results = nil
	showOffers()
	if pick.commodity then
		ns.Search({ itemID = pick.itemID, commodity = true, cb = done })
	else
		ns.Search({ itemKey = pick.key, cb = done })
	end
end

choose = function(b)
	clearQuote()
	local key = b.itemKey
	pick = { key = key, itemID = key.itemID, commodity = ns.IsCommodityKey(key), name = ns.ItemName(key) }
	detail.cap.userSet = false
	detail.cap:Set(nil)
	detail.qty:SetText("")
	detail.title:SetText(ns.QualityColor(pick.itemID) .. pick.name .. "|r" .. (pick.commodity and " · stackable: buy any amount at once" or " · one auction per click"))
	showBrowse()
	searchPick()
end

-- the click: one protected call each time
local function doBuy()
	if not pick then return end
	if pick.commodity then
		local qty = tonumber(detail.qty:GetText()) or 0
		if quote and quote.total and quote.qty == qty then
			AH.ConfirmCommoditiesPurchase(pick.itemID, qty)
			detail.buy:Disable()
			return
		end
		if qty < 1 then return end
		clearQuote()
		quote = { itemID = pick.itemID, qty = qty }
		AH.StartCommoditiesPurchase(pick.itemID, qty)
		updateButtons()
	else
		local r = detail.buy.target
		if not r or waitingBuy or r.bought then return end
		local c = cap()
		if c and r.unit > c then return end
		waitingBuy = r.auctionID
		AH.PlaceBid(r.auctionID, r.buyout)
		C_Timer.After(5, function()
			if waitingBuy == r.auctionID then waitingBuy = nil; updateButtons() end
		end)
		updateButtons()
	end
end

ns.On("COMMODITY_PRICE_UPDATED", function(unit, total)
	if not (quote and pick and quote.itemID == pick.itemID) then return end
	quote.unit, quote.total = unit, total
	local secs = AH.GetQuoteDurationRemaining and AH.GetQuoteDurationRemaining() or 30
	quote.expires = GetTime() + secs
	local q = quote
	C_Timer.After(secs, function()
		if quote == q then quote = nil; updateButtons() end
	end)
	updateButtons()
end)

ns.On("COMMODITY_PRICE_UNAVAILABLE", function()
	if quote then
		quote = nil
		ns.Print("that quantity isn't for sale any more.")
		updateButtons()
	end
end)

ns.On("COMMODITY_PURCHASE_SUCCEEDED", function()
	quote = nil
	if pick and pick.commodity then
		detail.qty:SetText("")
		updateButtons()
		C_Timer.After(0.5, searchPick)
	end
end)

ns.On("COMMODITY_PURCHASE_FAILED", function()
	quote = nil
	if detail then updateButtons() end
end)

local function boughtItem(auctionID)
	if waitingBuy and (not auctionID or waitingBuy == auctionID) then
		local id = waitingBuy
		waitingBuy = nil
		for i, r in ipairs(results or {}) do
			if r.auctionID == id then r.bought = true; table.remove(results, i); break end
		end
		if offers then showOffers() end
		-- a row can group several identical auctions; after a buy the server
		-- returns the rest under a NEW auctionID, so re-read the live listing
		if pick and not pick.commodity then C_Timer.After(0.5, searchPick) end
	end
end
ns.On("AUCTION_HOUSE_PURCHASE_COMPLETED", boughtItem)

ns.On("AUCTION_HOUSE_SHOW_ERROR", function()
	if waitingBuy then waitingBuy = nil; if detail then updateButtons() end end
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
	clearQuote()
	waitingBuy, waitingBrowse = nil, false
end)

-- Find from the shopping list: search by name and open the item, with its
-- price cap and the quantity still to buy.
function ns.BuyFind(name, itemID, cap, qty)
	ns.Show("buy")
	if not (searchBox and name) then return end
	searchBox:SetText(name)
	autoPick = { itemID = itemID, cap = cap, qty = qty }
	sendBrowse()
end

-- shift-click an item while the search box has focus
hooksecurefunc("ChatEdit_InsertLink", function(link)
	if searchBox and searchBox:HasFocus() and link then
		local name = link:match("%[(.-)%]")
		if name then
			searchBox:SetText(name)
			sendBrowse()
		end
	end
end)

-- ------------------------------------------------------------ layout
ns.AddTab({
	key = "buy", label = "Buy",
	build = function(panel)
		searchBox = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
		searchBox:SetSize(260, 20)
		searchBox:SetPoint("TOPLEFT", 8, 0)
		searchBox:SetAutoFocus(false)
		searchBox:SetScript("OnEnterPressed", function(self) self:ClearFocus(); sendBrowse() end)
		searchBox:SetScript("OnEscapePressed", searchBox.ClearFocus)
		local go = ns.Button(panel, "Search", 80, 22)
		go:SetPoint("LEFT", searchBox, "RIGHT", 8, 0)
		go:SetScript("OnClick", sendBrowse)

		list = ns.List(panel, 6, 18, {
			{ key = "name",   header = "Item",    width = 170 },
			{ key = "avail",  header = "For sale", width = 50, justify = "RIGHT" },
			{ key = "lowest", header = "Lowest",  width = 60, justify = "RIGHT" },
			{ key = "pct",    header = "vs usual", width = 48, justify = "RIGHT" },
		}, {
			onClick = function(row) choose(row.b) end,
			onEnter = function(row, f)
				local link = AH.GetItemKeySampleLink and AH.GetItemKeySampleLink(row.b.itemKey)
				if link then
					GameTooltip:SetOwner(f, "ANCHOR_RIGHT")
					GameTooltip:SetHyperlink(link)
					GameTooltip:Show()
				end
			end,
		})
		list:SetPoint("TOPLEFT", 0, -26)

		local d = CreateFrame("Frame", nil, panel)
		d:SetPoint("TOPLEFT", list, "BOTTOMLEFT", 0, -4)
		d:SetPoint("BOTTOMRIGHT", 0, 0)
		detail = d

		d.title = ns.Text(d, "GameFontNormal")
		d.title:SetPoint("TOPLEFT", 4, 0)
		d.title:SetWidth(390)
		d.usual = ns.Text(d, "GameFontDisableSmall")
		d.usual:SetPoint("TOPLEFT", d.title, "BOTTOMLEFT", 0, -2)
		d.usual:SetWidth(390)

		offers = ns.List(d, 5, 16, {
			{ key = "price", header = "Each",  width = 80, justify = "RIGHT" },
			{ key = "qty",   header = "Qty",   width = 50, justify = "RIGHT" },
			{ key = "cum",   header = "",      width = 80, justify = "RIGHT" },
			{ key = "pct",   header = "vs usual", width = 60, justify = "RIGHT" },
		}, {})
		offers:SetPoint("TOPLEFT", 0, -30)

		local cl = ns.Text(d, "GameFontNormalSmall")
		cl:SetText("Max each")
		cl:SetPoint("TOPLEFT", offers, "BOTTOMLEFT", 4, -4)
		d.cap = ns.MoneyBox(d)
		d.cap:SetPoint("LEFT", cl, "RIGHT", 4, 0)
		d.cap.onChange = function() d.cap.userSet = true; updateButtons() end
		ns.Tip(cl, "Price cap", "The most you'll pay per item. Starts at the usual price from your tracker.")

		d.qtyLabel = ns.Text(d, "GameFontNormalSmall")
		d.qtyLabel:SetText("Quantity")
		d.qtyLabel:SetPoint("LEFT", d.cap, "RIGHT", 14, 0)
		d.qty = ns.NumberBox(d, 50, 6)
		d.qty:SetPoint("LEFT", d.qtyLabel, "RIGHT", 8, 0)
		d.qty:SetScript("OnTextChanged", function(_, user) if user then clearQuote(); updateButtons() end end)

		d.info = ns.Text(d)
		d.info:SetPoint("TOPLEFT", cl, "BOTTOMLEFT", 0, -10)
		d.info:SetWidth(390)

		d.buy = ns.Button(d, "Buy", 190, 24)
		d.buy:SetPoint("BOTTOMRIGHT", 0, 4)
		d.buy:SetScript("OnClick", doBuy)
		ns.Tip(d.buy, "Buy", {
			"Stackables: the first click gets a price quote, the second buys that many from the cheapest sellers.",
			"Single items: each click buys the cheapest auction at or under your cap.",
		})

		local refresh = ns.Button(d, "Refresh", 80, 24)
		refresh:SetPoint("BOTTOMLEFT", 0, 4)
		refresh:SetScript("OnClick", function() clearQuote(); searchPick() end)

		d:Hide()
	end,
	show = function()
		showBrowse()
		updateButtons()
	end,
})
