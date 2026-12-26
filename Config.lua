local _, ns = ...

-- Settings screen, driven by the gamepad first:
--   LB / RB   switch tab (or picker category)
--   D-pad     move
--   A         open / choose        B   back / close
--   X         clear / delete       Y   set a button for the ring
--   In a ring: right stick jumps to the slot in that direction, LB moves a
--   slot, RB gives it its own key
-- Keyboard (arrows, Enter, Esc, Tab, Delete) and mouse work as well: click
-- rows, tabs and slots, right-click a slot to clear it, and drag spells, items,
-- mounts and macros straight onto a slot.

local WIDTH, HEIGHT = 900, 540
-- Rows of the left column: the title row (where you are + its buttons), the
-- picker's category row, then the list.
local TITLE_Y, CATEGORY_Y, LIST_Y, LIST_Y_PICK = -58, -96, -100, -130
local ROW_HEIGHT, VISIBLE_ROWS = 34, 10
local LIST_WIDTH = 480

-- Buttons on every ring row, left to right.
local CELLS = {
	{ name = "edit", label = "Edit", width = 46, tip = "Edit this ring." },
	{ name = "setbar", label = "Set key", width = 80, tip = "Then press the action bar button where this ring\nshould go, e.g. L2 + Triangle." },
	{ name = "clearbar", label = "Clear", width = 54, tip = "Take this ring off your action bars." },
	{ name = "plus", label = "+", width = 26, tip = "Add something to this ring." },
	{ name = "minus", label = "-", width = 26, tip = "Delete this ring (click twice)." },
}
local PREVIEW_RADIUS, SLOT_SIZE = 95, 42
local ACCENT = { 0.35, 0.75, 1 }
local CIRCLE_MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local QUESTION_MARK = "Interface\\Icons\\INV_Misc_QuestionMark"

local KEYS = {
	PADDUP = "up", PADLSTICKUP = "up", UP = "up",
	PADDDOWN = "down", PADLSTICKDOWN = "down", DOWN = "down",
	PADDLEFT = "left", PADLSTICKLEFT = "left", LEFT = "left",
	PADDRIGHT = "right", PADLSTICKRIGHT = "right", RIGHT = "right",
	PADRSTICKUP = "up", PADRSTICKDOWN = "down", PADRSTICKLEFT = "left", PADRSTICKRIGHT = "right",
	PAD1 = "accept", ENTER = "accept",
	PAD2 = "back", ESCAPE = "back",
	PAD3 = "x", DELETE = "x",
	PAD4 = "y", F2 = "y",
	M = "move",
	PADLSHOULDER = "prevTab", PADRSHOULDER = "nextTab", TAB = "nextTab",
}

-- Keys that can't become a ring button: they select and go back inside rings.
local RESERVED = { PAD1 = "A", PAD2 = "B", ESCAPE = "Esc" }
local MODIFIERS = { LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true, LALT = true, RALT = true }

local ui
local state = {
	tab = "rings",      -- "rings" | "settings"
	mode = "list",      -- rings tab: "list" | "edit" | "pick"
	ringIndex = 1,
	slot = 1,
	pickCategory = 1,
	pickIndex = 1,
	settingIndex = 1,
	nameIndex = 1,
	welcome = false,
	capture = nil,      -- ring key, or "config" for the settings button
	barPick = nil,      -- ring waiting for an action bar button (capture = "bar")
	confirmDelete = nil,
	message = nil,
	page = "main",      -- settings tab: "main" | "party" | "more"
	moving = nil,       -- ring editor: slot being moved
	keyboard = nil,     -- last input was a key, not the gamepad: hints name keys
	col = nil,          -- ring list: focused row button (gamepad), index into CELLS
}

-- Picker sources ----------------------------------------------------------------

local function SortByName(list)
	table.sort(list, function(a, b) return (a.name or "") < (b.name or "") end)
	return list
end

