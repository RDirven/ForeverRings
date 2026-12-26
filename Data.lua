local _, ns = ...

-- Eight slices per ring: one per stick direction (incl. diagonals).
-- Need more? Put a sub-ring in a slot.
ns.MAX_SLICES = 8

-- Item class/subclass IDs (Enum.ItemClass / Enum.ItemConsumableSubclass)
local CLASS_CONSUMABLE = 0
local SUBCLASS_FOOD_DRINK = 5
local CLASS_WEAPON = 2
local CLASS_ARMOR = 4
local CLASS_QUEST = 12

local function ItemSlice(itemID)
	local slice = {
		type = "item",
		value = "item:" .. itemID,
		itemID = itemID,
		icon = C_Item.GetItemIconByID(itemID),
		name = C_Item.GetItemNameByID(itemID),
	}
	if PlayerHasToy and PlayerHasToy(itemID) then
		slice.type, slice.value = "toy", itemID
	end
	return slice
end

-- "Rank 3" and the like, for spells that have ranks.
function ns.SpellRank(spellID)
	local sub = (C_Spell.GetSpellSubtext and C_Spell.GetSpellSubtext(spellID))
		or (GetSpellSubtext and GetSpellSubtext(spellID))
	return sub ~= "" and sub or nil
end

-- "Fireball (Rank 3)", or just the name.
function ns.SpellLabel(spellID)
	local name = C_Spell.GetSpellName(spellID)
	local rank = name and ns.SpellRank(spellID)
	return rank and (name .. " (" .. rank .. ")") or name
end

local function SpellSlice(spellID)
	return {
		type = "spell",
		value = spellID,
		icon = C_Spell.GetSpellTexture(spellID),
		name = ns.SpellLabel(spellID),
	}
end

-- Where slots sit: up, right, down, left, then the diagonals. A slot's place
-- never depends on how many there are, so adding one never moves the others,
-- and every slot is exactly one stick direction.
ns.PLACES = { 0, 90, 180, 270, 45, 135, 225, 315 }
ns.PLACE_NAMES = { "Up", "Right", "Down", "Left", "Up-right", "Down-right", "Down-left", "Up-left" }

-- Angles of the slots, and the slot for each stick direction (0-7, clockwise
-- from up). A direction between two slots belongs to neither: the aim stays
-- where it was. The Party ring is a pizza: equal slices, every direction hits.
function ns.Layout(slices, pizza)
	local angles, dirs = {}, {}
	for i = 1, #slices do
		angles[i] = pizza and (i - 1) * 360 / #slices or ns.PLACES[i]
	end
	for d = 0, 7 do
		local best, off, tie = nil, 360, false
		for i, angle in ipairs(angles) do
			local diff = math.abs((d * 45 - angle + 180) % 360 - 180)
			if diff < off - 0.01 then
				best, off, tie = i, diff, false
			elseif diff < off + 0.01 then
				tie = true
			end
		end
		if best and (pizza or not tie) and slices[best].type then
			dirs[d] = best
		end
	end
	return angles, dirs
end

