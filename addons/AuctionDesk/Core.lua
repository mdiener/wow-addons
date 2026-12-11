-- AuctionDesk core: saved data, price data from your tracker (Data.lua),
-- money formatting, which auction house you're at, what you paid for things,
-- and a throttled search queue.
--
-- Rules this addon keeps (Blizzard's AddOn policy and the game's own limits):
--   * every buy, bid, cancel and post is one call from one click of yours;
--     nothing protected runs from a timer, an event or a loop
--   * searches go one at a time and wait whenever the game says the
--     auction system is throttled (100 searches a minute at most)
--   * no full-house scans: market data comes from Data.lua, written outside
--     the game from Blizzard's official API

local ADDON, ns = ...
local AH = C_AuctionHouse

ns.VERSION = 1
local DB

-- ------------------------------------------------------------ helpers
local function call(fn, ...)
	if not fn then return nil end
	local ok, a, b, c, d = pcall(fn, ...)
	if ok then return a, b, c, d end
end
ns.call = call

function ns.Print(msg, ...)
	if select("#", ...) > 0 then msg = msg:format(...) end
	print("|cffe6b422AuctionDesk|r: " .. msg)
end

function ns.ItemIDFromLink(link)
	return link and tonumber(link:match("item:(%d+)"))
end

-- Does this item stack? Non-stackable items on the AH are one item per auction,
-- so a row's quantity counts grouped auctions, never a stack.
function ns.Stacks(itemID)
	local maxStack = itemID and select(8, C_Item.GetItemInfo(itemID))
	return (maxStack or 1) > 1
end

