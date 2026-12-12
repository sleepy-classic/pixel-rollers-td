--[[
	Hud (ModuleScript, client)
	--------------------------------------------------------------------------
	The permanent heads-up display:
	  - top bar: coins, gems, level + XP bar, pity counter, VIP badge
	  - wave plate: wave number, build timer / enemies alive, base HP pixel hearts
	  - left rail: the eight big menu buttons (roll, towers, loadout, shop,
	    quests, rank, daily, settings)
	  - bottom bar: loadout cards that arm placement, and the Start Wave button
	  - right column: auto-roll toggle, map selector, luck timer

	The HUD reads only from State and never polls the server. It updates when a
	State snapshot arrives, plus a small local countdown between waves.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Util = require(Shared:WaitForChild("Util"))
local Net = require(Shared:WaitForChild("Net"))
local Theme = require(script.Parent.Theme)
local State = require(script.Parent.Parent.State)
local Screens = require(script.Parent.Screens)
local Notify = require(script.Parent.Notify)

-- Optional siblings: the HUD must still build if one of them is unavailable.
local towersOk, Towers = pcall(require, Shared:WaitForChild("Towers", 15))
local mapsOk, Maps = pcall(require, Shared:WaitForChild("Maps", 15))

local Hud = {}

local gui
local root
local rootScale

local coinLabel, gemLabel, levelLabel, pityLabel, vipLabel
local waveLabel, statusLabel, buildLabel, heartText
local luckLabel
local startWaveButton, autoRollButton
local bossBanner
local setXpFraction
local hearts = {}
local cards = {}
local cardsKey = ""
local mapButtons = {}

local autoRoll = false
local buildEndsAt = 0
local selectedTower = nil
local lastStatus = ""
local started = false

Hud.defaultButton = nil

-- --------------------------------------------------------------- utilities --
local function towerById(towerId)
	if towersOk and Towers then
		if Towers.byId then
			return Towers.byId[towerId]
		end
		for _, tower in ipairs(Towers.list or {}) do
			if tower.id == towerId then
				return tower
			end
		end
	end
	return nil
end

local function selectTower(towerId)
	selectedTower = towerId
	for cardId, card in pairs(cards) do
		local stroke = card:FindFirstChildOfClass("UIStroke")
		if stroke then
			stroke.Color = (cardId == towerId) and Theme.colors.gold or Theme.colors.stroke
		end
	end
	local ok, placement = pcall(function()
		return require(script.Parent:WaitForChild("Placement", 8))
	end)
	if ok and placement and type(placement.select) == "function" then
		placement.select(towerId)
	else
		Notify.show("Placement is not ready yet. Open the match first.", "bad")
	end
end

local function mapList()
	if not (mapsOk and Maps) then
		return {}
	end
	local list = {}
	if type(Maps.list) == "table" then
		for _, entry in ipairs(Maps.list) do
			if type(entry) == "table" and entry.id then
				table.insert(list, entry)
			end
		end
	elseif type(Maps.maps) == "table" then
		for _, entry in ipairs(Maps.maps) do
			if type(entry) == "table" and entry.id then
				table.insert(list, entry)
			end
		end
	else
		for _, entry in pairs(Maps) do
			if type(entry) == "table" and entry.id then
				table.insert(list, entry)
			end
		end
	end
	table.sort(list, function(a, b)
		return (a.order or 0) < (b.order or 0)
	end)
	return list
end

-- -------------------------------------------------------------- build parts --
local function buildTopBar(parent)
	local bar = Theme.panel({
		Name = "TopBar",
		size = UDim2.new(1, -16, 0, 58),
		position = UDim2.fromOffset(8, 8),
		anchor = Vector2.new(0, 0),
		color = Theme.colors.ink,
		transparency = 0.12,
		parent = parent,
		zIndex = 10,
	})
	bar.Visible = true

	local function chip(name, offsetX, width, iconColor, iconText)
		local holder = Theme.make("Frame", {
			Name = name,
			Size = UDim2.fromOffset(width, 42),
			Position = UDim2.fromOffset(offsetX, 8),
			BackgroundColor3 = Theme.colors.panelLight,
			BackgroundTransparency = 0.15,
			BorderSizePixel = 0,
			ZIndex = 11,
		})
		Theme.corner(holder, 8)
		holder.Parent = bar

		local icon = Theme.make("Frame", {
			Name = "Icon",
			Size = UDim2.fromOffset(26, 26),
			Position = UDim2.fromOffset(8, 8),
			BackgroundColor3 = iconColor,
			BorderSizePixel = 0,
			ZIndex = 12,
		})
		Theme.corner(icon, 4)
		icon.Parent = holder

		Theme.label({
			text = iconText,
			size = UDim2.fromScale(1, 1),
			textSize = 15,
			textColor = Theme.colors.ink,
			parent = icon,
			zIndex = 13,
		})

		local value = Theme.label({
			text = "0",
			size = UDim2.new(1, -44, 1, 0),
			position = UDim2.fromOffset(40, 0),
			textSize = 17,
			transparent = true,
			align = Enum.TextXAlignment.Left,
			parent = holder,
			zIndex = 12,
		})
		return holder, value
	end

	local _, coinValue = chip("Coins", 8, 150, Theme.colors.coin, "$")
	coinLabel = coinValue
	local _, gemValue = chip("Gems", 166, 150, Theme.colors.gem, "G")
	gemLabel = gemValue

	-- Level chip with an XP bar underneath.
	local levelChip = Theme.make("Frame", {
		Name = "Level",
		Size = UDim2.fromOffset(190, 42),
		Position = UDim2.fromOffset(324, 8),
		BackgroundColor3 = Theme.colors.panelLight,
		BackgroundTransparency = 0.15,
		BorderSizePixel = 0,
		ZIndex = 11,
	})
	Theme.corner(levelChip, 8)
	levelChip.Parent = bar
	levelLabel = Theme.label({
		text = "LV 1",
		size = UDim2.new(0, 64, 0, 20),
		position = UDim2.fromOffset(8, 4),
		textSize = 15,
		transparent = true,
		align = Enum.TextXAlignment.Left,
		parent = levelChip,
		zIndex = 12,
	})
	local _, setXp = Theme.bar({
		size = UDim2.new(1, -16, 0, 8),
		position = UDim2.fromOffset(8, 28),
		color = Theme.colors.purple,
		parent = levelChip,
		zIndex = 12,
	})
	setXpFraction = setXp

	-- Pity counter, anchored to the right side of the bar.
	pityLabel = Theme.label({
		text = "PITY 0/" .. Config.Roll.PityRolls,
		size = UDim2.fromOffset(150, 42),
		position = UDim2.new(1, -158, 0, 8),
		textSize = 13,
		transparent = true,
		textColor = Theme.colors.muted,
		parent = bar,
		zIndex = 12,
	})
	vipLabel = Theme.label({
		text = "VIP",
		size = UDim2.fromOffset(52, 22),
		position = UDim2.new(1, -218, 0, 18),
		textSize = 16,
		textColor = Theme.colors.gold,
		transparent = true,
		parent = bar,
		zIndex = 12,
	})
	vipLabel.Visible = false
end

local function buildWavePlate(parent)
	local plate = Theme.panel({
		Name = "WavePlate",
		size = UDim2.fromOffset(340, 104),
		position = UDim2.new(0.5, 0, 0, 76),
		anchor = Vector2.new(0.5, 0),
		color = Theme.colors.ink,
		transparency = 0.16,
		parent = parent,
		zIndex = 10,
	})

	waveLabel = Theme.label({
		text = "WAVE 0 / " .. Config.Gameplay.MaxWave,
		size = UDim2.new(1, -16, 0, 32),
		position = UDim2.fromOffset(8, 6),
		textSize = 24,
		transparent = true,
		textColor = Theme.colors.gold,
		parent = plate,
		zIndex = 11,
	})
	statusLabel = Theme.label({
		text = "Pick a map to start",
		size = UDim2.new(1, -16, 0, 22),
		position = UDim2.fromOffset(8, 38),
		textSize = 13,
		transparent = true,
		textColor = Theme.colors.muted,
		parent = plate,
		zIndex = 11,
	})
	buildLabel = Theme.label({
		text = "",
		size = UDim2.new(1, -16, 0, 18),
		position = UDim2.fromOffset(8, 60),
		textSize = 12,
		transparent = true,
		textColor = Theme.colors.blue,
		parent = plate,
		zIndex = 11,
	})

	-- 20 pixel hearts for base HP.
	local heartHolder = Theme.make("Frame", {
		Name = "Hearts",
		Size = UDim2.new(1, -70, 0, 14),
		Position = UDim2.fromOffset(8, 82),
		BackgroundTransparency = 1,
		ZIndex = 11,
	})
	heartHolder.Parent = plate
	local heartLayout = Theme.make("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 3),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	heartLayout.Parent = heartHolder

	for index = 1, 20 do
		local heart = Theme.make("Frame", {
			Name = "Heart" .. index,
			Size = UDim2.fromOffset(10, 12),
			BackgroundColor3 = Theme.colors.red,
			BorderSizePixel = 0,
			LayoutOrder = index,
			ZIndex = 12,
		})
		Theme.corner(heart, 2)
		heart.Parent = heartHolder
		hearts[index] = heart
	end

	heartText = Theme.label({
		text = "",
		size = UDim2.fromOffset(58, 14),
		position = UDim2.new(1, -62, 0, 82),
		textSize = 12,
		transparent = true,
		textColor = Theme.colors.red,
		parent = plate,
		zIndex = 12,
	})
end

local function buildRail(parent)
	local rail = Theme.make("Frame", {
		Name = "LeftRail",
		Size = UDim2.fromOffset(128, 472),
		Position = UDim2.fromOffset(8, 190),
		BackgroundTransparency = 1,
		ZIndex = 10,
	})
	rail.Parent = parent
	local layout = Theme.make("UIListLayout", {
		Padding = UDim.new(0, 7),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	layout.Parent = rail

	local buttons = {
		{ text = "ROLL", panel = "roll", color = Theme.colors.gold, textColor = Theme.colors.ink },
		{ text = "TOWERS", panel = "collection" },
		{ text = "LOADOUT", panel = "loadout" },
		{ text = "SHOP", panel = "shop" },
		{ text = "QUESTS", panel = "quests" },
		{ text = "RANK", panel = "leaderboard" },
		{ text = "DAILY", panel = "daily" },
		{ text = "AWARDS", panel = "achievements" },
		{ text = "SETTINGS", panel = "settings" },
	}

	for index, entry in ipairs(buttons) do
		local button = Theme.button({
			Name = "Rail_" .. entry.panel,
			text = entry.text,
			size = UDim2.fromOffset(128, 44),
			color = entry.color,
			textColor = entry.textColor,
			layoutOrder = index,
			parent = rail,
			zIndex = 11,
			onClick = function()
				Screens.toggle(entry.panel)
			end,
		})
		if index == 1 then
			Hud.defaultButton = button
		end
	end
end

local function buildBottomBar(parent)
	local bar = Theme.panel({
		Name = "BottomBar",
		size = UDim2.new(1, -16, 0, 96),
		position = UDim2.new(0, 8, 1, -104),
		anchor = Vector2.new(0, 0),
		color = Theme.colors.ink,
		transparency = 0.12,
		parent = parent,
		zIndex = 10,
	})

	local cardHolder = Theme.make("Frame", {
		Name = "LoadoutCards",
		Size = UDim2.new(1, -210, 0, 80),
		Position = UDim2.fromOffset(8, 8),
		BackgroundTransparency = 1,
		ZIndex = 11,
	})
	cardHolder.Parent = bar
	local layout = Theme.make("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	layout.Parent = cardHolder
	Hud.cardHolder = cardHolder

	startWaveButton = Theme.button({
		Name = "StartWave",
		text = "START WAVE",
		size = UDim2.fromOffset(186, 62),
		position = UDim2.new(1, -194, 0, 17),
		color = Theme.colors.gold,
		textColor = Theme.colors.ink,
		textSize = 20,
		parent = bar,
		zIndex = 11,
		onClick = function()
			Net.fire(Config.Remotes.StartWave)
			Notify.show("Wave starting...", "info")
		end,
	})
end

local function buildRightColumn(parent)
	local column = Theme.make("Frame", {
		Name = "RightColumn",
		Size = UDim2.fromOffset(152, 300),
		Position = UDim2.new(1, -8, 0, 190),
		AnchorPoint = Vector2.new(1, 0),
		BackgroundTransparency = 1,
		ZIndex = 10,
	})
	column.Parent = parent
	local layout = Theme.make("UIListLayout", {
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	layout.Parent = column

	autoRollButton = Theme.button({
		Name = "AutoRoll",
		text = "AUTO-ROLL: OFF",
		size = UDim2.fromOffset(152, 40),
		textSize = 13,
		layoutOrder = 1,
		parent = column,
		zIndex = 11,
		onClick = function()
			autoRoll = not autoRoll
			autoRollButton.Text = "AUTO-ROLL: " .. (autoRoll and "ON" or "OFF")
			autoRollButton.TextColor3 = autoRoll and Theme.colors.green or Theme.colors.text
			Net.fire(Config.Remotes.AutoRoll, autoRoll)
		end,
	})

	Theme.label({
		text = "MAPS",
		size = UDim2.fromOffset(152, 18),
		textSize = 12,
		transparent = true,
		textColor = Theme.colors.muted,
		layoutOrder = 2,
		parent = column,
		zIndex = 11,
	})

	local list = mapList()
	for index, map in ipairs(list) do
		local button = Theme.button({
			Name = "Map_" .. tostring(map.id),
			text = string.upper(map.name or map.id),
			size = UDim2.fromOffset(152, 36),
			textSize = 12,
			layoutOrder = 2 + index,
			parent = column,
			zIndex = 11,
			onClick = function()
				local snapshot = State.get()
				if snapshot.match and snapshot.match.running then
					Notify.show("Finish this match before you switch maps.", "bad")
					return
				end
				Net.fire(Config.Remotes.SetMap, map.id)
				Notify.show("Map: " .. tostring(map.name or map.id), "info")
			end,
		})
		table.insert(mapButtons, { button = button, id = map.id })
	end

	luckLabel = Theme.label({
		text = "",
		size = UDim2.fromOffset(152, 24),
		textSize = 12,
		transparent = true,
		textColor = Theme.colors.purple,
		layoutOrder = 20,
		parent = column,
		zIndex = 11,
	})
	luckLabel.Visible = false
end

local function buildBossBanner(parent)
	bossBanner = Theme.panel({
		Name = "BossBanner",
		size = UDim2.fromOffset(440, 64),
		position = UDim2.new(0.5, 0, 0.28, 0),
		color = Theme.colors.red,
		transparency = 0.08,
		parent = parent,
		zIndex = 30,
	})
	bossBanner.Visible = false
	Theme.label({
		text = "BOSS WAVE",
		size = UDim2.new(1, 0, 0, 30),
		position = UDim2.fromOffset(0, 6),
		textSize = 26,
		textColor = Theme.colors.ink,
		transparent = true,
		parent = bossBanner,
		zIndex = 31,
	})
	Theme.label({
		text = "Brace the line!",
		size = UDim2.new(1, 0, 0, 18),
		position = UDim2.fromOffset(0, 38),
		textSize = 13,
		textColor = Theme.colors.ink,
		transparent = true,
		parent = bossBanner,
		zIndex = 31,
	})
end

-- ------------------------------------------------------------ loadout cards --
local function refreshCards(snapshot)
	local slots = snapshot.loadoutSlots or 5
	if slots < 5 then
		slots = 5
	end
	local loadout = snapshot.loadout or {}
	local key = table.concat({ tostring(loadout[1] or ""), tostring(loadout[2] or ""), tostring(loadout[3] or ""), tostring(loadout[4] or ""), tostring(loadout[5] or ""), tostring(loadout[6] or ""), tostring(slots) }, "|")
	if key == cardsKey then
		return
	end
	cardsKey = key
	cards = {}
	for _, child in ipairs(Hud.cardHolder:GetChildren()) do
		if child:IsA("TextButton") then
			child:Destroy()
		end
	end

	for index = 1, slots do
		local towerId = loadout[index]
		local tower = towerId and towerId ~= "" and towerById(towerId) or nil
		local inventory = snapshot.inventory or {}
		local owned = towerId and towerId ~= "" and inventory[towerId] ~= nil

		local card = Theme.button({
			Name = "Card" .. index,
			text = "",
			size = UDim2.fromOffset(84, 80),
			color = Theme.colors.panelLight,
			layoutOrder = index,
			parent = Hud.cardHolder,
			zIndex = 12,
			onClick = function()
				if not tower then
					Notify.show("That slot is empty. Open LOADOUT to equip a tower.", "info")
					Screens.open("loadout")
					return
				end
				if not owned then
					Notify.show("You do not own that tower yet. Roll for it!", "bad")
					return
				end
				selectTower(tower.id)
			end,
		})

		if tower then
			local icon = Theme.towerIcon(tower, 44, false)
			icon.Position = UDim2.fromOffset(20, 6)
			icon.ZIndex = 13
			icon.Parent = card

			Theme.label({
				text = string.upper(string.sub(tower.name or tower.id, 1, 9)),
				size = UDim2.new(1, -4, 0, 14),
				position = UDim2.fromOffset(2, 52),
				textSize = 9,
				transparent = true,
				textColor = Theme.rarityColor(tower.rarity),
				parent = card,
				zIndex = 13,
			})
			Theme.label({
				text = "$" .. Util.formatNumber(tower.cost or 0),
				size = UDim2.new(1, -4, 0, 12),
				position = UDim2.fromOffset(2, 64),
				textSize = 10,
				transparent = true,
				textColor = Theme.colors.gold,
				parent = card,
				zIndex = 13,
			})
			cards[tower.id] = card
		else
			Theme.label({
				text = "EMPTY",
				size = UDim2.fromScale(1, 1),
				textSize = 12,
				transparent = true,
				textColor = Theme.colors.muted,
				parent = card,
				zIndex = 13,
			})
		end
	end

	-- Keep the previous selection highlighted if it is still in the loadout.
	if selectedTower and cards[selectedTower] then
		selectTower(selectedTower)
	else
		selectedTower = nil
	end
end

-- ------------------------------------------------------------------ refresh --
local function refresh(snapshot)
	if not snapshot or not coinLabel then
		return
	end
	coinLabel.Text = Util.formatNumber(snapshot.coins or 0)
	gemLabel.Text = Util.formatNumber(snapshot.gems or 0)
	levelLabel.Text = "LV " .. tostring(snapshot.level or 1)
	if setXpFraction then
		local needed = math.max(1, snapshot.xpNeeded or 1)
		setXpFraction((snapshot.xp or 0) / needed)
	end
	pityLabel.Text = "PITY " .. tostring(snapshot.pity or 0) .. "/" .. Config.Roll.PityRolls
	if vipLabel then
		vipLabel.Visible = snapshot.ownedPasses ~= nil and snapshot.ownedPasses.vip == true
	end

	local match = snapshot.match
	if match then
		local wave = match.wave or 0
		waveLabel.Text = wave > Config.Gameplay.MaxWave
			and ("ENDLESS WAVE " .. tostring(wave))
			or ("WAVE " .. tostring(wave) .. " / " .. Config.Gameplay.MaxWave)

		local baseHp = match.baseHp or 0
		local maxBaseHp = match.maxBaseHp or 20
		local filled = math.clamp(math.floor((baseHp / math.max(1, maxBaseHp)) * 20 + 0.5), 0, 20)
		for index, heart in ipairs(hearts) do
			heart.BackgroundColor3 = index <= filled and Theme.colors.red or Theme.colors.panelLight
			heart.BackgroundTransparency = index <= filled and 0 or 0.35
		end
		heartText.Text = tostring(baseHp) .. "/" .. tostring(maxBaseHp)

		if match.intermission or match.running ~= true then
			if buildEndsAt == 0 then
				buildEndsAt = os.clock() + Config.Gameplay.IntermissionSeconds
			end
		else
			buildEndsAt = 0
		end
	else
		waveLabel.Text = "WAVE 0 / " .. Config.Gameplay.MaxWave
		statusLabel.Text = "Pick a map, then press START WAVE"
		buildLabel.Text = ""
		heartText.Text = ""
		for index, heart in ipairs(hearts) do
			heart.BackgroundColor3 = Theme.colors.panelLight
			heart.BackgroundTransparency = 0.5
		end
	end

	local luckSeconds = snapshot.luckSecondsLeft or 0
	if luckLabel then
		if luckSeconds > 0 and (snapshot.luckMult or 1) > 1 then
			luckLabel.Visible = true
			luckLabel.Text = string.format("LUCK x%.1f  %s", snapshot.luckMult, Util.formatClock(luckSeconds))
		else
			luckLabel.Visible = false
		end
	end

	if startWaveButton then
		local running = match and match.running == true
		startWaveButton.Text = running and "WAVE RUNNING" or "START WAVE"
		startWaveButton.TextColor3 = running and Theme.colors.muted or Theme.colors.ink
	end

	refreshCards(snapshot)
end

-- Countdown text between waves. One Heartbeat connection, started once.
local function tick()
	local snapshot = State.get()
	local match = snapshot.match
	if not match then
		return
	end
	local text
	if match.running then
		text = "Enemies alive: " .. tostring(match.alive or 0)
			.. (match.bossActive and "  -  BOSS" or "")
		if buildEndsAt ~= 0 then
			buildEndsAt = 0
		end
	elseif buildEndsAt > 0 then
		local seconds = math.max(0, buildEndsAt - os.clock())
		text = "Build phase: " .. Util.formatClock(seconds)
		buildLabel.Text = "Place and upgrade towers now."
	else
		text = "Waiting for the next wave"
	end
	if text ~= lastStatus then
		lastStatus = text
		statusLabel.Text = text
	end
end

-- --------------------------------------------------------------- wave events --
local function showBoss()
	if not bossBanner then
		return
	end
	bossBanner.Visible = true
	bossBanner.BackgroundTransparency = 0.08
	bossBanner.Position = UDim2.new(0.5, 0, 0.24, 0)
	TweenService:Create(
		bossBanner,
		TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ Position = UDim2.new(0.5, 0, 0.28, 0) }
	):Play()
	task.delay(3, function()
		if bossBanner and bossBanner.Parent then
			TweenService:Create(
				bossBanner,
				TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ BackgroundTransparency = 1 }
			):Play()
			task.delay(0.45, function()
				if bossBanner then
					bossBanner.Visible = false
				end
			end)
		end
	end)
end

local function onWaveEvent(payload)
	if type(payload) ~= "table" then
		return
	end
	local kind = payload.kind
	if kind == "started" then
		buildEndsAt = 0
	elseif kind == "cleared" then
		buildEndsAt = os.clock() + Config.Gameplay.IntermissionSeconds
		if payload.reward then
			Notify.show("Wave " .. tostring(payload.wave or "?") .. " cleared  +$" .. Util.formatNumber(payload.reward), "good")
		end
	elseif kind == "boss" then
		showBoss()
	elseif kind == "endless" then
		Notify.show("ENDLESS MODE  -  every wave is stronger!", "gold")
	elseif kind == "lost" then
		buildEndsAt = 0
		Notify.show("Your base fell on wave " .. tostring(payload.wave or "?"), "bad")
	end
end

-- --------------------------------------------------------------------- start --
-- Called by Main.client.lua when the viewport is small (phones).
function Hud.setScale(scale)
	if rootScale and tonumber(scale) then
		rootScale.Scale = math.clamp(tonumber(scale), 0.6, 1.4)
	end
end

function Hud.start()
	if started then
		return
	end
	started = true

	gui = Theme.gui()
	root = Theme.make("Frame", {
		Name = "Hud",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		ZIndex = 9,
	})
	-- A UIScale inside the HUD root reliably shrinks the HUD on phones. Main
	-- calls setScale() when the viewport changes.
	rootScale = Instance.new("UIScale")
	rootScale.Scale = 1
	rootScale.Parent = root
	root.Parent = gui

	buildTopBar(root)
	buildWavePlate(root)
	buildRail(root)
	buildBottomBar(root)
	buildRightColumn(root)
	buildBossBanner(root)

	State.on(refresh)
	RunService.Heartbeat:Connect(tick)

	-- Feature panels can be smaller than the screen, so hide the HUD while one
	-- is open. Some panels use a low ZIndex, and hiding removes every overlap
	-- instead of fighting about draw order. Toasts live on the ScreenGui, so
	-- they still show above a panel.
	Screens.onChanged(function(name)
		if root then
			root.Visible = (name == nil)
		end
	end)

	local ok, waveRemote = pcall(function()
		return Net.event(Config.Remotes.WaveEvent)
	end)
	if ok and waveRemote then
		waveRemote.OnClientEvent:Connect(onWaveEvent)
	end
end

return Hud