local PICKERS = {
	{
		label = "Bags",
		build = function()
			local list = {}
			for _, id in ipairs(ns.ScanBags(function(itemID) return C_Item.GetItemSpell(itemID) ~= nil end)) do
				list[#list + 1] = { entry = { kind = "item", id = id }, name = C_Item.GetItemNameByID(id) or ("item " .. id), icon = C_Item.GetItemIconByID(id) }
			end
			return SortByName(list)
		end,
	},
	{
		label = "Spells",
		build = function()
			local list = {}
			local book = C_SpellBook
			if not (book and book.GetNumSpellBookSkillLines and Enum and Enum.SpellBookSpellBank) then
				return list
			end
			for line = 1, book.GetNumSpellBookSkillLines() do
				local info = book.GetSpellBookSkillLineInfo(line)
				if info and not info.offSpecID then
					for slot = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
						local item = book.GetSpellBookItemInfo(slot, Enum.SpellBookSpellBank.Player)
						if item and item.itemType == Enum.SpellBookItemType.Spell and not item.isPassive and item.spellID then
							list[#list + 1] = {
								entry = { kind = "spell", id = item.spellID },
								name = ns.SpellLabel(item.spellID) or item.name,
								baseName = item.name or "",
								rank = tonumber(((ns.SpellRank(item.spellID) or ""):match("(%d+)"))) or 0,
								icon = item.iconID,
							}
						end
					end
				end
			end
			-- Same spell together, highest rank first.
			table.sort(list, function(a, b)
				if a.baseName ~= b.baseName then
					return a.baseName < b.baseName
				end
				return a.rank > b.rank
			end)
			return list
		end,
	},
	{
		label = "Mounts",
		build = function()
			local list = {}
			if not C_MountJournal then
				return list
			end
			for _, mountID in ipairs(C_MountJournal.GetMountIDs()) do
				local name, spellID, icon, _, _, _, _, _, _, shouldHide, isCollected = C_MountJournal.GetMountInfoByID(mountID)
				if isCollected and not shouldHide then
					list[#list + 1] = { entry = { kind = "spell", id = spellID }, name = name, icon = icon }
				end
			end
			return SortByName(list)
		end,
	},
	{
		label = "Toys",
		build = function()
			local list = {}
			if not (C_ToyBox and C_ToyBox.GetNumFilteredToys) then
				return list
			end
			for i = 1, C_ToyBox.GetNumFilteredToys() do
				local itemID = C_ToyBox.GetToyFromIndex(i)
				if itemID and itemID > 0 and PlayerHasToy(itemID) then
					local _, name, icon = C_ToyBox.GetToyInfo(itemID)
					list[#list + 1] = { entry = { kind = "item", id = itemID }, name = name, icon = icon }
				end
			end
			return SortByName(list)
		end,
	},
	{
		label = "Macros",
		build = function()
			local list = {}
			local global, perChar = GetNumMacros()
			local indexes = {}
			for i = 1, global do
				indexes[#indexes + 1] = i
			end
			for i = 1, perChar do
				indexes[#indexes + 1] = ns.MAX_ACCOUNT_MACROS + i
			end
			for _, index in ipairs(indexes) do
				local name, icon = GetMacroInfo(index)
				if name then
					list[#list + 1] = { entry = { macro = name }, name = name, icon = icon }
				end
			end
			return SortByName(list)
		end,
	},
	{
		label = "Menus",
		build = function()
			local list = {}
			for _, slice in ipairs(ns.AvailableMenus()) do
				list[#list + 1] = { entry = { menu = slice.menu }, name = slice.name, icon = slice.icon }
			end
			return list
		end,
	},
	{
		label = "Rings",
		build = function(currentKey)
			local list = { { entry = { settings = true }, name = "Settings (this screen)", icon = ns.SETTINGS_ICON } }
			for _, key in ipairs(ns.RingKeys()) do
				if key ~= currentKey then
					list[#list + 1] = { entry = { ring = key }, name = ns.RingLabel(key), icon = ns.RingIcon(key) }
				end
			end
			return list
		end,
	},
}

local WELCOME = "|cff59bfffWelcome to Forever Rings!|r\n\n"
	.. "1. Main is selected. Press |cffffffffY|r (F2, or Set key), then the\n   action bar button where it should go.\n"
	.. "2. Press that button to open the ring, aim with the\n   stick, let go to use.\n\n"
	.. "The Settings slot in Main brings you back here."

-- Names to pick from, since typing on a controller is no fun.
local NAMES = {
	"Portals", "Travel", "Buffs", "Pets", "Toys", "Utility", "Combat", "Defensive",
	"Healing", "Cooldowns", "Professions", "Raid", "PvP", "Fun", "Gathering", "Misc",
}

-- Settings rows -----------------------------------------------------------------

local function Cycle(list, current, step)
	for i, value in ipairs(list) do
		if value == current then
			return list[(i - 1 + step) % #list + 1]
		end
	end
	return list[1]
end

local function BindingText(binding)
	return binding and (GetBindingText and GetBindingText(binding) or binding) or "|cff888888none|r"
end

-- Three short pages. "main" has what most people change.
local PAGES = {
	main = {
		{
			label = "Aim with",
			value = function() return ns.INPUT_LABELS[ForeverRingsDB.input] end,
			help = "What you point with while a ring is open.\nA always selects, B always goes back.",
			change = function(step) return ns.SetInput(Cycle(ns.INPUTS, ForeverRingsDB.input, step)) end,
		},
		{
			label = "Use a slot by",
			value = function() return ForeverRingsDB.releasePick and "Letting go of the stick" or "Pressing a button" end,
			help = "Letting go: aim, let go of the stick or arrow key,\nand that slot is used.\nPressing: aim, then press A (Enter) or the ring's\nbutton. Take your time, nothing fires by itself.",
			change = function() return ns.SetReleasePick(not ForeverRingsDB.releasePick) end,
		},
		{
			label = "Keyboard",
			value = function() return ns.KEYBOARD_LABELS[ForeverRingsDB.keyboard] end,
			help = "Keys that aim while a ring is open. Enter selects,\nEsc goes back. With WASD you stand still while\na ring is open.",
			change = function(step) return ns.SetKeyboard(Cycle(ns.KEYBOARDS, ForeverRingsDB.keyboard, step)) end,
		},
		{
			label = "Ring size",
			value = function() return math.floor((ForeverRingsDB.scale or 1) * 100 + 0.5) .. "%" end,
			help = "How big the rings are on screen.",
			change = function(step) ns.SetScale(Cycle(ns.SCALES, ForeverRingsDB.scale or 1, step)) return true end,
		},
		{
			label = "Vibration",
			value = function() return ForeverRingsDB.vibration and "On" or "Off" end,
			help = "A short rumble when the stick moves to another slot.",
			change = function() ns.SetVibration(not ForeverRingsDB.vibration) return true end,
		},
		{
			label = "Settings button",
			value = function() return BindingText(GetBindingKey("FOREVERRINGS_CONFIG")) end,
			help = "Press A, then the button that should open this screen.\nOr type /frings.",
			accept = "capture",
		},
		{
			label = "Party ring",
			value = function() return ">" end,
			help = "For healers: what the Party ring casts and shows.",
			page = "party",
		},
		{
			label = "More",
			value = function() return ">" end,
			help = "Looks, tap to repeat, the camera, and resetting Main.",
			page = "more",
		},
	},
	party = {
		{
			label = "Party heals",
			value = function()
				local mode = ForeverRingsDB.partyHeals
				return mode == "hover" and "Hover cast" or mode == "buttons" and "Spell per button" or "One spell"
			end,
			help = "One spell: aim at someone and release to cast it.\nSpell per button: release, A, X and Y each cast\ntheir own heal on whoever you aim at.",
			change = function(step)
				local modes = { "one", "buttons", "hover" }
				local now = 1
				for i, m in ipairs(modes) do
					if m == ForeverRingsDB.partyHeals then now = i end
				end
				return ns.SetPartyHeals(modes[(now - 1 + (step or 1)) % #modes + 1])
			end,
		},
		{
			label = "Party button",
			value = function()
				local how = ForeverRingsDB.partyOpen
				return how == "hold" and "Hold" or how == "toggle" and "Toggle" or "Tap"
			end,
			help = "Hover cast. Tap: tap, aim, one heal, it closes.\nToggle: tap, heal as many as you like, tap again\nto close. Hold: open while you hold the button, let\ngo to close (set the button under Party hold key).",
			change = function(step)
				local order = { "tap", "toggle", "hold" }
				local now = 1
				for i, how in ipairs(order) do
					if how == ForeverRingsDB.partyOpen then now = i end
				end
				return ns.SetPartyOpen(order[(now - 1 + (step or 1)) % #order + 1])
			end,
		},
		{
			label = "Party hold key",
			value = function() return BindingText(ForeverRingsDB.binds.party) end,
			help = "Press A, then a button (L2 for example): the Party\nring is open while you hold it and gone when you let\ngo. Left or right removes it. The button does nothing\nelse while it's set.",
			accept = "partykey",
			change = function()
				if not ForeverRingsDB.binds.party then
					return nil, "No key set. Press A to pick one."
				end
				return ns.BindRing("party", nil)
			end,
		},
		{
			label = "Party order",
			value = function() return ForeverRingsDB.partyOrder == "role" and "By role" or "Group order" end,
			help = "By role: you on top, the tank always right, a\nhealer left and DPS below, so they never move.\nGroup order: everyone in the order of your group.",
			change = function() return ns.SetPartyOrder(ForeverRingsDB.partyOrder == "role" and "group" or "role") end,
		},
		{
			label = "Health fills from",
			value = function() return ForeverRingsDB.partyFill == "centre" and "Centre" or "Crust" end,
			help = "Party ring. Crust: a slice fills from the outside\nin, so it empties toward the crust. Centre: it fills\nfrom the middle out.",
			change = function() ns.SetPartyFill(ForeverRingsDB.partyFill == "centre" and "crust" or "centre") return true end,
		},
		{
			label = "Your buffs",
			value = function() return ForeverRingsDB.partyBuffs == "all" and "All" or "HoTs only" end,
			help = "Party ring: which of your buffs show (green circle\nand icons). HoTs only skips anything over five minutes,\nlike Blessing of the Bronze. Hide one by name with\n/frings hidebuff <name>.",
			change = function() ns.SetPartyBuffs(ForeverRingsDB.partyBuffs == "all" and "hots" or "all") return true end,
		},
		{
			label = "HoT circle",
			value = function() return ForeverRingsDB.hotCircle and "On" or "Off" end,
			help = "Party ring: a green circle round the name of whoever\nhas your HoT. Off keeps just the icons.",
			change = function() ForeverRingsDB.hotCircle = not ForeverRingsDB.hotCircle return true end,
		},
	},
	more = {
		{
			label = "Style",
			value = function() return ForeverRingsDB.style == "classic" and "Classic" or "Clean" end,
			help = "Clean: round icons on a dark disc.\nClassic: Blizzard-style borders and glow.",
			change = function(step) ns.SetStyle(Cycle(ns.STYLES, ForeverRingsDB.style, step)) return true end,
		},
		{
			label = "Ring opacity",
			value = function() return math.floor((ForeverRingsDB.opacity or 1) * 100 + 0.5) .. "%" end,
			help = "How see-through a ring is, except the slot you\naim at: that one always stays fully visible.\n0% shows only what you aim at.",
			change = function(step) ns.SetOpacity(Cycle(ns.OPACITIES, ForeverRingsDB.opacity or 1, -step)) return true end,
		},
		{
			label = "Tap to repeat",
			value = function() return ForeverRingsDB.tapRepeat and "On" or "Off" end,
			help = "Tap a ring button without aiming to use the\nlast thing you picked from that ring again.",
			change = function() return ns.SetTapRepeat(not ForeverRingsDB.tapRepeat) end,
		},
		{
			label = "Hold still while aiming",
			value = function() return ForeverRingsDB.holdCamera and "On" or "Off" end,
			help = "While a ring is open, the stick you aim with only\naims: the right stick doesn't turn the camera, the\nleft stick doesn't walk.",
			change = function() ns.SetHoldCamera(not ForeverRingsDB.holdCamera) return true end,
		},
		{
			label = "Main ring",
			value = function() return state.confirmReset and "|cffff5555Press again|r" or "Reset" end,
			help = "Puts Main back to its default slots: Food, Mounts,\nBag, Quest, Markers, Tools, Menu and Settings.",
			accept = "reset",
		},
	},
}
local PAGE_NAMES = { party = "Party ring", more = "More" }

local function PageRows()
	return PAGES[state.page]
end

-- Widgets -----------------------------------------------------------------------

local function Text(parent, template, size)
	local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlight")
	if size then
		fs:SetWidth(size)
	end
	return fs
end

local function Fill(parent, layer, r, g, b, a)
	local tex = parent:CreateTexture(nil, layer)
	tex:SetColorTexture(r, g, b, a)
	return tex
end

local SlotClicked, DropOnSlot

local function CreateRow(parent, index)
	local row = CreateFrame("Button", nil, parent)
	row:SetSize(LIST_WIDTH, ROW_HEIGHT - 2)
	row:SetPoint("TOPLEFT", 0, -(index - 1) * ROW_HEIGHT)
	row.bg = Fill(row, "BACKGROUND", ACCENT[1], ACCENT[2], ACCENT[3], 0.25)
	row.bg:SetAllPoints()
	row.icon = row:CreateTexture(nil, "ARTWORK")
	row.icon:SetSize(ROW_HEIGHT - 8, ROW_HEIGHT - 8)
	row.icon:SetPoint("LEFT", 6, 0)
	row.text = Text(row)
	row.text:SetPoint("LEFT", row.icon, "RIGHT", 8, 0)
	row.text:SetJustifyH("LEFT")
	row.right = Text(row, "GameFontDisable")
	row.right:SetPoint("RIGHT", -8, 0)
	row.right:SetJustifyH("RIGHT")
	row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	return row
end

local function CreateSlot(parent)
	local slot = CreateFrame("Button", nil, parent)
	slot:SetSize(SLOT_SIZE, SLOT_SIZE)
	slot.disc = Fill(slot, "BACKGROUND", ACCENT[1], ACCENT[2], ACCENT[3], 1)
	slot.disc:SetPoint("CENTER")
	slot.disc:SetSize(SLOT_SIZE + 12, SLOT_SIZE + 12)
	local discMask = slot:CreateMaskTexture()
	discMask:SetAllPoints(slot.disc)
	discMask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
	slot.disc:AddMaskTexture(discMask)
	slot.icon = slot:CreateTexture(nil, "ARTWORK")
	slot.icon:SetAllPoints()
	local iconMask = slot:CreateMaskTexture()
	iconMask:SetAllPoints(slot.icon)
	iconMask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
	slot.icon:AddMaskTexture(iconMask)
	slot.plus = Text(slot, "GameFontNormalHuge")
	slot.plus:SetPoint("CENTER")
	slot.plus:SetText("+")
	slot:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	slot:SetScript("OnClick", function(self, button) SlotClicked(self.index, button) end)
	slot:SetScript("OnReceiveDrag", function(self) DropOnSlot(self.index) end)
	return slot
end

-- Rendering ---------------------------------------------------------------------

local Render

local function CurrentRingKey()
	return ui.ringKeys[state.ringIndex]
end

-- Hints are written for the gamepad; on a keyboard they name its keys.
local KEY_NAMES = { A = "Enter", B = "Esc", X = "Del", Y = "F2", LB = "M", RB = "Tab" }

local function SetHint(text)
	if state.keyboard then
		text = text:gsub("LB/RB", "Tab"):gsub("D%-pad left/right", "Left/Right"):gsub("Right stick jump   ", "")
			:gsub("%f[%w]%u%u?%f[%W]", KEY_NAMES)
	end
	ui.hint:SetText(state.message and ("|cffffd100" .. state.message .. "|r   " .. text) or text)
end

local function SetEnabled(button, on)
	if on then
		button:Enable()
	else
		button:Disable()
	end
end

-- The Edit / key / Bar / + / - buttons of a ring row.
local function RenderCells(row, key, selected)
	local show = key ~= nil and state.tab == "rings" and state.mode == "list"
	for c, b in ipairs(row.cells) do
		b:SetShown(show)
		if show and selected and state.col == c then
			b:LockHighlight()
		else
			b:UnlockHighlight()
		end
	end
	if not show then
		return
	end
	local cells = row.cells
	SetEnabled(cells[3], ns.RingOnBar(key) ~= nil)
	SetEnabled(cells[4], ns.IsEditable(key))
	SetEnabled(cells[5], ns.IsDeletable(key))
	cells[5]:SetText(state.confirmDelete == key and "|cffff5555?|r" or "-")
end

local function RenderList(items, selected)
	local offset = math.max(0, math.min(selected - VISIBLE_ROWS, #items - VISIBLE_ROWS))
	offset = math.max(offset, 0)
	ui.listOffset = offset
	for i = 1, VISIBLE_ROWS do
		local row, item = ui.rows[i], items[offset + i]
		if item then
			row.icon:SetTexture(item.icon or QUESTION_MARK)
			row.icon:SetShown(item.icon ~= false)
			row.text:SetText(item.text)
			row.right:SetText(item.right or "")
			row.bg:SetShown(offset + i == selected)
			row:Show()
			RenderCells(row, item.ring, offset + i == selected)
		else
			row:Hide()
		end
	end
	ui.empty:SetShown(#items == 0)
end

-- Slots of a ring as the preview shows them: real slices, plus a "+" slot
-- while editing a ring that has room.
local function PreviewSlices(key)
	local slices = {}
	for i, slice in ipairs(ns.resolved[key] or {}) do
		slices[i] = slice
	end
	if state.mode ~= "list" and ns.IsEditable(key) and #slices < ns.MAX_SLICES then
		slices[#slices + 1] = { add = true, name = "Add", type = "add" }
	end
	return slices
end

local function RenderPreview(key, selected)
	local slices = PreviewSlices(key)
	local n = #slices
	local angles = ns.Layout(slices, key == "party")
	for i, slice in ipairs(slices) do
		local slot = ui.slots[i] or CreateSlot(ui.preview)
		ui.slots[i] = slot
		slot.index = i
		local angle = math.rad(angles[i])
		slot:ClearAllPoints()
		slot:SetPoint("CENTER", ui.preview, "CENTER", math.sin(angle) * PREVIEW_RADIUS, math.cos(angle) * PREVIEW_RADIUS)
		slot.icon:SetTexture(slice.add and nil or (slice.icon or QUESTION_MARK))
		slot.icon:SetShown(not slice.add and not slice.empty)
		slot.icon:SetAlpha(state.moving and state.moving ~= i and 0.5 or 1)
		slot.plus:SetShown(slice.add == true)
		slot.disc:SetShown(i == selected)
		slot:Show()
	end
	for i = n + 1, #ui.slots do
		ui.slots[i]:Hide()
	end
	local current = selected and slices[selected]
	ui.center:SetText(current and current.name or ns.RingLabel(key))
	return slices
end

local function RenderTabs()
	ui.tabRings:SetTextColor(state.tab == "rings" and 1 or 0.5, state.tab == "rings" and 1 or 0.5, state.tab == "rings" and 1 or 0.5)
	ui.tabSettings:SetTextColor(state.tab == "settings" and 1 or 0.5, state.tab == "settings" and 1 or 0.5, state.tab == "settings" and 1 or 0.5)
	ui.tabLine:ClearAllPoints()
	local active = state.tab == "rings" and ui.tabRings or ui.tabSettings
	ui.tabLine:SetPoint("TOPLEFT", active, "BOTTOMLEFT", 0, -4)
	ui.tabLine:SetPoint("TOPRIGHT", active, "BOTTOMRIGHT", 0, -4)
end

local function RenderRings()
	ui.ringKeys = ns.RingKeys()
	state.ringIndex = math.min(state.ringIndex, #ui.ringKeys + 1)
	local key = CurrentRingKey()

	if state.mode == "pick" then
		local picker = PICKERS[state.pickCategory]
		ui.pickItems = picker.build(key)
		state.pickIndex = math.max(1, math.min(state.pickIndex, #ui.pickItems))
		local items = {}
		for i, item in ipairs(ui.pickItems) do
			items[i] = { text = item.name, icon = item.icon }
		end
		ui.listTitle:SetText(ns.RingLabel(key) .. "  |cff888888>  slot " .. state.slot .. "|r")
		for i, b in ipairs(ui.categories) do
			local on = i == state.pickCategory
			b.label:SetTextColor(on and 1 or 0.55, on and 1 or 0.55, on and 1 or 0.55)
			b.line:SetShown(on)
		end
		RenderList(items, state.pickIndex)
		RenderPreview(key, state.slot)
		ui.info:SetText("Choose what goes in slot " .. state.slot .. ".")
		return SetHint("LB/RB category   A choose   B back")
	end

	if key and state.mode == "name" then
		local items = {}
		for i, name in ipairs(NAMES) do
			items[i] = { text = name, icon = false }
		end
		ui.listTitle:SetText("Rename " .. ns.RingLabel(key))
		RenderList(items, state.nameIndex)
		RenderPreview(key)
		ui.info:SetText("Pick a name. To type your own, use\n/frings new <name> on a keyboard.")
		return SetHint("A choose   B back")
	end

	-- The editor lists the ring's own slots.
	if key and state.mode == "edit" then
		local slices = PreviewSlices(key)
		-- (The Party ring's rows are its spells, not its members: see below.)
		if key ~= "party" then
			state.slot = math.max(1, math.min(state.slot, #slices))
		end
		local items = {}
		for i, slice in ipairs(slices) do
			local keyName = ns.ShortKey(slice.bind)
			items[i] = slice.add and { text = "|cff59bfff+ Add|r", icon = false }
				or { right = ns.PLACE_NAMES[i], text = (slice.name or "?") .. (keyName and ("  |cff59bfff[" .. keyName .. "]|r") or ""), icon = slice.icon }
		end
		ui.listTitle:SetText(ns.RingLabel(key))
		RenderList(items, state.slot)
		RenderPreview(key, state.slot)
		if key == "party" then
			if ForeverRingsDB.partyHeals == "hover" then
				-- Twelve rows: the face buttons alone, with L2, with R2.
				state.slot = math.min(state.slot, #ns.HOVER_BUTTONS)
				local barSlots = ns.HoverBarSlots()
				local rows = {}
				for i, id in ipairs(ns.HOVER_BUTTONS) do
					local layer, face = id:match("^(%a)%-(%a)$")
					local label = (layer == "l" and "L2 + " or layer == "r" and "R2 + " or "") .. (face or id):upper()
					local spell = ns.PartySpell(i)
					local text = spell and (C_Spell.GetSpellName(spell) or "?")
					local icon = spell and C_Spell.GetSpellTexture(spell)
					if not spell then
						-- Nothing chosen: the action bar's spell for that button.
						local slot = barSlots[id]
						if slot then
							text = "|cff888888" .. (ns.ActionName(slot) or "action") .. " (bar)|r"
							icon = GetActionTexture and GetActionTexture(slot)
						end
					end
					rows[i] = { text = label .. ":  " .. (text or "|cff888888none|r"), icon = icon or false }
				end
				ui.listTitle:SetText("Party  |cff888888>  Hover cast|r")
				RenderList(rows, state.slot)
				ui.info:SetText("Open the ring, aim at someone, then press A, B, X or Y\n(or hold L2 or R2 with them): that spell lands on\nthem. The ring stays open; its button closes it.")
				return SetHint("Up/Down button   A choose spell" .. (ns.PartySpell(state.slot) and "   X clear" or "") .. "   B back")
			end
			if ForeverRingsDB.partyHeals == "buttons" then
				-- One row per button, each with its own spell.
				state.slot = math.min(state.slot, 4)
				local rows = {}
				for i, label in ipairs({ "Release", "A", "X", "Y" }) do
					local spell = ns.PartySpell(i)
					rows[i] = { text = label .. ":  " .. (spell and (C_Spell.GetSpellName(spell) or "?") or "|cff888888none|r"),
						icon = spell and C_Spell.GetSpellTexture(spell) or false }
				end
				ui.listTitle:SetText("Party  |cff888888>  heal per button|r")
				RenderList(rows, state.slot)
				ui.info:SetText("Aim at someone, then release or press A, X or Y:\nthat button's spell lands on them, without\nchanging your target. Release without a spell targets.")
				return SetHint("Up/Down button   A choose spell" .. (ns.PartySpell(state.slot) and "   X clear" or "") .. "   B back")
			end
			local spell = ForeverRingsDB.partySpell
			ui.info:SetText(spell
				and ("Aim at someone and release: |cffffffff" .. (C_Spell.GetSpellName(spell) or "?") .. "|r lands on them,\nwithout changing your target.")
				or "No spell yet: aiming at someone targets them.\nPress A to pick the heal it should cast.")
			return SetHint("A choose spell" .. (spell and "   X clear spell" or "") .. "   B back")
		end
		if ns.IsEditable(key) then
			if state.moving then
				ui.info:SetText("Choose the slot to trade places with.")
				return SetHint("|cffffd100Moving " .. (slices[state.moving].name or "?") .. "|r   A swap   B cancel")
			end
			if state.confirmClear == state.slot then
				ui.info:SetText("")
				return SetHint("|cffff5555Press X (or right-click) again to clear this slot|r   B cancel")
			end
			ui.info:SetText(("Slot %d of %d: |cffffffff%s|r.\n|cff888888Slots stay where they are when you add more.\nDrag a spell, item, mount or macro onto a slot.\nRight-click a slot to clear it.|r"):format(state.slot, ns.MAX_SLICES, (ns.PLACE_NAMES[state.slot] or ""):lower()))
			return SetHint("Right stick jump   A choose   X clear   LB move   RB key" .. (key ~= "main" and "   Y rename" or "") .. "   B back")
		end
		ui.info:SetText("This ring fills itself from your bags and collection.")
		return SetHint("Up/Down look around   B back")
	end

	local items = {}
	for i, ringKey in ipairs(ui.ringKeys) do
		local auto = ns.autoRings[ringKey] ~= nil
		items[i] = {
			text = ns.RingLabel(ringKey) .. (auto and " |cff888888(auto)|r" or ""),
			icon = ns.RingIcon(ringKey),
			ring = ringKey,
		}
	end
	items[#items + 1] = { text = "|cff59bfff+ New ring|r", icon = false }
	ui.listTitle:SetText("Rings")
	RenderList(items, state.ringIndex)

	if not key then
		RenderPreview("main")
		ui.preview:SetAlpha(0.3)
		ui.info:SetText("Create a new ring. Put it in your Main ring\nor on your action bar.")
		return SetHint("A create   B close")
	end
	ui.preview:SetAlpha(1)

	RenderPreview(key)
	local slot = ns.RingOnBar(key)
	local lines = { slot and ("On your action bar (slot " .. slot .. ").") or "Not on your action bar yet: press Set key." }
	if ns.autoRings[key] then
		lines[#lines + 1] = "Fills itself from your bags and collection."
	else
		lines[#lines + 1] = "|cff888888Share it: /frings export " .. key .. "|r"
	end
	ui.info:SetText(state.welcome and WELCOME or table.concat(lines, "\n"))
	if state.confirmDelete == key then
		return SetHint("|cffff5555Press - (or X) again to delete " .. ns.RingLabel(key) .. "|r   B cancel")
	end
	if state.col then
		return SetHint("Left/Right choose   A press   B back")
	end
	SetHint("A " .. (ns.IsEditable(key) and "edit" or "view") .. "   Y set key (action bar)" .. (ns.IsDeletable(key) and "   X delete" or "") .. "   Right row buttons   B close")
end

local function RenderSettings()
	local rows, items = PageRows(), {}
	state.settingIndex = math.min(state.settingIndex, #rows)
	for i, setting in ipairs(rows) do
		items[i] = { text = setting.label, right = "|cffffffff" .. setting.value() .. "|r", icon = false }
	end
	local setting, sub = rows[state.settingIndex], PAGE_NAMES[state.page]
	ui.listTitle:SetText("Settings" .. (sub and ("  |cff888888>  " .. sub .. "|r") or ""))
	RenderList(items, state.settingIndex)
	RenderPreview(state.page == "party" and "party" or "main")
	ui.preview:SetAlpha(1)
	ui.info:SetText(setting.help)
	SetHint((setting.page and "A open" or setting.accept and "A change" or "D-pad left/right change") .. (sub and "   B back" or "   B close"))
end

-- Small buttons above the list while editing a ring: Back, Rename, + and -.
local function RenderToolbar()
	local key = CurrentRingKey()
	local rings = not state.capture and state.tab == "rings" and key ~= nil
	local editing = rings and state.mode == "edit" and ns.IsEditable(key)
	local picking = rings and state.mode == "pick"
	ui.back:SetShown(rings and state.mode ~= "list" or not state.capture and state.tab == "settings" and state.page ~= "main")
	for _, b in ipairs(ui.categories) do
		b:SetShown(picking)
	end
	ui.list:ClearAllPoints()
	ui.list:SetPoint("TOPLEFT", 20, picking and LIST_Y_PICK or LIST_Y)
	ui.rename:SetShown(editing and key ~= "main")
	ui.keyButton:SetShown(editing)
	ui.moveButton:SetShown(editing)
	ui.plus:SetShown(editing)
	ui.minus:SetShown(editing)
	if state.tab ~= "rings" or state.mode ~= "list" then
		state.col = nil
	end
	if state.mode ~= "edit" or state.tab ~= "rings" then
		state.confirmClear, state.moving = nil, nil
	end
end

Render = function()
	if not (ui and ui.frame:IsShown()) then
		return
	end
	RenderTabs()
	if state.capture then
		RenderToolbar()
		if state.capture == "slot" then
			local ringKey, index = state.captureSlot[1], state.captureSlot[2]
			local slice = ns.resolved[ringKey] and ns.resolved[ringKey][index]
			ui.capture:SetText(ns.SlotCapturePrompt(slice and slice.name or ("slot " .. index), ns.RingLabel(ringKey)))
		elseif state.capture == "bar" then
			ui.capture:SetText("Press the action bar button where " .. ns.RingLabel(state.barPick) .. " should go\n(for example L2 + Triangle), or click one: the ring is on\nyour cursor. An empty one is best.\n\n|cff888888Right-click here or wait 15 seconds to cancel.|r")
		else
			ui.capture:SetText(state.capture == "party" and "Hold which button for the Party ring?\n\n|cff888888B, Esc or right-click cancels.|r"
				or "Press the button that opens this screen.\n\n|cff888888B, Esc or right-click cancels.|r")
		end
		ui.capture:Show()
		SetHint("")
		return
	end
	ui.capture:Hide()
	if state.tab == "rings" then
		RenderRings()
	else
		RenderSettings()
	end
	RenderToolbar()
end

-- Input -------------------------------------------------------------------------

local function Say(msg)
	state.message = msg
end

local function Try(result, err)
	if not result then
		Say(err)
	end
	return result
end

local ApplyBindings, StartCapture

local function Close()
	if not ui then
		return
	end
	state.capture = nil
	state.confirmDelete = nil
	state.welcome = false
	state.col = nil
	state.barPick, state.barToken = nil, nil
	ui.frame:EnableKeyboard(false)
	ui.frame:EnableGamePadButton(false)
	ns.configOpen = false
	if not InCombatLockdown() then
		ClearOverrideBindings(ui.frame)
		ns.ApplyRingBindings()
	end
	ui.frame:Hide()
end

local function Move(current, step, count)
	if count == 0 then
		return 1
	end
	return (current - 1 + step) % count + 1
end

local actions = {}
local NextCell, RowAction, StartBarPick, EndBarPick

function actions.rings(action)
	local key = CurrentRingKey()
	local mode = state.mode

	if mode == "pick" then
		if action == "up" or action == "down" then
			state.pickIndex = Move(state.pickIndex, action == "up" and -1 or 1, #ui.pickItems)
		elseif action == "prevTab" or action == "nextTab" then
			state.pickCategory = Move(state.pickCategory, action == "prevTab" and -1 or 1, #PICKERS)
			state.pickIndex = 1
		elseif action == "accept" then
			local item = ui.pickItems[state.pickIndex]
			if item and Try(ns.SetSlot(key, state.slot, item.entry)) then
				state.mode = "edit"
			end
		elseif action == "back" then
			state.mode = "edit"
		end
		return
	end

	if mode == "name" then
		if action == "up" or action == "down" then
			state.nameIndex = Move(state.nameIndex, action == "up" and -1 or 1, #NAMES)
		elseif action == "accept" then
			if Try(ns.RenameRing(key, NAMES[state.nameIndex])) then
				state.mode = "edit"
			end
		elseif action == "back" then
			state.mode = "edit"
		end
		return
	end

	if mode == "edit" then
		if action ~= "x" then
			state.confirmClear = nil
		end
		local count = #PreviewSlices(key)
		if key == "party" then
			-- Rows are the buttons (or the one spell), not the group members.
			count = ns.PartySpellCount()
		end
		if state.moving and (action == "accept" or action == "move" or action == "prevTab") then
			local from = state.moving
			state.moving = nil
			if from ~= state.slot then
				Try(ns.SwapSlots(key, from, state.slot))
			end
		elseif state.moving and action == "back" then
			state.moving = nil
		elseif state.moving and not (action == "left" or action == "up" or action == "right" or action == "down") then
			return
		elseif action == "left" or action == "up" then
			state.slot = Move(state.slot, -1, count)
		elseif action == "right" or action == "down" then
			state.slot = Move(state.slot, 1, count)
		elseif action == "nextTab" and ns.IsEditable(key) and ForeverRingsDB.rings[key].slots[state.slot] then
			-- RB: the selected slot's own key.
			state.captureSlot = { key, state.slot }
			StartCapture("slot")
		elseif (action == "prevTab" or action == "move") and ns.IsEditable(key) and ForeverRingsDB.rings[key].slots[state.slot] then
			state.moving = state.slot
		elseif action == "accept" and key == "party" then
			for i, picker in ipairs(PICKERS) do
				if picker.label == "Spells" then
					state.pickCategory = i
				end
			end
			state.mode, state.pickIndex = "pick", 1
		elseif action == "x" and key == "party" then
			if ns.PartySpell(math.min(state.slot, ns.PartySpellCount())) then
				Try(ns.RemoveSlot(key, state.slot))
			end
		elseif action == "accept" and ns.IsEditable(key) then
			state.mode, state.pickIndex = "pick", 1
		elseif action == "y" and ns.IsEditable(key) and key ~= "main" then
			state.mode, state.nameIndex = "name", 1
		elseif action == "x" and ns.IsEditable(key) and ForeverRingsDB.rings[key].slots[state.slot] then
			if state.confirmClear ~= state.slot then
				state.confirmClear = state.slot
				return
			end
			state.confirmClear = nil
			if Try(ns.RemoveSlot(key, state.slot)) then
				state.slot = math.max(1, math.min(state.slot, #ForeverRingsDB.rings[key].slots))
			end
		elseif action == "back" then
			state.mode = "list"
		end
		return
	end

	-- Ring list
	local count = #ui.ringKeys + 1
	if action ~= "x" then
		state.confirmDelete = nil
	end
	if key and (action == "right" or (action == "left" and state.col)) then
		state.col = NextCell(key, state.col or 0, action == "right" and 1 or -1)
		return
	elseif key and state.col and action == "accept" then
		return RowAction(key, CELLS[state.col].name, "LeftButton")
	elseif state.col and action == "back" then
		state.col = nil
		return
	end
	if action == "up" or action == "down" then
		state.ringIndex = Move(state.ringIndex, action == "up" and -1 or 1, count)
	elseif action == "prevTab" or action == "nextTab" then
		state.tab = "settings"
	elseif action == "accept" then
		if not key then
			local newKey = Try(ns.NewNumberedRing())
			if newKey then
				ui.ringKeys = ns.RingKeys()
				for i, k in ipairs(ui.ringKeys) do
					if k == newKey then
						state.ringIndex = i
					end
				end
				state.mode, state.slot = "edit", 1
				Say("Created " .. ns.RingLabel(newKey) .. ". Add it to Main from Main's picker > Rings.")
			end
		else
			state.mode, state.slot = "edit", 1
		end
	elseif action == "y" and key then
		StartBarPick(key)
	elseif action == "x" and key and ns.IsDeletable(key) then
		if state.confirmDelete == key then
			state.confirmDelete = nil
			if Try(ns.DeleteRing(key)) then
				Say("Deleted.")
			end
		else
			state.confirmDelete = key
		end
	elseif action == "back" then
		Close()
	end
end

function actions.settings(action)
	local setting = PageRows()[state.settingIndex]
	if action == "up" or action == "down" then
		state.settingIndex = Move(state.settingIndex, action == "up" and -1 or 1, #PageRows())
	elseif action == "prevTab" or action == "nextTab" then
		state.tab = "rings"
	elseif (action == "left" or action == "right") and setting.change then
		Try(setting.change(action == "left" and -1 or 1))
	elseif action == "accept" then
		if setting.page then
			state.pageIndex = state.settingIndex
			state.page, state.settingIndex = setting.page, 1
		elseif setting.accept == "capture" then
			StartCapture("config")
		elseif setting.accept == "partykey" then
			StartCapture("party")
		elseif setting.accept == "reset" then
			if state.confirmReset then
				state.confirmReset = nil
				if Try(ns.ResetMain()) then
					Say("Main is back to its default slots.")
				end
			else
				state.confirmReset = true
			end
			return
		elseif setting.change then
			Try(setting.change(1))
		end
	elseif action == "back" and state.page ~= "main" then
		state.page, state.settingIndex = "main", state.pageIndex or 1
	elseif action == "back" then
		Close()
	end
	state.confirmReset = nil
end

-- Next usable row button from `col` in direction `step`; nil when moving left
-- off the first one.
NextCell = function(key, col, step)
	local c = col + step
	while c >= 1 and c <= #CELLS do
		local name = CELLS[c].name
		if (name ~= "plus" or ns.IsEditable(key)) and (name ~= "minus" or ns.IsDeletable(key))
			and (name ~= "clearbar" or ns.RingOnBar(key)) then
			return c
		end
		c = c + step
	end
	if c < 1 then
		return nil
	end
	return col > 0 and col or nil
end

-- In a ring the right stick points at slots, like it does in the real ring.
local STICK = { PADRSTICKUP = "up", PADRSTICKRIGHT = "right", PADRSTICKDOWN = "down", PADRSTICKLEFT = "left" }
local stickHeld = {}

local function StickJump(button, down)
	stickHeld[STICK[button]] = down or nil
	local key = CurrentRingKey()
	if state.tab ~= "rings" or state.mode ~= "edit" or not key or key == "party" then
		return false
	end
	local dx = (stickHeld.right and 1 or 0) - (stickHeld.left and 1 or 0)
	local dy = (stickHeld.up and 1 or 0) - (stickHeld.down and 1 or 0)
	if down and (dx ~= 0 or dy ~= 0) then
		local _, dirs = ns.Layout(PreviewSlices(key))
		local slot = dirs[math.floor(math.deg(math.atan2(dx, dy)) / 45 + 0.5) % 8]
		if slot and slot ~= state.slot then
			state.slot, state.message, state.confirmClear = slot, nil, nil
			Render()
		end
	end
	return true
end

local function HandleKey(key)
	local action = KEYS[key]
	if not action or InCombatLockdown() then
		return
	end
	state.message = nil
	actions[state.tab](action)
	Render()
end

-- What's on the cursor, as a ring entry: spells, items (and toys), mounts
-- and macros dragged from the spellbook, bags, mount journal or macro frame.
-- nil when the cursor is empty, false for something a ring can't hold.
local function CursorEntry()
	local kind, a, b, c = GetCursorInfo()
	if kind == "item" and a then
		return { kind = "item", id = a }
	elseif kind == "spell" then
		local id = c or (b == nil and a)
		return id and { kind = "spell", id = id } or false
	elseif kind == "macro" and a then
		local name = GetMacroInfo(a)
		return name and { macro = name } or false
	elseif kind == "mount" and C_MountJournal then
		local _, spellID = C_MountJournal.GetMountInfoByID(a)
		if not spellID and C_MountJournal.GetDisplayedMountInfo then
			_, spellID = C_MountJournal.GetDisplayedMountInfo(b or a)
		end
		return spellID and { kind = "spell", id = spellID } or false
	elseif kind == "companion" and GetCompanionInfo then
		local _, _, spellID = GetCompanionInfo(b, a)
		return spellID and { kind = "spell", id = spellID } or false
	end
	return kind and false
end

-- Puts whatever is on the cursor into slot `index` of ring `key` (no index
-- appends). Returns true when the cursor held something.
local function DropOnRing(key, index)
	local entry = CursorEntry()
	if entry == nil then
		return false
	end
	ClearCursor()
	state.message = nil
	if not entry then
		Say("That can't go in a ring.")
	elseif not key or not ns.IsEditable(key) then
		Say("That ring fills itself. Drop it on Main, Tools or your own ring.")
	else
		local slots = ForeverRingsDB.rings[key].slots
		if Try(ns.SetSlot(key, math.min(index or #slots + 1, #slots + 1), entry)) then
			Say("Added " .. ns.EntryName(entry) .. " to " .. ns.RingLabel(key) .. ".")
		end
	end
	Render()
	return true
end

DropOnSlot = function(index)
	if state.capture or state.tab ~= "rings" then
		return
	end
	if DropOnRing(CurrentRingKey(), index) and state.mode == "list" then
		state.mode, state.slot = "edit", index
		Render()
	end
end

-- Left click: select the slot, or choose what goes in it when it's already
-- selected. Right click: clear it.
SlotClicked = function(index, button)
	if state.capture or state.tab ~= "rings" or not CurrentRingKey() then
		return
	end
	if GetCursorInfo() then
		return DropOnSlot(index)
	end
	state.message = nil
	if state.mode == "pick" then
		state.slot = index
	elseif button == "RightButton" then
		state.mode, state.slot = "edit", index
		return HandleKey("PAD3")
	elseif state.moving then
		state.slot = index
		return HandleKey("PAD1")
	elseif state.mode == "edit" and state.slot == index then
		return HandleKey("PAD1")
	else
		state.mode, state.slot = "edit", index
	end
	Render()
end

-- Editor toolbar +: add a slot (opens the picker).
local function Plus()
	local key = CurrentRingKey()
	if state.capture or state.mode ~= "edit" or not (key and ns.IsEditable(key)) then
		return
	end
	local slots = ForeverRingsDB.rings[key].slots
	if #slots >= ns.MAX_SLICES then
		Say("That ring is full (" .. ns.MAX_SLICES .. " slots). Use a sub-ring for more.")
		return Render()
	end
	state.slot = #slots + 1
	HandleKey("PAD1")
end

-- Editor toolbar -: clear the selected slot.
local function Minus()
	if not state.capture and state.mode == "edit" then
		HandleKey("PAD3")
	end
end

local function PutOnActionBar(key)
	local message, err = ns.PlaceRingOnBar(key)
	Say(message or err)
	if message and GetCursorInfo() then
		-- No free slot: the macro is on the cursor, so get out of the way.
		Close()
		return ns.Print(message)
	end
	Render()
end

-- Set key: the next action bar button pressed gets the ring. The menu's own
-- buttons step aside so the game's bindings (and L2/R2 pages) work as usual.
EndBarPick = function(message)
	-- Still holding the ring's macro (nothing placed): let go of it.
	if state.barPick and GetCursorInfo() == "macro" then
		ClearCursor()
	end
	state.capture, state.barPick, state.barConfirm, state.barToken = nil, nil, nil, nil
	Say(message)
	ApplyBindings()
	Render()
end

StartBarPick = function(key)
	state.capture, state.barPick, state.barConfirm = "bar", key, nil
	ClearOverrideBindings(ui.frame)
	ui.frame:EnableKeyboard(false)
	ui.frame:EnableGamePadButton(false)
	ns.HookActionButtons()
	-- Second way in: the ring's macro on the cursor. Clicking (or on some
	-- clients pressing) an action button drops it there, and the bar change
	-- tells us it landed (ns.OnActionBarChanged).
	state.barPlaced = ns.RingOnBar(key)
	ns.PickupRingMacro(key)
	local token = {}
	state.barToken = token
	C_Timer.After(15, function()
		if state.barToken == token then
			EndBarPick("No button pressed, cancelled.")
		end
	end)
	Render()
end

-- An action bar slot changed while Set key waits: if the ring's macro now
-- sits somewhere new, the player dropped it there.
function ns.OnActionBarChanged()
	if state.capture ~= "bar" or not (ui and ui.frame:IsShown()) then
		return
	end
	local slot = ns.RingOnBarExcept(state.barPick, state.barPlaced)
	if slot then
		local key = state.barPick
		-- Only one copy: drop the old place.
		if state.barPlaced and state.barPlaced ~= slot then
			ns.RemoveRingFromSlot(key, state.barPlaced)
		end
		EndBarPick(ns.RingLabel(key) .. " is on that button now.")
	end
end

-- Called (via hooks) whenever an action button is pressed.
function ns.OnActionButtonPressed(slot)
	if state.capture ~= "bar" or not (ui and ui.frame:IsShown()) or type(slot) ~= "number" then
		return
	end
	local key = state.barPick
	if HasAction(slot) and ns.RingOnBar(key) ~= slot and state.barConfirm ~= slot then
		state.barConfirm = slot
		Say("That button already has something. Press it again to replace it, or pick an empty one.")
		return Render()
	end
	local message, err = ns.PlaceRingInSlot(key, slot)
	EndBarPick(message or err)
end

-- A ring row's button: edit, Set key (action bar), Clear, + or -.
RowAction = function(key, name, button)
	state.message = nil
	if name ~= "minus" then
		state.confirmDelete = nil
	end
	if name == "edit" then
		state.mode, state.slot, state.col = "edit", 1, nil
	elseif name == "setbar" then
		state.mode = "list"
		return StartBarPick(key)
	elseif name == "clearbar" then
		state.mode = "list"
		Say(ns.RemoveRingFromBar(key))
	elseif name == "plus" then
		if not ns.IsEditable(key) then
			Say(ns.RingLabel(key) .. " fills itself.")
		elseif #ForeverRingsDB.rings[key].slots >= ns.MAX_SLICES then
			Say("That ring is full (" .. ns.MAX_SLICES .. " slots). Use a sub-ring for more.")
		else
			state.mode, state.slot, state.pickIndex, state.col = "pick", #ForeverRingsDB.rings[key].slots + 1, 1, nil
		end
	elseif name == "minus" then
		state.mode = "list"
		if not ns.IsDeletable(key) then
			Say(ns.RingLabel(key) .. " can't be deleted.")
		elseif state.confirmDelete == key then
			local label = ns.RingLabel(key)
			state.confirmDelete, state.col = nil, nil
			if Try(ns.DeleteRing(key)) then
				Say("Deleted " .. label .. ".")
			end
		else
			state.confirmDelete = key
		end
	end
	Render()
end

-- Gamepad buttons the client turns into Shift/Ctrl/Alt
-- (Options > Gamepad, or the GamePadEmulate* settings).
local function IsEmulatedModifier(button)
	for _, cvar in ipairs({ "GamePadEmulateShift", "GamePadEmulateCtrl", "GamePadEmulateAlt" }) do
		if GetCVar and GetCVar(cvar) == button then
			return true
		end
	end
end

-- "SHIFT-PAD2" when a modifier is held, in WoW's ALT-CTRL-SHIFT order.
local function WithModifiers(key)
	return (IsAltKeyDown and IsAltKeyDown() and "ALT-" or "")
		.. (IsControlKeyDown and IsControlKeyDown() and "CTRL-" or "")
		.. (IsShiftKeyDown and IsShiftKeyDown() and "SHIFT-" or "") .. key
end

function ns.SlotCapturePrompt(slotName, ringName)
	return "Press the button for |cffffffff" .. slotName .. "|r.\n"
		.. "It only counts while " .. ringName .. " is open, so any button works,\n"
		.. "even the one that opens the ring.\n\n"
		.. "|cff888888The same button again removes it. Esc or right-click cancels.|r"
end

local function FinishCapture(key)
	local target = state.capture
	if target == "slot" then
		if key ~= "ESCAPE" then
			local result, err = ns.SetSlotKey(state.captureSlot[1], state.captureSlot[2], key)
			if result then
				Say("Slot key: " .. ns.ShortKey(result))
			elseif result == false then
				Say("Slot key removed.")
			else
				Say(err)
			end
		end
		state.capture, state.captureSlot = nil, nil
		ui.frame:EnableKeyboard(false)
		ui.frame:EnableGamePadButton(false)
		ApplyBindings()
		return Render()
	end
	if key == "ESCAPE" or key == "PAD2" then
		state.capture = nil
	elseif RESERVED[key] then
		Say(RESERVED[key] .. " is used inside rings. Pick another button.")
		Render()
		return
	elseif target == "config" then
		for _, old in ipairs({ GetBindingKey("FOREVERRINGS_CONFIG") }) do
			SetBinding(old)
		end
		SetBinding(key, "FOREVERRINGS_CONFIG")
		SaveBindings(GetCurrentBindingSet())
		Say("Settings button: " .. key)
		state.capture = nil
	elseif Try(ns.BindRing(target, key)) then
		if target == "party" then
			ns.SetPartyOpen("hold")
		end
		local warning = ns.BindingWarning(key)
		Say(ns.RingLabel(target) .. " button: " .. key .. (warning and ("  " .. warning) or ""))
		state.capture = nil
	end
	ui.frame:EnableKeyboard(false)
	ui.frame:EnableGamePadButton(false)
	ApplyBindings()
	Render()
end

-- While capturing, our own override bindings are off so every key reaches us.
StartCapture = function(target)
	state.capture = target
	ClearOverrideBindings(ui.frame)
	ui.frame:EnableKeyboard(true)
	ui.frame:SetPropagateKeyboardInput(false)
	ui.frame:EnableGamePadButton(true)
end

-- The screen reads the gamepad and keyboard itself instead of through key
-- bindings: right after a reload, Blizzard's gamepad navigation could get to
-- bindings first and the controller did nothing until the screen reopened.
ApplyBindings = function()
	ClearOverrideBindings(ui.frame)
	ui.frame:EnableKeyboard(true)
	ui.frame:EnableGamePadButton(true)
end

-- Frame -------------------------------------------------------------------------

local function Build()
	ui = { rows = {}, slots = {}, ringKeys = {}, pickItems = {} }
	ns.configUI, ns.configState = ui, state -- for tests

	local frame = CreateFrame("Frame", "ForeverRingsConfig", UIParent)
	frame:SetSize(WIDTH, HEIGHT)
	frame:SetPoint("CENTER")
	frame:SetFrameStrata("DIALOG")
	frame:EnableMouse(true)
	frame:Hide()
	ui.frame = frame

	local bg = Fill(frame, "BACKGROUND", 0.05, 0.06, 0.09, 0.96)
	bg:SetAllPoints()
	local bar = Fill(frame, "BORDER", ACCENT[1], ACCENT[2], ACCENT[3], 1)
	bar:SetPoint("TOPLEFT")
	bar:SetPoint("TOPRIGHT")
	bar:SetHeight(3)

	local title = Text(frame, "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 20, -18)
	title:SetText("Forever Rings")

	ui.tabRings = Text(frame, "GameFontHighlightLarge")
	ui.tabRings:SetPoint("TOP", -60, -18)
	ui.tabRings:SetText("Rings")
	ui.tabSettings = Text(frame, "GameFontHighlightLarge")
	ui.tabSettings:SetPoint("TOP", 60, -18)
	ui.tabSettings:SetText("Settings")
	ui.tabLine = Fill(frame, "ARTWORK", ACCENT[1], ACCENT[2], ACCENT[3], 1)
	ui.tabLine:SetHeight(2)
	ui.tabButtons = {}
	for _, tab in ipairs({ { ui.tabRings, "rings" }, { ui.tabSettings, "settings" } }) do
		local hit = CreateFrame("Button", nil, frame)
		ui.tabButtons[tab[2]] = hit
		hit:SetPoint("TOPLEFT", tab[1], "TOPLEFT", -8, 6)
		hit:SetPoint("BOTTOMRIGHT", tab[1], "BOTTOMRIGHT", 8, -6)
		hit:SetScript("OnClick", function()
			if not state.capture then
				state.tab, state.mode, state.message, state.confirmDelete, state.col = tab[2], "list", nil, nil, nil
				state.page = "main"
				Render()
			end
		end)
	end
	local lb = Text(frame, "GameFontDisable")
	lb:SetPoint("RIGHT", ui.tabRings, "LEFT", -16, 0)
	lb:SetText("LB")
	local rb = Text(frame, "GameFontDisable")
	rb:SetPoint("LEFT", ui.tabSettings, "RIGHT", 16, 0)
	rb:SetText("RB")

	local close = CreateFrame("Button", nil, frame)
	close:SetSize(24, 24)
	close:SetPoint("TOPRIGHT", -12, -12)
	local closeText = Text(close, "GameFontNormalLarge")
	closeText:SetPoint("CENTER")
	closeText:SetText("×")
	close:SetScript("OnClick", Close)

	-- Title row: where you are on the left, its buttons on the right.
	ui.listTitle = Text(frame, "GameFontNormalLarge")
	ui.listTitle:SetPoint("TOPLEFT", 22, TITLE_Y - 6)
	ui.listTitle:SetJustifyH("LEFT")

	local function SmallButton(label, width, right, onClick)
		local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
		b:SetSize(width, 22)
		b:SetText(label)
		b:SetPoint("TOPRIGHT", frame, "TOPLEFT", 20 + LIST_WIDTH - right, TITLE_Y)
		b:SetScript("OnClick", onClick)
		return b
	end
	-- Picker categories, clickable (LB/RB on a gamepad).
	ui.categories = {}
	for i, picker in ipairs(PICKERS) do
		local b = CreateFrame("Button", nil, frame)
		b.label = Text(b, "GameFontHighlight")
		b.label:SetPoint("CENTER")
		b.label:SetText(picker.label)
		b:SetSize(b.label:GetStringWidth() + 16, 24)
		b.line = Fill(b, "ARTWORK", ACCENT[1], ACCENT[2], ACCENT[3], 1)
		b.line:SetPoint("BOTTOMLEFT", 4, 0)
		b.line:SetPoint("BOTTOMRIGHT", -4, 0)
		b.line:SetHeight(2)
		if i == 1 then
			b:SetPoint("TOPLEFT", 14, CATEGORY_Y)
		else
			b:SetPoint("LEFT", ui.categories[i - 1], "RIGHT", 4, 0)
		end
		b:SetScript("OnClick", function()
			if not state.capture and state.mode == "pick" then
				state.pickCategory, state.pickIndex, state.message = i, 1, nil
				Render()
			end
		end)
		b:Hide()
		ui.categories[i] = b
	end

	ui.minus = SmallButton("-", 26, 0, Minus)
	ui.plus = SmallButton("+", 26, 30, Plus)
	ui.rename = SmallButton("Rename", 70, 60, function() HandleKey("PAD4") end)
	ui.back = SmallButton("Back", 56, 134, function() HandleKey("ESCAPE") end)
	ui.keyButton = SmallButton("Key", 44, 194, function() HandleKey("PADRSHOULDER") end)
	ui.moveButton = SmallButton("Move", 56, 242, function() HandleKey("M") end)

	local list = CreateFrame("Frame", nil, frame)
	list:SetSize(LIST_WIDTH, VISIBLE_ROWS * ROW_HEIGHT)
	list:SetPoint("TOPLEFT", 20, LIST_Y)
	for i = 1, VISIBLE_ROWS do
		local row = CreateRow(list, i)
		local function Select()
			state.col = nil
			local index = ui.listOffset + i
			if state.tab == "settings" then
				state.settingIndex = index
			elseif state.mode == "pick" then
				state.pickIndex = index
			elseif state.mode == "edit" then
				state.slot = index
			elseif state.mode == "list" then
				state.ringIndex = index
			end
		end
		row:SetScript("OnEnter", function()
			if not state.capture then
				Select()
				Render()
			end
		end)
		row:SetScript("OnClick", function(_, button)
			if state.capture then
				return
			end
			Select()
			if state.tab == "rings" and (state.mode == "list" or state.mode == "edit") and GetCursorInfo() then
				DropOnRing(CurrentRingKey(), state.mode == "edit" and state.slot or nil)
			elseif button == "RightButton" then
				if state.tab == "settings" then
					HandleKey("LEFT")
				elseif state.mode == "edit" then
					HandleKey("PAD3")
				else
					HandleKey("ESCAPE")
				end
			else
				HandleKey("PAD1")
			end
		end)
		row:RegisterForDrag("LeftButton")
		row:SetScript("OnDragStart", function()
			if not state.capture and state.tab == "rings" and state.mode == "list" then
				Select()
				if CurrentRingKey() then
					PutOnActionBar(CurrentRingKey())
				end
			end
		end)
		row:SetScript("OnReceiveDrag", function()
			if state.tab == "rings" and state.mode == "list" then
				state.ringIndex = ui.listOffset + i
				DropOnRing(CurrentRingKey())
			elseif state.tab == "rings" and state.mode == "edit" then
				state.slot = ui.listOffset + i
				DropOnRing(CurrentRingKey(), state.slot)
			end
		end)
		row.cells = {}
		local x = -4
		for c = #CELLS, 1, -1 do
			local cell = CELLS[c]
			local b = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
			b:SetSize(cell.width, ROW_HEIGHT - 10)
			b:SetPoint("RIGHT", x, 0)
			b:SetText(cell.label)
			b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
			b:SetScript("OnClick", function(_, button)
				local index = ui.listOffset + i
				local key = ui.ringKeys[index]
				if state.capture or not key then
					return
				end
				state.ringIndex, state.col = index, nil
				RowAction(key, cell.name, button)
			end)
			b:SetScript("OnEnter", function(self)
				if GameTooltip then
					GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
					GameTooltip:SetText(cell.tip, 1, 1, 1, 1, true)
					GameTooltip:Show()
				end
			end)
			b:SetScript("OnLeave", function()
				if GameTooltip then
					GameTooltip:Hide()
				end
			end)
			row.cells[c] = b
			x = x - cell.width - 3
		end
		ui.rows[i] = row
	end
	ui.list = list
	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", function(_, delta)
		if not state.capture then
			HandleKey(delta > 0 and "UP" or "DOWN")
		end
	end)
	ui.empty = Text(list, "GameFontDisable")
	ui.empty:SetPoint("TOP", 0, -20)
	ui.empty:SetText("Nothing here yet.")

	ui.preview = CreateFrame("Frame", nil, frame)
	ui.preview:SetSize(PREVIEW_RADIUS * 2 + SLOT_SIZE * 2, PREVIEW_RADIUS * 2 + SLOT_SIZE * 2)
	ui.preview:SetPoint("TOPRIGHT", -40, -70)
	local disc = Fill(ui.preview, "BACKGROUND", 0, 0, 0, 0.5)
	disc:SetAllPoints()
	local discMask = ui.preview:CreateMaskTexture()
	discMask:SetAllPoints(disc)
	discMask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
	disc:AddMaskTexture(discMask)
	ui.center = Text(ui.preview, "GameFontHighlight", 110)
	ui.center:SetPoint("CENTER")

	ui.info = Text(frame, "GameFontHighlightSmall", 320)
	ui.info:SetPoint("TOP", ui.preview, "BOTTOM", 0, -12)

	local rule = Fill(frame, "BORDER", 1, 1, 1, 0.08)
	rule:SetPoint("BOTTOMLEFT", 20, 44)
	rule:SetPoint("BOTTOMRIGHT", -20, 44)
	rule:SetHeight(1)

	ui.hint = Text(frame, "GameFontNormal")
	ui.hint:SetPoint("BOTTOM", 0, 16)

	ui.capture = Text(frame, "GameFontHighlightLarge")
	ui.capture:SetPoint("CENTER")
	ui.capture:Hide()

	-- Middle and side mouse buttons can open rings too; right click cancels.
	local MOUSE_KEYS = { MiddleButton = "BUTTON3", Button4 = "BUTTON4", Button5 = "BUTTON5", RightButton = "ESCAPE" }
	frame:SetScript("OnMouseDown", function(_, button)
		if state.capture == "bar" then
			if button == "RightButton" then
				EndBarPick("Cancelled.")
			end
			return
		end
		if state.capture and MOUSE_KEYS[button] then
			FinishCapture(MOUSE_KEYS[button])
		end
	end)


	-- Modifiers alone don't count: hold one and press the second button.
	-- Keys the screen doesn't use (chat, screenshots...) go on to the game.
	frame:SetScript("OnKeyDown", function(self, key)
		if state.capture then
			self:SetPropagateKeyboardInput(false)
			if not MODIFIERS[key] then
				FinishCapture(WithModifiers(key))
			end
			return
		end
		self:SetPropagateKeyboardInput(KEYS[key] == nil)
		if KEYS[key] then
			state.keyboard = true
			HandleKey(key)
		end
	end)
	frame:SetScript("OnGamePadButtonDown", function(_, button)
		if state.capture then
			if not IsEmulatedModifier(button) then
				FinishCapture(WithModifiers(button))
			elseif state.capture == "party" then
				state.capture = nil
				Say("The game uses that button as Shift, Ctrl or Alt, so a ring can't sit on it.")
				ApplyBindings()
				Render()
			end
		elseif KEYS[button] then
			state.keyboard = false
			if not (STICK[button] and StickJump(button, true)) then
				HandleKey(button)
			end
		end
	end)
	frame:SetScript("OnGamePadButtonUp", function(_, button)
		if STICK[button] then
			StickJump(button, false)
		end
	end)
	frame:SetScript("OnEvent", function()
		if frame:IsShown() then
			Close()
			ns.Print("Settings closed for combat.")
		end
	end)
	frame:RegisterEvent("PLAYER_REGEN_DISABLED")
end

-- Copy box for share codes. Copying needs a keyboard (Ctrl+C); WoW has no
-- clipboard API for addons.
local copyBox

function ns.ShowCopyBox(title, text)
	if not copyBox then
		copyBox = CreateFrame("Frame", "ForeverRingsCopyBox", UIParent)
		copyBox:SetSize(460, 110)
		copyBox:SetPoint("TOP", 0, -140)
		copyBox:SetFrameStrata("FULLSCREEN_DIALOG")
		copyBox:EnableMouse(true)
		local bg = Fill(copyBox, "BACKGROUND", 0.05, 0.06, 0.09, 0.97)
		bg:SetAllPoints()
		local bar = Fill(copyBox, "BORDER", ACCENT[1], ACCENT[2], ACCENT[3], 1)
		bar:SetPoint("TOPLEFT")
		bar:SetPoint("TOPRIGHT")
		bar:SetHeight(3)
		copyBox.title = Text(copyBox, "GameFontNormal")
		copyBox.title:SetPoint("TOP", 0, -14)
		local edit = CreateFrame("EditBox", nil, copyBox, "InputBoxTemplate")
		edit:SetSize(400, 24)
		edit:SetPoint("CENTER", 0, -2)
		edit:SetAutoFocus(false)
		edit:SetScript("OnEscapePressed", function() copyBox:Hide() end)
		edit:SetScript("OnEnterPressed", function() copyBox:Hide() end)
		-- Read-only: typing puts the code back.
		edit:SetScript("OnTextChanged", function(self, userInput)
			if userInput then
				self:SetText(copyBox.code)
				self:HighlightText()
			end
		end)
		copyBox.edit = edit
		local hint = Text(copyBox, "GameFontDisableSmall")
		hint:SetPoint("BOTTOM", 0, 12)
		hint:SetText("Ctrl+C to copy, Esc to close. Friends paste it after /frings import")
	end
	copyBox.code = text
	copyBox.title:SetText(title)
	copyBox.edit:SetText(text)
	copyBox:Show()
	copyBox.edit:SetFocus()
	copyBox.edit:HighlightText()
end

function ns.ToggleConfig()
	if ui and ui.frame:IsShown() then
		return Close()
	end
	if InCombatLockdown() then
		return ns.Print("Settings can't be opened in combat.")
	end
	if not ui then
		Build()
	end
	state.mode, state.message, state.capture, state.col = "list", nil, nil, nil
	state.page, state.moving, stickHeld = "main", nil, {}
	if state.keyboard == nil then
		state.keyboard = ns.UsesKeyboard()
	end
	ui.frame:Show()
	ns.configOpen = true
	ns.ApplyRingBindings()
	ApplyBindings()
	Render()
end

-- First login: open on the Main ring with a short how-to.
function ns.ShowWelcome()
	ForeverRingsDB.welcomed = true
	if ui and ui.frame:IsShown() then
		return
	end
	ns.ToggleConfig()
	state.welcome = true
	state.tab, state.ringIndex = "rings", 1
	Render()
end

function ns.OnRingsChanged()
	Render()
end

-- A page under Options > AddOns, reachable with the gamepad menus.
local function RegisterOptionsPage()
	if not (Settings and Settings.RegisterCanvasLayoutCategory) then
		return
	end
	local page = CreateFrame("Frame")
	local title = Text(page, "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 16, -16)
	title:SetText("Forever Rings")
	local about = Text(page, "GameFontHighlight", 500)
	about:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
	about:SetJustifyH("LEFT")
	about:SetText("Rings, buttons and settings live in their own controller-friendly screen.")
	local open = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
	open:SetSize(220, 32)
	open:SetPoint("TOPLEFT", about, "BOTTOMLEFT", 0, -16)
	open:SetText("Open Forever Rings")
	open:SetScript("OnClick", function()
		if SettingsPanel and SettingsPanel:IsShown() then
			HideUIPanel(SettingsPanel)
		end
		if not (ui and ui.frame:IsShown()) then
			ns.ToggleConfig()
		end
	end)
	local category = Settings.RegisterCanvasLayoutCategory(page, "Forever Rings")
	Settings.RegisterAddOnCategory(category)
	ns.optionsButton = open -- for tests
end

RegisterOptionsPage()

ForeverRings_ToggleConfig = ns.ToggleConfig