-- 12g 34s 56c, colored, compact: silver and copper are left off once gold is big.
-- exact keeps every non-zero part (two prices that differ by a few copper).
function ns.Money(c, plain, exact)
	if not c then return "-" end
	c = math.floor(c + 0.5)
	local neg = c < 0
	if neg then c = -c end
	local g, s, cp = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
	local G, S, C = "|cffffd700g|r", "|cffc7c7cfs|r", "|cffeda55fc|r"
	if plain then G, S, C = "g", "s", "c" end
	local out
	if exact then
		local parts = {}
		if g > 0 then parts[#parts + 1] = g .. G end
		if s > 0 then parts[#parts + 1] = s .. S end
		if cp > 0 or #parts == 0 then parts[#parts + 1] = cp .. C end
		out = table.concat(parts, " ")
	elseif g >= 100 then
		out = g .. G
	elseif g > 0 then
		out = s > 0 and (g .. G .. " " .. s .. S) or (g .. G)
	elseif s > 0 then
		out = cp > 0 and (s .. S .. " " .. cp .. C) or (s .. S)
	else
		out = cp .. C
	end
	return neg and ("-" .. out) or out
end

-- Two prices worth pointing out: more than 3% apart (and at least 3c).
function ns.PricesDiffer(a, b)
	if not (a and b) then return false end
	local d = math.abs(a - b)
	return d >= 3 and d > 0.03 * math.max(a, b)
end

function ns.Age(secs)
	if not secs then return "?" end
	if secs < 90 then return "just now" end
	if secs < 5400 then return ("%d min ago"):format(secs / 60) end
	if secs < 172800 then return ("%.0f h ago"):format(secs / 3600) end
	return ("%.0f days ago"):format(secs / 86400)
end

-- ------------------------------------------------------------ houses
-- Auction house IDs (Blizzard Game Data API, WoW Forever, Normal ruleset).
-- Data.lua can set them instead: houses[id].faction = "Horde" | "Alliance" | "Neutral".
ns.HOUSES = {
	Horde = 114,
	Alliance = 111,
	Neutral = 117,
}
if type(AuctionDeskData) == "table" and type(AuctionDeskData.houses) == "table" then
	for id, h in pairs(AuctionDeskData.houses) do
		if type(h) == "table" and ns.HOUSES[h.faction] and tonumber(id) then ns.HOUSES[h.faction] = tonumber(id) end
	end
end

-- The neutral (Steamwheedle) auction houses: Booty Bay, Gadgetzan, Everlook.
-- Their zones have no faction AH, so the zone's map ID settles it on any
-- client language; the English names are a second check.
local NEUTRAL_TOWNS = { ["Booty Bay"] = true, ["Gadgetzan"] = true, ["Everlook"] = true }
local NEUTRAL_MAPS = {
	[1434] = true, [1446] = true, [1452] = true,   -- Stranglethorn Vale, Tanaris, Winterspring (classic map IDs)
	[210] = true, [224] = true, [71] = true, [83] = true, -- the same zones' modern map IDs
}

local function inNeutralTown()
	if NEUTRAL_TOWNS[GetSubZoneText() or ""] or NEUTRAL_TOWNS[GetZoneText() or ""]
		or NEUTRAL_TOWNS[GetMinimapZoneText and GetMinimapZoneText() or ""] then
		return true
	end
	local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
	-- walk up from a sub-map (e.g. a building) to its zone
	for _ = 1, 4 do
		if not map then break end
		if NEUTRAL_MAPS[map] then return true end
		local info = C_Map.GetMapInfo and C_Map.GetMapInfo(map)
		map = info and info.parentMapID
		if map == 0 then break end
	end
	return false
end

function ns.FactionHouse()
	return ns.HOUSES[UnitFactionGroup("player") or ""] or ns.HOUSES.Horde
end

-- The house you're standing at while the AH is open, else your faction's.
function ns.CurrentHouse()
	if ns.ahOpen and ns.ahHouse then return ns.ahHouse end
	if inNeutralTown() then return ns.HOUSES.Neutral end
	return ns.FactionHouse()
end

function ns.IsNeutral(house) return house == ns.HOUSES.Neutral end

function ns.Cut(house)
	local h = ns.HouseData(house)
	if h and h.cut then return h.cut end
	return ns.IsNeutral(house) and 0.15 or 0.05
end

-- ------------------------------------------------------------ price data
-- Data.lua defines AuctionDeskData (see its header for the format). Item
-- entries are packed strings, unpacked on first use and kept.
local cache = {}

function ns.HouseData(house)
	local d = AuctionDeskData
	return d and d.houses and d.houses[house or ns.CurrentHouse()]
end

function ns.HouseName(house)
	local h = ns.HouseData(house)
	if h and h.name then return h.name end
	for name, id in pairs(ns.HOUSES) do if id == house then return name end end
	return tostring(house)
end

local FIELDS = { "usual", "min", "qty", "listings", "spd", "avg", "book" }

-- Price facts for an item at a house (default: the current one), or nil.
function ns.Price(itemID, house)
	if not itemID then return nil end
	house = house or ns.CurrentHouse()
	local hc = cache[house]
	if not hc then hc = {}; cache[house] = hc end
	local p = hc[itemID]
	if p ~= nil then return p or nil end
	local h = ns.HouseData(house)
	local raw = h and h.items and h.items[itemID]
	if type(raw) ~= "string" then hc[itemID] = false; return nil end
	p = {}
	local i = 0
	for field in (raw .. ","):gmatch("([^,]*),") do
		i = i + 1
		if FIELDS[i] then p[FIELDS[i]] = tonumber(field) end
	end
	hc[itemID] = p
	return p
end

-- How old the snapshot behind the data is, in seconds.
function ns.DataAge(house)
	local h = ns.HouseData(house)
	if h and h.snapshot then return time() - h.snapshot end
end

-- ------------------------------------------------------------ what you paid
-- Every purchase (this addon or the default UI) and every mail you send to
-- your own characters is saved account-wide, so the character that sells
-- sees what another one paid and what mailing it cost.
--
-- An outside tool may read this from SavedVariables. Any change to this layout: bump
-- PURCHASES_VERSION and tell whoever maintains the tool that reads it.
-- DB.purchases = { version = 1,
--   lots = { { item = itemID, qty = n, total = copper paid for all n,
--              unit = total / qty, house = 114|111|117 (nil if unknown),
--              char = "First Last", realm = "Realm" or nil, time = unix }, ... },
--   mail = { { item = itemID, qty = n, postage = copper for this attachment,
--              from = "First Last", to = as typed, realm = "Realm" or nil, time = unix }, ... } }
-- DB.chars = { ["First Last"] = true } (or "First Last-Realm" when the game has a realm name)
local PURCHASES_VERSION = 2   -- v2: full character names ("First Last"), realm nil when the game gives none
local BASIS = 30 * 86400    -- cost basis: the last 30 days
local STORE = 90 * 86400    -- records kept this long

-- Forever characters have a first and a last name: UnitName's second value is
-- the last name there, not a realm (BagExport reads it the same way).
local function blank(v) if v == nil or v == "" then return nil end return v end

local function me()
	local name, surname
	if UnitNameUnmodified then name, surname = UnitNameUnmodified("player") end
	if not name then name, surname = UnitName("player") end
	surname = blank(surname)
	local realm = blank(GetNormalizedRealmName and GetNormalizedRealmName()) or blank(GetRealmName and GetRealmName())
	return surname and (name .. " " .. surname) or name, realm
end

function ns.RecordPurchase(itemID, qty, copper)
	if not (DB and itemID and qty and qty > 0 and copper and copper > 0) then return end
	local char, realm = me()
	table.insert(DB.purchases.lots, {
		item = itemID, qty = qty, total = copper, unit = copper / qty,
		house = ns.ahOpen and ns.ahHouse or nil, char = char, realm = realm, time = time(),
	})
end

function ns.RecordPostage(itemID, qty, postage, to)
	if not (DB and itemID and qty and qty > 0 and postage and postage > 0) then return end
	local char, realm = me()
	table.insert(DB.purchases.mail, {
		item = itemID, qty = qty, postage = postage,
		from = char, to = to, realm = realm, time = time(),
	})
end

-- Cost per unit over the last 30 days: what you paid plus what mailing it
-- cost, spread over the units bought. Returns
-- costPerUnit, units, paidPerUnit, postagePerUnit, houses ({[house] = units}).
function ns.Cost(itemID)
	local P = DB and DB.purchases
	if not (P and itemID) then return nil end
	local now, q, paid, post, houses = time(), 0, 0, 0, {}
	for _, l in ipairs(P.lots) do
		if l.item == itemID and now - l.time <= BASIS then
			q, paid = q + l.qty, paid + l.total
			if l.house then houses[l.house] = (houses[l.house] or 0) + l.qty end
		end
	end
	if q == 0 then return nil end
	for _, m in ipairs(P.mail) do
		-- only mail between your own characters is part of the cost
		if m.item == itemID and now - m.time <= BASIS and ns.IsMyChar(m.to) then post = post + m.postage end
	end
	return (paid + post) / q, q, paid / q, post / q, houses
end

-- "you paid 1s 75c (40 bought at Blackwater) + 1c postage = 1s 76c each"
function ns.CostLine(itemID)
	local cost, q, paid, post, houses = ns.Cost(itemID)
	if not cost then return nil end
	local where = {}
	local known = 0
	for h, n in pairs(houses) do where[#where + 1] = ("%d at %s"):format(n, ns.HouseName(h)); known = known + n end
	table.sort(where)
	if #where > 0 and known < q then where[#where + 1] = ("%d elsewhere"):format(q - known) end
	local s = ("you paid %s (%s)"):format(ns.Money(paid), #where > 0 and table.concat(where, ", ") or (q .. " bought"))
	if post > 0 then
		s = s .. (" + %s postage = %s each"):format(post < 0.5 and "under 1c" or ns.Money(post), ns.Money(cost))
	end
	return s
end

local function prunePurchases()
	local now = time()
	for _, list in ipairs({ DB.purchases.lots, DB.purchases.mail }) do
		for i = #list, 1, -1 do
			if now - (list[i].time or 0) > STORE then table.remove(list, i) end
		end
	end
end

local function setupPurchases()
	DB.purchases = DB.purchases or { version = PURCHASES_VERSION, lots = {}, mail = {} }
	DB.purchases.version = PURCHASES_VERSION
	DB.purchases.lots = DB.purchases.lots or {}
	DB.purchases.mail = DB.purchases.mail or {}
	-- older layout: DB.costs[itemID] = { { time, qty, copper }, ... }
	if DB.costs then
		for id, lots in pairs(DB.costs) do
			for _, l in ipairs(lots) do
				table.insert(DB.purchases.lots, { item = id, qty = l[2], total = l[3], unit = l[3] / l[2], time = l[1] })
			end
		end
		DB.costs = nil
	end
	-- characters on this account that ran AuctionDesk: mail between them counts as postage
	local char, realm = me()
	DB.chars = DB.chars or {}
	-- v1 keys looked like "First-" (first name, empty realm): drop the empty realm
	local old = {}
	for key in pairs(DB.chars) do
		if key:sub(-1) == "-" then old[#old + 1] = key end
	end
	for _, key in ipairs(old) do DB.chars[key] = nil; DB.chars[key:sub(1, -2)] = true end
	DB.chars[realm and (char .. "-" .. realm) or char] = true
	-- the full name replaces an old first-name-only key ("First" -> "First Last")
	local first = char:match("^(%S+)%s")
	if first then DB.chars[first] = nil end
	for _, list in ipairs({ DB.purchases.lots, DB.purchases.mail }) do
		for _, r in ipairs(list) do r.realm = blank(r.realm) end
	end
	prunePurchases()
end

-- "First Last" -> "first", "last", nil;  "First-Realm" -> "first", nil, "realm"
local function splitName(n)
	n = n:gsub("^%s+", ""):gsub("%s+$", "")
	local who, realm = n:match("^(.-)%-(.*)$")
	if not who then who = n end
	local first, last = who:match("^(%S+)%s+(%S+)")
	first = first or who
	return first:lower(), last and last:lower(), blank(realm) and realm:gsub("[%s%-]", ""):lower()
end

-- Is this mail recipient one of your characters? Names match on the first
-- name; the last name and the realm only have to agree when both sides have one.
function ns.IsMyChar(name)
	if not (DB and DB.chars and name and name ~= "") then return false end
	local f, l, r = splitName(name)
	for key in pairs(DB.chars) do
		local kf, kl, kr = splitName(key)
		if kf == f and (not l or not kl or l == kl) and (not r or not kr or r == kr) then return true end
	end
	return false
end

-- Lowest price per unit that doesn't lose money, and why:
--   "paid":   (what you paid + postage) / (1 - cut)
--   "vendor": a vendor gives you more than that, so the floor is vendor / (1 - cut)
-- The deposit is NOT included: you get it back when the item sells; it is
-- only lost if the auction expires. Posting shows it separately.
function ns.BreakEven(itemID, house)
	local cost = ns.Cost(itemID)
	local vendor = select(11, C_Item.GetItemInfo(itemID))
	local base, why = cost, "paid"
	if not base or (vendor and vendor > base) then base, why = vendor, "vendor" end
	if not base or base <= 0 then return nil end
	return base / (1 - ns.Cut(house)), why
end

-- ------------------------------------------------------------ searches
-- One search at a time. A search waits until the throttled message system is
-- ready; results arrive through events and go to the callback as a list of
-- { unit, qty, auctionID, ownQty, timeLeft, link, buyout, bid } sorted by
-- unit price, cheapest first.
local queue, current = {}, nil
local SEARCH_TIMEOUT = 10

local function priceSort()
	local order = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0
	return { { sortOrder = order, reverseSort = false } }
end

local function readCommodity(itemID)
	local out = {}
	for i = 1, AH.GetNumCommoditySearchResults(itemID) or 0 do
		local r = AH.GetCommoditySearchResultInfo(itemID, i)
		if r then
			out[#out + 1] = {
				unit = r.unitPrice, qty = r.quantity, auctionID = r.auctionID,
				ownQty = r.numOwnerItems or 0, timeLeft = r.timeLeftSeconds,
			}
		end
	end
	return out
end

local function readItems(itemKey)
	local out = {}
	for i = 1, AH.GetNumItemSearchResults(itemKey) or 0 do
		local r = AH.GetItemSearchResultInfo(itemKey, i)
		if r and r.buyoutAmount and r.buyoutAmount > 0 then
			-- buyoutAmount is the price of ONE item; quantity counts identical
			-- auctions grouped into this row (seen in game: Blizzard's sell frame
			-- prefills the row's buyoutAmount as "per item" next to a "x3" row).
			local q = math.max(1, r.quantity or 1)
			out[#out + 1] = {
				unit = r.buyoutAmount, buyout = r.buyoutAmount, bid = r.bidAmount or r.minBid,
				qty = q, auctionID = r.auctionID, ownQty = r.containsOwnerItem and q or 0,
				timeLeft = r.timeLeftSeconds, link = r.itemLink, itemKey = r.itemKey,
			}
		end
	end
	table.sort(out, function(a, b) return a.unit < b.unit end)
	return out
end

local function sameKey(a, b)
	return a and b and a.itemID == b.itemID and (a.itemLevel or 0) == (b.itemLevel or 0)
		and (a.itemSuffix or 0) == (b.itemSuffix or 0)
end

-- Lowest price by OTHER sellers in a result list, the next price above it,
-- and how many units others have listed. Your own auctions don't count.
function ns.Floor(results)
	local floor, nextUp, count = nil, nil, 0
	for _, r in ipairs(results or {}) do
		if (r.qty or 0) > (r.ownQty or 0) then
			count = count + (r.qty - (r.ownQty or 0))
			if not floor then
				floor = r.unit
			elseif r.unit > floor and not nextUp then
				nextUp = r.unit
			end
		end
	end
	return floor, nextUp, count
end

-- "c<itemID>" for commodities, "i<itemID>:<itemLevel>:<suffix>" for items
function ns.KeyString(key, commodity)
	if commodity then return "c" .. key.itemID end
	return ("i%d:%d:%d"):format(key.itemID, key.itemLevel or 0, key.itemSuffix or 0)
end

-- ------------------------------------------------------------ live prices
-- The newest search result per item, from any tab. Once you've searched an
-- item at this auction house, tooltips and the tabs show that live price
-- instead of the tracker's snapshot (unless the snapshot is newer).
local live = { byItem = {}, byKey = {} }

local function remember(job, results)
	if not results then return end
	local itemID = job.commodity and job.itemID or (job.itemKey and job.itemKey.itemID)
	if not itemID then return end
	local floor, nextUp, count = ns.Floor(results)
	local e = {
		floor = floor, nextUp = nextUp, count = count, results = results,
		at = time(), house = ns.CurrentHouse(),
	}
	live.byItem[itemID] = e
	live.byKey[ns.KeyString(job.commodity and { itemID = itemID } or job.itemKey, job.commodity)] = e
end

local function fresh(e, house)
	if not e or e.house ~= (house or ns.CurrentHouse()) then return nil end
	local h = ns.HouseData(e.house)
	if h and h.snapshot and h.snapshot > e.at then return nil end -- the tracker has newer data
	return e
end

-- Live price facts for an item at a house (default: the current one), or nil:
-- { floor, nextUp, count, results, at (unix secs), house }. floor is nil when
-- nobody else is selling.
function ns.LivePrice(itemID, house) return fresh(itemID and live.byItem[itemID], house) end
function ns.LiveByKey(ks, house) return fresh(ks and live.byKey[ks], house) end

local pump

local function finish(results)
	local job = current
	current = nil
	if job then
		ns.lastResults = ns.lastResults or {}
		if job.commodity then ns.lastResults["c" .. job.itemID] = { at = GetTime(), list = results } end
		local okLive, errLive = pcall(remember, job, results)
		if not okLive then geterrorhandler()(errLive) end
		local ok, err = pcall(job.cb, results, job)
		if not ok then geterrorhandler()(err) end
	end
	pump()
end

pump = function()
	if current or #queue == 0 or not ns.ahOpen then return end
	if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then return end
	current = table.remove(queue, 1)
	current.sent = GetTime()
	local job = current
	if job.commodity then
		AH.SendSearchQuery(AH.MakeItemKey(job.itemID), priceSort(), true)
	elseif job.sell then
		AH.SendSellSearchQuery(job.itemKey, priceSort(), true)
	else
		AH.SendSearchQuery(job.itemKey, priceSort(), true)
	end
	C_Timer.After(SEARCH_TIMEOUT, function()
		if current == job then finish(nil) end
	end)
end

-- ns.Search{ itemID = n, commodity = true, cb = fn }  or
-- ns.Search{ itemKey = key, sell = bool, cb = fn }. Same item queued twice
-- keeps one entry and calls both callbacks.
function ns.Search(job)
	local pending = { unpack(queue) }
	if current then pending[#pending + 1] = current end
	for _, q in ipairs(pending) do
		if (job.commodity and q.commodity and q.itemID == job.itemID)
			or (not job.commodity and not q.commodity and sameKey(q.itemKey, job.itemKey)) then
			local a, b = q.cb, job.cb
			q.cb = function(...) a(...); b(...) end
			return
		end
	end
	queue[#queue + 1] = job
	pump()
end

function ns.QueueLength() return #queue + (current and 1 or 0) end

-- ------------------------------------------------------------ events
local frame = CreateFrame("Frame")
ns.eventFrame = frame
local listeners = {}

-- ns.On("EVENT", fn): several modules can listen to the same event.
function ns.On(event, fn)
	if not listeners[event] then
		listeners[event] = {}
		pcall(frame.RegisterEvent, frame, event)
	end
	table.insert(listeners[event], fn)
end

frame:SetScript("OnEvent", function(_, event, ...)
	for _, fn in ipairs(listeners[event] or {}) do
		local ok, err = pcall(fn, ...)
		if not ok then geterrorhandler()(err) end
	end
end)

ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON then return end
	AuctionDeskDB = AuctionDeskDB or {}
	DB = AuctionDeskDB
	ns.DB = DB
	DB.settings = DB.settings or {}
	DB.pos = DB.pos or {}
	setupPurchases()
	if ns.OnLoad then ns.OnLoad() end
end)

ns.On("AUCTION_HOUSE_SHOW", function()
	ns.ahOpen = true
	ns.ahHouse = inNeutralTown() and ns.HOUSES.Neutral or ns.FactionHouse()
	pump()
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
	ns.ahOpen = false
	wipe(queue)
	current = nil
end)

ns.On("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", function() pump() end)

ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", function(itemID)
	if current and current.commodity and current.itemID == itemID then finish(readCommodity(itemID)) end
end)

ns.On("ITEM_SEARCH_RESULTS_UPDATED", function(itemKey)
	if current and not current.commodity and current.itemKey and itemKey and itemKey.itemID == current.itemKey.itemID then
		finish(readItems(itemKey))
	end
end)

-- ------------------------------------------------------------ purchases
-- Anything you buy, through this addon or the default UI, is recorded so the
-- posting helper knows your break-even. Hooks only watch; they never call
-- anything protected.
local pendingBids = {}   -- auctionID -> { itemID, qty, amount }
local pendingCommodity   -- { itemID, qty, total }

local function lookupItemAuction(auctionID)
	local info = AH.GetAuctionInfoByID and AH.GetAuctionInfoByID(auctionID)
	local key = info and info.itemKey
	if not key then return nil end
	-- a grouped row of non-stackable items: one PlaceBid buys one of them
	local qty = 1
	if ns.Stacks(key.itemID) then
		for i = 1, AH.GetNumItemSearchResults(key) or 0 do
			local r = AH.GetItemSearchResultInfo(key, i)
			if r and r.auctionID == auctionID then qty = r.quantity or 1; break end
		end
	end
	return key.itemID, qty, info.buyoutAmount
end

hooksecurefunc(AH, "PlaceBid", function(auctionID, amount)
	local itemID, qty, buyout = lookupItemAuction(auctionID)
	-- only buyouts count as purchases; a bid may still be outbid
	if itemID and buyout and amount and amount >= buyout then
		pendingBids[auctionID] = { itemID, qty, amount }
	end
end)

hooksecurefunc(AH, "ConfirmCommoditiesPurchase", function(itemID, qty)
	pendingCommodity = { itemID, qty, ns.commodityQuote and ns.commodityQuote.itemID == itemID and ns.commodityQuote.total }
end)

ns.On("COMMODITY_PRICE_UPDATED", function(unit, total)
	if ns.commodityQuote then ns.commodityQuote.unit, ns.commodityQuote.total = unit, total end
end)

hooksecurefunc(AH, "StartCommoditiesPurchase", function(itemID, qty)
	ns.commodityQuote = { itemID = itemID, qty = qty }
end)

ns.On("AUCTION_HOUSE_PURCHASE_COMPLETED", function(auctionID)
	local p = pendingBids[auctionID]
	if p then
		ns.RecordPurchase(p[1], p[2], p[3])
		pendingBids[auctionID] = nil
	end
end)

ns.On("COMMODITY_PURCHASE_SUCCEEDED", function()
	local p = pendingCommodity
	if p and p[3] then ns.RecordPurchase(p[1], p[2], p[3]) end
	pendingCommodity = nil
	ns.commodityQuote = nil
end)

ns.On("COMMODITY_PURCHASE_FAILED", function()
	pendingCommodity = nil
end)

-- ------------------------------------------------------------ your posts
-- At the same price the newest listing sells first, but the AH doesn't say
-- which listing is newest. So when you post (through AuctionDesk or the
-- default UI) we note how many OTHER auctions were already at your price.
-- Later, more of them at that price means someone posted after you.
-- DB.posts["itemID:unit"] = { at = time(), others = n or nil (unknown) }
local POST_KEEP = 3 * 86400

-- Others' quantity at exactly this unit price in a normalized result list.
function ns.OthersAt(results, unit)
	local n = 0
	for _, r in ipairs(results or {}) do
		if r.unit == unit then n = n + math.max(0, (r.qty or 0) - (r.ownQty or 0)) end
	end
	return n
end

-- Who is ahead of your auction at its price? The server hands out auction IDs
-- from one increasing counter (checked against two days of API snapshots: new
-- IDs are always higher), and at the same price the newest listing sells first
-- (newest-first in about 70% of commodity partial fills, oldest-first in 1-2%).
-- So other sellers' listings at your price with a higher ID sell before yours.
-- Returns units ahead, listings ahead, and mixed = true when a result row mixes
-- your units with other sellers' (one row per price): then the order inside it
-- can't be read, and listings in it aren't counted.
function ns.NewerAt(results, unit, myAuctionID)
	local units, listings, mixed = 0, 0, false
	for _, r in ipairs(results or {}) do
		local others = (r.qty or 0) - (r.ownQty or 0)
		if r.unit == unit and others > 0 and r.auctionID ~= myAuctionID then
			if (r.ownQty or 0) > 0 then
				mixed = true
			elseif myAuctionID and r.auctionID and r.auctionID > myAuctionID then
				units, listings = units + others, listings + 1
			end
		end
	end
	return units, listings, mixed
end

function ns.PostRecord(itemID, unit)
	return DB and DB.posts and itemID and unit and DB.posts[itemID .. ":" .. unit]
end

local function recordPost(itemID, unit, results)
	if not (DB and itemID and unit and unit > 0) then return end
	DB.posts[itemID .. ":" .. unit] = {
		at = time(),
		-- an empty list may just mean "not searched": count it at the first check instead
		others = results and #results > 0 and ns.OthersAt(results, unit) or nil,
	}
end

-- what the client last saw for this item, without asking the server
local function cachedItemResults(loc)
	local key = AH.GetItemKeyFromItem and AH.GetItemKeyFromItem(loc)
	if not key then return nil end
	local res = readItems(key)
	if #res == 0 then
		local k = { itemID = key.itemID, itemLevel = 0, itemSuffix = 0 }
		res = readItems(k)
	end
	return res, key.itemID
end

local function onPostItem(loc, duration, qty, bid, buyout)
	local ok, res, itemID = pcall(cachedItemResults, loc)
	if ok and itemID then recordPost(itemID, buyout, res) end
end

local function postedCommodity(loc, unitPrice)
	local itemID = loc and C_Item.GetItemID and C_Item.GetItemID(loc)
	if not itemID and loc and loc.bag and loc.slot then
		itemID = C_Container.GetContainerItemID(loc.bag, loc.slot)
	elseif not itemID and loc and loc.GetBagAndSlot then
		itemID = C_Container.GetContainerItemID(loc:GetBagAndSlot())
	end
	if itemID then recordPost(itemID, unitPrice, readCommodity(itemID)) end
end

local function onPostCommodity(loc, duration, qty, unitPrice)
	local ok, err = pcall(postedCommodity, loc, unitPrice)
	if not ok and ns.debug then ns.Print(err) end
end

-- watch only: these hooks run after Blizzard's call and change nothing
if AH.PostItem then hooksecurefunc(AH, "PostItem", onPostItem) end
if AH.ConfirmPostItem then hooksecurefunc(AH, "ConfirmPostItem", onPostItem) end
if AH.PostCommodity then hooksecurefunc(AH, "PostCommodity", onPostCommodity) end
if AH.ConfirmPostCommodity then hooksecurefunc(AH, "ConfirmPostCommodity", onPostCommodity) end

local function prunePosts()
	local now = time()
	for k, p in pairs(DB.posts) do
		if now - (p.at or 0) > POST_KEEP then DB.posts[k] = nil end
	end
end

ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON then return end
	DB.posts = DB.posts or {}
	prunePosts()
end)

-- ------------------------------------------------------------ mail
-- Watch only: the SendMail hook snapshots the attachments and the postage;
-- the record is kept once the game says the mail went out. Sends that stop
-- at a confirmation dialog and are cancelled never reach MAIL_SEND_SUCCESS.
local pendingMail = {}   -- oldest first: { to, items = { { itemID, count } }, price, at }

local function snapshotMail(recipient)
	local items = {}
	for i = 1, ATTACHMENTS_MAX_SEND or 12 do
		local _, itemID, _, count = GetSendMailItem(i)
		if itemID then items[#items + 1] = { itemID, math.max(1, count or 1) } end
	end
	if #items == 0 then return end
	-- a send that never went out (cancelled confirmation) shouldn't linger
	for i = #pendingMail, 1, -1 do
		if GetTime() - pendingMail[i].at > 60 then table.remove(pendingMail, i) end
	end
	table.insert(pendingMail, {
		to = recipient, items = items, at = GetTime(),
		price = (GetSendMailPrice and GetSendMailPrice()) or 30 * #items,
	})
end

if SendMail then
	hooksecurefunc("SendMail", function(recipient)
		local ok, err = pcall(snapshotMail, recipient)
		if not ok and ns.debug then ns.Print(err) end
	end)
end

ns.On("MAIL_SEND_SUCCESS", function()
	local m = table.remove(pendingMail, 1)
	if not m then return end
	-- postage is charged per filled attachment slot
	local each = m.price / #m.items
	local to = m.to and m.to:gsub("^%s+", ""):gsub("%s+$", "")
	for _, it in ipairs(m.items) do ns.RecordPostage(it[1], it[2], each, to) end
end)

ns.On("MAIL_FAILED", function() table.remove(pendingMail, 1) end)
