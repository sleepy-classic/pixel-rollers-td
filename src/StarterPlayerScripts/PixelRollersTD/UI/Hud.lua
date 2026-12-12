--[[
	Hud (ModuleScript, client)
	--------------------------------------------------------------------------
	The match HUD, and nothing else. On screen during a wave:

	  top strip   : coins, gems, wave, hearts  (plus the round MENU button)
	  bottom strip: five tower cards, one gold START WAVE button

	Every menu (map, loadout, roll, shop, quests, rank, daily, settings) lives
	in its own sheet and is reached from the MENU button. Nothing floats in a
	corner and nothing is drawn behind a button.

	Layout adapts to the screen: on a landscape phone the START button sits at
	the bottom right of the card row; on a narrow portrait screen it gets its
	own full-width row under the cards. Sizes use scale plus small offsets, so
	nothing runs off the edge.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local GuiService = game:GetService("GuiService")
local TweenService = game:GetService("TweenService")

local UI = script.Parent
local Theme = require(UI:WaitForChild("Theme"))
local Kit = require(UI:WaitForChild("Kit"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Package:WaitForChild("Config"))
local Util = require(Package:WaitForChild("Util"))
local Net = require(Package:WaitForChild("Net"))

local towersOk, Towers = pcall(require, Package:WaitForChild("Towers", 10))
if not towersOk then
	Towers = nil
end

local Hud = {}

local gui
local root
local rootScale
local menuButton
local topStrip
local coinText, gemText, waveText, heartText
local cardsFrame
local startButton
local hintBar
local hintText
local cardButtons = {}
local cardKey = ""
local started = false

Hud.defaultButton = nil

-- ------------------------------------------------------------------- motion --
-- Short motion only: UIScale pulses and colour flashes. No size, position or
-- anchor is touched here, so the phone layout cannot shift.
local lastWave = nil
local lastRunning = nil
local lastTowerCount = nil
local lastBaseHp = nil

local function pulse(button)
	if not button or not button.Parent then
		return
	end
	pcall(function()
		local scale = button:FindFirstChildOfClass("UIScale")
		if not scale then
			scale = Instance.new("UIScale")
			scale.Parent = button
		end
		TweenService:Create(scale, TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Scale = 1.06,
		}):Play()
		task.delay(0.12, function()
			pcall(function()
				TweenService:Create(scale, TweenInfo.new(0.13, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
					Scale = 1,
				}):Play()
			end)
		end)
	end)
end

-- Effects is a sibling module one level up (UI/../Effects). A missing module or
-- a missing screenFlash must never raise an error here.
local effectsModule = nil
local function getEffects()
	if effectsModule ~= nil then
		return effectsModule or nil
	end
	local parent = script.Parent and script.Parent.Parent
	local candidates = {
		parent and parent:FindFirstChild("Effects"),
		script.Parent and script.Parent:FindFirstChild("Effects"),
	}
	for _, module in ipairs(candidates) do
		if module then
			local ok, required = pcall(require, module)
			if ok and type(required) == "table" then
				effectsModule = required
				return effectsModule
			end
		end
	end
	effectsModule = false
	return nil
end

local function baseHitFlash(hp)
	local effects = getEffects()
	if effects and type(effects.screenFlash) == "function" then
		pcall(effects.screenFlash, Kit.colors.red)
	end
	pcall(function()
		if not heartText then
			return
		end
		heartText.TextColor3 = Color3.fromRGB(255, 120, 120)
		task.delay(0.25, function()
			pcall(function()
				if not heartText then
					return
				end
				heartText.TextColor3 = (hp or 0) <= 4 and Kit.colors.red or Kit.colors.white
			end)
		end)
	end)
end

local function popTowerCard(towerId)
	if not towerId then
		return
	end
	for _, card in ipairs(cardButtons) do
		local ok, id = pcall(function()
			return card:GetAttribute("TowerId")
		end)
		if ok and id == towerId then
			pulse(card)
			return
		end
	end
end

-- ------------------------------------------------------------------ helpers --
local function towerById(towerId)
	if Towers and type(Towers.byId) == "table" then
		return Towers.byId[towerId]
	end
	return nil
end

local function openModule(name)
	local moduleScript = script.Parent:FindFirstChild(name) or script.Parent:WaitForChild(name, 5)
	if not moduleScript then
		return nil
	end
	local ok, module = pcall(require, moduleScript)
	if ok and type(module) == "table" then
		return module
	end
	return nil
end

local function openMenu()
	local menu = openModule("MenuSheet")
	if menu and type(menu.open) == "function" then
		local ok, err = pcall(menu.open)
		if not ok then
			warn("[PixelRollersTD] menu failed: " .. tostring(err))
		end
	end
end

local function openRoll()
	local roll = openModule("RollScreen")
	if roll and type(roll.open) == "function" then
		local ok, err = pcall(roll.open)
		if not ok then
			warn("[PixelRollersTD] roll failed: " .. tostring(err))
		end
	end
end

local function armPlacement(towerId)
	local placement = openModule("Placement")
	if placement and type(placement.select) == "function" then
		local ok, err = pcall(placement.select, towerId)
		if not ok then
			warn("[PixelRollersTD] placement failed: " .. tostring(err))
		end
	end
end

-- ------------------------------------------------------------------- chips ---
-- Each chip is as wide as its own text, so four chips fit a phone without
-- overflowing. The word (COINS, GEMS, …) is dropped under 420 px; the icon
-- and the number always stay.
local chipWords = {}
local chipValues = {}
local wideScreen = true

local function chipText(label)
	local value = chipValues[label] or ""
	if wideScreen then
		return (chipWords[label] or "") .. " " .. value
	end
	return value
end

local function showChip(label, value)
	chipValues[label] = tostring(value)
	label.Text = chipText(label)
end

local function chip(parent, order, word, dotColor)
	local holder = Kit.make("Frame", {
		Name = word,
		-- Equal shares of the strip: four chips always fit, whatever the
		-- numbers say. Long values truncate instead of pushing the row off
		-- the screen.
		Size = UDim2.new(0.25, -6, 1, 0),
		BackgroundTransparency = 1,
		LayoutOrder = order,
		ZIndex = 12,
	})

	local dot = Kit.make("Frame", {
		Name = "Dot",
		Size = UDim2.fromOffset(10, 10),
		Position = UDim2.new(0, 0, 0.5, 0),
		AnchorPoint = Vector2.new(0, 0.5),
		BackgroundColor3 = dotColor,
		BorderSizePixel = 0,
		ZIndex = 13,
	})
	Kit.corner(dot, 6)
	dot.Parent = holder

	local text = Kit.make("TextLabel", {
		Name = "Value",
		Size = UDim2.new(1, -16, 1, 0),
		Position = UDim2.fromOffset(14, 0),
		BackgroundTransparency = 1,
		Text = "",
		TextColor3 = Kit.colors.white,
		TextSize = Kit.TEXT,
		Font = Kit.FONT,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		TextTruncate = Enum.TextTruncate.AtEnd,
		ZIndex = 13,
	})
	text.Parent = holder
	holder.Parent = parent

	chipWords[text] = word
	chipValues[text] = ""
	return text
end

-- ------------------------------------------------------------------- layout --
-- The bottom inset holds the phone home bar. Keep every bottom control this
-- many pixels above the screen edge.
local function bottomPadding()
	local ok, _, bottomRight = pcall(function()
		return GuiService:GetGuiInset()
	end)
	if ok and typeof(bottomRight) == "Vector2" then
		return math.max(20, bottomRight.Y + 8)
	end
	return 20
end

local function applyLayout()
	if not root or not startButton or not cardsFrame then
		return
	end
	local camera = workspace.CurrentCamera
	local viewport = camera and camera.ViewportSize or Vector2.new(392, 739)
	if viewport.X <= 100 or viewport.Y <= 100 then
		return
	end

	-- With IgnoreGuiInset off, the GUI space is the screen minus the top bar.
	-- The GUI space can also lag the camera (it reported 800x542 on a 392x739
	-- phone), so the root is pinned to the camera size when the two differ.
	local insetOk, topLeft = pcall(function()
		return GuiService:GetGuiInset()
	end)
	local insetY = (insetOk and typeof(topLeft) == "Vector2") and topLeft.Y or 0
	local target = Vector2.new(viewport.X, math.max(120, viewport.Y - insetY))
	local absolute = root.AbsoluteSize
	if math.abs(absolute.X - target.X) > 8 or math.abs(absolute.Y - target.Y) > 8 then
		root.Size = UDim2.fromOffset(target.X, target.Y)
		warn(string.format(
			"[PixelRollersTD] HUD: GUI space %dx%d, pinned to %dx%d",
			absolute.X, absolute.Y, target.X, target.Y
		))
	end

	local pad = bottomPadding()
	local width = target.X
	wideScreen = width >= 420

	-- Round MENU button, top left, clears the strip by 12 px.
	menuButton.Size = UDim2.fromOffset(Kit.TAP, Kit.TAP)
	menuButton.Position = UDim2.fromOffset(12, 8)

	-- Top strip: starts after the MENU button and never runs past the edge.
	topStrip.Size = UDim2.new(1, -88, 0, 56)
	topStrip.Position = UDim2.new(0, 88, 0, 8)

	-- Tower cards: five equal cards in one row.
	local cardsLift = 108 + (pad - 20)
	cardsFrame.Size = UDim2.new(1, -24, 0, 84)
	cardsFrame.Position = UDim2.new(0, 12, 1, -cardsLift)
	cardsFrame.AnchorPoint = Vector2.new(0, 1)

	-- START WAVE: bottom right, 20 px above the home bar, never off screen.
	startButton.Size = UDim2.new(0.58, 0, 0, 64)
	startButton.Position = UDim2.new(0.42, -12, 1, -pad)
	startButton.AnchorPoint = Vector2.new(0, 1)

	-- Teaching hint sits 8 px above the card row.
	hintBar.Size = UDim2.new(1, -24, 0, 40)
	hintBar.Position = UDim2.new(0, 12, 1, -(cardsLift + 84 + 8))
	hintBar.AnchorPoint = Vector2.new(0, 1)

	for _, card in ipairs(cardButtons) do
		card.Size = UDim2.new(0.2, -6, 1, 0)
		local stars = card:FindFirstChild("Stars")
		if stars then
			stars.Visible = wideScreen
		end
	end

	for label in pairs(chipWords) do
		label.Text = chipText(label)
	end
end

-- ------------------------------------------------------------------- cards ---
local function loadoutList(state)
	local list = {}
	local loadout = state and state.loadout or {}
	for index = 1, 5 do
		list[index] = loadout[index] or ""
	end
	return list
end

local function buildCards(state)
	local list = loadoutList(state)
	local key = table.concat(list, "|")
	if key == cardKey then
		return
	end
	cardKey = key

	for _, card in ipairs(cardButtons) do
		card:Destroy()
	end
	cardButtons = {}

	local hasAny = false
	for _, id in ipairs(list) do
		if id ~= "" then
			hasAny = true
			break
		end
	end

	for index = 1, 5 do
		local towerId = list[index]
		local tower = towerId ~= "" and towerById(towerId) or nil
		local inventory = state and state.inventory or {}
		local owned = towerId ~= "" and inventory[towerId] or nil

		local card = Kit.button(cardsFrame, {
			Name = "Slot" .. index,
			text = "",
			kind = "dark",
			radius = 12,
			size = UDim2.new(0.2, -6, 1, 0),
			order = index,
			onClick = function()
				if towerId ~= "" then
					armPlacement(towerId)
				else
					openRoll()
				end
			end,
		})

		if tower then
			local icon = Theme.towerIcon(tower, 54, owned and owned.shiny == true)
			icon.Position = UDim2.new(0.5, 0, 0.5, -6)
			icon.AnchorPoint = Vector2.new(0.5, 0.5)
			icon.Parent = card

			local stars = (owned and owned.stars) or 0
			local starsLabel = Kit.text(card, {
				name = "Stars",
				text = stars > 0 and string.rep("*", math.min(5, stars)) or tower.rarity,
				textSize = Kit.TEXT,
				color = stars > 0 and Kit.colors.gold or Kit.colors.muted,
				size = UDim2.new(1, -4, 0, 22),
				position = UDim2.new(0, 2, 1, -24),
				align = Enum.TextXAlignment.Center,
			})
			-- A phone card is 68 px wide: no room for a label under 420 px.
			starsLabel.Visible = wideScreen
		else
			-- Never the word EMPTY: an empty slot invites a roll instead.
			Kit.text(card, {
				name = "Empty",
				text = hasAny and "+" or "ROLL",
				textSize = hasAny and Kit.TEXT_BIG or Kit.TEXT,
				color = Kit.colors.gold,
				size = UDim2.fromScale(1, 1),
				align = Enum.TextXAlignment.Center,
				verticalAlign = Enum.TextYAlignment.Center,
			})
		end

		pcall(function()
			-- Remember which tower this card shows, so a placement can pop it.
			card:SetAttribute("TowerId", towerId)
		end)
		table.insert(cardButtons, card)
	end

	-- The teaching hint only shows while the loadout has no towers at all.
	hintBar.Visible = not hasAny
end

-- ------------------------------------------------------------------ refresh --
local function refresh(state)
	state = state or State.get() or {}
	showChip(coinText, Util.formatNumber(state.coins or 0))
	showChip(gemText, Util.formatNumber(state.gems or 0))

	local match = state.match
	if match then
		if match.endless then
			showChip(waveText, tostring(match.wave or 0))
		else
			showChip(waveText, string.format("%d/%d", match.wave or 0, Config.Gameplay.MaxWave))
		end
		showChip(heartText, tostring(math.max(0, match.baseHp or 0)))
		heartText.TextColor3 = (match.baseHp or 0) <= 4 and Kit.colors.red or Kit.colors.white
		if match.running then
			startButton.Text = string.format("WAVE %d", match.wave or 0)
			startButton.BackgroundTransparency = 0.45
		else
			startButton.Text = "START WAVE"
			startButton.BackgroundTransparency = 0
		end
	else
		showChip(waveText, string.format("0/%d", Config.Gameplay.MaxWave))
		showChip(heartText, tostring(Config.Gameplay.BaseHealth))
		heartText.TextColor3 = Kit.colors.white
		startButton.Text = "START WAVE"
		startButton.BackgroundTransparency = 0
	end

	buildCards(state)

	-- Motion, from the previous snapshot. A first snapshot sets the counters and
	-- pops nothing.
	local towerCount = 0
	local newestTowerId = nil
	if match and type(match.towers) == "table" then
		towerCount = #match.towers
		local newest = match.towers[towerCount]
		if type(newest) == "table" then
			newestTowerId = newest.towerId or newest.id
		end
	end
	local running = match ~= nil and match.running == true
	local wave = tonumber(match and match.wave) or 0
	local baseHp = match and tonumber(match.baseHp) or nil

	if lastRunning ~= nil then
		if running and lastRunning ~= true then
			pulse(startButton)
		elseif wave > (lastWave or 0) then
			pulse(startButton)
		end
		if towerCount > (lastTowerCount or 0) then
			popTowerCard(newestTowerId)
		end
		if baseHp and lastBaseHp and baseHp < lastBaseHp then
			baseHitFlash(baseHp)
		end
	end

	lastRunning = running
	lastWave = wave
	lastTowerCount = towerCount
	if baseHp then
		lastBaseHp = baseHp
	end
end

-- -------------------------------------------------------------------- build --
function Hud.setScale(_scale)
	-- The HUD is already scale based; a UIScale below 1 would push the text
	-- under 18 px, so it is ignored. Re-layout on viewport changes instead.
	applyLayout()
end

-- One bad property in one widget must never remove the whole HUD. Each part
-- runs in its own pcall and logs its name, so the rest still builds.
local function step(name, fn)
	local ok, err = pcall(fn)
	if not ok then
		warn("[PixelRollersTD] HUD part failed: " .. name .. ": " .. tostring(err))
	end
	return ok
end

local function build()
	gui = Theme.gui()
	gui.IgnoreGuiInset = false

	root = Kit.make("Frame", {
		Name = "Hud",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		ZIndex = 10,
	})
	root.Parent = gui

	rootScale = Instance.new("UIScale")
	rootScale.Scale = 1
	rootScale.Parent = root

	-- Round MENU button, top left.
	step("menu button", function()
	menuButton = Kit.action(root, {
		Name = "Menu",
		text = "MENU",
		textSize = Kit.TEXT,
		size = UDim2.fromOffset(Kit.TAP, Kit.TAP),
		position = UDim2.fromOffset(12, 8),
		radius = Kit.TAP / 2,
		onClick = openMenu,
	})
	menuButton.TextScaled = true
	Hud.defaultButton = menuButton
	end)

	-- Top strip: coins, gems, wave, hearts.
	step("top strip", function()
	topStrip = Kit.panel(root, {
		Name = "TopStrip",
		size = UDim2.new(1, -88, 0, 56),
		position = UDim2.fromOffset(88, 8),
		color = Kit.colors.ink,
		transparency = 0.12,
		radius = 14,
	})
	local stripList = Instance.new("UIListLayout")
	stripList.FillDirection = Enum.FillDirection.Horizontal
	stripList.Padding = UDim.new(0, 6)
	stripList.SortOrder = Enum.SortOrder.LayoutOrder
	stripList.Parent = topStrip

	local stripPadding = Instance.new("UIPadding")
	stripPadding.PaddingLeft = UDim.new(0, 8)
	stripPadding.PaddingRight = UDim.new(0, 8)
	stripPadding.Parent = topStrip

	coinText = chip(topStrip, 1, "Coins", Kit.colors.gold)
	gemText = chip(topStrip, 2, "Gems", Kit.colors.blue)
	waveText = chip(topStrip, 3, "Wave", Kit.colors.white)
	heartText = chip(topStrip, 4, "Hearts", Kit.colors.red)
	end)

	-- Bottom strip: five tower cards.
	step("tower cards", function()
	cardsFrame = Kit.make("Frame", {
		Name = "Cards",
		Size = UDim2.new(1, -24, 0, 84),
		Position = UDim2.new(0, 12, 1, -108),
		AnchorPoint = Vector2.new(0, 1),
		BackgroundTransparency = 1,
		ZIndex = 12,
	})
	cardsFrame.Parent = root

	local cardList = Instance.new("UIListLayout")
	cardList.FillDirection = Enum.FillDirection.Horizontal
	cardList.Padding = UDim.new(0, 6)
	cardList.SortOrder = Enum.SortOrder.LayoutOrder
	cardList.Parent = cardsFrame
	end)

	-- One gold action button.
	step("start button", function()
	startButton = Kit.action(root, {
		Name = "StartWave",
		text = "START WAVE",
		textSize = Kit.TEXT_BIG,
		size = UDim2.new(0.58, 0, 0, 64),
		position = UDim2.new(0.42, -12, 1, -20),
		anchor = Vector2.new(0, 1),
		onClick = function()
			local state = State.get() or {}
			if state.match and state.match.running then
				return
			end
			Net.fire(Config.Remotes.StartWave)
		end,
	})
	end)

	-- Teaching hint: arrow back to the MENU (which holds ROLL).
	step("roll hint", function()
	hintBar = Kit.action(root, {
		Name = "RollHint",
		text = "<  ROLL A TOWER",
		textSize = Kit.TEXT,
		size = UDim2.new(1, -24, 0, 40),
		position = UDim2.new(0, 12, 1, -200),
		anchor = Vector2.new(0, 1),
		onClick = function()
			openRoll()
		end,
	})
	hintBar.Visible = false
	end)

	step("layout", applyLayout)
	step("refresh", function()
		refresh(State.get())
	end)

	if workspace.CurrentCamera then
		workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(applyLayout)
	end
end

function Hud.start()
	if started then
		return
	end
	started = true

	local ok, err = pcall(build)
	if not ok then
		warn("[PixelRollersTD] HUD build failed: " .. tostring(err))
	end
	if not root then
		warn("[PixelRollersTD] HUD root is missing; the HUD cannot draw")
	end

	State.on(function(snapshot)
		local okRefresh, errRefresh = pcall(refresh, snapshot)
		if not okRefresh then
			warn("[PixelRollersTD] HUD refresh failed: " .. tostring(errRefresh))
		end
	end)
end

-- Kept for the old callers: Hud.openMenu() opens the menu sheet.
function Hud.openMenu()
	openMenu()
end

-- Gamepad users need one entry point; MENU is it.
function Hud.focusDefault()
	local ok = pcall(function()
		GuiService.SelectedObject = menuButton
	end)
	return ok
end

return Hud
