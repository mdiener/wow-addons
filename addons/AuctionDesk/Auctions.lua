-- My Auctions tab: each of your auctions against the current lowest price of
-- everyone else's, and a button that cancels the ticked ones one per click.

local ADDON, ns = ...
local AH = C_AuctionHouse
local Money = ns.Money

local ROWS, ROW_H = 15, 18

-- ------------------------------------------------------------ shared helpers
-- Is this item key a commodity (stackable, bought by quantity)?
function ns.IsCommodityKey(key)
	if not key then return false end
	local info = AH.GetItemKeyInfo(key)
	if info and info.isCommodity ~= nil then return info.isCommodity end
	local stack = select(8, C_Item.GetItemInfo(key.itemID))
	return (stack or 1) > 1
end

function ns.ItemName(key, link)
	if link then
		local n = link:match("%[(.-)%]")
		if n then return n end
	end
	local info = key and AH.GetItemKeyInfo(key)
	if info and info.itemName then return info.itemName end
	return key and (C_Item.GetItemInfo(key.itemID)) or "?"
end

function ns.QualityColor(itemID)
	local q = select(3, C_Item.GetItemInfo(itemID))
	local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
	return c and c.hex or "|cffffffff"
end

-- ------------------------------------------------------------ state
local list, cancelBtn, scanBtn, summary
local auctions = {}          -- rows shown
local floors = {}            -- itemKey string -> { floor, at }
local ticked = {}            -- auctionID -> true/false (your choice survives refreshes)
local waitingCancel          -- auctionID being canceled
local gone = {}              -- canceled auctionIDs, kept out of stale lists until the AH closes

local function statusOf(a)
	-- this tab's own check, else a live search from Post or Buy, else the snapshot
	local f = floors[a.ks] or ns.LiveByKey(a.ks)
	if not f then
		local p = ns.Price(a.itemID)
		if p and p.min then
			if a.unit > p.min then return "|cff999999~over|r", p.min, "over" end
			return "|cff999999~lowest|r", p.min, "ok"
		end
		return "|cff999999?|r", nil, "unknown"
	end
	if not f.floor then return "|cff20ff20only one|r", nil, "ok" end
	if a.unit < f.floor then return "|cff20ff20lowest|r", f.floor, "ok" end
	if a.unit > f.floor then return "|cffff4040undercut|r", f.floor, "under" end
	-- tied at the lowest price: the newest listing sells first. Listings with a
	-- higher auction ID than yours are newer, so they sell before yours.
	local ahead, _, mixed = ns.NewerAt(f.results, a.unit, a.auctionID)
	if ahead > 0 then
		return ("|cffff4040behind %d|r"):format(ahead), f.floor, "newer", ahead
	end
	if not mixed then return "|cff20ff20newest|r", f.floor, "ok" end
	-- your units share a row with other sellers' (one row per price): fall back
	-- to how many others were at your price when you posted
	local rec = ns.PostRecord(a.itemID, a.unit)
	if not (rec and rec.others) then return "|cffffd100tied|r", f.floor, "tied" end
	if ns.OthersAt(f.results, a.unit) > rec.others then
		return "|cffff4040undercut|r", f.floor, "newer"
	end
	return "|cff20ff20newest|r", f.floor, "ok"
end

local function rebuild()
	if not list then return end
	local rows, cost, n = {}, 0, 0
	for _, a in ipairs(auctions) do
		local status, floor, kind, ahead = statusOf(a)
		if a.sold then
			status, kind = "|cff20ff20sold|r", "sold"
		end
		local checked = ticked[a.auctionID]
		if checked == nil then checked = kind == "under" or kind == "newer" end
		a.checked = checked and not a.sold
		a.kind, a.ahead = kind, ahead
		-- 1g 39s 90c vs 1g 39s 87c both read "1g 39s": show the copper when it matters
		local exact = floor and floor ~= a.unit and Money(floor) == Money(a.unit)
		local cancelling = a.auctionID == waitingCancel
		if cancelling then status = "|cff999999cancelling|r" end
		rows[#rows + 1] = {
			a = a, checked = a.checked, checkable = not a.sold,
			name = ns.QualityColor(a.itemID) .. a.name .. "|r",
			qty = tostring(a.qty),
			yours = Money(a.unit, nil, exact),
			lowest = floor and Money(floor, nil, exact) or "-",
			status = status,
		}
		if a.checked and not cancelling then
			n = n + 1
			cost = cost + (AH.GetCancelCost(a.auctionID) or 0)
		end
	end
	list:SetData(rows, ns.ahOpen and "No auctions." or "Open the auction house to see your auctions.")
	local scanning = ns.QueueLength()
	summary:SetText(("%d ticked%s%s"):format(n,
		cost > 0 and (" · cancelling costs " .. Money(cost)) or "",
		scanning > 0 and (" · checking prices (%d left)"):format(scanning) or ""))
	if waitingCancel then
		cancelBtn:SetText("Cancelling...")
		cancelBtn:Disable()
	else
		cancelBtn:SetText(n > 0 and ("Cancel next (%d)"):format(n) or "Cancel next")
		cancelBtn:SetEnabled(n > 0 and ns.ahOpen)
	end
