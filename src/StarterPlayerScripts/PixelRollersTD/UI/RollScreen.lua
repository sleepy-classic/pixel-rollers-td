--[[
	RollScreen (LocalScript module, client)
	--------------------------------------------------------------------------
	The gacha screen: odds display, pity counter, luck timer, event banner and
	the cinematic pixel roll.

	Flow:
	 1. The player presses Roll x1 / x10. The client sends only the count.
	 2. The server rolls with its own RNG, applies pity and shiny, updates the
	    profile and answers with `RollResult` (array of results).
	 3. This module plays the animation: three spinning reels, then the cards
	    fan out with a rarity-coloured glow. Legendary and above shake the
	    camera and play a sound (built-in Roblox asset, nothing to upload).

	The client never decides a result and never sees the odds used server-side;
	the displayed table comes from Rarities.odds() so it matches the roll math.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

-- The shared modules live in ReplicatedStorage, never next to the UI folder.
local package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not package then
	error("[PixelRollersTD] Ui.RollScreen: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(package:WaitForChild("Config"))
local Towers = require(package:WaitForChild("Towers"))
local Util = require(package:WaitForChild("Util"))
local Rarities = require(package:WaitForChild("Rarities"))
local Net = require(package:WaitForChild("Net"))
local Theme = require(script.Parent:WaitForChild("Theme"))
local State = require(script.Parent:WaitForChild("State"))
local Notify = require(script.Parent:WaitForChild("Notify"))
local Effects = require(script.Parent:WaitForChild("Effects"))
local Screens = require(script.Parent:WaitForChild("Screens"))
local Placement = require(script.Parent:WaitForChild("Placement"))

local player = Players.LocalPlayer
local PALETTE = Config.Palette

--------------------------------------------------------------------------------
-- Theme-safe helpers (only Theme.make and Theme.towerIcon are assumed)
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
		Size = props.size or UDim2.fromOffset(150, 48),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchorPoint or Vector2.new(0, 0),
		BackgroundColor3 = props.color or PALETTE.gold,
		BackgroundTransparency = props.transparency or 0,
		TextColor3 = props.textColor or PALETTE.ink,
		TextSize = props.textSize or 16,
		Font = Enum.Font.Arcade,
		BorderSizePixel = 0,
		AutoButtonColor = true,
		TextWrapped = true,
		Visible = props.visible ~= false,
	})
	corner(instance, props.radius or 8)
	stroke(instance, props.strokeColor or PALETTE.goldDark, 1.5, 0.3)

	instance.SelectionImageObject = make("Frame", {
		Name = "Selection",
		Size = UDim2.fromScale(1.06, 1.12),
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

-- Pixel tower mark used on reels and result cards.
local function towerArt(tower, size)
	local holder = make("Frame", {
		Name = "Art",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
	})
	if Theme and Theme.towerIcon then
		local ok, icon = pcall(Theme.towerIcon, tower, size)
		if ok and icon then
			icon.Size = UDim2.fromScale(1, 1)
			icon.Position = UDim2.fromScale(0, 0)
			icon.BackgroundTransparency = 1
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
		Size = UDim2.fromScale(0.24, 0.24),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.24),
		BackgroundColor3 = tower.colors and tower.colors.accent or PALETTE.gold,
		BorderSizePixel = 0,
	})
	accent.Parent = holder
	return holder
end

--------------------------------------------------------------------------------
-- Panel state
--------------------------------------------------------------------------------

local RollScreen = {}

local gui = nil
local root = nil
local coinsLabel = nil
local pityLabel = nil
local pityBarFill = nil
local luckLabel = nil
local autoButton = nil
local roll1Button = nil
local roll10Button = nil
local resultsLayer = nil
local reelsFrame = nil
local cardsFrame = nil
local cardsLayout = nil
local continueButton = nil
local skipButton = nil
local busy = false
local open = false
local spinConnection = nil
local autoEnabled = false

-- Auto-roll is free while the Auto-Roll pass id is 0 (the owner has not created
-- the pass yet). Once the id is set, only players who own the pass can toggle it.
-- This mirrors RollService.autoAllowed on the server.
local function autoRollAllowed(passes)
	if passes and passes.auto_roll == true then
		return true
	end
	for _, pass in ipairs(Config.Monetization.GamePasses) do
		if pass.key == "auto_roll" and (tonumber(pass.id) or 0) == 0 then
			return true
		end
	end
	return false
