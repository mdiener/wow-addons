-- BagExport: writes every character's bags, bank, gold and own auctions to
-- the account-wide SavedVariables table BagExportDB, for outside tools.
-- Plain data only (tables, strings, numbers, booleans). Schema version 1:
--
-- BagExportDB = {
--   version = 1,
--   chars = {
--     ["Name Surname"] = {
--       name, surname, realm, faction, class, level,
--       money,                 -- copper
--       updated,               -- time() of the last bags/money update
--       bags = { [itemID] = item },
--       bank = { [itemID] = item }, bankUpdated,   -- only refreshed at the bank
--       auctions = { auction, ... }, auctionsUpdated, -- only refreshed at the AH
--       auctionsZone, auctionsSubZone, -- where that AH is (Booty Bay, Gadgetzan and
--                                         Everlook are the neutral houses)
--     },
--   },
-- }
-- item    = { count, boundCount, bound (= every copy is bound), name, link, quality }
-- auction = { itemID, name, link, count, buyout, bid, timeLeft, timeLeftSeconds, sold }

local ADDON = ...
local VERSION = 1

local DB, char
local bankOpen = false

-- ------------------------------------------------------------ helpers
local function isSecret(v) return issecretvalue ~= nil and issecretvalue(v) end
local function val(v) if v ~= nil and not isSecret(v) then return v end end

local function pack(...) return { n = select("#", ...), ... } end

-- call a game API without letting a missing function or an error stop us
local function call(fn, ...)
	if not fn then return end
	local r = pack(pcall(fn, ...))
	if not r[1] then return end
	return unpack(r, 2, r.n)
end

local function itemIDFromLink(link)
	return link and tonumber(link:match("|Hitem:(%d+)"))
end

local function nameFromLink(link)
	return link and link:match("|h%[(.-)%]|h")
end

