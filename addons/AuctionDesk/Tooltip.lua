-- AuctionDesk tooltip: market facts from your tracker on every item tooltip.

local ADDON, ns = ...
local Money = ns.Money

local function speed(p)
	if not p.spd then return nil end
	if p.spd <= 0 then return "no sales in 7 days" end
	local s = (p.spd >= 10 and "%.0f a day" or "%.1f a day"):format(p.spd)
	if p.book and p.book > 0 then
		if p.book < 1 then
			s = s .. ", what's listed at the usual price sells in under a day"
		else
			s = s .. (", what's listed at the usual price lasts %.0f %s"):format(p.book, p.book < 1.5 and "day" or "days")
		end
	end
	return s
end

-- "Lowest now (checked 2 min ago)   18c (80 by others)": your latest live search here
local function liveLine(tt, lv)
	local label = ("Lowest now (checked %s)"):format(ns.Age(time() - lv.at))
	if lv.floor then
		tt:AddDoubleLine(label, ("%s (%d by others)"):format(Money(lv.floor), lv.count or 0), 1, 1, 1, 0.5, 1, 0.5)
	else
		tt:AddDoubleLine(label, "nobody else selling", 1, 1, 1, 0.5, 1, 0.5)
	end
end

local function addLines(tt, itemID, count)
	if not itemID or (ns.DB and ns.DB.settings.tooltip == false) then return end
	local house = ns.CurrentHouse()
	local p = ns.Price(itemID, house)
	local lv = ns.LivePrice(itemID, house) -- you searched it here: live beats the snapshot
	local cost = ns.Cost(itemID)
	if not p and not cost and not lv then return end
	local name = ns.HouseName(house)
	tt:AddLine(" ")
	tt:AddLine(("AuctionDesk · %s (%s)"):format(name, ns.Age(ns.DataAge(house))), 0.9, 0.7, 0.13)
	if p then
		local usual = p.usual and Money(p.usual) or "-"
		if count and count > 1 and p.usual then usual = usual .. (" · x%d: %s"):format(count, Money(p.usual * count)) end
		tt:AddDoubleLine("Usual price", usual, 1, 1, 1, 1, 1, 1)
		if lv then
			liveLine(tt, lv) -- replaces the snapshot's lowest price
		elseif p.min then
			local listed = ("%s (%d listed)"):format(Money(p.min), p.qty or 0)
			tt:AddDoubleLine("Lowest at snapshot", listed, 1, 1, 1, 1, 1, 1)
		else
			tt:AddDoubleLine("Lowest at snapshot", "none listed", 1, 1, 1, 0.6, 0.6, 0.6)
		end
		if p.avg then tt:AddDoubleLine("Sold for on average (7d)", Money(p.avg), 1, 1, 1, 1, 1, 1) end
		local sp = speed(p)
		if sp then tt:AddDoubleLine("Sells (estimate)", sp, 1, 1, 1, 0.8, 0.8, 0.8) end
	end
	if lv and not p then liveLine(tt, lv) end
	if cost then
		local _, _, paid, post = ns.Cost(itemID)
		tt:AddDoubleLine("You paid (30d avg)", Money(paid), 1, 1, 1, 1, 1, 1)
		if post > 0 then
			tt:AddDoubleLine("+ postage per item", post < 0.5 and "under 1c" or Money(post), 1, 1, 1, 1, 1, 1)
		end
		local be = ns.BreakEven(itemID, house)
		if be then
			tt:AddDoubleLine(("Break-even at %s (%d%% cut)"):format(name, ns.Cut(house) * 100 + 0.5), Money(be), 1, 1, 1, 1, 0.82, 0)
		end
	end
	-- the other side of the spread: faction house vs Booty Bay
	local other = ns.IsNeutral(house) and ns.FactionHouse() or ns.HOUSES.Neutral
	local op = ns.Price(itemID, other)
	if op and op.usual and ns.DB.settings.spread ~= false then
		tt:AddDoubleLine(("Usual at %s"):format(ns.HouseName(other)), Money(op.usual), 0.7, 0.7, 0.7, 0.7, 0.7, 0.7)
	end
	tt:Show()
end

local function stackCount(tt)
	-- bag tooltips: the hovered button's count
	local owner = tt:GetOwner()
	local c = owner and owner.count
	return type(c) == "number" and c or nil
end

local function fromTooltip(tt, data)
	-- an item shown inside another tooltip (the dish in a recipe) is not ours to price
	if data and tt.GetPrimaryTooltipData then
		local primary = tt:GetPrimaryTooltipData()
		if primary and primary ~= data then return end
	end
	-- The tooltip data names the item the tooltip is about. Ask it first:
	-- GetDisplayedItem/GetItem answer with the item a recipe teaches, so a
	-- recipe tooltip would show the cooked dish's prices.
	local id = data and type(data.id) == "number" and data.id or nil
	if not id then
		local link
		if TooltipUtil and TooltipUtil.GetDisplayedItem then
			link = select(2, TooltipUtil.GetDisplayedItem(tt))
		elseif tt.GetItem then
			link = select(2, tt:GetItem())
		end
		id = ns.ItemIDFromLink(link)
	end
	-- once per item, so an earlier call for another item can't block this one
	if id and tt._auctionDeskDone ~= id then
		tt._auctionDeskDone = id
		addLines(tt, id, stackCount(tt))
	end
end

local function hookClear(tt)
	tt:HookScript("OnTooltipCleared", function(self) self._auctionDeskDone = nil end)
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
	TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
		if tt ~= GameTooltip and tt ~= ItemRefTooltip then return end
		fromTooltip(tt, data)
	end)
	hookClear(GameTooltip)
	hookClear(ItemRefTooltip)
else
	-- older engines only
	for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
		if tt:HasScript("OnTooltipSetItem") then
			tt:HookScript("OnTooltipSetItem", fromTooltip)
			hookClear(tt)
		end
	end
end