end
local rollSound = nil
local connections = {}

local function isSfxOn()
	local state = State.get() or {}
	local settings = state.settings or {}
	return settings.sfx ~= false
end

local function playRaritySound(rarityName)
	if not isSfxOn() then
		return
	end
	if not Rarities.isAtLeast(rarityName, "Legendary") then
		return
	end
	if not rollSound then
		return
	end
	rollSound.TimePosition = 0
	rollSound.PlaybackSpeed = Rarities.orderOf(rarityName) >= 6 and 0.85 or 1
	rollSound.Volume = 0.6
	rollSound:Play()
end

local function stopSound()
	if rollSound and rollSound.IsPlaying then
		rollSound:Stop()
	end
end

--------------------------------------------------------------------------------
-- Header refresh
--------------------------------------------------------------------------------

function RollScreen.refresh()
	if not gui then
		return
	end
	local state = State.get() or {}
	local coins = tonumber(state.coins) or 0
	coinsLabel.Text = string.format("%s coins", Util.formatNumber(coins))

	local pity = tonumber(state.pity) or 0
	local needed = math.max(0, Config.Roll.PityRolls - pity)
	pityLabel.Text = needed <= 0 and "PITY READY" or string.format("Epic+ in %d rolls", needed)
	if pityBarFill then
		pityBarFill.Size = UDim2.fromScale(math.clamp(pity / Config.Roll.PityRolls, 0, 1), 1)
	end

	local luckSeconds = tonumber(state.luckSecondsLeft) or 0
	local luckMult = tonumber(state.luckMult) or 1
	if luckSeconds > 0 and luckMult > 1 then
		luckLabel.Text = string.format("LUCK x%.1f  ·  %s", luckMult, Util.formatTime(luckSeconds))
		luckLabel.Visible = true
	else
		luckLabel.Visible = false
	end

	local rollCost = tonumber(state.rollCost) or Config.Economy.RollCost
	local roll10Cost = tonumber(state.roll10Cost) or math.floor(Config.Economy.RollCost * 10 * Config.Economy.Roll10Multiplier)
	if roll1Button and not busy then
		roll1Button.Text = string.format("ROLL x1\n%s", Util.formatNumber(rollCost))
		roll1Button.BackgroundColor3 = coins >= rollCost and PALETTE.gold or PALETTE.panel
		roll1Button.TextColor3 = coins >= rollCost and PALETTE.ink or PALETTE.white
	end
	if roll10Button and not busy then
		roll10Button.Text = string.format("ROLL x10\n%s", Util.formatNumber(roll10Cost))
		roll10Button.BackgroundColor3 = coins >= roll10Cost and PALETTE.gold or PALETTE.panel
		roll10Button.TextColor3 = coins >= roll10Cost and PALETTE.ink or PALETTE.white
	end

	local passes = state.ownedPasses or {}
	local hasAuto = autoRollAllowed(passes)
	if autoButton then
		autoButton.Text = hasAuto and (autoEnabled and "AUTO: ON" or "AUTO: OFF") or "AUTO (PASS)"
		autoButton.BackgroundColor3 = (hasAuto and autoEnabled) and PALETTE.green or PALETTE.panel
		autoButton.TextColor3 = (hasAuto and autoEnabled) and PALETTE.ink or PALETTE.white
	end
end

--------------------------------------------------------------------------------
-- Result cards
--------------------------------------------------------------------------------