end

local function scanPrices(force)
	local seen = {}
	for _, a in ipairs(auctions) do
		if not a.sold and not seen[a.ks] and (force or not floors[a.ks]) then
			seen[a.ks] = true
			local ks, key = a.ks, a.key
			local done = function(results)
				if results then
					local floor = ns.Floor(results)
					floors[ks] = { floor = floor, at = GetTime(), results = results }
					-- posted without a price check first: this check is the baseline
					for _, b in ipairs(auctions) do
						local rec = b.ks == ks and ns.PostRecord(b.itemID, b.unit)
						if rec and not rec.others then rec.others = ns.OthersAt(results, b.unit) end
					end
				end
				rebuild()
			end
			if a.commodity then
				ns.Search({ itemID = a.itemID, commodity = true, cb = done })
			else
				ns.Search({ itemKey = key, cb = done })
			end
		end
	end
	rebuild()
end

-- What a row shows that can change; same signature for every auction = no redraw.
local function signature(list)
	local s = {}
	for i, a in ipairs(list) do
		s[i] = ("%s:%s:%s:%s:%s"):format(a.auctionID, a.qty, a.unit, a.sold and 1 or 0, a.name)
	end
	return table.concat(s, ",")
end

-- force: redraw even when nothing changed (opening the tab)
local function readOwned(force)
	local fresh = {}
	local owned = AH.GetOwnedAuctions and AH.GetOwnedAuctions() or {}
	local sold = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1
	for _, o in ipairs(owned) do
		local key = o.itemKey
		if key and o.buyoutAmount and o.buyoutAmount > 0 and not gone[o.auctionID] then
			local commodity = ns.IsCommodityKey(key)
			local qty = math.max(1, o.quantity or 1)
			-- commodities: buyoutAmount is per unit. Items: per item, unless a real
			-- stack was posted as one auction (rare outside commodities).
			local unit = (commodity or not ns.Stacks(key.itemID)) and o.buyoutAmount or o.buyoutAmount / qty
			fresh[#fresh + 1] = {
				auctionID = o.auctionID, key = key, itemID = key.itemID, link = o.itemLink,
				name = ns.ItemName(key, o.itemLink), qty = qty, unit = unit,
				commodity = commodity, ks = ns.KeyString(key, commodity),
				sold = o.status == sold, timeLeft = o.timeLeftSeconds,
			}
		end
	end
	table.sort(fresh, function(x, y)
		if x.sold ~= y.sold then return y.sold end
		if x.name ~= y.name then return x.name < y.name end
		if x.unit ~= y.unit then return x.unit < y.unit end
		return x.auctionID < y.auctionID -- same item and price: keep a fixed order
	end)
	if not force and signature(fresh) == signature(auctions) then return end -- nothing changed: no redraw
	wipe(auctions)
	for i, a in ipairs(fresh) do auctions[i] = a end
	-- forget ticks for auctions that are gone
	local live = {}
	for _, a in ipairs(auctions) do live[a.auctionID] = true end
	for id in pairs(ticked) do if not live[id] then ticked[id] = nil end end
	-- scanPrices redraws when it has queued the searches
	if ns.ActiveTab() == "auctions" then scanPrices(false) else rebuild() end
end

