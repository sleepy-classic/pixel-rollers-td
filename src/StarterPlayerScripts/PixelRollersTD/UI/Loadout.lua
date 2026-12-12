--[[
	Loadout (LocalScript module, client)
	--------------------------------------------------------------------------
	Pick the 5 towers (6 with the extra-slot pass) that can be placed in a
	match.

	- Tap a slot to select it, then tap an owned tower to equip it there.
	- Tap the selected, already-filled slot again to clear it.
	- Save sends the whole table to the server with `SetLoadout`. The server
	  validates ownership, slot count and duplicate ids before it stores it.

	The draft is local only until Save, so cancelling never touches the profile.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

-- The shared modules live in ReplicatedStorage, never next to the UI folder.
local package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not package then
	error("[PixelRollersTD] Ui.Loadout: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(package:WaitForChild("Config"))
local Towers = require(package:WaitForChild("Towers"))
local Rarities = require(package:WaitForChild("Rarities"))
local Net = require(package:WaitForChild("Net"))
local Theme = require(script.Parent:WaitForChild("Theme"))
local State = require(script.Parent:WaitForChild("State"))
local Notify = require(script.Parent:WaitForChild("Notify"))
local Screens = require(script.Parent:WaitForChild("Screens"))

local player = Players.LocalPlayer
local PALETTE = Config.Palette

--------------------------------------------------------------------------------
-- Theme-safe helpers
--------------------------------------------------------------------------------

local function make(className, props, children)
	if Theme and Theme.make then
		return Theme.make(className, props, children)
	end
	local instance = Instance.new(className)
	for key, value in pairs(props or {}) do
		instance[key] = value
	end
	for _, child in ipairs(children or {}) do
		child.Parent = instance
	end
	return instance
end

local function corner(parent, radius)
	make("UICorner", { CornerRadius = UDim.new(0, radius or 8) }).Parent = parent
	return parent
end

local function stroke(parent, color, thickness, transparency)
	make("UIStroke", {
		Color = color or PALETTE.gold,
		Thickness = thickness or 1.5,
		Transparency = transparency or 0,
	}).Parent = parent
	return parent
end

local function label(props)
	props.Font = props.Font or Enum.Font.Arcade
	props.BackgroundTransparency = props.BackgroundTransparency or 1
	props.BorderSizePixel = 0
	return make("TextLabel", props)
end

local function button(props, onClick)
	local instance = make("TextButton", {
		Name = props.name or "Button",
		Text = props.text or "",
		Size = props.size or UDim2.fromOffset(120, 44),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchorPoint or Vector2.new(0, 0),
		BackgroundColor3 = props.color or PALETTE.panel,
		BackgroundTransparency = props.transparency or 0,
		TextColor3 = props.textColor or PALETTE.white,
		TextSize = props.textSize or 14,
		Font = Enum.Font.Arcade,
		BorderSizePixel = 0,
		AutoButtonColor = true,
		TextWrapped = true,
	})
	corner(instance, props.radius or 8)
	stroke(instance, props.strokeColor or PALETTE.goldDark, 1.5, 0.3)
	instance.SelectionImageObject = make("Frame", {
		Name = "Selection",
		Size = UDim2.fromScale(1.08, 1.14),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundTransparency = 1,
	}, {
		make("UICorner", { CornerRadius = UDim.new(0, 10) }),
		make("UIStroke", { Color = PALETTE.white, Thickness = 2 }),
	})
	instance.Activated:Connect(function()
		if onClick then
			onClick()
		end
	end)
	return instance
end

local function towerArt(tower, size)
	local holder = make("Frame", {
		Name = "Art",
		Size = UDim2.fromOffset(size, size),
		BackgroundTransparency = 1,
	})
	if Theme and Theme.towerIcon then
		local ok, icon = pcall(Theme.towerIcon, tower, size)
		if ok and icon then
			icon.Parent = holder
			return holder
		end
	end
	local base = make("Frame", {
		Size = UDim2.fromScale(0.6, 0.6),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.62),
		BackgroundColor3 = tower.colors and tower.colors.base or PALETTE.blue,
		BorderSizePixel = 0,
	})
	base.Parent = holder
	local accent = make("Frame", {
		Size = UDim2.fromScale(0.22, 0.22),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.24),
		BackgroundColor3 = tower.colors and tower.colors.accent or PALETTE.gold,
		BorderSizePixel = 0,
	})
	accent.Parent = holder
	return holder
end

local function starRow(count, total, pixel)
	pixel = pixel or 5
	local holder = make("Frame", {
		Name = "Stars",
		Size = UDim2.fromOffset(total * (pixel + 3), pixel),
		BackgroundTransparency = 1,
	})
	for index = 1, total do
		local pip = make("Frame", {
			Size = UDim2.fromOffset(pixel, pixel),
			Position = UDim2.fromOffset((index - 1) * (pixel + 3), 0),
			BackgroundColor3 = index <= count and PALETTE.gold or PALETTE.panel,
			BorderSizePixel = 0,
		})
		pip.Parent = holder
	end
	return holder
end

--------------------------------------------------------------------------------
-- Panel state
--------------------------------------------------------------------------------

local Loadout = {}

local gui = nil
local root = nil
local slotsFrame = nil
local listFrame = nil
local hintLabel = nil
local saveButton = nil
local open = false
local selectedIndex = 1
local draft = {}
local connections = {}

local function slotCount()
	local state = State.get() or {}
	local slots = tonumber(state.loadoutSlots) or #(state.loadout or {}) or 5
	return math.max(5, math.min(slots, Config.Monetization.MaxLoadoutSlots))
end

local function owned(towerId)
	local state = State.get() or {}
	local inventory = state.inventory or {}
	return inventory[towerId] ~= nil
end

local function inventoryEntry(towerId)
	local state = State.get() or {}
	local inventory = state.inventory or {}
	return inventory[towerId]
end

local function resetDraft()
	draft = {}
	local state = State.get() or {}
	local source = state.loadout or {}
	for index = 1, slotCount() do
		local towerId = source[index]
		draft[index] = (type(towerId) == "string" and towerId ~= "" and owned(towerId)) and towerId or ""
	end
	selectedIndex = 1
end

local function equippedElsewhere(towerId, exceptIndex)
	for index = 1, slotCount() do
		if index ~= exceptIndex and draft[index] == towerId then
			return index
		end
	end
	return nil
end

--------------------------------------------------------------------------------
-- Rendering
--------------------------------------------------------------------------------

local function updateHint()
	if not hintLabel then
		return
	end
	if selectedIndex and draft[selectedIndex] and draft[selectedIndex] ~= "" then
		hintLabel.Text = string.format("Slot %d · tap it again to clear, or pick another tower.", selectedIndex)
	else
		hintLabel.Text = string.format("Slot %d selected · tap a tower to equip.", selectedIndex)
	end
end

local function updateSaveButton()
	if not saveButton then
		return
	end
	local count = 0
	for index = 1, slotCount() do
		if draft[index] and draft[index] ~= "" then
			count += 1
		end
	end
	saveButton.Text = string.format("SAVE LOADOUT (%d)", count)
	saveButton.BackgroundColor3 = count > 0 and PALETTE.gold or PALETTE.panel
	saveButton.TextColor3 = count > 0 and PALETTE.ink or PALETTE.white
end

local function renderSlots()
	if not slotsFrame then
		return
	end
	slotsFrame:ClearAllChildren()
	make("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}).Parent = slotsFrame

	for index = 1, slotCount() do
		local towerId = draft[index] or ""
		local tower = towerId ~= "" and Towers.byId[towerId] or nil
		local isSelected = index == selectedIndex
		local rarity = tower and Rarities.get(tower.rarity) or nil

		local slot = button({
			name = "Slot" .. index,
			text = "",
			-- Scale width so all 5 or 6 slots fit on a phone screen.
			size = UDim2.new(0.158, 0, 0, 84),
			color = isSelected and Color3.fromRGB(38, 34, 22) or PALETTE.panel,
			strokeColor = isSelected and PALETTE.gold or PALETTE.goldDark,
		}, function()
			if selectedIndex == index and draft[index] and draft[index] ~= "" then
				draft[index] = ""
				renderSlots()
				updateHint()
				updateSaveButton()
			else
				selectedIndex = index
				renderSlots()
				updateHint()
			end
		end)
		slot.LayoutOrder = index
		slot.Parent = slotsFrame
		stroke(slot, isSelected and PALETTE.gold or (rarity and rarity.color or PALETTE.goldDark), isSelected and 2.5 or 1.5, 0.1)

		label({
			Text = tostring(index),
			Size = UDim2.fromOffset(14, 14),
			Position = UDim2.fromOffset(4, 3),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = PALETTE.white,
			TextTransparency = 0.5,
			TextSize = 10,
			Parent = slot,
		})

		if tower then
			local art = towerArt(tower, 38)
			art.AnchorPoint = Vector2.new(0.5, 0)
			art.Position = UDim2.new(0.5, 0, 0, 14)
			art.Parent = slot

			label({
				Text = tower.name,
				Size = UDim2.new(1, -6, 0, 14),
				Position = UDim2.new(0, 3, 1, -32),
				TextColor3 = PALETTE.white,
				TextSize = 9,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Parent = slot,
			})

			label({
				Text = string.format("%d", tower.cost),
				Size = UDim2.new(1, -6, 0, 14),
				Position = UDim2.new(0, 3, 1, -18),
				TextColor3 = PALETTE.gold,
				TextSize = 10,
				Parent = slot,
			})

			local entry = inventoryEntry(towerId)
			local stars = starRow(entry and entry.stars or 0, Config.Economy.MaxStars, 4)
			stars.Position = UDim2.new(0, 4, 1, -44)
			stars.Parent = slot
		else
			label({
				Text = "+",
				Size = UDim2.fromScale(1, 1),
				TextColor3 = PALETTE.gold,
				TextTransparency = 0.3,
				TextSize = 34,
				Parent = slot,
			})
		end
	end
end

local function equip(towerId)
	if not owned(towerId) then
		return
	end
	local otherIndex = equippedElsewhere(towerId, selectedIndex)
	if otherIndex then
		draft[otherIndex] = ""
	end
	draft[selectedIndex] = towerId
	renderSlots()
	updateHint()
	updateSaveButton()
end

local function renderList()
	if not listFrame then
		return
	end
	listFrame:ClearAllChildren()
	make("UIGridLayout", {
		CellSize = UDim2.fromOffset(0, 52),
		CellPadding = UDim2.fromOffset(6, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		FillDirectionMaxCells = 2,
	}).Parent = listFrame

	local ownedTowers = {}
	for _, tower in ipairs(Towers.list) do
		if owned(tower.id) then
			table.insert(ownedTowers, tower)
		end
	end
	table.sort(ownedTowers, function(a, b)
		local orderA = Rarities.orderOf(a.rarity)
		local orderB = Rarities.orderOf(b.rarity)
		if orderA == orderB then
			return a.name < b.name
		end
		return orderA > orderB
	end)

	if #ownedTowers == 0 then
		label({
			Text = "No towers yet. Roll on the ROLL screen to get your first one!",
			Size = UDim2.fromOffset(0, 60),
			TextColor3 = PALETTE.white,
			TextTransparency = 0.35,
			TextSize = 12,
			TextWrapped = true,
			LayoutOrder = 1,
			Parent = listFrame,
		})
		return
	end

	for index, tower in ipairs(ownedTowers) do
		local rarity = Rarities.get(tower.rarity)
		local entry = inventoryEntry(tower.id)
		local isEquipped = equippedElsewhere(tower.id, -1) ~= nil

		local row = button({
			name = tower.id,
			text = "",
			size = UDim2.fromOffset(0, 52),
			color = isEquipped and Color3.fromRGB(30, 40, 28) or PALETTE.panel,
			strokeColor = rarity.color,
		}, function()
			equip(tower.id)
		end)
		row.LayoutOrder = index
		row.Parent = listFrame

		local art = towerArt(tower, 36)
		art.AnchorPoint = Vector2.new(0, 0.5)
		art.Position = UDim2.new(0, 6, 0.5, 0)
		art.Parent = row

		label({
			Text = tower.name,
			Size = UDim2.new(1, -110, 0, 16),
			Position = UDim2.fromOffset(50, 8),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = PALETTE.white,
			TextSize = 12,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Parent = row,
		})

		label({
			Text = string.upper(tower.rarity),
			Size = UDim2.new(1, -110, 0, 12),
			Position = UDim2.fromOffset(50, 24),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = rarity.color,
			TextSize = 9,
			Parent = row,
		})

		local stars = starRow(entry and entry.stars or 0, Config.Economy.MaxStars, 4)
		stars.Position = UDim2.fromOffset(50, 39)
		stars.Parent = row

		label({
			Text = string.format("%d", tower.cost),
			Size = UDim2.fromOffset(52, 18),
			Position = UDim2.new(1, -56, 0.5, 0),
			AnchorPoint = Vector2.new(0, 0.5),
			TextXAlignment = Enum.TextXAlignment.Right,
			TextColor3 = PALETTE.gold,
			TextSize = 13,
			Parent = row,
		})
	end
end

local function save()
	local count = 0
	local slots = {}
	for index = 1, slotCount() do
		local towerId = draft[index] or ""
		if towerId ~= "" and owned(towerId) then
			slots[index] = towerId
			count += 1
		else
			slots[index] = ""
		end
	end
	if count == 0 then
		Notify.show("Equip at least one tower before saving.", "bad")
		updateHint()
		return
	end
	Net.fire(Config.Remotes.SetLoadout, slots)
	Notify.show("Loadout saved.", "good")
	Loadout.close()
end

--------------------------------------------------------------------------------
-- GUI
--------------------------------------------------------------------------------

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "PRTD_Loadout"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 13
	gui.Parent = player:WaitForChild("PlayerGui")

	root = make("Frame", {
		Name = "Root",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = PALETTE.ink,
		BackgroundTransparency = 0.45,
		BorderSizePixel = 0,
		Visible = false,
	})
	root.Parent = gui

	local panel = make("Frame", {
		Name = "Panel",
		Size = UDim2.fromScale(0.95, 0.9),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = PALETTE.ink,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	}, {
		make("UISizeConstraint", { MaxSize = Vector2.new(860, 700), MinSize = Vector2.new(300, 380) }),
	})
	corner(panel, 14)
	stroke(panel, PALETTE.gold, 2, 0)
	panel.Parent = root

	label({
		Text = "LOADOUT",
		Size = UDim2.new(0.6, 0, 0, 34),
		Position = UDim2.fromOffset(14, 10),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.gold,
		TextSize = 22,
		Parent = panel,
	})

	local closeButton = button({
		name = "Close",
		text = "X",
		size = UDim2.fromOffset(40, 34),
		position = UDim2.new(1, -10, 0, 10),
		anchorPoint = Vector2.new(1, 0),
		color = PALETTE.panel,
		textColor = PALETTE.white,
		textSize = 18,
	}, function()
		Loadout.close()
	end)
	closeButton.Parent = panel

	slotsFrame = make("Frame", {
		Name = "Slots",
		Size = UDim2.new(1, -24, 0, 100),
		Position = UDim2.fromOffset(12, 50),
		BackgroundColor3 = PALETTE.panel,
		BackgroundTransparency = 0.6,
		BorderSizePixel = 0,
	})
	corner(slotsFrame, 10)
	slotsFrame.Parent = panel

	hintLabel = label({
		Text = "",
		Size = UDim2.new(1, -24, 0, 24),
		Position = UDim2.fromOffset(12, 156),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.white,
		TextTransparency = 0.35,
		TextSize = 11,
		Parent = panel,
	})

	label({
		Text = "OWNED TOWERS",
		Size = UDim2.fromOffset(200, 18),
		Position = UDim2.fromOffset(14, 184),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.gold,
		TextSize = 11,
		Parent = panel,
	})

	listFrame = make("ScrollingFrame", {
		Name = "TowerList",
		Size = UDim2.new(1, -24, 1, -276),
		Position = UDim2.fromOffset(12, 204),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = PALETTE.gold,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.fromOffset(0, 0),
	})
	listFrame.Parent = panel

	saveButton = button({
		name = "Save",
		text = "SAVE LOADOUT",
		size = UDim2.new(1, -24, 0, 48),
		position = UDim2.new(0, 12, 1, -60),
		color = PALETTE.gold,
		textColor = PALETTE.ink,
		textSize = 16,
	}, function()
		save()
	end)
	saveButton.Parent = panel

	root.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			local position = input.Position
			local panelPosition = panel.AbsolutePosition
			local panelSize = panel.AbsoluteSize
			if position.X < panelPosition.X or position.X > panelPosition.X + panelSize.X
				or position.Y < panelPosition.Y or position.Y > panelPosition.Y + panelSize.Y then
				Loadout.close()
			end
		end
	end)
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

function Loadout.open()
	if not gui then
		return
	end
	resetDraft()
	open = true
	root.Visible = true
	renderSlots()
	renderList()
	updateHint()
	updateSaveButton()
	if Screens and Screens.open then
		Screens.open("loadout")
	end
end

function Loadout.close()
	open = false
	if root then
		root.Visible = false
	end
	if Screens and Screens.current and Screens.current() == "loadout" then
		Screens.close()
	end
end

function Loadout.toggle()
	if open then
		Loadout.close()
	else
		Loadout.open()
	end
end

Loadout.isOpen = function()
	return open
end

function Loadout.start()
	buildGui()
	table.insert(connections, State.on(function()
		if open then
			-- Keep the slot count in sync with a pass bought mid-session.
			for index = 1, slotCount() do
				if draft[index] == nil then
					draft[index] = ""
				end
			end
			renderSlots()
			updateSaveButton()
		end
	end))
	table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.Escape or input.KeyCode == Enum.KeyCode.ButtonB then
			if open then
				Loadout.close()
			end
		end
	end))
	if Screens and Screens.register then
		Screens.register("loadout", { open = Loadout.open, close = Loadout.close })
	end
end

return Loadout