local function newCard(result, big)
	local tower = Towers.byId[result.towerId]
	local rarity = Rarities.get(result.rarity)
	if not tower then
		return nil
	end

	local card = make("Frame", {
		Name = tower.id,
		Size = big and UDim2.fromOffset(250, 300) or UDim2.fromScale(1, 1),
		BackgroundColor3 = PALETTE.panel,
		BorderSizePixel = 0,
	})
	corner(card, 10)
	stroke(card, rarity.color, 3, 0)

	local glow = make("Frame", {
		Name = "Glow",
		Size = UDim2.fromScale(1.14, 1.14),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = rarity.color,
		BackgroundTransparency = 0.55,
		BorderSizePixel = 0,
		ZIndex = 0,
	})
	corner(glow, 16)
	glow.Parent = card

	local ribbon = make("Frame", {
		Name = "Ribbon",
		Size = UDim2.new(1, 0, 0, 26),
		BackgroundColor3 = rarity.color,
		BorderSizePixel = 0,
	})
	corner(ribbon, 8)
	ribbon.Parent = card
	label({
		Text = string.upper(result.rarity),
		Size = UDim2.fromScale(1, 1),
		TextColor3 = PALETTE.ink,
		TextSize = big and 14 or 12,
		Parent = ribbon,
	})

	local art = towerArt(tower, big and 110 or 64)
	art.Size = big and UDim2.fromOffset(120, 120) or UDim2.fromOffset(70, 70)
	art.AnchorPoint = Vector2.new(0.5, 0)
	art.Position = UDim2.new(0.5, 0, 0, 32)
	art.Parent = card

	label({
		Text = tower.name,
		Size = UDim2.new(1, -12, 0, 20),
		Position = UDim2.new(0, 6, 1, -74),
		TextColor3 = PALETTE.white,
		TextSize = big and 16 or 12,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = card,
	})

	local tag
	if result.isNew then
		tag = "NEW!"
	elseif result.stars and result.stars > 0 then
		tag = string.format("+%d STAR", result.stars)
	else
		tag = "DUPLICATE"
	end
	label({
		Text = tag,
		Size = UDim2.new(1, -12, 0, 18),
		Position = UDim2.new(0, 6, 1, -52),
		TextColor3 = result.isNew and PALETTE.green or PALETTE.gold,
		TextSize = big and 14 or 11,
		Parent = card,
	})

	if result.shiny then
		local shiny = make("Frame", {
			Name = "Shiny",
			Size = UDim2.fromOffset(64, 20),
			Position = UDim2.new(1, -6, 0, 30),
			AnchorPoint = Vector2.new(1, 0),
			BackgroundColor3 = PALETTE.gold,
			BorderSizePixel = 0,
		})
		corner(shiny, 6)
		shiny.Parent = card
		label({
			Text = "GOLDEN",
			Size = UDim2.fromScale(1, 1),
			TextColor3 = PALETTE.ink,
			TextSize = 11,
			Parent = shiny,
		})
	end

	-- Star pips for the tower's new star level.
	local stars = tonumber(result.stars) or 0
	if stars > 0 then
		for index = 1, math.min(stars, Config.Economy.MaxStars) do
			local pip = make("Frame", {
				Size = UDim2.fromOffset(6, 6),
				Position = UDim2.new(0, 6 + (index - 1) * 9, 1, -30),
				BackgroundColor3 = PALETTE.gold,
				BorderSizePixel = 0,
			})
			pip.Parent = card
		end
	end

	-- Reveal scale, tweened when the card appears.
	local scale = make("UIScale", { Scale = 0.3 })
	scale.Parent = card

	return card, scale, rarity
end

local function clearCards()
	if cardsFrame then
		for _, child in ipairs(cardsFrame:GetChildren()) do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
	end
end

local function revealCard(card, scale, rarity, delaySeconds)
	task.delay(delaySeconds, function()
		if not card or not card.Parent then
			return
		end
		card.Visible = true
		TweenService:Create(scale, TweenInfo.new(0.28, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			Scale = 1,
		}):Play()

		-- A short colour pulse on the frame of the card.
		local glow = card:FindFirstChild("Glow")
		if glow then
			TweenService:Create(glow, TweenInfo.new(0.9, Enum.EasingStyle.Sine, Enum.EasingDirection.Out, 2, true), {
				BackgroundTransparency = 0.2,
			}):Play()
		end

		if Effects and Effects.shake and rarity.order >= 5 then
			Effects.shake(0.35 + rarity.order * 0.12)
		end
		playRaritySound(rarity.name)
	end)
end

--------------------------------------------------------------------------------
-- Reels
--------------------------------------------------------------------------------

local function stopSpin()
	if spinConnection then
		spinConnection:Disconnect()
		spinConnection = nil
	end
end

