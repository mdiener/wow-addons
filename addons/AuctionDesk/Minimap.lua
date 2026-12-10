-- AuctionDesk minimap button (LibDBIcon, like Leatrix, VuhDo and Questie).
-- Left-click opens or closes the panel; right-click opens a menu with the
-- tabs and settings; drag to move it around the minimap.

local ADDON, ns = ...

local LDB = LibStub("LibDataBroker-1.1", true)
local DBIcon = LibStub("LibDBIcon-1.0", true)
if not (LDB and DBIcon) then return end

local TABS = {
	{ key = "auctions", label = "My Auctions" },
	{ key = "post",     label = "Post" },
	{ key = "buy",      label = "Buy" },
}

local function hideButton()
	ns.DB.minimap.hide = true
	DBIcon:Hide(ADDON)
	ns.Print("minimap button hidden. /ad minimap brings it back.")
end

function ns.ToggleMinimapButton()
	if ns.DB.minimap.hide then
		ns.DB.minimap.hide = false
		DBIcon:Show(ADDON)
		ns.Print("minimap button shown.")
	else
		hideButton()
	end
end

-- the modern menu (MenuUtil); the old dropdown if this client lacks it
local function openMenu(owner)
	if MenuUtil and MenuUtil.CreateContextMenu then
		MenuUtil.CreateContextMenu(owner, function(_, root)
			root:CreateTitle("AuctionDesk")
			for _, t in ipairs(TABS) do
				root:CreateButton(t.label, function() ns.Show(t.key) end)
			end
			root:CreateButton("Shopping list", ns.ToggleShopping)
			root:CreateDivider()
			for _, def in ipairs(ns.SETTINGS) do
				root:CreateCheckbox(def.label,
					function() return ns.IsOn(def.key) end,
					function() ns.SetSetting(def.key, not ns.IsOn(def.key)) end)
			end
			root:CreateDivider()
			root:CreateButton("Price data info", ns.PrintDataInfo)
			root:CreateButton("Hide minimap button", hideButton)
		end)
		return
	end

	local menu = AuctionDeskMinimapMenu or CreateFrame("Frame", "AuctionDeskMinimapMenu", UIParent, "UIDropDownMenuTemplate")
	UIDropDownMenu_Initialize(menu, function(_, level)
		local info = UIDropDownMenu_CreateInfo()
		info.text, info.isTitle, info.notCheckable = "AuctionDesk", true, true
		UIDropDownMenu_AddButton(info, level)
		for _, t in ipairs(TABS) do
			info = UIDropDownMenu_CreateInfo()
			info.text, info.notCheckable = t.label, true
			info.func = function() ns.Show(t.key) end
			UIDropDownMenu_AddButton(info, level)
		end
		info = UIDropDownMenu_CreateInfo()
		info.text, info.notCheckable, info.func = "Shopping list", true, ns.ToggleShopping
		UIDropDownMenu_AddButton(info, level)
		for _, def in ipairs(ns.SETTINGS) do
			info = UIDropDownMenu_CreateInfo()
			info.text, info.isNotRadio, info.keepShownOnClick = def.label, true, true
			info.checked = function() return ns.IsOn(def.key) end
			info.func = function() ns.SetSetting(def.key, not ns.IsOn(def.key)) end
			UIDropDownMenu_AddButton(info, level)
		end
		for _, item in ipairs({ { "Price data info", ns.PrintDataInfo }, { "Hide minimap button", hideButton } }) do
			info = UIDropDownMenu_CreateInfo()
			info.text, info.notCheckable, info.func = item[1], true, item[2]
			UIDropDownMenu_AddButton(info, level)
		end
	end, "MENU")
	ToggleDropDownMenu(1, nil, menu, owner, 0, 0)
end

local broker = LDB:NewDataObject(ADDON, {
	type = "launcher",
	text = "AuctionDesk",
	icon = "Interface\\Icons\\INV_Misc_Coin_02",
	OnClick = function(self, button)
		if button == "RightButton" then
			openMenu(self)
		else
			ns.Toggle()
		end
	end,
	OnTooltipShow = function(tt)
		tt:AddLine("AuctionDesk")
		local house = ns.CurrentHouse()
		local age = ns.DataAge(house)
		if age then
			tt:AddLine(("%s prices from %s"):format(ns.HouseName(house), ns.Age(age)), 0.8, 0.8, 0.8)
		else
			tt:AddLine("No price data loaded", 1, 0.4, 0.4)
		end
		tt:AddLine(" ")
		tt:AddLine("|cffffffffLeft-click|r open or close", 0.8, 0.8, 0.8)
		tt:AddLine("|cffffffffRight-click|r menu and settings", 0.8, 0.8, 0.8)
		tt:AddLine("|cffffffffDrag|r move around the minimap", 0.8, 0.8, 0.8)
	end,
})

ns.On("ADDON_LOADED", function(name)
	if name ~= ADDON then return end
	ns.DB.minimap = ns.DB.minimap or {}
	DBIcon:Register(ADDON, broker, ns.DB.minimap)
end)