-- The game can send several list updates in a row (ours, Blizzard's own UI):
-- read once after they settle.
local readPending
local function readOwnedSoon()
	if readPending then return end
	readPending = true
	C_Timer.After(0.2, function() readPending = nil; readOwned() end)
end

-- Ask the server for the real list; rows we saw cancelled stay out (gone).
local function resync()
	if ns.ahOpen and AH.QueryOwnedAuctions then AH.QueryOwnedAuctions({}) end
end

-- A cancel that wasn't confirmed: reload the list so an auction that did go
-- disappears. failed (the server said no): untick it so the next click moves on.
local function cancelUnconfirmed(auctionID, failed)
	if not auctionID or waitingCancel ~= auctionID then return end
	waitingCancel = nil
	if failed then ticked[auctionID] = false end
	resync()
	rebuild()
end

-- One cancel per click: the first ticked auction that can be cancelled.
local function cancelNext()
	if waitingCancel then return end
	for _, a in ipairs(auctions) do
		if a.checked and not a.sold then
			if AH.CanCancelAuction(a.auctionID) then
				local id = a.auctionID
				waitingCancel = id
				local ok, err = pcall(AH.CancelAuction, id)
				if not ok then
					print("|cffffd100AuctionDesk:|r couldn't cancel " .. a.name .. ": " .. tostring(err))
					cancelUnconfirmed(id, true)
					return
				end
				C_Timer.After(5, function() cancelUnconfirmed(id) end)
				rebuild()
				return
			else
				ticked[a.auctionID] = false
			end
		end
	end
	rebuild()
end

local function rowTooltip(row, frame)
	local a = row.a
	GameTooltip:SetOwner(frame, "ANCHOR_RIGHT")
	if a.link then GameTooltip:SetHyperlink(a.link) else GameTooltip:SetText(a.name) end
	GameTooltip:AddLine(" ")
	if a.commodity then
		GameTooltip:AddDoubleLine("Your price per unit", Money(a.unit, nil, true), 1, 1, 1, 1, 1, 1)
	else
		GameTooltip:AddDoubleLine("Your buyout", Money(a.unit * a.qty, nil, true), 1, 1, 1, 1, 1, 1)
	end
	if a.timeLeft then GameTooltip:AddDoubleLine("Time left", SecondsToTime(a.timeLeft), 1, 1, 1, 1, 1, 1) end
	if not a.sold then
		GameTooltip:AddDoubleLine("Cancel costs", Money(AH.GetCancelCost(a.auctionID) or 0), 1, 1, 1, 1, 1, 1)
	end
	local f = floors[a.ks] or ns.LiveByKey(a.ks)
	if a.kind == "tied" then
		GameTooltip:AddLine("Someone else is at your price in the same row as yours, and AuctionDesk didn't see when you posted, so it can't tell whose listing is newer. The newest listing at a price sells first.", 1, 0.82, 0, true)
	elseif a.kind == "newer" and a.ahead then
		GameTooltip:AddLine(("%d %s at your price %s listed after yours, so %s first. Cancel and repost at the same price to be the newest again."):format(
			a.ahead, a.ahead == 1 and "unit" or "units", a.ahead == 1 and "was" or "were", a.ahead == 1 and "it sells" or "they sell"), 1, 0.3, 0.3, true)
	elseif a.kind == "newer" then
		GameTooltip:AddLine("Someone posted at your price after you, so their listing sells first. Cancel and repost at the same price to be the newest again.", 1, 0.3, 0.3, true)
	elseif a.kind == "ok" and f and f.floor and a.unit == f.floor then
		GameTooltip:AddLine("Tied at the lowest price, and yours is the newest listing there, so it sells first.", 0.3, 1, 0.3, true)
	elseif a.kind == "under" and f and f.floor then
		GameTooltip:AddLine(("Someone is cheaper: %s. Cancel and repost at that price (don't undercut)."):format(Money(f.floor, nil, true)), 1, 0.3, 0.3, true)
	elseif a.kind == "unknown" or not f then
		GameTooltip:AddLine("Not checked yet: \"~\" means compared with the tracker's last snapshot.", 0.6, 0.6, 0.6, true)
	end
	GameTooltip:Show()
end

ns.AddTab({
	key = "auctions", label = "My Auctions",
	build = function(panel)
		list = ns.List(panel, ROWS, ROW_H, {
			{ key = "name",   header = "Item",   width = 146 },
			{ key = "qty",    header = "Qty",    width = 28, justify = "RIGHT" },
			{ key = "yours",  header = "Yours",  width = 60, justify = "RIGHT" },
			{ key = "lowest", header = "Lowest", width = 60, justify = "RIGHT" },
			{ key = "status", header = "",       width = 58, justify = "RIGHT" },
		}, {
			check = true,
			onCheck = function(row) ticked[row.a.auctionID] = row.checked; rebuild() end,
			onClick = function(row, button)
				if IsModifiedClick() and row.a.link then HandleModifiedItemClick(row.a.link); return end
				if row.checkable then
					ticked[row.a.auctionID] = not row.checked
					rebuild()
				end
			end,
			onEnter = rowTooltip,
		})
		list:SetPoint("TOPLEFT", 0, 0)

		summary = ns.Text(panel)
		summary:SetPoint("TOPLEFT", list, "BOTTOMLEFT", 4, -6)
		summary:SetWidth(380)

		cancelBtn = ns.Button(panel, "Cancel next", 112, 24)
		cancelBtn:SetPoint("BOTTOMRIGHT", 0, 4)
		cancelBtn:SetScript("OnClick", cancelNext)
		ns.Tip(cancelBtn, "Cancel next", {
			"Cancels the first ticked auction. One click, one cancel: the game requires a click for each.",
			"Undercut auctions are ticked for you; tick or untick any row.",
		})

		scanBtn = ns.Button(panel, "Check prices", 100, 24)
		scanBtn:SetPoint("BOTTOMLEFT", 0, 4)
		scanBtn:SetScript("OnClick", function() scanPrices(true) end)
		ns.Tip(scanBtn, "Check prices", "Searches the auction house once for each item you have listed, to see who's cheaper. Searches wait whenever the game says to slow down.")

		local tickAll = ns.Button(panel, "Tick undercut", 96, 24)
		tickAll:SetPoint("LEFT", scanBtn, "RIGHT", 4, 0)
		tickAll:SetScript("OnClick", function()
			for _, a in ipairs(auctions) do
				if not a.sold then ticked[a.auctionID] = a.kind == "under" or a.kind == "newer" end
			end
			rebuild()
		end)
		ns.Tip(tickAll, "Tick undercut", "Ticks the auctions someone is cheaper than, or that someone matched after you posted, and unticks the rest.")

		local untickAll = ns.Button(panel, "Untick all", 80, 24)
		untickAll:SetPoint("LEFT", tickAll, "RIGHT", 4, 0)
		untickAll:SetScript("OnClick", function()
			-- false, not nil: nil would let the next price check tick them again
			for _, a in ipairs(auctions) do ticked[a.auctionID] = false end
			rebuild()
		end)
		ns.Tip(untickAll, "Untick all", "Unticks every auction, so \"Cancel next\" cancels nothing until you tick some. A new price check won't tick them again.")
	end,
	show = function()
		if ns.ahOpen then AH.QueryOwnedAuctions({}) end
		readOwned(true)
	end,
})

ns.On("OWNED_AUCTIONS_UPDATED", readOwnedSoon)

-- A cancel removes just that row; no reload of the whole list.
-- Stackables can confirm with an ID that isn't in the list (or none): then
-- it's the one we were waiting on.
ns.On("AUCTION_CANCELED", function(auctionID)
	local index
	for i, a in ipairs(auctions) do
		if a.auctionID == auctionID then index = i; break end
	end
	if not index and waitingCancel then
		auctionID = waitingCancel
		for i, a in ipairs(auctions) do
			if a.auctionID == auctionID then index = i; break end
		end
	end
	waitingCancel = nil
	if index then
		gone[auctionID] = true -- auction IDs are never reused
		ticked[auctionID] = nil
		table.remove(auctions, index)
	end
	rebuild()
	resync() -- the server's list catches anything else; gone rows stay out
end)

-- The server turned the cancel down (often: that auction is already gone).
ns.On("AUCTION_HOUSE_SHOW_ERROR", function() cancelUnconfirmed(waitingCancel, true) end)

ns.On("AUCTION_HOUSE_SHOW", function() wipe(floors) end)
ns.On("AUCTION_HOUSE_CLOSED", function() wipe(gone) end)