local function startReels(duration)
	stopSpin()
	if not reelsFrame then
		return
	end
	reelsFrame.Visible = true

	local reels = {}
	for index = 1, 3 do
		local reel = reelsFrame:FindFirstChild("Reel" .. index)
		if reel then
			table.insert(reels, reel)
		end
	end
	if #reels == 0 then
		return
	end

	local towerIds = {}
	for _, tower in ipairs(Towers.list) do
		table.insert(towerIds, tower.id)
	end

	local startedAt = os.clock()
	local nextSwap = 0
	local swapInterval = 0.055

	spinConnection = RunService.Heartbeat:Connect(function()
		local elapsed = os.clock() - startedAt
		if elapsed >= duration then
			stopSpin()
			if reelsFrame then
				reelsFrame.Visible = false
			end
			return
		end
		if os.clock() >= nextSwap then
			-- Slow the reels down as they approach the stop.
			local progress = elapsed / duration
			swapInterval = 0.055 + progress * progress * 0.28
			nextSwap = os.clock() + swapInterval
			for _, reel in ipairs(reels) do
				local art = reel:FindFirstChild("Art")
				if art then
					art:Destroy()
				end
				local towerId = towerIds[math.random(1, #towerIds)]
				local tower = Towers.byId[towerId]
				if tower then
					local newArt = towerArt(tower, 64)
					newArt.Size = UDim2.fromScale(0.86, 0.86)
					newArt.AnchorPoint = Vector2.new(0.5, 0.5)
					newArt.Position = UDim2.fromScale(0.5, 0.5)
					newArt.Name = "Art"
					newArt.Parent = reel
				end
			end
		end
	end)
end

--------------------------------------------------------------------------------
-- Results
--------------------------------------------------------------------------------

local function revealAll()
	if not cardsFrame then
		return
	end
	for _, card in ipairs(cardsFrame:GetChildren()) do
		if card:IsA("GuiObject") then
			card.Visible = true
			local scale = card:FindFirstChildOfClass("UIScale")
			if scale then
				scale.Scale = 1
			end
		end
	end
	stopSpin()
	if reelsFrame then
		reelsFrame.Visible = false
	end
	if continueButton then
		continueButton.Visible = true
	end
	if skipButton then
		skipButton.Visible = false
	end
end

local function finishRoll()
	busy = false
	if resultsLayer then
		resultsLayer.Visible = false
	end
	clearCards()
	stopSpin()
	RollScreen.refresh()
end

local function playResults(results)
	if type(results) ~= "table" or #results == 0 then
		return
	end
	if not resultsLayer then
		return
	end

	local wasBusy = busy
	busy = true
	resultsLayer.Visible = true
	if not wasBusy then
		clearCards()
	end
	if continueButton then
		continueButton.Visible = false
	end
	if skipButton then
		skipButton.Visible = #results > 1
	end

	local big = #results == 1
	if big then
		startReels(1.25)
		if Effects and Effects.shake then
			Effects.shake(0.12)
		end
	end

	task.delay(big and 1.3 or 0.15, function()
		if not resultsLayer or not resultsLayer.Visible then
			return
		end
		if reelsFrame then
			reelsFrame.Visible = false
		end

		cardsFrame.Visible = true
		cardsLayout.CellSize = big and UDim2.fromOffset(250, 300) or UDim2.fromOffset(132, 176)

		local order = 0
		for _, result in ipairs(results) do
			order += 1
			local card, scale, rarity = newCard(result, big)
			if card then
				card.LayoutOrder = order
				card.Visible = false
				card.Parent = cardsFrame
				revealCard(card, scale, rarity, order * 0.09)
			end
		end

		task.delay(#results * 0.09 + 0.35, function()
			if busy then
				if continueButton then
					continueButton.Visible = true
				end
				if skipButton then
					skipButton.Visible = false
				end
			end
		end)
	end)
end

--------------------------------------------------------------------------------
-- Actions
--------------------------------------------------------------------------------

local function requestRoll(count)
	if busy then
		return
	end
	if Placement and Placement.isActive and Placement.isActive() then
		Placement.cancel()
	end
	local state = State.get() or {}
	local coins = tonumber(state.coins) or 0
	local cost = count == 10
		and (tonumber(state.roll10Cost) or math.floor(Config.Economy.RollCost * 10 * Config.Economy.Roll10Multiplier))
		or (tonumber(state.rollCost) or Config.Economy.RollCost)
	if coins < cost then
		Notify.show(string.format("Need %d coins. Clear waves to earn more.", cost), "bad")
		return
	end
	Net.fire(Config.Remotes.Roll, count)
end

local function toggleAuto()
	local state = State.get() or {}
	local passes = state.ownedPasses or {}
	if not autoRollAllowed(passes) then
		Notify.show("Auto-Roll needs the Auto-Roll game pass.", "bad")
		return
	end
	autoEnabled = not autoEnabled
	Net.fire(Config.Remotes.AutoRoll, autoEnabled)
	RollScreen.refresh()
	Notify.show(autoEnabled and "Auto-Roll on." or "Auto-Roll off.", "info")
end

--------------------------------------------------------------------------------
-- GUI
--------------------------------------------------------------------------------

local function buildOdds(parent)
	local holder = make("Frame", {
		Name = "Odds",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
	})
	holder.Parent = parent
	make("UIGridLayout", {
		-- Scale cells so the four-column odds table still fits on a phone.
		CellSize = UDim2.new(0.25, -6, 0, 16),
		CellPadding = UDim2.fromOffset(4, 2),
		SortOrder = Enum.SortOrder.LayoutOrder,
		FillDirectionMaxCells = 4,
	}).Parent = holder

	for index, entry in ipairs(Rarities.odds()) do
		local row = make("Frame", {
			Name = entry.name,
			BackgroundColor3 = PALETTE.ink,
			BackgroundTransparency = 0.4,
			BorderSizePixel = 0,
			LayoutOrder = index,
		})
		corner(row, 4)
		row.Parent = holder

		local dot = make("Frame", {
			Size = UDim2.fromOffset(6, 6),
			Position = UDim2.fromOffset(5, 6),
			BackgroundColor3 = entry.color,
			BorderSizePixel = 0,
		})
		dot.Parent = row

		label({
			Text = string.format("%s %.1f%%", entry.name, entry.weight),
			Size = UDim2.new(1, -14, 1, 0),
			Position = UDim2.fromOffset(14, 0),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = entry.color,
			TextSize = 11,
			Parent = row,
		})
	end
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "PRTD_Roll"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 14
	gui.Parent = player:WaitForChild("PlayerGui")

	rollSound = Instance.new("Sound")
	rollSound.Name = "RollSting"
	rollSound.SoundId = "rbxasset://sounds/electronicpingshort.wav"
	rollSound.Volume = 0.5
	rollSound.Parent = SoundService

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
		Size = UDim2.fromScale(0.94, 0.9),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = PALETTE.ink,
		BorderSizePixel = 0,
	}, {
		make("UISizeConstraint", { MaxSize = Vector2.new(760, 640), MinSize = Vector2.new(300, 380) }),
	})
	corner(panel, 14)
	stroke(panel, PALETTE.gold, 2, 0)
	panel.Parent = root

	-- Header
	label({
		Text = "PIXEL ROLL",
		Size = UDim2.new(0.6, 0, 0, 40),
		Position = UDim2.fromOffset(16, 12),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.gold,
		TextSize = 26,
		Parent = panel,
	})

	coinsLabel = label({
		Text = "0 coins",
		Size = UDim2.new(0.34, -16, 0, 24),
		Position = UDim2.new(0.66, 0, 12),
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = PALETTE.gold,
		TextSize = 16,
		Parent = panel,
	})

	luckLabel = label({
		Text = "",
		Size = UDim2.new(0.34, -16, 0, 18),
		Position = UDim2.new(0.66, 0, 34),
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = PALETTE.green,
		TextSize = 12,
		Visible = false,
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
		RollScreen.close()
	end)
	closeButton.Parent = panel

	-- Event banner
	if Config.Event.enabled then
		local banner = make("Frame", {
			Name = "Event",
			Size = UDim2.new(1, -24, 0, 34),
			Position = UDim2.fromOffset(12, 52),
			BackgroundColor3 = PALETTE.purple,
			BackgroundTransparency = 0.15,
			BorderSizePixel = 0,
		})
		corner(banner, 8)
		stroke(banner, PALETTE.gold, 1.5, 0.1)
		banner.Parent = panel
		label({
			Text = string.format("%s  ·  %s", Config.Event.title, Config.Event.desc),
			Size = UDim2.fromScale(1, 1),
			TextColor3 = PALETTE.white,
			TextSize = 12,
			TextWrapped = true,
			Parent = banner,
		})
	end

	-- Pity bar
	local pityHolder = make("Frame", {
		Name = "Pity",
		Size = UDim2.new(1, -24, 0, 30),
		Position = UDim2.new(0, 12, 0, Config.Event.enabled and 92 or 56),
		BackgroundTransparency = 1,
	})
	pityHolder.Parent = panel

	pityLabel = label({
		Text = "Epic+ in 50 rolls",
		Size = UDim2.fromScale(1, 0.55),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = PALETTE.white,
		TextTransparency = 0.25,
		TextSize = 12,
		Parent = pityHolder,
	})

	local pityBar = make("Frame", {
		Name = "Bar",
		Size = UDim2.new(1, 0, 0, 8),
		Position = UDim2.new(0, 0, 1, -8),
		BackgroundColor3 = PALETTE.panel,
		BorderSizePixel = 0,
	})
	corner(pityBar, 4)
	pityBar.Parent = pityHolder
	pityBarFill = make("Frame", {
		Size = UDim2.fromScale(0, 1),
		BackgroundColor3 = PALETTE.gold,
		BorderSizePixel = 0,
	})
	corner(pityBarFill, 4)
	pityBarFill.Parent = pityBar

	-- Odds table
	local oddsFrame = make("Frame", {
		Name = "OddsFrame",
		Size = UDim2.new(1, -24, 0, 48),
		Position = UDim2.new(0, 12, 0, Config.Event.enabled and 128 or 92),
		BackgroundColor3 = PALETTE.panel,
		BackgroundTransparency = 0.35,
		BorderSizePixel = 0,
	})
	corner(oddsFrame, 8)
	oddsFrame.Parent = panel
	make("UIPadding", {
		PaddingTop = UDim.new(0, 5),
		PaddingLeft = UDim.new(0, 6),
	}).Parent = oddsFrame
	buildOdds(oddsFrame)

	-- Action buttons
	local actionHolder = make("Frame", {
		Name = "Actions",
		Size = UDim2.new(1, -24, 0, 66),
		Position = UDim2.new(0, 12, 1, -78),
		BackgroundTransparency = 1,
	}, {
		make("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Center,
		}),
	})
	actionHolder.Parent = panel

	roll1Button = button({
		name = "Roll1",
		text = "ROLL x1",
		size = UDim2.fromScale(0.36, 1),
		color = PALETTE.gold,
		textColor = PALETTE.ink,
		textSize = 16,
	}, function()
		requestRoll(1)
	end)
	roll1Button.LayoutOrder = 1
	roll1Button.Parent = actionHolder

	roll10Button = button({
		name = "Roll10",
		text = "ROLL x10",
		size = UDim2.fromScale(0.36, 1),
		color = PALETTE.gold,
		textColor = PALETTE.ink,
		textSize = 16,
	}, function()
		requestRoll(10)
	end)
	roll10Button.LayoutOrder = 2
	roll10Button.Parent = actionHolder

	autoButton = button({
		name = "Auto",
		text = "AUTO: OFF",
		size = UDim2.fromScale(0.28, 1),
		color = PALETTE.panel,
		textColor = PALETTE.white,
		textSize = 13,
	}, function()
		toggleAuto()
	end)
	autoButton.LayoutOrder = 3
	autoButton.Parent = actionHolder

	-- Results layer (covers the panel and the screen).
	resultsLayer = make("Frame", {
		Name = "Results",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = PALETTE.ink,
		BackgroundTransparency = 0.08,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 30,
	})
	resultsLayer.Parent = root

	reelsFrame = make("Frame", {
		Name = "Reels",
		Size = UDim2.fromOffset(320, 110),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0.5, -40),
		BackgroundTransparency = 1,
		ZIndex = 31,
	}, {
		make("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 10),
			SortOrder = Enum.SortOrder.LayoutOrder,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		}),
	})
	reelsFrame.Parent = resultsLayer
	for index = 1, 3 do
		local reel = make("Frame", {
			Name = "Reel" .. index,
			Size = UDim2.fromOffset(100, 100),
			BackgroundColor3 = PALETTE.panel,
			BorderSizePixel = 0,
			ZIndex = 31,
			LayoutOrder = index,
		})
		corner(reel, 10)
		stroke(reel, PALETTE.gold, 2, 0.1)
		reel.Parent = reelsFrame
	end

	cardsFrame = make("ScrollingFrame", {
		Name = "Cards",
		Size = UDim2.fromScale(0.9, 0.72),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.48),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.fromOffset(0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 0,
		Visible = false,
		ZIndex = 31,
	})
	cardsFrame.Parent = resultsLayer
	cardsLayout = make("UIGridLayout", {
		CellSize = UDim2.fromOffset(132, 176),
		CellPadding = UDim2.fromOffset(10, 10),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		FillDirectionMaxCells = 5,
	})
	cardsLayout.Parent = cardsFrame

	skipButton = button({
		name = "Skip",
		text = "SKIP",
		size = UDim2.fromOffset(120, 44),
		position = UDim2.new(1, -16, 1, -16),
		anchorPoint = Vector2.new(1, 1),
		color = PALETTE.panel,
		textColor = PALETTE.white,
		textSize = 15,
		visible = false,
	}, function()
		revealAll()
	end)
	skipButton.ZIndex = 40
	skipButton.Parent = resultsLayer

	continueButton = button({
		name = "Continue",
		text = "CONTINUE",
		size = UDim2.fromOffset(180, 46),
		position = UDim2.new(0.5, 0, 1, -16),
		anchorPoint = Vector2.new(0.5, 1),
		color = PALETTE.gold,
		textColor = PALETTE.ink,
		textSize = 16,
		visible = false,
	}, function()
		finishRoll()
	end)
	continueButton.ZIndex = 40
	continueButton.Parent = resultsLayer

	root.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			local position = input.Position
			local panelPosition = panel.AbsolutePosition
			local panelSize = panel.AbsoluteSize
			if position.X < panelPosition.X or position.X > panelPosition.X + panelSize.X
				or position.Y < panelPosition.Y or position.Y > panelPosition.Y + panelSize.Y then
				if not busy then
					RollScreen.close()
				end
			end
		end
	end)
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