-- ------------------------------------------------------------ containers
local function bagIDs()
	local ids, BI = {}, Enum and Enum.BagIndex
	if BI and BI.Backpack then
		for _, k in ipairs({ "Backpack", "Bag_1", "Bag_2", "Bag_3", "Bag_4", "ReagentBag" }) do
			if BI[k] then ids[#ids + 1] = BI[k] end
		end
	else
		for i = 0, (NUM_BAG_SLOTS or 4) do ids[#ids + 1] = i end
	end
	return ids
end

-- character bank: the main bank plus its bags (or bank tabs on newer clients);
-- the account-wide warband bank is left out
local function bankIDs()
	local ids, seen = {}, {}
	local function add(id) if id and not seen[id] then seen[id] = true ids[#ids + 1] = id end end
	local BI = Enum and Enum.BagIndex
	if BI then
		for k, id in pairs(BI) do
			if type(k) == "string" and type(id) == "number"
				and (k == "Bank" or k == "Reagentbank" or k:match("^BankBag_%d+$") or k:match("^CharacterBankTab_%d+$")) then
				add(id)
			end
		end
	end
	if #ids == 0 then
		add(BANK_CONTAINER or -1)
		local first = (NUM_BAG_SLOTS or 4) + 1
		for i = first, first + (NUM_BANKBAGSLOTS or 6) - 1 do add(i) end
	end
	table.sort(ids)
	return ids
end

local function isBound(bag, slot, info)
	if info and type(val(info.isBound)) == "boolean" then return info.isBound end
	if C_Item and C_Item.IsBound and ItemLocation and ItemLocation.CreateFromBagAndSlot then
		local loc = call(ItemLocation.CreateFromBagAndSlot, ItemLocation, bag, slot)
		if loc then return val(call(C_Item.IsBound, loc)) == true end
	end
	return false
end

-- Returns items, item count, and the number of slots seen. No slots at all
-- means the containers aren't readable (logging out, bank closed): the caller
-- then keeps what it had.
local function scan(ids)
	local items, total, slots = {}, 0, 0
	local C = C_Container
	if not C then return items, 0, 0 end
	for _, bag in ipairs(ids) do
		local n = val(call(C.GetContainerNumSlots, bag)) or 0
		slots = slots + n
		for slot = 1, n do
			local info = call(C.GetContainerItemInfo, bag, slot)
			if type(info) == "table" then
				local link = val(info.hyperlink)
				local id = val(info.itemID) or itemIDFromLink(link)
				local count = val(info.stackCount) or 1
				if id then
					local it = items[id]
					if not it then
						it = { count = 0, boundCount = 0, link = link, quality = val(info.quality) }
						it.name = nameFromLink(link) or (C_Item and C_Item.GetItemNameByID and val(call(C_Item.GetItemNameByID, id)))
						items[id] = it
					end
					it.count = it.count + count
					if isBound(bag, slot, info) then it.boundCount = it.boundCount + count end
					total = total + count
				end
			end
		end
	end
	for _, it in pairs(items) do it.bound = it.boundCount == it.count end
	return items, total, slots
end

-- ------------------------------------------------------------ character
local function charKey()
	local name, surname
	if UnitNameUnmodified then name, surname = UnitNameUnmodified("player") end
	if not name then name, surname = UnitName("player") end
	name, surname = val(name), val(surname)
	if surname == "" then surname = nil end
	return surname and (name .. " " .. surname) or name, name, surname
end

local function initChar()
	local key, name, surname = charKey()
	if not key then return end
	DB.chars[key] = DB.chars[key] or {}
	char = DB.chars[key]
	char.name, char.surname = name, surname
	char.realm = val(call(GetRealmName))
	char.faction = val((call(UnitFactionGroup, "player")))
	char.class = val(select(2, call(UnitClass, "player")))
end

-- moneyEvent: the money really changed (PLAYER_MONEY), so 0 is trusted;
-- otherwise a 0 (e.g. while logging out) doesn't replace a known amount
local function updateBasics(moneyEvent)
	if not char then return end
	local level = val(call(UnitLevel, "player"))
	if type(level) == "number" and level > 0 then char.level = level end
	local money = val(call(GetMoney))
	if type(money) == "number" and (money > 0 or moneyEvent or not char.money) then char.money = money end
	char.updated = time()
end

local function updateBags()
	if not char then return end
	local items, count, slots = scan(bagIDs())
	if slots > 0 then char.bags, char.bagCount = items, count end
	updateBasics()
end

local function updateBank()
	if not char or not bankOpen then return end
	local items, count, slots = scan(bankIDs())
	if slots == 0 then return end
	char.bank, char.bankCount = items, count
	char.bankUpdated = time()
end

-- ------------------------------------------------------------ auctions
local TIME_LEFT_LEGACY = { "short", "medium", "long", "very long" }

local function updateAuctionsModern()
	local AH = C_AuctionHouse
	local n = val(call(AH.GetNumOwnedAuctions))
	if not n then return end
	local list = {}
	for i = 1, n do
		local a = call(AH.GetOwnedAuctionInfo, i)
		if type(a) == "table" then
			local link = val(a.itemLink)
			local key = type(a.itemKey) == "table" and a.itemKey or {}
			list[#list + 1] = {
				itemID = val(key.itemID) or itemIDFromLink(link),
				name = nameFromLink(link), link = link,
				count = val(a.quantity) or 1,
				buyout = val(a.buyoutAmount), bid = val(a.bidAmount),
				timeLeftSeconds = val(a.timeLeftSeconds),
				sold = val(a.status) == 1,
			}
		end
	end
	char.auctions, char.auctionsUpdated = list, time()
	char.auctionsZone, char.auctionsSubZone = val(call(GetRealZoneText)), val(call(GetSubZoneText))
end

local function updateAuctionsLegacy()
	local n = val(call(GetNumAuctionItems, "owner"))
	if not n then return end
	local list = {}
	for i = 1, n do
		local name, _, count, _, _, _, _, _, _, buyout, bid, _, _, _, _, saleStatus, itemID = call(GetAuctionItemInfo, "owner", i)
		if val(name) then
			local link = val(call(GetAuctionItemLink, "owner", i))
			list[#list + 1] = {
				itemID = val(itemID) or itemIDFromLink(link),
				name = name, link = link, count = val(count) or 1,
				buyout = val(buyout), bid = val(bid),
				timeLeft = TIME_LEFT_LEGACY[val(call(GetAuctionItemTimeLeft, "owner", i)) or 0],
				sold = val(saleStatus) == 1,
			}
		end
	end
	char.auctions, char.auctionsUpdated = list, time()
	char.auctionsZone, char.auctionsSubZone = val(call(GetRealZoneText)), val(call(GetSubZoneText))
end

-- ------------------------------------------------------------ events
local frame = CreateFrame("Frame")
local pending = {}
local function later(what, fn, delay)
	if pending[what] then return end
	pending[what] = true
	C_Timer.After(delay or 0.3, function() pending[what] = nil fn() end)
end

local function reg(ev) pcall(frame.RegisterEvent, frame, ev) end
for _, ev in ipairs({
	"ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_LOGOUT", "BAG_UPDATE_DELAYED", "PLAYER_MONEY", "PLAYER_LEVEL_UP",
	"BANKFRAME_OPENED", "BANKFRAME_CLOSED", "PLAYERBANKSLOTS_CHANGED", "PLAYERBANKBAGSLOTS_CHANGED",
	"AUCTION_HOUSE_SHOW", "OWNED_AUCTIONS_UPDATED", "AUCTION_OWNED_LIST_UPDATE",
}) do reg(ev) end

frame:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" then
		if arg1 ~= ADDON then return end
		BagExportDB = BagExportDB or {}
		DB = BagExportDB
		DB.version = VERSION
		DB.chars = DB.chars or {}
		return
	end
	if not DB then return end
	if event == "PLAYER_LOGIN" then
		initChar()
		later("bags", updateBags, 2)
	elseif not char then
		return
	elseif event == "PLAYER_LOGOUT" then
		-- nothing to do: the containers already read empty by now, and the
		-- data is kept current by the events below
		return
	elseif event == "BAG_UPDATE_DELAYED" then
		later("bags", updateBags)
		if bankOpen then later("bank", updateBank) end
	elseif event == "PLAYER_MONEY" then
		updateBasics(true)
	elseif event == "PLAYER_LEVEL_UP" then
		updateBasics()
	elseif event == "BANKFRAME_OPENED" then
		bankOpen = true
		later("bank", updateBank, 0.5)
	elseif event == "BANKFRAME_CLOSED" then
		bankOpen = false -- the bank is already unreadable here: keep the last scan
	elseif event == "PLAYERBANKSLOTS_CHANGED" or event == "PLAYERBANKBAGSLOTS_CHANGED" then
		later("bank", updateBank)
	elseif event == "AUCTION_HOUSE_SHOW" then
		if C_AuctionHouse and C_AuctionHouse.QueryOwnedAuctions then
			call(C_AuctionHouse.QueryOwnedAuctions, {})
		end
	elseif event == "OWNED_AUCTIONS_UPDATED" then
		if C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions then updateAuctionsModern() end
	elseif event == "AUCTION_OWNED_LIST_UPDATE" then
		later("auctions", updateAuctionsLegacy)
	end
end)

-- ------------------------------------------------------------ /bagexport
local function ago(t)
	if not t then return "never" end
	local s = time() - t
	if s < 60 then return s .. "s ago" end
	if s < 3600 then return math.floor(s / 60) .. "m ago" end
	return math.floor(s / 3600) .. "h ago"
end

local function kinds(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end

SLASH_BAGEXPORT1 = "/bagexport"
SlashCmdList.BAGEXPORT = function()
	if not char then print("|cff33ff99BagExport|r: not ready yet.") return end
	updateBags()
	local m = char.money or 0
	print(("|cff33ff99BagExport|r %s: bags %d items (%d kinds), bank %s, %d auctions (%s, %s), %dg %ds %dc. Saved on /reload or logout."):format(
		charKey(), char.bagCount or 0, kinds(char.bags),
		char.bank and ("%d items, %s"):format(char.bankCount or 0, ago(char.bankUpdated)) or "not seen yet (open it once)",
		#(char.auctions or {}), ago(char.auctionsUpdated), char.auctionsZone or "AH not opened yet",
		math.floor(m / 10000), math.floor(m / 100) % 100, m % 100))
end