-- Keeps every item of a self-filling ring in its own place, also after a
-- relog. ids: what should be in the ring, most important first. A place is
-- only given away when something else needs it, so the potion you bought back
-- lands where it always was. Returns one id or false per place.
local function KeepPlaces(ring, ids)
	local who = (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "")
	local all = ForeverRingsDB.places
	all[who] = all[who] or {}
	all[who][ring] = all[who][ring] or {}
	local places, wanted, placed = all[who][ring], {}, {}
	for i = 1, math.min(#ids, ns.MAX_SLICES) do
		wanted[ids[i]] = true
	end
	for i = 1, ns.MAX_SLICES do
		if places[i] and wanted[places[i]] then
			placed[places[i]] = true
		end
	end
	for i = 1, math.min(#ids, ns.MAX_SLICES) do
		local id = ids[i]
		if not placed[id] then
			local spot
			for p = 1, ns.MAX_SLICES do
				if not places[p] then
					spot = p
					break
				end
			end
			for p = 1, spot and 0 or ns.MAX_SLICES do
				if not wanted[places[p]] then
					spot = p
					break
				end
			end
			places[spot] = id
		end
	end
	local list = {}
	for p = 1, ns.MAX_SLICES do
		list[p] = places[p] and wanted[places[p]] and places[p] or false
	end
	while list[#list] == false do
		list[#list] = nil
	end
	return list
end

local function Truncate(list)
	for i = #list, ns.MAX_SLICES + 1, -1 do
		list[i] = nil
	end
	return list
end

-- Returns the unique itemIDs in the player's bags that pass the filter.
local function ScanBags(filter)
	local found, seen = {}, {}
	local lastBag = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS
	for bag = 0, lastBag do
		for slot = 1, C_Container.GetContainerNumSlots(bag) do
			local info = C_Container.GetContainerItemInfo(bag, slot)
			local id = info and info.itemID
			if id and not seen[id] and filter(id) then
				seen[id] = true
				found[#found + 1] = id
			end
		end
	end
	return found
end

ns.ScanBags = ScanBags

local function IsFood(itemID)
	local _, _, _, _, _, classID, subClassID = C_Item.GetItemInfoInstant(itemID)
	return classID == CLASS_CONSUMABLE and subClassID == SUBCLASS_FOOD_DRINK
end

-- Usable items for the Bag ring; quest items get their own ring.
-- Consumables you reach for in a fight, in this order. Known by their class, so
-- they count even while the client hasn't loaded the item's spell yet.
local BAG_FIRST = { [1] = 1, [7] = 2, [2] = 3, [3] = 3, [4] = 4 } -- potion, bandage, elixir, flask, scroll

local function BagRank(itemID)
	local _, _, _, _, _, classID, subClassID = C_Item.GetItemInfoInstant(itemID)
	return classID == CLASS_CONSUMABLE and BAG_FIRST[subClassID] or 9
end

local function IsUsable(itemID)
	local _, _, _, _, _, classID = C_Item.GetItemInfoInstant(itemID)
	if BagRank(itemID) < 9 then
		return true
	end
	if classID == CLASS_WEAPON or classID == CLASS_ARMOR or classID == CLASS_QUEST or IsFood(itemID) then
		return false
	end
	return C_Item.GetItemSpell(itemID) ~= nil
end

local function IsQuestUsable(itemID)
	local _, _, _, _, _, classID = C_Item.GetItemInfoInstant(itemID)
	return classID == CLASS_QUEST and C_Item.GetItemSpell(itemID) ~= nil
end

-- Game panels, opened by clicking their micro menu button or calling the
-- function behind it. Only the ones this client has show up. The character
-- window (and its Reputation/Skills tabs) only opens through its button: from
-- addon code it trips over the client's secret values.
--   buttons: micro menu buttons to click (first one that exists)
--   fn, arg: function to call when there's no button
ns.MENUS = {
	{ id = "character", name = "Character", icon = "Interface\\Icons\\INV_Chest_Chain_05", buttons = { "CharacterMicroButton" } },
	{ id = "bags", name = "Bags", icon = "Interface\\Icons\\INV_Misc_Bag_10", fn = "ToggleAllBags" },
	{ id = "spellbook", name = "Spellbook", icon = "Interface\\Icons\\INV_Misc_Book_09", buttons = { "SpellbookMicroButton", "PlayerSpellsMicroButton" } },
	{ id = "talents", name = "Talents", icon = "Interface\\Icons\\Ability_Marksmanship", buttons = { "TalentMicroButton" } },
	{ id = "quests", name = "Quest log", icon = "Interface\\Icons\\INV_Misc_Book_08", buttons = { "QuestLogMicroButton" }, fn = "ToggleQuestLog" },
	{ id = "map", name = "Map", icon = "Interface\\Icons\\INV_Misc_Map_01", fn = "ToggleWorldMap", buttons = { "WorldMapMicroButton" } },
	{ id = "social", name = "Social", icon = "Interface\\Icons\\INV_Letter_15", buttons = { "SocialsMicroButton", "FriendsMicroButton" }, fn = "ToggleFriendsFrame" },
	{ id = "lfg", name = "Group finder", icon = "Interface\\Icons\\INV_Misc_GroupNeedMore", buttons = { "LFGMicroButton", "LFDMicroButton", "GroupFinderMicroButton" } },
	{ id = "achievements", name = "Achievements", icon = "Interface\\Icons\\Achievement_General", buttons = { "AchievementMicroButton" } },
	{ id = "guild", name = "Guild", icon = "Interface\\Icons\\INV_Shirt_GuildTabard_01", buttons = { "GuildMicroButton" } },
	{ id = "pvp", name = "PvP", icon = "Interface\\Icons\\INV_BannerPVP_02", buttons = { "PVPMicroButton" } },
	{ id = "collections", name = "Collections", icon = "Interface\\Icons\\Spell_Nature_SpiritWolf", buttons = { "CollectionsMicroButton" } },
	{ id = "calendar", name = "Calendar", icon = "Interface\\Icons\\Spell_Holy_BorrowedTime", fn = "ToggleCalendar" },
	{ id = "gamemenu", name = "Game menu", icon = "Interface\\Icons\\INV_Misc_Gear_08", buttons = { "MainMenuMicroButton" } },
}

-- The micro menu button that opens a menu, if this client has one. Rings
-- click it with secure code (see FIRE in Snippets.lua).
function ns.MenuButton(menu)
	for _, name in ipairs(menu.buttons or {}) do
		if _G[name] then
			return _G[name]
		end
	end
end

-- Opens a menu without a micro button by calling the function behind it.
-- Returns nil when this client doesn't have the menu at all.
local function MenuOpener(menu)
	if menu.frame and not _G[menu.frame] then
		return nil
	end
	if ns.MenuButton(menu) then
		return true
	end
	local fn = menu.fn and _G[menu.fn]
	if fn then
		return function() fn(menu.arg) end
	end
end

-- A menu as a slice: a secure click on its button, else an addon call.
local function MenuAction(menu)
	if ns.MenuButton(menu) then
		return "click", "menu:" .. menu.id
	end
	return "run", "menu:" .. menu.id
end

local MENU_BY_ID = {}

-- Carries out a "run" action picked in a ring. Called from insecure code, so
-- only things addons may do in combat belong here.
function ns.RunAction(action)
	local what, arg = action:match("^(%a+):?(.*)$")
	if what == "menu" then
		local menu = MENU_BY_ID[arg]
		local open = menu and MenuOpener(menu)
		if type(open) == "function" then
			open()
		end
	elseif what == "settings" then
		ns.ToggleConfig()
	end
end

for _, menu in ipairs(ns.MENUS) do
	MENU_BY_ID[menu.id] = menu
end

function ns.MenuName(id)
	return MENU_BY_ID[id] and MENU_BY_ID[id].name or id
end

-- The menus this client has, as slices.
function ns.AvailableMenus()
	local list = {}
	for _, menu in ipairs(ns.MENUS) do
		if MenuOpener(menu) then
			local kind, value = MenuAction(menu)
			list[#list + 1] = { type = kind, value = value, icon = menu.icon, name = menu.name, menu = menu.id }
		end
	end
	return list
end

local function MenuSlice(id)
	local menu = MENU_BY_ID[id]
	if menu and MenuOpener(menu) then
		local kind, value = MenuAction(menu)
		return { type = kind, value = value, icon = menu.icon, name = menu.name }
	end
	return { name = (menu and menu.name or id) .. " (not in this game)", icon = "Interface\\Icons\\INV_Misc_QuestionMark" }
end

-- Raid target markers, skull first. /tm on an already marked target clears it.
local MARKER_NAMES = { "Star", "Circle", "Diamond", "Triangle", "Moon", "Square", "Cross", "Skull" }

local function MarkerSlices()
	local slices = {}
	for i = 8, 1, -1 do
		slices[#slices + 1] = {
			type = "raidtarget",
			value = i,
			icon = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_" .. i,
			name = _G["RAID_TARGET_" .. i] or MARKER_NAMES[i],
		}
	end
	return slices
end

-- The spells behind food and drink items are named "Food" and "Drink" (in the
-- client's language), so compare against the names of the base spells.
local FOOD_SPELL, DRINK_SPELL = 433, 430

local function FoodAndDrink(itemID)
	local spellName = C_Item.GetItemSpell(itemID)
	if not spellName then
		return false, false
	end
	local food = C_Spell.GetSpellName(FOOD_SPELL) or "Food"
	local drink = C_Spell.GetSpellName(DRINK_SPELL) or "Drink"
	return spellName:find(food, 1, true) ~= nil, spellName:find(drink, 1, true) ~= nil
end

-- One slot that eats the best food and drinks the best drink at once.
local function EatAndDrinkSlice(sortedIDs)
	local foodID, drinkID
	for _, id in ipairs(sortedIDs) do
		local isFood, isDrink = FoodAndDrink(id)
		if isFood and not isDrink and not foodID then
			foodID = id
		elseif isDrink and not isFood and not drinkID then
			drinkID = id
		end
	end
	if foodID and drinkID then
		return {
			type = "macro",
			value = ("/use item:%d\n/use item:%d"):format(foodID, drinkID),
			icon = C_Item.GetItemIconByID(foodID),
			icon2 = C_Item.GetItemIconByID(drinkID),
			name = "Eat & Drink",
		}
	end
end

local function ItemLevel(itemID)
	return select(4, C_Item.GetItemInfo(itemID)) or 0
end

-- Rings that fill themselves. Everything else comes from ForeverRingsDB.rings.
ns.autoRings = {
	food = {
		label = "Food",
		build = function()
			local ids = ScanBags(IsFood)
			table.sort(ids, function(a, b)
				local la, lb = ItemLevel(a), ItemLevel(b)
				if la ~= lb then
					return la > lb
				end
				return C_Item.GetItemCount(a) > C_Item.GetItemCount(b)
			end)
			local slices = {}
			slices[1] = EatAndDrinkSlice(ids)
			for _, id in ipairs(ids) do
				slices[#slices + 1] = ItemSlice(id)
			end
			return Truncate(slices)
		end,
	},
	bag = {
		label = "Bag",
		build = function()
			local slices = {}
			local ids = ScanBags(IsUsable)
			-- Potions first, so they always fit, and never in bag order: moving
			-- an item in your bags shouldn't move it in the ring.
			table.sort(ids, function(a, b)
				local ra, rb = BagRank(a), BagRank(b)
				if ra ~= rb then
					return ra < rb
				end
				return a < b
			end)
			for i, id in ipairs(KeepPlaces("bag", ids)) do
				slices[i] = id and ItemSlice(id) or { name = "Empty", empty = true }
			end
			return slices
		end,
	},
	quest = {
		label = "Quest",
		build = function()
			local slices = {}
			for i, id in ipairs(Truncate(ScanBags(IsQuestUsable))) do
				slices[i] = ItemSlice(id)
			end
			return slices
		end,
	},
	markers = {
		label = "Markers",
		build = MarkerSlices,
		center = { type = "raidtarget", value = 0, name = "Clear" },
	},
	-- The most used game panels; every one of them can also go in your own rings.
	menu = {
		label = "Menu",
		build = function()
			return Truncate(ns.AvailableMenus())
		end,
	},
	-- You and your group. Aim at someone and release: your Party spell lands on
	-- them without changing your target. No spell set: it targets them.
	-- Raids show your own group of five.
	party = {
		label = "Party",
		build = function()
			return ns.PartySlices()
		end,
	},
	-- Favorites first; all usable mounts when nothing is favorited.
	mount = {
		label = "Mounts",
		build = function()
			if not C_MountJournal then
				return {}
			end
			local favorites, others = {}, {}
			for _, mountID in ipairs(C_MountJournal.GetMountIDs()) do
				local name, spellID, icon, _, isUsable, _, isFavorite, _, _, shouldHide, isCollected =
					C_MountJournal.GetMountInfoByID(mountID)
				if isCollected and isUsable and not shouldHide then
					local slice = { type = "spell", value = spellID, icon = icon, name = name }
					table.insert(isFavorite and favorites or others, slice)
				end
			end
			return Truncate(#favorites > 0 and favorites or others)
		end,
	},
}

-- Party ring ------------------------------------------------------------------

-- You first (top), then your party. In a raid, the members of your own
-- subgroup: raid units, so heals still land on the right people.
local function GroupUnits()
	local units = { "player" }
	if IsInRaid and IsInRaid() then
		local myGroup
		for i = 1, 40 do
			local name, _, subgroup = GetRaidRosterInfo(i)
			if name and UnitIsUnit("raid" .. i, "player") then
				myGroup = subgroup
			end
		end
		for i = 1, 40 do
			local name, _, subgroup = GetRaidRosterInfo(i)
			if name and subgroup == myGroup and not UnitIsUnit("raid" .. i, "player") then
				units[#units + 1] = "raid" .. i
			end
		end
	else
		for i = 1, 4 do
			if UnitExists("party" .. i) then
				units[#units + 1] = "party" .. i
			end
		end
	end
	return units
end

function ns.ClassColor(unit)
	local _, class = UnitClass(unit)
	local color = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
	if color then
		return color.r, color.g, color.b
	end
	return 1, 1, 1
end

local function IsTank(unit)
	if UnitGroupRolesAssigned and UnitGroupRolesAssigned(unit) == "TANK" then
		return true
	end
	return GetPartyAssignment ~= nil and GetPartyAssignment("MAINTANK", unit) == true
end

local function IsHealer(unit)
	return UnitGroupRolesAssigned ~= nil and UnitGroupRolesAssigned(unit) == "HEALER"
end

-- "By role": always five places, so everyone keeps their direction however
-- big the group is. You on top, the tank right, DPS below, a healer left.
-- Places without anyone stay empty (false).
local function RoleOrder(units)
	local tanks, healers, rest = {}, {}, {}
	for i = 2, #units do
		local unit = units[i]
		table.insert(IsTank(unit) and tanks or IsHealer(unit) and healers or rest, unit)
	end
	local places = { units[1], table.remove(tanks, 1) or false, false, false, table.remove(healers, 1) or false }
	local leftover = {}
	for _, list in ipairs({ rest, tanks, healers }) do
		for _, unit in ipairs(list) do
			leftover[#leftover + 1] = unit
		end
	end
	for _, place in ipairs({ 3, 4, 2, 5 }) do
		if not places[place] then
			places[place] = table.remove(leftover, 1) or false
		end
	end
	return places
end

function ns.PartySlices()
	local spell = ForeverRingsDB.partySpell
	local slices = {}
	local units = GroupUnits()
	if ForeverRingsDB.partyOrder == "role" then
		units = RoleOrder(units)
	end
	for _, unit in ipairs(units) do
		if not unit then
			slices[#slices + 1] = { name = "Empty", icon = "Interface\\Icons\\INV_Misc_QuestionMark", empty = true }
		else
			local _, class = UnitClass(unit)
			slices[#slices + 1] = {
				type = spell and "spell" or "target",
				value = spell or unit,
				unit = unit,
				name = UnitName(unit) or unit,
				icon = class and ("Interface\\Icons\\ClassIcon_" .. class:sub(1, 1) .. class:sub(2):lower())
					or "Interface\\Icons\\INV_Misc_QuestionMark",
			}
		end
	end
	return Truncate(slices)
end

-- Every ring has its own icon, so empty rings and rings that start with a
-- sub-ring still show something. Your own rings use their first action.
local RING_ICONS = {
	main = "Interface\\Icons\\INV_Jewelry_Ring_03",
	food = "Interface\\Icons\\INV_Misc_Food_15",
	bag = "Interface\\Icons\\INV_Misc_Bag_08",
	quest = "Interface\\Icons\\INV_Misc_Note_02",
	markers = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_8",
	mount = "Interface\\Icons\\Ability_Mount_RidingHorse",
	tools = "Interface\\Icons\\Trade_BlackSmithing",
	menu = "Interface\\Icons\\INV_Misc_Book_11",
	party = "Interface\\Icons\\Spell_Holy_PrayerOfHealing02",
}
local DEFAULT_RING_ICON = "Interface\\Icons\\INV_Jewelry_Ring_15"

function ns.RingIcon(key, resolved)
	if RING_ICONS[key] then
		return RING_ICONS[key]
	end
	local slices = (resolved or ns.resolved or {})[key]
	for _, slice in ipairs(slices or {}) do
		if slice.type ~= "ring" and slice.icon then
			return slice.icon
		end
	end
	return DEFAULT_RING_ICON
end

function ns.RingLabel(key)
	local auto = ns.autoRings[key]
	local custom = ForeverRingsDB.rings[key]
	return auto and auto.label or custom and custom.label or key
end

local QUESTION_MARK = "Interface\\Icons\\INV_Misc_QuestionMark"
ns.SETTINGS_ICON = "Interface\\Icons\\INV_Misc_Gear_01"

-- A slot that opens the settings screen, so controller players never need
-- to type /frings.
local function SettingsSlice()
	return { type = "run", value = "settings", icon = ns.SETTINGS_ICON, name = "Settings" }
end

-- The player's own WoW macro, by name. Its text is copied into the slot, so
-- an edited macro updates on the next refresh (UPDATE_MACROS). A deleted one
-- stays as an empty slot so slot numbers keep matching the saved ring.
local function MacroSlice(name)
	local index = GetMacroIndexByName(name)
	if index and index > 0 then
		local macroName, icon, body = GetMacroInfo(index)
		return { type = "macro", value = body, icon = icon, name = macroName, macroName = macroName }
	end
	return { name = name .. " (missing)", icon = QUESTION_MARK }
end

-- Builds the slices of every ring. Sub-ring slots show the icon of the ring
-- they open.
function ns.ResolveAll()
	local resolved = {}
	for key, auto in pairs(ns.autoRings) do
		resolved[key] = auto.build()
	end
	for key, ring in pairs(ForeverRingsDB.rings) do
		local slices = {}
		for _, entry in ipairs(ring.slots) do
			if entry.ring then
				slices[#slices + 1] = { type = "ring", value = entry.ring, name = ns.RingLabel(entry.ring) }
			elseif entry.settings then
				slices[#slices + 1] = SettingsSlice()
			elseif entry.menu then
				slices[#slices + 1] = MenuSlice(entry.menu)
			elseif entry.macro then
				slices[#slices + 1] = MacroSlice(entry.macro)
			elseif entry.kind == "spell" then
				slices[#slices + 1] = SpellSlice(entry.id)
			else
				slices[#slices + 1] = ItemSlice(entry.id)
			end
			-- The slot's own key (optional), picked while the ring is open.
			slices[#slices].bind = entry.bind
		end
		resolved[key] = Truncate(slices)
	end
	for _, slices in pairs(resolved) do
		for _, slice in ipairs(slices) do
			if slice.type == "ring" then
				slice.icon = ns.RingIcon(slice.value, resolved)
			end
		end
	end
	return resolved
end
