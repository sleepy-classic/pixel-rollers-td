--[[
	TowerPanel (LocalScript module, client)
	--------------------------------------------------------------------------
	The inspector for one placed tower.

	- Opens when the player taps a tower model (tag "TDTower", attribute `Uid`).
	- Can also be opened by the HUD through `TowerPanel.openFor(uid)`.
	- Shows level, stars, shiny variant, damage, range, fire rate, kills and the
	  tower's ability, plus the next three upgrades with costs.
	- Sends only intents: Upgrade(uid), Sell(uid), Targeting(uid, mode).
	  Every price and stat is re-checked on the server.

	Stats shown here mirror the server formula: three upgrade steps from the
	tower table, then the star bonus and the shiny bonus from Config.Economy.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

-- The shared modules live in ReplicatedStorage, never next to the UI folder.
local package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not package then
	error("[PixelRollersTD] Ui.TowerPanel: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(package:WaitForChild("Config"))
local Towers = require(package:WaitForChild("Towers"))
local Util = require(package:WaitForChild("Util"))
local Rarities = require(package:WaitForChild("Rarities"))
local Net = require(package:WaitForChild("Net"))
local Theme = require(script.Parent:WaitForChild("Theme"))
local State = require(script.Parent:WaitForChild("State"))
local Notify = require(script.Parent:WaitForChild("Notify"))
local Screens = require(script.Parent:WaitForChild("Screens"))
local Placement = require(script.Parent:WaitForChild("Placement"))

local player = Players.LocalPlayer
local PALETTE = Config.Palette

--------------------------------------------------------------------------------
-- Theme-safe helpers. Only Theme.make is required; everything else is built
-- here so this panel cannot break if the shared theme changes shape.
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

-- Every button is created here: big hit target, Arcade font, hover/press
-- feedback, and a visible gamepad selection box.
local function button(props, onClick)
	local instance = make("TextButton", {
		Name = props.name or "Button",
		Text = props.text or "",
		Size = props.size or UDim2.fromOffset(140, 44),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchorPoint or Vector2.new(0, 0),
		BackgroundColor3 = props.color or PALETTE.gold,
		BackgroundTransparency = props.transparency or 0,
		TextColor3 = props.textColor or PALETTE.ink,
		TextSize = props.textSize or 16,
		Font = Enum.Font.Arcade,
		BorderSizePixel = 0,
		AutoButtonColor = true,
		TextWrapped = props.wrapped == true,
		Visible = props.visible ~= false,
	})
	corner(instance, props.radius or 8)
	stroke(instance, props.strokeColor or PALETTE.goldDark, props.strokeThickness or 1.5, 0.25)

	local selection = make("Frame", {
		Name = "Selection",
		Size = UDim2.fromScale(1.06, 1.12),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundTransparency = 1,
	}, {
		make("UICorner", { CornerRadius = UDim.new(0, 10) }),
		make("UIStroke", { Color = PALETTE.white, Thickness = 2 }),
	})
	instance.SelectionImageObject = selection

	instance.Activated:Connect(function()
		if onClick then
			onClick()
		end
	end)
	return instance
end

local function pixelIcon(tower, size)
	local frame = make("Frame", {
		Name = "Icon",
		Size = UDim2.fromOffset(size, size),
		BackgroundColor3 = PALETTE.ink,
		BackgroundTransparency = 0.2,
		BorderSizePixel = 0,
	})
	corner(frame, 6)
	stroke(frame, Rarities.get(tower.rarity).color, 1.5, 0.1)

	if Theme and Theme.towerIcon then
		local ok, icon = pcall(Theme.towerIcon, tower, size)
		if ok and icon then
			icon.Parent = frame
			return frame
		end
	end

	-- Fallback pixel mark: the tower's base colour block with an accent pixel.
	local base = make("Frame", {
		Size = UDim2.fromScale(0.56, 0.56),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = tower.colors and tower.colors.base or PALETTE.blue,
		BorderSizePixel = 0,
	})
	base.Parent = frame
	local accent = make("Frame", {
		Size = UDim2.fromScale(0.22, 0.22),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.28),
		BackgroundColor3 = tower.colors and tower.colors.accent or PALETTE.gold,
		BorderSizePixel = 0,
	})
	accent.Parent = frame
	return frame
end

--------------------------------------------------------------------------------
-- Stat math (display only, server recalculates everything)
--------------------------------------------------------------------------------

local function statsFor(tower, level, stars, shiny)
	local damage = tower.damage
	local range = tower.range
	local fireRate = tower.fireRate
	local spent = tower.cost

	for index = 1, math.min((level or 1) - 1, #tower.upgrades) do
		local upgrade = tower.upgrades[index]
		damage = upgrade.damage or damage
		range = upgrade.range or range
		fireRate = upgrade.fireRate or fireRate
		spent = spent + (upgrade.cost or 0)
	end

	local starBonus = (stars or 0) * Config.Economy.StarStatBonus
	if shiny then
		starBonus = starBonus + Config.Economy.ShinyStatBonus
	end

	return {
		damage = damage * (1 + starBonus),
		range = range * (1 + starBonus * 0.35),
		fireRate = fireRate,
		spent = spent,
		dps = damage * (1 + starBonus) * fireRate,
	}
end

local function starPips(count, total)
	local holder = make("Frame", {
		Name = "Stars",
		Size = UDim2.fromOffset(total * 12, 10),
		BackgroundTransparency = 1,
	})
	for index = 1, total do
		local pip = make("Frame", {
			Size = UDim2.fromOffset(8, 8),
			Position = UDim2.fromOffset((index - 1) * 12, 1),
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

local TowerPanel = {}

local gui = nil
local root = nil
local content = nil
local open = false
local currentUid = nil
local connections = {}

-- MapService names each board folder "Map_<mapId>_<userId>"; use that (or an
-- Owner attribute, when present) to ignore other players' boards.
local function isMyCell(cell)
	if not cell or not cell:IsA("BasePart") then
		return false
	end
	if not CollectionService:HasTag(cell, "TDBuildCell") then
		return false
	end
	local owner = cell:GetAttribute("Owner")
	if owner ~= nil then
		return owner == player.UserId
	end
	local suffix = "_" .. tostring(player.UserId)
	local node = cell.Parent
	while node do
		if node:IsA("Folder") then
			if string.sub(node.Name, -#suffix) == suffix then
				return true
			end
			if string.match(node.Name, "^Map_") then
				return false
			end
		end
		node = node.Parent
	end
	return true
end

-- Tower models are not client-tagged, so resolve the tapped tower through the
-- build pad under the hit point: pad CellKey -> tower record with that cellKey.
local function uidFromHit(position)
	local state = State.get() or {}
	local match = state.match
	if not match or type(match.towers) ~= "table" then
		return nil
	end

	local bestCell, bestDistance = nil, math.huge
	for _, cell in ipairs(CollectionService:GetTagged("TDBuildCell")) do
		if isMyCell(cell) then
			local distance = (cell.Position - position).Magnitude
			if distance < bestDistance then
				bestCell, bestDistance = cell, distance
			end
		end
	end
	if not bestCell or bestDistance > 9 then
		return nil
	end

	local key = bestCell:GetAttribute("CellKey")
	if not key then
		return nil
	end
	for _, record in ipairs(match.towers) do
		if record.cellKey == key and record.towerId ~= "minion" then
			return record.uid
		end
	end
	return nil
end

local function findTower(uid)
	local state = State.get() or {}
	local match = state.match
	if not match or not match.towers then
		return nil
	end
	for _, record in ipairs(match.towers) do
		if tostring(record.uid) == tostring(uid) then
			return record
		end
	end
	return nil
end

local function close()
	open = false
	currentUid = nil
	if root then
		root.Visible = false
	end
	if Screens and Screens.current and Screens.current() == "tower" then
		Screens.close()
	end
end

local function addStatRow(parent, name, value, order)
	local row = make("Frame", {
		Name = name,
		Size = UDim2.fromOffset(0, 22),
		BackgroundTransparency = 1,
		LayoutOrder = order or 1,
	})
	row.Parent = parent
	label({
		Text = name,
		Size = UDim2.fromScale(0.55, 1),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.white,
		TextTransparency = 0.35,
		TextSize = 14,
		Parent = row,
	})
	label({
		Text = value,
		Size = UDim2.fromScale(0.45, 1),
		Position = UDim2.fromScale(0.55, 0),
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = PALETTE.gold,
		TextSize = 14,
		Parent = row,
	})
	return row
end

local function addTargeting(parent, record, order)
	local holder = make("Frame", {
		Name = "Targeting",
		Size = UDim2.fromOffset(0, 44),
		BackgroundTransparency = 1,
		LayoutOrder = order,
	})
	holder.Parent = parent

	label({
		Text = "TARGETING",
		Size = UDim2.fromScale(1, 0.35),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.white,
		TextTransparency = 0.4,
		TextSize = 12,
		Parent = holder,
	})

	local row = make("Frame", {
		Name = "Modes",
		Size = UDim2.new(1, 0, 0.6, 0),
		Position = UDim2.fromScale(0, 0.4),
		BackgroundTransparency = 1,
	}, {
		make("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	row.Parent = holder

	for index, mode in ipairs(Config.TargetingModes) do
		local active = (record.targeting or "First") == mode
		local modeButton = button({
			name = mode,
			text = mode,
			size = UDim2.fromScale(0.24, 1),
			color = active and PALETTE.gold or PALETTE.panel,
			textColor = active and PALETTE.ink or PALETTE.white,
			textSize = 12,
			strokeColor = active and PALETTE.gold or PALETTE.goldDark,
		}, function()
			Net.fire(Config.Remotes.Targeting, record.uid, mode)
			record.targeting = mode
			TowerPanel.refresh()
		end)
		modeButton.LayoutOrder = index
		modeButton.Parent = row
	end
end

local function addUpgradeRows(parent, tower, record, stats, order)
	label({
		Text = "UPGRADES",
		Size = UDim2.fromOffset(0, 18),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.white,
		TextTransparency = 0.4,
		TextSize = 12,
		LayoutOrder = order,
		Parent = parent,
	})

	local state = State.get() or {}
	local coins = tonumber(state.coins) or 0

	for index = 1, #tower.upgrades do
		local upgrade = tower.upgrades[index]
		local unlocked = (record.level or 1) >= index + 1
		local nextUpgrade = (record.level or 1) == index
		local row = make("Frame", {
			Name = "Upgrade" .. index,
			Size = UDim2.fromOffset(0, 40),
			BackgroundColor3 = PALETTE.panel,
			BackgroundTransparency = unlocked and 0.45 or 0.15,
			BorderSizePixel = 0,
			LayoutOrder = order + index,
		})
		corner(row, 6)
		row.Parent = parent

		local previous = statsFor(tower, index, record.stars, record.shiny)
		local after = statsFor(tower, index + 1, record.stars, record.shiny)
		local description
		if unlocked then
			description = string.format("LV %d  ·  DONE", index + 1)
		else
			description = string.format("LV %d  ·  +%d DMG  +%.1f RNG  ·  %d coins",
				index + 1,
				math.floor(after.damage - previous.damage + 0.5),
				after.range - previous.range,
				upgrade.cost or 0)
		end

		label({
			Text = description,
			Size = UDim2.new(1, -92, 1, 0),
			Position = UDim2.fromOffset(10, 0),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = unlocked and PALETTE.green or PALETTE.white,
			TextSize = 12,
			TextWrapped = true,
			Parent = row,
		})

		if not unlocked then
			local cost = upgrade.cost or 0
			local clickable = nextUpgrade and coins >= cost
			local upgradeButton = button({
				name = "Buy",
				text = nextUpgrade and string.format("%s", Util.formatNumber(cost)) or "LOCKED",
				size = UDim2.fromOffset(78, 32),
				position = UDim2.new(1, -8, 0.5, 0),
				anchorPoint = Vector2.new(1, 0.5),
				color = clickable and PALETTE.gold or PALETTE.panel,
				textColor = clickable and PALETTE.ink or PALETTE.white,
				textSize = 13,
				transparency = clickable and 0 or 0.3,
			}, function()
				if not nextUpgrade then
					Notify.show("Upgrade the earlier levels first.", "bad")
					return
				end
				if coins < cost then
					Notify.show(string.format("Need %d coins.", cost), "bad")
					return
				end
				Net.fire(Config.Remotes.Upgrade, record.uid)
			end)
			upgradeButton.Parent = row
		end
	end
end

function TowerPanel.refresh()
	if not open or not currentUid then
		return
	end
	local record = findTower(currentUid)
	if not record then
		close()
		return
	end
	local tower = Towers.byId[record.towerId]
	if not tower then
		close()
		return
	end

	content:ClearAllChildren()
	local stats = statsFor(tower, record.level, record.stars, record.shiny)
	local rarity = Rarities.get(tower.rarity)

	local layout = make("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	layout.Parent = content

	-- Header: icon, name, rarity, stars, shiny.
	local header = make("Frame", {
		Name = "Header",
		Size = UDim2.fromOffset(0, 64),
		BackgroundTransparency = 1,
		LayoutOrder = 1,
	})
	header.Parent = content

	local icon = pixelIcon(tower, 56)
	icon.Position = UDim2.fromOffset(0, 0)
	icon.Parent = header

	label({
		Text = tower.name,
		Size = UDim2.new(1, -64, 0.42, 0),
		Position = UDim2.fromOffset(64, 0),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.white,
		TextSize = 18,
		Parent = header,
	})
	label({
		Text = string.upper(tower.rarity) .. (record.shiny and "  ·  GOLDEN" or ""),
		Size = UDim2.new(1, -64, 0.26, 0),
		Position = UDim2.fromOffset(64, 26),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = record.shiny and PALETTE.gold or rarity.color,
		TextSize = 12,
		Parent = header,
	})

	local pips = starPips(record.stars or 0, Config.Economy.MaxStars)
	pips.Position = UDim2.fromOffset(64, 46)
	pips.Parent = header

	-- Stat block.
	local statsFrame = make("Frame", {
		Name = "Stats",
		Size = UDim2.fromOffset(0, 124),
		BackgroundColor3 = PALETTE.panel,
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		LayoutOrder = 2,
	})
	corner(statsFrame, 8)
	statsFrame.Parent = content

	local statsLayout = make("UIListLayout", {
		Padding = UDim.new(0, 2),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	statsLayout.Parent = statsFrame
	make("UIPadding", {
		PaddingTop = UDim.new(0, 6),
		PaddingBottom = UDim.new(0, 6),
		PaddingLeft = UDim.new(0, 10),
		PaddingRight = UDim.new(0, 10),
	}).Parent = statsFrame

	addStatRow(statsFrame, "Damage", string.format("%.0f", stats.damage), 1)
	addStatRow(statsFrame, "Range", string.format("%.1f", stats.range), 2)
	addStatRow(statsFrame, "Fire rate", string.format("%.2f/s", stats.fireRate), 3)
	addStatRow(statsFrame, "DPS", string.format("%.0f", stats.dps), 4)
	addStatRow(statsFrame, "Kills", tostring(record.kills or 0), 5)

	label({
		Text = tower.desc or "",
		Size = UDim2.fromOffset(0, 34),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextColor3 = PALETTE.white,
		TextTransparency = 0.2,
		TextSize = 12,
		TextWrapped = true,
		LayoutOrder = 3,
		Parent = content,
	})

	addTargeting(content, record, 4)
	addUpgradeRows(content, tower, record, stats, 10)

	local refund = math.floor(stats.spent * Config.Economy.SellRefund)
	local sellButton = button({
		name = "Sell",
		text = string.format("SELL  +%d", refund),
		size = UDim2.fromOffset(0, 44),
		color = Color3.fromRGB(120, 34, 44),
		textColor = PALETTE.white,
		textSize = 15,
		strokeColor = PALETTE.red,
	}, function()
		Net.fire(Config.Remotes.Sell, record.uid)
		close()
	end)
	sellButton.Size = UDim2.new(1, 0, 0, 44)
	sellButton.LayoutOrder = 20
	sellButton.Parent = content

	-- Make the scroll content tall enough for every child.
	task.defer(function()
		if layout.AbsoluteContentSize and content then
			content.CanvasSize = UDim2.new(0, 0, 0, layout.AbsoluteContentSize.Y + 8)
		end
	end)
end

function TowerPanel.openFor(uid)
	if not gui then
		return
	end
	if Placement and Placement.isActive and Placement.isActive() then
		Placement.cancel()
	end
	currentUid = uid
	open = true
	if root then
		root.Visible = true
	end
	TowerPanel.refresh()
	if Screens and Screens.open then
		Screens.open("tower")
	end
end

TowerPanel.open = function()
	TowerPanel.openFor(currentUid)
end
TowerPanel.close = close
TowerPanel.toggle = function(uid)
	if open and (uid == nil or tostring(uid) == tostring(currentUid)) then
		close()
	elseif uid then
		TowerPanel.openFor(uid)
	end
end

--------------------------------------------------------------------------------
-- GUI construction
--------------------------------------------------------------------------------

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "PRTD_TowerPanel"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 12
	gui.Enabled = true
	gui.Parent = player:WaitForChild("PlayerGui")

	root = make("Frame", {
		Name = "Root",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = PALETTE.ink,
		BackgroundTransparency = 0.55,
		BorderSizePixel = 0,
		Visible = false,
	})
	root.Parent = gui

	local panel = make("Frame", {
		Name = "Panel",
		Size = UDim2.fromScale(0.92, 0.82),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = PALETTE.ink,
		BorderSizePixel = 0,
	}, {
		make("UISizeConstraint", { MaxSize = Vector2.new(520, 640), MinSize = Vector2.new(280, 360) }),
	})
	corner(panel, 12)
	stroke(panel, PALETTE.gold, 2, 0)
	panel.Parent = root

	local titleBar = make("Frame", {
		Name = "TitleBar",
		Size = UDim2.new(1, 0, 0, 46),
		BackgroundTransparency = 1,
	})
	titleBar.Parent = panel

	label({
		Text = "TOWER",
		Size = UDim2.new(1, -70, 1, 0),
		Position = UDim2.fromOffset(14, 0),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.gold,
		TextSize = 20,
		Parent = titleBar,
	})

	local closeButton = button({
		name = "Close",
		text = "X",
		size = UDim2.fromOffset(40, 34),
		position = UDim2.new(1, -8, 0.5, 0),
		anchorPoint = Vector2.new(1, 0.5),
		color = PALETTE.panel,
		textColor = PALETTE.white,
		textSize = 18,
	}, function()
		close()
	end)
	closeButton.Parent = titleBar

	local scroller = make("ScrollingFrame", {
		Name = "Content",
		Size = UDim2.new(1, -24, 1, -62),
		Position = UDim2.fromOffset(12, 54),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = PALETTE.gold,
		CanvasSize = UDim2.fromOffset(0, 0),
		ScrollingDirection = Enum.ScrollingDirection.Y,
	})
	scroller.Parent = panel
	content = scroller

	-- Tap the dim backdrop to close (never on the panel itself).
	root.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			local position = input.Position
			local panelPosition = panel.AbsolutePosition
			local panelSize = panel.AbsoluteSize
			if position.X < panelPosition.X or position.X > panelPosition.X + panelSize.X
				or position.Y < panelPosition.Y or position.Y > panelPosition.Y + panelSize.Y then
				close()
			end
		end
	end)
end

function TowerPanel.start()
	buildGui()

	table.insert(connections, State.on(function()
		if open then
			TowerPanel.refresh()
		end
	end))

	table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.Escape or input.KeyCode == Enum.KeyCode.ButtonB then
			if open then
				close()
			end
			return
		end
		-- Tap a world tower to inspect it.
		if input.UserInputType ~= Enum.UserInputType.MouseButton1
			and input.UserInputType ~= Enum.UserInputType.Touch
			and input.KeyCode ~= Enum.KeyCode.ButtonA then
			return
		end
		if Placement and Placement.isActive and Placement.isActive() then
			return
		end
		-- Another screen is open: its backdrop handles the tap, not the world.
		if Screens and Screens.current and Screens.current() ~= nil then
			return
		end
		local camera = Workspace.CurrentCamera
		if not camera then
			return
		end
		local ray = camera:ViewportPointToRay(input.Position.X, input.Position.Y)
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		local exclude = {}
		if player.Character then
			table.insert(exclude, player.Character)
		end
		params.FilterDescendantsInstances = exclude
		local result = Workspace:Raycast(ray.Origin, ray.Direction * 3000, params)
		if not result then
			return
		end
		local node = result.Instance
		while node and node ~= Workspace do
			if CollectionService:HasTag(node, "TDTower") then
				local uid = node:GetAttribute("Uid")
				if uid ~= nil then
					TowerPanel.openFor(uid)
					return
				end
			end
			node = node.Parent
		end

		local uid = uidFromHit(result.Position)
		if uid ~= nil then
			TowerPanel.openFor(uid)
		end
	end))

	if Screens and Screens.register then
		Screens.register("tower", { open = TowerPanel.open, close = close })
	end
end

return TowerPanel