function RollScreen.open()
	if not gui then
		return
	end
	open = true
	root.Visible = true
	RollScreen.refresh()
	if Screens and Screens.open then
		Screens.open("roll")
	end
end

function RollScreen.close()
	open = false
	autoEnabled = false
	busy = false
	stopSpin()
	stopSound()
	if resultsLayer then
		resultsLayer.Visible = false
	end
	clearCards()
	if root then
		root.Visible = false
	end
	if Screens and Screens.current and Screens.current() == "roll" then
		Screens.close()
	end
end

function RollScreen.toggle()
	if open then
		RollScreen.close()
	else
		RollScreen.open()
	end
end

RollScreen.isOpen = function()
	return open
end

function RollScreen.start()
	buildGui()

	table.insert(connections, State.on(function()
		RollScreen.refresh()
	end))

	table.insert(connections, Net.event(Config.Remotes.RollResult).OnClientEvent:Connect(function(results)
		-- Normalise the payload: the server owns the field names, the animation
		-- only needs these five values.
		if type(results) ~= "table" then
			return
		end
		local normalised = {}
		for _, raw in ipairs(results) do
			if type(raw) == "table" then
				table.insert(normalised, {
					towerId = raw.towerId or raw.id,
					rarity = raw.rarity or "Common",
					shiny = raw.shiny == true,
					isNew = raw.isNew == true or raw.new == true,
					stars = tonumber(raw.stars) or 0,
				})
			end
		end
		if #normalised == 0 then
			return
		end
		-- Auto-roll can deliver results while the panel is closed; still show
		-- the reveal so the player sees what the server gave them.
		if not open then
			RollScreen.open()
		end
		playResults(normalised)
	end))

	table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.Escape or input.KeyCode == Enum.KeyCode.ButtonB then
			if open and not busy then
				RollScreen.close()
			elseif open and busy then
				revealAll()
			end
		end
	end))
	RollScreen.refresh()

	if Screens and Screens.register then
		Screens.register("roll", { open = RollScreen.open, close = RollScreen.close })
	end
end

return RollScreen
