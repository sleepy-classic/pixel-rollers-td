--[[
	Hud (ModuleScript, client)
	--------------------------------------------------------------------------
	The match HUD, and nothing else. The screen is split into three bands:

	  top strip    : one thin panel (56 px) with a small menu button and four
	                 chips: coins, gems, wave, hearts
	  board        : the whole middle of the screen. No HUD element is drawn
	                 there. The camera fits the whole path into this band.
	  bottom bar   : one compact panel with a status line, five equal tower
	                 cards (8 px gaps) and one action row (SPEED + START WAVE /
	                 AUTO NEXT / NEW RUN).

	The rectangle maths lives in `HudLayout`, so the HUD and the layout check
	always agree. `Hud.layoutFor(w, h)` lays the HUD out for any screen size and
	`Hud.boardRect()` returns the board band the camera must fill.

	Every menu (map, loadout, roll, shop, quests, rank, daily, settings) is its
	own sheet reached from the menu button. Nothing floats over the board except
	the short wave banner and the end card.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local GuiService = game:GetService("GuiService")
local TweenService = game:GetService("TweenService")

local UI = script.Parent
local Theme = require(UI:WaitForChild("Theme"))
local Kit = require(UI:WaitForChild("Kit"))
local HudLayout = require(UI:WaitForChild("HudLayout"))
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
local menuButton
local topStrip
local bottomBar
local statusText
local coinText, gemText, waveText, heartText
local chipHolders = {}
local startButton
local speedButton
local cardButtons = {}
local cardKey = ""
local started = false
local layoutCache = nil
local testSize = nil

local hasLoadout = false
local endScreen
local endPanel
local endTitle
local endWave
local endBest
local endNote

Hud.defaultButton = nil
Hud.TOP_H = HudLayout.TOP_H
Hud.BAR_H = HudLayout.BAR_H

-- ------------------------------------------------------------------- motion --
local lastWave = nil
local lastRunning = nil
local lastTowerCount = nil
local lastBaseHp = nil
local lastIntermission = nil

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
-- A chip is a dot plus a number. The word is added only when the chip has room
-- for it (a tablet), so a 360 px phone never clips a label.
local chipWords = {}
local chipValues = {}
local showWords = false

local function chipText(label)
	local value = chipValues[label] or ""
	if showWords then
		return (chipWords[label] or "") .. " " .. value
	end
	return value
end

local function showChip(label, value)
	if not label then
		return
	end
	chipValues[label] = tostring(value)
	label.Text = chipText(label)
end

-- ------------------------------------------------------------------- layout --
local function screenSize()
	if testSize then
		return testSize.X, testSize.Y
	end
	local size = root and root.AbsoluteSize or Vector2.new(0, 0)
	return size.X, size.Y
end

local function placeIn(parent, rect, parentRect)
	parent.Size = UDim2.fromOffset(rect.w, rect.h)
	parent.Position = UDim2.fromOffset(rect.x - parentRect.x, rect.y - parentRect.y)
end

local function placeCards()
	if not layoutCache then
		return
	end
	for index, card in ipairs(cardButtons) do
		local rect = layoutCache.cards[index]
		if rect then
			placeIn(card, rect, layoutCache.bar)
			local iconRect, nameRect, costRect = HudLayout.cardInner(rect)
			local icon = card:FindFirstChild("Icon")
			if icon then
				icon.Position = UDim2.fromOffset(iconRect.x - rect.x, iconRect.y - rect.y)
				if icon:IsA("TextLabel") then
					icon.Size = UDim2.fromOffset(iconRect.w, iconRect.h)
				end
			end
			local name = card:FindFirstChild("Name")
			if name then
				name.Position = UDim2.fromOffset(nameRect.x - rect.x, nameRect.y - rect.y)
				name.Size = UDim2.fromOffset(nameRect.w, nameRect.h)
			end
			local cost = card:FindFirstChild("Cost")
			if cost then
				cost.Position = UDim2.fromOffset(costRect.x - rect.x, costRect.y - rect.y)
				cost.Size = UDim2.fromOffset(costRect.w, costRect.h)
			end
		end
	end
end

local function applyLayout()
	if not root or not topStrip or not bottomBar then
		return
	end
	local width, height = screenSize()
	if width < 100 or height < 100 then
		return
	end

	local L = HudLayout.layout(width, height)
	layoutCache = L
	showWords = width >= 620

	placeIn(topStrip, L.strip, { x = 0, y = 0, w = width, h = height })
	placeIn(menuButton, L.menu, L.strip)
	for index, holder in ipairs(chipHolders) do
		local rect = L.chips[index]
		if rect then
			placeIn(holder, rect, L.strip)
		end
	end
	placeIn(bottomBar, L.bar, { x = 0, y = 0, w = width, h = height })
	placeIn(statusText, L.status, L.bar)
	placeIn(speedButton, L.speed, L.bar)
	placeIn(startButton, L.start, L.bar)
	placeCards()

	-- A 60 px card has room for the icon and the cost, not a six-letter name.
	-- The name appears only on a tablet, where the card is wide enough.
	local showCardNames = width >= 620
	for _, card in ipairs(cardButtons) do
		local name = card:FindFirstChild("Name")
		if name then
			local towerId = card:GetAttribute("TowerId")
			name.Visible = showCardNames or towerId == ""
		end
	end

	for label in pairs(chipWords) do
		label.Text = chipText(label)
	end

	if endPanel then
		local scale = endPanel:FindFirstChild("EndScale")
		if scale then
			scale.Scale = math.clamp((height - 40) / 380, 0.6, 1)
		end
	end
end

-- Lay the HUD out for a given screen size (the layout check uses this), or
-- pass nil to return to the live screen.
function Hud.layoutFor(width, height)
	if width and height then
		testSize = Vector2.new(width, height)
		if root then
			root.Size = UDim2.fromOffset(width, height)
		end
	else
		testSize = nil
		if root then
			root.Size = UDim2.fromScale(1, 1)
		end
	end
	applyLayout()
end

-- The board band in screen pixels: x, y, width, height. The camera fits the
-- whole path inside this rectangle.
function Hud.boardRect()
	local b = layoutCache and layoutCache.board
	if not b then
		return 0, HudLayout.TOP_H, 360, 400
	end
	local absolute = root and root.AbsolutePosition or Vector2.new(0, 0)
	return absolute.X + b.x, absolute.Y + b.y, b.w, b.h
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

local function shortName(name)
	if type(name) ~= "string" then
		return "TOWER"
	end
	local first = string.match(name, "^%S+")
	return string.upper(first or name)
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
	hasLoadout = hasAny

	for index = 1, 5 do
		local towerId = list[index]
		local tower = towerId ~= "" and towerById(towerId) or nil
		local inventory = state and state.inventory or {}
		local owned = towerId ~= "" and inventory[towerId] or nil

		local card = Kit.button(bottomBar, {
			Name = "Slot" .. index,
			text = "",
			kind = "dark",
			radius = 10,
			size = UDim2.fromOffset(60, HudLayout.CARD_H),
			min = HudLayout.ACTION_H,
			onClick = function()
				if towerId ~= "" then
					armPlacement(towerId)
				else
					openRoll()
				end
			end,
		})

		
		if tower then
			local iconSize = 30
			local icon = Theme.towerIcon(tower, iconSize, owned and owned.shiny == true)
			icon.Name = "Icon"
			icon.AnchorPoint = Vector2.new(0, 0)
			icon.Parent = card

			Kit.text(card, {
				name = "Name",
				text = shortName(tower.name),
				textSize = Kit.TEXT,
				scaled = true,
				color = Kit.colors.text,
				align = Enum.TextXAlignment.Center,
			})
			Kit.text(card, {
				name = "Cost",
				text = tostring(math.floor(tonumber(tower.cost) or 0)),
				textSize = 16,
				scaled = true,
				color = Kit.colors.gold,
				align = Enum.TextXAlignment.Center,
			})
		else
			-- Never the word EMPTY: an empty slot invites a roll instead.
			Kit.text(card, {
				name = "Icon",
				text = "+",
				textSize = 26,
				scaled = true,
				color = Kit.colors.gold,
				align = Enum.TextXAlignment.Center,
			})
			Kit.text(card, {
				name = "Name",
				text = "ROLL",
				textSize = Kit.TEXT,
				scaled = true,
				color = Kit.colors.gold,
				align = Enum.TextXAlignment.Center,
			})
		end

		pcall(function()
			card:SetAttribute("TowerId", towerId)
		end)
		table.insert(cardButtons, card)
	end

	placeCards()

	-- Keep the name label in step with the current width when cards rebuild.
	local showCardNames = layoutCache ~= nil and layoutCache.width >= 620
	for _, card in ipairs(cardButtons) do
		local name = card:FindFirstChild("Name")
		if name then
			name.Visible = showCardNames or card:GetAttribute("TowerId") == ""
		end
	end
end

-- ------------------------------------------------------------------ refresh --
local function previewLine(preview)
	local parts = {}
	for index = 1, math.min(#preview, 2) do
		local entry = preview[index]
		if type(entry) == "table" then
			local name = tostring(entry.name or entry.id or "ENEMY")
			local count = math.floor(tonumber(entry.count) or 1)
			parts[#parts + 1] = string.format("%d %s", count, name)
		end
	end
	local extra = #preview - 2
	if extra > 0 then
		parts[#parts + 1] = string.format("+%d", extra)
	end
	if #parts == 0 then
		return "NEXT WAVE"
	end
	return "NEXT  " .. table.concat(parts, "  ·  ")
end

local function refreshSpeed(match)
	if not speedButton then
		return
	end
	local speed = tonumber(match and match.speed) or 1
	speedButton.Visible = match ~= nil
	speedButton.Text = string.format("SPEED %dx", speed)
	speedButton.TextColor3 = speed >= 2 and Kit.colors.gold or Kit.colors.text
end

local function refreshStatus(match)
	if not statusText then
		return
	end
	if not hasLoadout then
		statusText.Text = "ROLL A TOWER TO START"
		statusText.TextColor3 = Kit.colors.gold
		return
	end
	local preview = match and match.preview
	local show = match ~= nil and match.phase ~= "ended" and type(preview) == "table" and #preview > 0
	if show then
		statusText.Text = previewLine(preview)
		statusText.TextColor3 = Kit.colors.muted
	else
		statusText.Text = match and match.running and "WAVE RUNNING" or "BUILD PHASE"
		statusText.TextColor3 = Kit.colors.muted
	end
end

local function popEndCard()
	if not endPanel then
		return
	end
	pcall(function()
		local pop = endPanel:FindFirstChild("Pop")
		if not pop then
			pop = Instance.new("UIScale")
			pop.Name = "Pop"
			pop.Parent = endPanel
		end
		pop.Scale = 0.86
		TweenService:Create(
			pop,
			TweenInfo.new(0.16, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			{ Scale = 1 }
		):Play()
	end)
end

local function refreshEndScreen(state, match)
	if not endScreen then
		return
	end
	local ended = match ~= nil and match.phase == "ended"
	local appeared = ended and not endScreen.Visible
	endScreen.Visible = ended
	if not ended then
		return
	end
	if appeared then
		popEndCard()
	end

	local wave = math.floor(tonumber(match.wave) or 0)
	local hp = math.floor(tonumber(match.baseHp) or 0)
	local won = hp > 0
	if endTitle then
		endTitle.Text = won and "VICTORY" or "DEFEAT"
		endTitle.TextColor3 = won and Kit.colors.gold or Kit.colors.red
	end
	if endWave then
		endWave.Text = string.format("REACHED WAVE %d", wave)
	end
	if endBest then
		local mapId = match.mapId
		local best
		if match.endless and type(state.endlessBests) == "table" and mapId then
			best = tonumber(state.endlessBests[mapId])
		end
		if not best and type(state.mapBests) == "table" and mapId then
			best = tonumber(state.mapBests[mapId])
		end
		best = math.floor(best or tonumber(state.bestWave) or 0)
		endBest.Text = string.format(match.endless and "BEST ENDLESS %d" or "BEST WAVE %d", best)
	end
	if endNote then
		local modifier = type(match.modifier) == "table" and tostring(match.modifier.name or "") or ""
		if match.endless then
			endNote.Text = modifier ~= "" and ("ENDLESS  ·  " .. modifier) or "ENDLESS RUN"
		else
			endNote.Text = modifier
		end
	end
end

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

		if match.phase == "ended" then
			startButton.Text = "NEW RUN"
			startButton.BackgroundTransparency = 0
		elseif match.running and not match.intermission then
			startButton.Text = match.autoNext and "AUTO NEXT ON" or "AUTO NEXT"
			startButton.BackgroundTransparency = match.autoNext and 0 or 0.45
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
	refreshSpeed(match)
	refreshStatus(match)
	refreshEndScreen(state, match)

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
		if wave > (lastWave or 0) then
			local effects = getEffects()
			if effects and type(effects.waveBanner) == "function" then
				local modifier = type(match and match.modifier) == "table"
					and tostring(match.modifier.name or "") or ""
				pcall(effects.waveBanner, "WAVE " .. tostring(wave), modifier)
			end
		end
		local intermission = match ~= nil and match.intermission == true
		if lastIntermission ~= nil and intermission and not lastIntermission and coinText then
			coinText.TextColor3 = Kit.colors.gold
			TweenService:Create(
				coinText,
				TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ TextColor3 = Kit.colors.white }
			):Play()
		end
		lastIntermission = intermission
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
	applyLayout()
end

local function step(name, fn)
	local ok, err = pcall(fn)
	if not ok then
		warn("[PixelRollersTD] HUD part failed: " .. name .. ": " .. tostring(err))
	end
	return ok
end

local function buildChip(parent, order, word, dotColor)
	local holder = Kit.make("Frame", {
		Name = word,
		BackgroundTransparency = 1,
		ZIndex = 12,
	})
	holder.Parent = parent
	chipHolders[order] = holder

	local dot = Kit.make("Frame", {
		Name = "Dot",
		Size = UDim2.fromOffset(8, 8),
		Position = UDim2.new(0, 6, 0.5, 0),
		AnchorPoint = Vector2.new(0, 0.5),
		BackgroundColor3 = dotColor,
		BorderSizePixel = 0,
		ZIndex = 13,
	})
	Kit.corner(dot, 4)
	dot.Parent = holder

	local text = Kit.text(holder, {
		name = "Value",
		text = "",
		textSize = Kit.TEXT,
		scaled = true,
		color = Kit.colors.white,
		size = UDim2.new(1, -24, 1, 0),
		position = UDim2.fromOffset(18, 0),
		align = Enum.TextXAlignment.Left,
		z = 13,
	})
	chipWords[text] = word
	chipValues[text] = ""
	return text
end

local function build()
	gui = Theme.gui()
	gui.IgnoreGuiInset = false
	pcall(function()
		gui.ClipToDeviceSafeArea = true
	end)
	-- DeviceSafeInsets makes the GUI area itself the safe area, so the board
	-- band never sits under a notch or the home bar.
	pcall(function()
		gui.ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets
	end)

	root = Kit.make("Frame", {
		Name = "Hud",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		ZIndex = 10,
	})
	root.Parent = gui

	-- One thin top strip. The menu button lives inside it.
	step("top strip", function()
		topStrip = Kit.panel(root, {
			Name = "TopStrip",
			size = UDim2.new(1, -12, 0, HudLayout.TOP_H),
			position = UDim2.fromOffset(6, 0),
			color = Kit.colors.ink,
			transparency = 0.1,
			radius = 12,
		})

		menuButton = Kit.button(topStrip, {
			Name = "Menu",
			text = "",
			kind = "dark",
			radius = 20,
			size = UDim2.fromOffset(HudLayout.MENU, HudLayout.MENU),
			min = HudLayout.MENU,
			onClick = openMenu,
		})
		for line = 1, 3 do
			Kit.make("Frame", {
				Name = "MenuBar" .. line,
				Size = UDim2.fromOffset(18, 3),
				Position = UDim2.fromOffset(13, 12 + (line - 1) * 7),
				BackgroundColor3 = Kit.colors.gold,
				BorderSizePixel = 0,
				ZIndex = 14,
			}).Parent = menuButton
		end
		Hud.defaultButton = menuButton

		coinText = buildChip(topStrip, 1, "Coins", Kit.colors.gold)
		gemText = buildChip(topStrip, 2, "Gems", Kit.colors.blue)
		waveText = buildChip(topStrip, 3, "Wave", Kit.colors.white)
		heartText = buildChip(topStrip, 4, "Hearts", Kit.colors.red)
	end)

	-- One compact bottom bar: status, five cards, one action row.
	step("bottom bar", function()
		bottomBar = Kit.panel(root, {
			Name = "BottomBar",
			size = UDim2.new(1, -12, 0, HudLayout.BAR_H),
			position = UDim2.new(0, 6, 1, -6 - HudLayout.BAR_H),
			color = Kit.colors.ink,
			transparency = 0.08,
			radius = 16,
		})

		statusText = Kit.text(bottomBar, {
			name = "Status",
			text = "",
			textSize = 17,
			scaled = true,
			color = Kit.colors.muted,
			size = UDim2.new(1, -16, 0, 22),
			position = UDim2.fromOffset(8, 6),
			align = Enum.TextXAlignment.Center,
		})

		speedButton = Kit.button(bottomBar, {
			Name = "Speed",
			text = "SPEED 1x",
			textSize = Kit.TEXT,
			textScaled = true,
			kind = "dark",
			radius = 12,
			size = UDim2.fromOffset(96, HudLayout.ACTION_H),
			min = HudLayout.ACTION_H,
			onClick = function()
				local state = State.get() or {}
				local match = state.match
				if not match then
					return
				end
				local current = tonumber(match.speed) or 1
				Net.fire(Config.Remotes.SetSpeed, current >= 2 and 1 or 2)
				pulse(speedButton)
			end,
		})
		speedButton.Visible = false

		startButton = Kit.action(bottomBar, {
			Name = "StartWave",
			text = "START WAVE",
			textSize = Kit.TEXT_BIG,
			textScaled = true,
			size = UDim2.new(1, -112, 0, HudLayout.ACTION_H),
			min = HudLayout.ACTION_H,
			onClick = function()
				local state = State.get() or {}
				local match = state.match
				if match and match.running and not match.intermission and match.phase ~= "ended" then
					Net.fire(Config.Remotes.AutoNext, true)
					pulse(startButton)
					return
				end
				Net.fire(Config.Remotes.StartWave)
			end,
		})
	end)

	-- End screen overlay. It is a child of the ScreenGui, not of the HUD root,
	-- and it is modal: the layout check skips a full-screen element named
	-- Backdrop, exactly like a sheet.
	step("end screen", function()
		endScreen = Kit.make("Frame", {
			Name = "Backdrop",
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = Kit.colors.ink,
			BackgroundTransparency = 0.25,
			BorderSizePixel = 0,
			Visible = false,
			ZIndex = 60,
		})
		endScreen.Parent = gui

		local backdrop = Kit.make("TextButton", {
			Name = "Backdrop",
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			Selectable = false,
			ZIndex = 61,
		})
		backdrop.Parent = endScreen

		endPanel = Kit.panel(endScreen, {
			Name = "EndPanel",
			size = UDim2.new(1, -48, 0, 380),
			position = UDim2.fromScale(0.5, 0.5),
			anchor = Vector2.new(0.5, 0.5),
			color = Kit.colors.panel,
			strokeColor = Kit.colors.goldDark,
			strokeThickness = 2,
			z = 62,
		})
		local endScale = Kit.make("UIScale", { Name = "EndScale", Scale = 1 })
		endScale.Parent = endPanel

		endTitle = Kit.text(endPanel, {
			Name = "Title",
			text = "BASE DOWN",
			textSize = Kit.TEXT_HUGE,
			color = Kit.colors.red,
			size = UDim2.new(1, -24, 0, 44),
			position = UDim2.fromOffset(12, 18),
			align = Enum.TextXAlignment.Center,
			z = 63,
		})
		endWave = Kit.text(endPanel, {
			Name = "Wave",
			text = "REACHED WAVE 0",
			textSize = Kit.TEXT_BIG,
			color = Kit.colors.white,
			size = UDim2.new(1, -24, 0, 28),
			position = UDim2.fromOffset(12, 68),
			align = Enum.TextXAlignment.Center,
			z = 63,
		})
		endBest = Kit.text(endPanel, {
			Name = "Best",
			text = "BEST WAVE 0",
			textSize = Kit.TEXT,
			color = Kit.colors.gold,
			size = UDim2.new(1, -24, 0, 28),
			position = UDim2.fromOffset(12, 100),
			align = Enum.TextXAlignment.Center,
			z = 63,
		})
		endNote = Kit.text(endPanel, {
			Name = "Note",
			text = "",
			textSize = Kit.TEXT,
			color = Kit.colors.muted,
			size = UDim2.new(1, -24, 0, 24),
			position = UDim2.fromOffset(12, 132),
			align = Enum.TextXAlignment.Center,
			z = 63,
		})
		Kit.action(endPanel, {
			Name = "Retry",
			text = "RETRY",
			textSize = Kit.TEXT_BIG,
			textScaled = true,
			size = UDim2.new(1, -32, 0, 64),
			position = UDim2.fromOffset(16, 172),
			z = 63,
			onClick = function()
				Net.fire(Config.Remotes.StartWave)
				if endScreen then
					endScreen.Visible = false
				end
			end,
		})
		Kit.button(endPanel, {
			Name = "Maps",
			text = "CHANGE MAP",
			textSize = Kit.TEXT,
			textScaled = true,
			kind = "dark",
			size = UDim2.new(1, -32, 0, 64),
			position = UDim2.fromOffset(16, 248),
			z = 63,
			onClick = function()
				local maps = openModule("MapSheet")
				if maps and type(maps.open) == "function" then
					pcall(maps.open)
				end
			end,
		})
	end)

	step("cards", function()
		buildCards(State.get())
	end)
	step("layout", applyLayout)
	step("refresh", function()
		refresh(State.get())
	end)

	-- First real size may not be known at build time. Wait for it, then lay
	-- out once. Viewport changes are handled by the signal below.
	task.spawn(function()
		for _ = 1, 25 do
			local size = root.AbsoluteSize
			if size.X > 100 and size.Y > 100 then
				applyLayout()
				return
			end
			task.wait(0.2)
		end
	end)

	local camera = workspace.CurrentCamera
	if camera then
		camera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			if not testSize then
				task.defer(applyLayout)
			end
		end)
	end
end

function Hud.start()
	if started then
		return
	end
	started = true

	local effects = getEffects()
	if effects and type(effects.setCoinTarget) == "function" then
		pcall(effects.setCoinTarget, function()
			if not coinText or not coinText.Parent then
				return Vector2.new(90, 34)
			end
			local point = coinText.AbsolutePosition
			local size = coinText.AbsoluteSize
			return Vector2.new(point.X + size.X * 0.5, point.Y + size.Y * 0.5)
		end)
	end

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

function Hud.openMenu()
	openMenu()
end

function Hud.focusDefault()
	local ok = pcall(function()
		GuiService.SelectedObject = menuButton
	end)
	return ok
end

return Hud
