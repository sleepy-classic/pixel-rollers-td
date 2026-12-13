--[[
	TowerPanel (ModuleScript, client)
	--------------------------------------------------------------------------
	The inspector for one placed tower, drawn as a full-height sheet.

	- Opens when the player taps a tower model (tag "TDTower", attribute `Uid`).
	- Can also be opened by the HUD through `TowerPanel.openFor(uid)`.
	- Shows level, stars, golden tag, damage, range, fire rate, kills and the
	  tower's ability, plus the three upgrades with costs.
	- Sends only intents: Upgrade(uid), Sell(uid), Targeting(uid, mode).
	  Every price and stat is re-checked on the server.

	Stats shown here mirror the server formula: three upgrade steps from the
	tower table, then the star bonus and the shiny bonus from Config.Economy.
	Phone rules: pixel font, text >= 18 px, buttons >= 56 px tall.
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

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local Theme = require(UI:WaitForChild("Theme"))
local State = require(UI:WaitForChild("State"))
local Notify = require(UI:WaitForChild("Notify"))
local Screens = require(UI:WaitForChild("Screens"))
local Placement = require(UI:WaitForChild("Placement"))
local Effects = require(UI:WaitForChild("Effects"))

local player = Players.LocalPlayer
local colors = Kit.colors
local PALETTE = Config.Palette

local TowerPanel = {}

local open = false
local currentUid = nil
local body = nil          -- sheet body frame
local closeSheet = nil    -- close function from Sheet.open
local connections = {}

--------------------------------------------------------------------------------
-- Lookups
--------------------------------------------------------------------------------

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

-- Tower models carry a Uid attribute when the server tags them; when they do
-- not, resolve the tapped tower through the build pad under the hit point.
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

--------------------------------------------------------------------------------
-- Stat math (display only, the server recalculates everything)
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

	local bonus = (stars or 0) * Config.Economy.StarStatBonus
	if shiny then
		bonus = bonus + Config.Economy.ShinyStatBonus
	end

	return {
		damage = damage * (1 + bonus),
		range = range * (1 + bonus * 0.35),
		fireRate = fireRate,
		spent = spent,
		dps = damage * (1 + bonus) * fireRate,
	}
end

--------------------------------------------------------------------------------
-- Small pieces
--------------------------------------------------------------------------------

local function starPips(parent, count, total)
	local holder = Kit.make("Frame", {
		Name = "Stars",
		Size = UDim2.fromOffset(total * 16, 16),
		BackgroundTransparency = 1,
	})
	for index = 1, total do
		local pip = Kit.make("Frame", {
			Size = UDim2.fromOffset(12, 12),
			Position = UDim2.fromOffset((index - 1) * 16, 2),
			BackgroundColor3 = index <= count and colors.gold or colors.panelLight,
			BorderSizePixel = 0,
		})
		Kit.corner(pip, 3)
		pip.Parent = holder
	end
	holder.Parent = parent
	return holder
end

local function statRow(parent, name, value, order)
	local row = Kit.make("Frame", {
		Name = name,
		Size = UDim2.new(1, 0, 0, 28),
		BackgroundTransparency = 1,
		LayoutOrder = order,
	})
	Kit.text(row, {
		text = name,
		textSize = Kit.TEXT,
		color = colors.muted,
		size = UDim2.new(0.55, 0, 1, 0),
	})
	Kit.text(row, {
		text = value,
		textSize = Kit.TEXT,
		color = colors.gold,
		size = UDim2.new(0.45, 0, 1, 0),
		position = UDim2.new(0.55, 0, 0, 0),
		align = Enum.TextXAlignment.Right,
	})
	row.Parent = parent
	return row
end

local function upgradeRow(parent, tower, record, stats, index, coins)
	local upgrade = tower.upgrades[index]
	local level = record.level or 1
	local unlocked = level >= index + 1
	local nextUpgrade = level == index
	local cost = upgrade.cost or 0
	local row = Kit.make("Frame", {
		Name = "Upgrade" .. index,
		Size = UDim2.new(1, 0, 0, 72),
		BackgroundColor3 = colors.panelLight,
		BackgroundTransparency = unlocked and 0.45 or 0,
		BorderSizePixel = 0,
		LayoutOrder = 20 + index,
	})
	Kit.corner(row, 10)
	Kit.stroke(row, unlocked and colors.stroke or colors.goldDark, 1.5)

	local before = statsFor(tower, index, record.stars, record.shiny)
	local afterStats = statsFor(tower, index + 1, record.stars, record.shiny)
	local text
	if unlocked then
		text = string.format("LEVEL %d  ·  DONE", index + 1)
	elseif nextUpgrade then
		text = string.format("LEVEL %d\n+%d damage  ·  +%.1f range\n%d coins",
			index + 1,
			math.floor(afterStats.damage - before.damage + 0.5),
			afterStats.range - before.range,
			cost)
	else
		text = string.format("LEVEL %d  ·  %d coins\nunlock the earlier levels first", index + 1, cost)
	end

	Kit.text(row, {
		text = text,
		textSize = Kit.TEXT,
		color = unlocked and colors.green or colors.text,
		size = UDim2.new(1, -150, 1, 0),
		position = UDim2.fromOffset(10, 0),
		wrap = true,
		verticalAlign = Enum.TextYAlignment.Center,
	})

	if not unlocked then
		local clickable = nextUpgrade and coins >= cost
		Kit.button(row, {
			name = "Buy",
			text = clickable and "UPGRADE" or (nextUpgrade and "NEED COINS" or "LOCKED"),
			textSize = Kit.TEXT,
			kind = clickable and "gold" or "dark",
			size = UDim2.fromOffset(132, Kit.TALL),
			position = UDim2.new(1, -8, 0.5, 0),
			anchor = Vector2.new(1, 0.5),
			onClick = function()
				if not nextUpgrade then
					Notify.show("Upgrade the earlier levels first.", "bad")
					return
				end
				if coins < cost then
					Notify.show(string.format("Need %d coins.", cost), "bad")
					return
				end
				Net.fire(Config.Remotes.Upgrade, record.uid)
			end,
		})
	end

	row.Parent = parent
	return row
end

local function targetingRow(parent, record, order)
	local row = Kit.make("Frame", {
		Name = "Targeting",
		Size = UDim2.new(1, 0, 0, 64),
		BackgroundColor3 = colors.panelLight,
		BorderSizePixel = 0,
		LayoutOrder = order,
	})
	Kit.corner(row, 10)

	local mode = record.targeting or "First"
	Kit.text(row, {
		name = "Mode",
		text = "TARGETING: " .. string.upper(mode),
		textSize = Kit.TEXT,
		color = colors.text,
		size = UDim2.new(1, -140, 1, 0),
		position = UDim2.fromOffset(10, 0),
	})

	Kit.button(row, {
		name = "Cycle",
		text = "CHANGE",
		textSize = Kit.TEXT,
		kind = "dark",
		size = UDim2.fromOffset(120, Kit.TALL),
		position = UDim2.new(1, -8, 0.5, 0),
		anchor = Vector2.new(1, 0.5),
		onClick = function(button)
			local modes = Config.TargetingModes
			local nextMode = modes[1]
			for index, entry in ipairs(modes) do
				if entry == mode then
					nextMode = modes[(index % #modes) + 1]
					break
				end
			end
			mode = nextMode
			record.targeting = nextMode
			Net.fire(Config.Remotes.Targeting, record.uid, nextMode)

			local label = row:FindFirstChild("Mode")
			if label then
				label.Text = "TARGETING: " .. string.upper(nextMode)
			end
			if button then
				button.BackgroundTransparency = 0.2
				task.delay(0.15, function()
					if button.Parent then
						button.BackgroundTransparency = 0
					end
				end)
			end
		end,
	})

	row.Parent = parent
	return row
end

--------------------------------------------------------------------------------
-- Render
--------------------------------------------------------------------------------

local function render()
	if not open or not currentUid or not body then
		return
	end
	local record = findTower(currentUid)
	if not record then
		TowerPanel.close()
		return
	end
	local tower = Towers.byId[record.towerId]
	if not tower then
		TowerPanel.close()
		return
	end

	body:ClearAllChildren()
	local state = State.get() or {}
	local coins = tonumber(state.coins) or 0
	local stats = statsFor(tower, record.level, record.stars, record.shiny)
	local rarity = Rarities.get(tower.rarity)

	local scroll = Kit.scroll(body, {
		name = "Content",
		size = UDim2.fromScale(1, 1),
		padding = 4,
		gap = 10,
	})

	-- Header: icon, name, rarity, stars.
	local header = Kit.make("Frame", {
		Name = "Header",
		Size = UDim2.new(1, 0, 0, 76),
		BackgroundColor3 = colors.panelLight,
		BorderSizePixel = 0,
		LayoutOrder = 1,
	})
	Kit.corner(header, 12)
	header.Parent = scroll

	local iconHolder = Kit.make("Frame", {
		Name = "Icon",
		Size = UDim2.fromOffset(64, 64),
		Position = UDim2.fromOffset(6, 6),
		BackgroundColor3 = colors.ink,
		BorderSizePixel = 0,
	})
	Kit.corner(iconHolder, 8)
	Kit.stroke(iconHolder, rarity.color, 2)
	iconHolder.Parent = header

	local iconOk, icon = pcall(function()
		return Theme.towerIcon(tower, 56)
	end)
	if iconOk and icon then
		icon.Position = UDim2.fromScale(0.5, 0.5)
		icon.AnchorPoint = Vector2.new(0.5, 0.5)
		icon.Parent = iconHolder
	end

	Kit.text(header, {
		text = tower.name,
		textSize = Kit.TEXT_BIG,
		color = colors.white,
		size = UDim2.new(1, -160, 0, 30),
		position = UDim2.fromOffset(78, 8),
	})
	Kit.text(header, {
		text = string.upper(tower.rarity) .. (record.shiny and "  ·  GOLDEN" or ""),
		textSize = Kit.TEXT,
		color = record.shiny and colors.gold or rarity.color,
		size = UDim2.new(1, -160, 0, 22),
		position = UDim2.fromOffset(78, 38),
	})
	starPips(header, record.stars or 0, Config.Economy.MaxStars).Position = UDim2.fromOffset(78, 60)
	Kit.text(header, {
		text = "LV " .. tostring(record.level or 1),
		textSize = Kit.TEXT,
		color = colors.gold,
		size = UDim2.fromOffset(60, 24),
		position = UDim2.new(1, -8, 0, 8),
		anchor = Vector2.new(1, 0),
		align = Enum.TextXAlignment.Right,
	})

	-- Stats.
	local statsFrame = Kit.make("Frame", {
		Name = "Stats",
		Size = UDim2.new(1, 0, 0, 146),
		BackgroundColor3 = colors.panelLight,
		BorderSizePixel = 0,
		LayoutOrder = 2,
	})
	Kit.corner(statsFrame, 12)
	statsFrame.Parent = scroll
	local statsList = Kit.make("UIListLayout", {
		Padding = UDim.new(0, 2),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	statsList.Parent = statsFrame
	local statsPad = Instance.new("UIPadding")
	statsPad.PaddingTop = UDim.new(0, 8)
	statsPad.PaddingBottom = UDim.new(0, 8)
	statsPad.PaddingLeft = UDim.new(0, 12)
	statsPad.PaddingRight = UDim.new(0, 12)
	statsPad.Parent = statsFrame

	statRow(statsFrame, "Damage", string.format("%.0f", stats.damage), 1)
	statRow(statsFrame, "Range", string.format("%.1f", stats.range), 2)
	statRow(statsFrame, "Fire rate", string.format("%.2f/s", stats.fireRate), 3)
	statRow(statsFrame, "Damage per second", string.format("%.0f", stats.dps), 4)
	statRow(statsFrame, "Kills", tostring(record.kills or 0), 5)

	if tower.desc and tower.desc ~= "" then
		Kit.text(scroll, {
			name = "Ability",
			text = tower.desc,
			textSize = Kit.TEXT,
			color = colors.text,
			size = UDim2.new(1, 0, 0, 52),
			wrap = true,
			verticalAlign = Enum.TextYAlignment.Top,
			order = 3,
		})
	end

	Kit.text(scroll, {
		text = "UPGRADES",
		textSize = Kit.TEXT,
		color = colors.gold,
		size = UDim2.new(1, 0, 0, 24),
		order = 19,
	})
	for index = 1, #tower.upgrades do
		upgradeRow(scroll, tower, record, stats, index, coins)
	end

	Kit.text(scroll, {
		text = "TARGETING",
		textSize = Kit.TEXT,
		color = colors.gold,
		size = UDim2.new(1, 0, 0, 24),
		order = 40,
	})
	targetingRow(scroll, record, 41)

	local refund = math.floor(stats.spent * Config.Economy.SellRefund)
	Kit.button(scroll, {
		name = "Sell",
		text = string.format("SELL  +%s COINS", Util.formatNumber(refund)),
		textSize = Kit.TEXT,
		kind = "danger",
		size = UDim2.new(1, 0, 0, Kit.TALL_BIG),
		order = 60,
		onClick = function()
			-- A short puff where the tower stood, so a sell reads as a sell.
			if Effects and type(Effects.towerPop) == "function" and typeof(record.position) == "Vector3" then
				pcall(Effects.towerPop, record.position + Vector3.new(0, 1, 0), tower.colors and tower.colors.accent or Theme.colors.gold)
			end
			Net.fire(Config.Remotes.Sell, record.uid)
			TowerPanel.close()
		end,
	})
end

--------------------------------------------------------------------------------
-- Open / close
--------------------------------------------------------------------------------

local function registerScreens()
	if Screens and Screens.register then
		Screens.register("tower", {
			open = function()
				if currentUid ~= nil then
					TowerPanel.openFor(currentUid)
				end
			end,
			close = function()
				TowerPanel.close()
			end,
		})
	end
end

function TowerPanel.close()
	open = false
	currentUid = nil
	body = nil
	closeSheet = nil
	-- Close the sheet first: its destroy path calls onClose, which restores the
	-- permanent Screens entry below.
	if Sheet.isOpen() and Sheet.currentName() == "tower" then
		Sheet.close()
	end
	registerScreens()
end

function TowerPanel.openFor(uid)
	local record = findTower(uid)
	if not record then
		Notify.show("That tower is not on this map.", "bad")
		return
	end
	local tower = Towers.byId[record.towerId]
	if not tower then
		return
	end
	if Placement and Placement.isActive and Placement.isActive() then
		Placement.cancel()
	end

	currentUid = uid
	open = true

	local ok = Sheet.open({
		name = "tower",
		title = tower.name,
		subtitle = "TAP X TO GO BACK",
		onClose = function()
			open = false
			currentUid = nil
			body = nil
			closeSheet = nil
			registerScreens()
		end,
		build = function(content, close)
			body = content
			closeSheet = close
			render()
		end,
	})
	if not ok then
		open = false
		currentUid = nil
	end
end

function TowerPanel.refresh()
	if open then
		render()
	end
end

TowerPanel.open = function()
	if currentUid ~= nil then
		TowerPanel.openFor(currentUid)
	end
end

TowerPanel.toggle = function(uid)
	if open and (uid == nil or tostring(uid) == tostring(currentUid)) then
		TowerPanel.close()
	elseif uid then
		TowerPanel.openFor(uid)
	end
end

-- Kept for older callers that expect a close callback.
TowerPanel.isOpen = function()
	return open
end

--------------------------------------------------------------------------------
-- Start
--------------------------------------------------------------------------------

function TowerPanel.start()
	registerScreens()

	table.insert(connections, State.on(function()
		if open then
			render()
		end
	end))

	table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.Escape or input.KeyCode == Enum.KeyCode.ButtonB then
			if open then
				TowerPanel.close()
			end
			return
		end
		if input.UserInputType ~= Enum.UserInputType.MouseButton1
			and input.UserInputType ~= Enum.UserInputType.Touch
			and input.KeyCode ~= Enum.KeyCode.ButtonA then
			return
		end
		if Placement and Placement.isActive and Placement.isActive() then
			return
		end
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
end

return TowerPanel
