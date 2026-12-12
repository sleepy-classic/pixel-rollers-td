--[[
	Collection (LocalScript module, client)
	--------------------------------------------------------------------------
	The index book: every tower in the game, owned or not.

	- Owned towers show in full colour with star pips and a GOLDEN badge.
	- Unowned towers are greyed out and hide their stats behind "???".
	- Filter chips (All + one per rarity) and an "Owned only" toggle narrow the
	  grid; a counter shows how complete the index is.
	- Selecting a card opens a detail sheet with the tower's stats, ability text
	  and its three upgrades.

	Everything is drawn from the shared Towers table and the profile snapshot,
	so the book always matches what the server can actually give out.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")

-- The shared modules live in ReplicatedStorage, never next to the UI folder.
local package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not package then
	error("[PixelRollersTD] Ui.Collection: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(package:WaitForChild("Config"))
local Towers = require(package:WaitForChild("Towers"))
local Rarities = require(package:WaitForChild("Rarities"))
local Theme = require(script.Parent:WaitForChild("Theme"))
local State = require(script.Parent:WaitForChild("State"))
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
		Size = props.size or UDim2.fromOffset(100, 40),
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
	stroke(instance, props.strokeColor or PALETTE.goldDark, 1.5, 0.35)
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

-- Small pixel star pips (the Arcade font has no star glyph, so these are frames).
local function starRow(count, total, pixel)
	pixel = pixel or 6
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

local Collection = {}

local gui = nil
local root = nil
local grid = nil
local gridLayout = nil
local counterLabel = nil
local detailSheet = nil
local detailContent = nil
local open = false
local activeFilter = "All"
local ownedOnly = false
local connections = {}
local filterButtons = {}

local function isOwned(towerId)
	local state = State.get() or {}
	local inventory = state.inventory or {}
	return inventory[towerId] ~= nil
end

local function ownedEntry(towerId)
	local state = State.get() or {}
	local inventory = state.inventory or {}
	return inventory[towerId]
end

local function matchesFilter(tower)
	if activeFilter ~= "All" and tower.rarity ~= activeFilter then
		return false
	end
	if ownedOnly and not isOwned(tower.id) then
		return false
	end
	return true
end

--------------------------------------------------------------------------------
-- Detail sheet
--------------------------------------------------------------------------------

local function closeDetail()
	if detailSheet then
		detailSheet.Visible = false
	end
end

local function addDetailRow(parent, name, value, order)
	local row = make("Frame", {
		Name = name,
		Size = UDim2.fromOffset(0, 20),
		BackgroundTransparency = 1,
		LayoutOrder = order,
	})
	row.Parent = parent
	label({
		Text = name,
		Size = UDim2.fromScale(0.6, 1),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.white,
		TextTransparency = 0.4,
		TextSize = 12,
		Parent = row,
	})
	label({
		Text = value,
		Size = UDim2.fromScale(0.4, 1),
		Position = UDim2.fromScale(0.6, 0),
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = PALETTE.gold,
		TextSize = 12,
		Parent = row,
	})
end

local function fillDetail(tower)
	if not detailContent then
		return
	end
	detailContent:ClearAllChildren()
	local owned = isOwned(tower.id)
	local entry = ownedEntry(tower.id)
	local rarity = Rarities.get(tower.rarity)

	make("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}).Parent = detailContent

	local header = make("Frame", {
		Name = "Header",
		Size = UDim2.fromOffset(0, 56),
		BackgroundTransparency = 1,
		LayoutOrder = 1,
	})
	header.Parent = detailContent

	local art = towerArt(tower, 48)
	art.Position = UDim2.fromOffset(0, 0)
	art.Parent = header

	label({
		Text = owned and tower.name or "???",
		Size = UDim2.new(1, -60, 0.5, 0),
		Position = UDim2.fromOffset(56, 0),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.white,
		TextSize = 16,
		Parent = header,
	})
	label({
		Text = string.upper(tower.rarity) .. (entry and entry.shiny and "  ·  GOLDEN" or ""),
		Size = UDim2.new(1, -60, 0.34, 0),
		Position = UDim2.fromOffset(56, 22),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = entry and entry.shiny and PALETTE.gold or rarity.color,
		TextSize = 11,
		Parent = header,
	})

	if entry then
		local stars = starRow(entry.stars or 0, Config.Economy.MaxStars, 7)
		stars.Position = UDim2.fromOffset(56, 40)
		stars.Parent = header
	end

	label({
		Text = owned and (tower.desc or "") or "Roll this tower to reveal its stats.",
		Size = UDim2.fromOffset(0, 30),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextColor3 = PALETTE.white,
		TextTransparency = 0.2,
		TextSize = 11,
		TextWrapped = true,
		LayoutOrder = 2,
		Parent = detailContent,
	})

	if owned then
		local stats = make("Frame", {
			Name = "Stats",
			Size = UDim2.fromOffset(0, 96),
			BackgroundColor3 = PALETTE.panel,
			BackgroundTransparency = 0.3,
			BorderSizePixel = 0,
			LayoutOrder = 3,
		})
		corner(stats, 6)
		stats.Parent = detailContent
		make("UIListLayout", { Padding = UDim.new(0, 0) }).Parent = stats
		make("UIPadding", {
			PaddingTop = UDim.new(0, 6),
			PaddingLeft = UDim.new(0, 8),
			PaddingRight = UDim.new(0, 8),
		}).Parent = stats
		addDetailRow(stats, "Damage", string.format("%.0f", tower.damage), 1)
		addDetailRow(stats, "Range", string.format("%.1f", tower.range), 2)
		addDetailRow(stats, "Fire rate", string.format("%.2f/s", tower.fireRate), 3)
		addDetailRow(stats, "Cost", string.format("%d coins", tower.cost), 4)

		label({
			Text = "UPGRADES",
			Size = UDim2.fromOffset(0, 16),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = PALETTE.gold,
			TextSize = 10,
			LayoutOrder = 4,
			Parent = detailContent,
		})
		for index, upgrade in ipairs(tower.upgrades) do
			label({
				Text = string.format("LV %d  ·  %d DMG  ·  %.1f RNG  ·  %d coins",
					index + 1,
					upgrade.damage or tower.damage,
					upgrade.range or tower.range,
					upgrade.cost or 0),
				Size = UDim2.fromOffset(0, 18),
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = PALETTE.white,
				TextTransparency = 0.25,
				TextSize = 10,
				LayoutOrder = 4 + index,
				Parent = detailContent,
			})
		end
	else
		label({
			Text = "ABILITY  ·  " .. string.upper((string.gsub(tower.ability or "none", "(%u)", " %1"))),
			Size = UDim2.fromOffset(0, 18),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = PALETTE.white,
			TextTransparency = 0.5,
			TextSize = 10,
			LayoutOrder = 3,
			Parent = detailContent,
		})
	end
end

local function openDetail(towerId)
	local tower = Towers.byId[towerId]
	if not tower or not detailSheet then
		return
	end
	fillDetail(tower)
	detailSheet.Visible = true
	-- Slide up from just off the bottom edge into its resting place.
	detailSheet.Position = UDim2.new(0, 0, 1, -208)
	TweenService:Create(detailSheet, TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Position = UDim2.new(0, 0, 1, -250),
	}):Play()
end

--------------------------------------------------------------------------------
-- Grid
--------------------------------------------------------------------------------

local function buildCard(tower)
	local owned = isOwned(tower.id)
	local entry = ownedEntry(tower.id)
	local rarity = Rarities.get(tower.rarity)

	local card = button({
		name = tower.id,
		text = "",
		size = UDim2.fromOffset(140, 178),
		color = PALETTE.panel,
		strokeColor = owned and rarity.color or PALETTE.goldDark,
	}, function()
		openDetail(tower.id)
	end)
	stroke(card, owned and rarity.color or PALETTE.goldDark, 2, owned and 0 or 0.4)

	local art = towerArt(tower, 64)
	art.AnchorPoint = Vector2.new(0.5, 0)
	art.Position = UDim2.new(0.5, 0, 0, 12)
	art.Parent = card

	if not owned then
		-- Silhouette: a dark plate over the art, plus a "?" tag.
		for _, piece in ipairs(art:GetDescendants()) do
			if piece:IsA("Frame") then
				piece.BackgroundColor3 = Color3.fromRGB(48, 52, 66)
			elseif piece:IsA("ImageLabel") or piece:IsA("ImageButton") then
				piece.ImageColor3 = Color3.fromRGB(48, 52, 66)
			end
		end
		local tag = label({
			Text = "?",
			Size = UDim2.fromOffset(28, 28),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.3),
			BackgroundColor3 = PALETTE.ink,
			BackgroundTransparency = 0,
			TextColor3 = PALETTE.gold,
			TextSize = 20,
			Parent = card,
		})
		corner(tag, 6)
	end

	label({
		Text = owned and tower.name or "???",
		Size = UDim2.new(1, -10, 0, 18),
		Position = UDim2.new(0, 5, 1, -56),
		TextColor3 = owned and PALETTE.white or PALETTE.white,
		TextTransparency = owned and 0 or 0.5,
		TextSize = 12,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = card,
	})

	label({
		Text = string.upper(tower.rarity),
		Size = UDim2.new(1, -10, 0, 14),
		Position = UDim2.new(0, 5, 1, -38),
		TextColor3 = owned and rarity.color or PALETTE.white,
		TextTransparency = owned and 0 or 0.6,
		TextSize = 10,
		Parent = card,
	})

	local stars = starRow(entry and entry.stars or 0, Config.Economy.MaxStars, 5)
	stars.Position = UDim2.new(0, 5, 1, -18)
	stars.Parent = card

	if entry and entry.shiny then
		local shiny = make("Frame", {
			Size = UDim2.fromOffset(48, 16),
			Position = UDim2.new(1, -4, 0, 4),
			AnchorPoint = Vector2.new(1, 0),
			BackgroundColor3 = PALETTE.gold,
			BorderSizePixel = 0,
		})
		corner(shiny, 4)
		shiny.Parent = card
		label({
			Text = "GOLDEN",
			Size = UDim2.fromScale(1, 1),
			TextColor3 = PALETTE.ink,
			TextSize = 9,
			Parent = shiny,
		})
	end

	return card
end

local function renderGrid()
	if not grid then
		return
	end
	for _, child in ipairs(grid:GetChildren()) do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end

	local shown = 0
	local total = 0
	local ownedCount = 0
	for _, tower in ipairs(Towers.list) do
		total += 1
		if isOwned(tower.id) then
			ownedCount += 1
		end
		if matchesFilter(tower) then
			local card = buildCard(tower)
			card.LayoutOrder = shown
			card.Parent = grid
			shown += 1
		end
	end

	if counterLabel then
		counterLabel.Text = string.format("%d/%d owned  ·  %d shown", ownedCount, total, shown)
	end
	if shown == 0 then
		label({
			Text = "No towers match this filter.",
			Size = UDim2.fromOffset(0, 40),
			TextColor3 = PALETTE.white,
			TextTransparency = 0.4,
			TextSize = 13,
			LayoutOrder = 1,
			Parent = grid,
		})
	end
end

local function refreshFilterButtons()
	for name, filterButton in pairs(filterButtons) do
		local isActive = (name == activeFilter)
		filterButton.BackgroundColor3 = isActive and PALETTE.gold or PALETTE.panel
		filterButton.TextColor3 = isActive and PALETTE.ink or PALETTE.white
	end
end

local function buildFilters(parent)
	local holder = make("Frame", {
		Name = "Filters",
		Size = UDim2.new(1, 0, 0, 40),
		BackgroundTransparency = 1,
		Parent = parent,
	}, {
		make("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 5),
			SortOrder = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Wraps = true,
		}),
	})

	local names = { "All" }
	for _, name in ipairs(Rarities.Order) do
		table.insert(names, name)
	end

	for index, name in ipairs(names) do
		local chip = button({
			name = name,
			text = name,
			size = UDim2.fromOffset(74, 32),
			textSize = 11,
		}, function()
			activeFilter = name
			refreshFilterButtons()
			renderGrid()
		end)
		chip.LayoutOrder = index
		chip.Parent = holder
		filterButtons[name] = chip
	end

	local ownedChip
	ownedChip = button({
		name = "OwnedOnly",
		text = "OWNED",
		size = UDim2.fromOffset(74, 32),
		textSize = 11,
		color = PALETTE.panel,
	}, function()
		ownedOnly = not ownedOnly
		ownedChip.BackgroundColor3 = ownedOnly and PALETTE.green or PALETTE.panel
		ownedChip.TextColor3 = ownedOnly and PALETTE.ink or PALETTE.white
		renderGrid()
	end)
	ownedChip.LayoutOrder = 20
	ownedChip.Parent = holder
	filterButtons.owned = ownedChip

	refreshFilterButtons()
	return holder
end

--------------------------------------------------------------------------------
-- GUI
--------------------------------------------------------------------------------

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "PRTD_Collection"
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
		make("UISizeConstraint", { MaxSize = Vector2.new(880, 720), MinSize = Vector2.new(300, 380) }),
	})
	corner(panel, 14)
	stroke(panel, PALETTE.gold, 2, 0)
	panel.Parent = root

	label({
		Text = "COLLECTION",
		Size = UDim2.new(0.6, 0, 0, 36),
		Position = UDim2.fromOffset(14, 10),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.gold,
		TextSize = 22,
		Parent = panel,
	})

	counterLabel = label({
		Text = "",
		Size = UDim2.new(0.5, -56, 0, 36),
		Position = UDim2.new(0.5, 0, 10),
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = PALETTE.white,
		TextTransparency = 0.35,
		TextSize = 12,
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
		Collection.close()
	end)
	closeButton.Parent = panel

	buildFilters(panel).Position = UDim2.fromOffset(12, 50)

	grid = make("ScrollingFrame", {
		Name = "Grid",
		Size = UDim2.new(1, -24, 1, -152),
		Position = UDim2.fromOffset(12, 96),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = PALETTE.gold,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.fromOffset(0, 0),
	})
	grid.Parent = panel
	gridLayout = make("UIGridLayout", {
		CellSize = UDim2.fromOffset(140, 178),
		CellPadding = UDim2.fromOffset(8, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
	})
	gridLayout.Parent = grid

	detailSheet = make("Frame", {
		Name = "Detail",
		Size = UDim2.new(1, 0, 0, 250),
		Position = UDim2.new(0, 0, 1, -250),
		BackgroundColor3 = PALETTE.panel,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 5,
	})
	corner(detailSheet, 12)
	stroke(detailSheet, PALETTE.gold, 2, 0)
	detailSheet.Parent = panel

	detailContent = make("ScrollingFrame", {
		Name = "Content",
		Size = UDim2.new(1, -20, 1, -40),
		Position = UDim2.fromOffset(10, 34),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 3,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.fromOffset(0, 0),
	})
	detailContent.Parent = detailSheet

	label({
		Text = "DETAILS",
		Size = UDim2.fromOffset(120, 20),
		Position = UDim2.fromOffset(12, 8),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.gold,
		TextSize = 12,
		Parent = detailSheet,
	})

	local closeDetailButton = button({
		name = "CloseDetail",
		text = "X",
		size = UDim2.fromOffset(32, 26),
		position = UDim2.new(1, -8, 0, 8),
		anchorPoint = Vector2.new(1, 0),
		color = PALETTE.ink,
		textColor = PALETTE.white,
		textSize = 14,
	}, function()
		closeDetail()
	end)
	closeDetailButton.Parent = detailSheet
	closeDetailButton.ZIndex = 6

	root.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			local position = input.Position
			local panelPosition = panel.AbsolutePosition
			local panelSize = panel.AbsoluteSize
			if position.X < panelPosition.X or position.X > panelPosition.X + panelSize.X
				or position.Y < panelPosition.Y or position.Y > panelPosition.Y + panelSize.Y then
				Collection.close()
			end
		end
	end)
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

function Collection.open()
	if not gui then
		return
	end
	open = true
	root.Visible = true
	renderGrid()
	if Screens and Screens.open then
		Screens.open("collection")
	end
end

function Collection.close()
	open = false
	closeDetail()
	if root then
		root.Visible = false
	end
	if Screens and Screens.current and Screens.current() == "collection" then
		Screens.close()
	end
end

function Collection.toggle()
	if open then
		Collection.close()
	else
		Collection.open()
	end
end

Collection.isOpen = function()
	return open
end

function Collection.start()
	buildGui()
	table.insert(connections, State.on(function()
		if open then
			renderGrid()
		end
	end))
	table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.Escape or input.KeyCode == Enum.KeyCode.ButtonB then
			if open then
				if detailSheet and detailSheet.Visible then
					closeDetail()
				else
					Collection.close()
				end
			end
		end
	end))
	if Screens and Screens.register then
		Screens.register("collection", { open = Collection.open, close = Collection.close })
	end
end

return Collection
