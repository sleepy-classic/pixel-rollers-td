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

-- In-match additions. They live in empty space (bottom left) and in the slot
-- the teaching hint uses, so the fixed phone layout never moves.
local speedButton
local previewBar
local previewText
local hasLoadout = false
local endScreen
local endPanel
local endTitle
local endWave
local endBest
local endNote

Hud.defaultButton = nil

-- ------------------------------------------------------------------- motion --
-- Short motion only: UIScale pulses and colour flashes. No size, position or
-- anchor is touched here, so the phone layout cannot shift.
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

	-- 2x speed: bottom left, same padding as START, never under it. At 392 px
	-- it ends at ~137 px and START begins at ~153 px.
	if speedButton then
		speedButton.Size = UDim2.new(0.34, -8, 0, 64)
		speedButton.Position = UDim2.new(0, 12, 1, -pad)
		speedButton.AnchorPoint = Vector2.new(0, 1)
	end

	-- Wave preview: the hint slot, 8 px above the cards. Only one of the two
	-- bars is ever visible, so they cannot overlap.
	if previewBar then
		previewBar.Size = UDim2.new(1, -24, 0, 40)
		previewBar.Position = UDim2.new(0, 12, 1, -(cardsLift + 84 + 8))
		previewBar.AnchorPoint = Vector2.new(0, 1)
	end

	if endPanel then
		local scale = endPanel:FindFirstChild("EndScale")
		if scale then
			scale.Scale = math.clamp((target.Y - 40) / 380, 0.6, 1)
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
	hasLoadout = hasAny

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
-- "NEXT 4 Runner · 2 Tank" from the server preview. Never longer than the
-- bar: long waves are cut at three groups plus a +N tail.
local function previewLine(preview)
	local parts = {}
	for index = 1, math.min(#preview, 3) do
		local entry = preview[index]
		if type(entry) == "table" then
			local name = tostring(entry.name or entry.id or "ENEMY")
			local count = math.floor(tonumber(entry.count) or 1)
			parts[#parts + 1] = string.format("%d %s", count, name)
		end
	end
	local extra = #preview - 3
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
	if not match then
		speedButton.Visible = false
		return
	end
	speedButton.Visible = true
	speedButton.Text = string.format("SPEED %dx", speed)
	speedButton.TextColor3 = speed >= 2 and Kit.colors.gold or Kit.colors.text
end

local function refreshPreview(match)
	if not previewBar then
		return
	end
	local preview = match and match.preview
	local show = hasLoadout and match ~= nil and match.phase ~= "ended"
		show = show and type(preview) == "table" and #preview > 0
	previewBar.Visible = show == true
	if show and previewText then
		previewText.Text = previewLine(preview)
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
		-- Show the saved best for this map: the endless best on an endless run,
		-- otherwise the designed-match best. The global best is the fallback.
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

		local ended = match.phase == "ended"
		if ended then
			-- The end screen owns the screen from here; START becomes a retry.
			startButton.Text = "NEW RUN"
			startButton.BackgroundTransparency = 0
		elseif match.running and not match.intermission then
			-- A wave is walking: the button arms the next wave instead of
			-- doing nothing. The server starts it the moment this one clears.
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

	-- Cards first: they decide whether the teaching hint or the wave preview
	-- owns the strip above them.
	buildCards(state)
	refreshSpeed(match)
	refreshPreview(match)
	refreshEndScreen(state, match)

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
		-- A new wave number means it just began: a short banner slides in.
		if wave > (lastWave or 0) then
			local effects = getEffects()
			if effects and type(effects.waveBanner) == "function" then
				local modifier = type(match and match.modifier) == "table"
					and tostring(match.modifier.short or match.modifier.name or "") or ""
				pcall(effects.waveBanner, "WAVE " .. tostring(wave), modifier)
			end
		end
		-- A wave that just ended pays its reward: the coin counter flashes gold.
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
			local match = state.match
			if match and match.running and not match.intermission and match.phase ~= "ended" then
				-- Mid-wave: arm the next wave.
				Net.fire(Config.Remotes.AutoNext, true)
				pulse(startButton)
				return
			end
			Net.fire(Config.Remotes.StartWave)
		end,
	})
	end)

	-- 2x speed toggle, bottom left. The server owns the value; this only asks.
	step("speed button", function()
	speedButton = Kit.button(root, {
		Name = "Speed",
		text = "SPEED 1x",
		textSize = Kit.TEXT,
		kind = "dark",
		radius = 14,
		size = UDim2.new(0.34, -8, 0, 64),
		position = UDim2.new(0, 12, 1, -20),
		anchor = Vector2.new(0, 1),
		onClick = function()
			local state = State.get() or {}
			local match = state.match
			if not match then
				return
			end
			local current = tonumber(match.speed) or 1
			local nextSpeed = current >= 2 and 1 or 2
			Net.fire(Config.Remotes.SetSpeed, nextSpeed)
			pulse(speedButton)
		end,
	})
	speedButton.Visible = false
	end)

	-- Wave preview strip in the hint slot. Read only, never a button.
	step("wave preview", function()
	previewBar = Kit.make("Frame", {
		Name = "WavePreview",
		Size = UDim2.new(1, -24, 0, 40),
		Position = UDim2.new(0, 12, 1, -200),
		AnchorPoint = Vector2.new(0, 1),
		BackgroundColor3 = Kit.colors.ink,
		BackgroundTransparency = 0.08,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 12,
	})
	Kit.corner(previewBar, 12)
	Kit.stroke(previewBar, Kit.colors.stroke, 1.5)
	previewBar.Parent = root
	previewText = Kit.text(previewBar, {
		Name = "Text",
		text = "",
		textSize = Kit.TEXT,
		color = Kit.colors.muted,
		size = UDim2.new(1, -16, 1, 0),
		position = UDim2.fromOffset(8, 0),
		verticalAlign = Enum.TextYAlignment.Center,
	})
	end)

	-- End screen overlay. It is a child of the ScreenGui, not of the HUD root,
	-- so it never changes a HUD rect. It only appears when the server reports
	-- phase "ended" (the base fell).
	step("end screen", function()
	endScreen = Kit.make("Frame", {
		-- LayoutCheck skips a full-screen element named Backdrop, exactly like a
		-- sheet: this overlay is modal and must never be read as a HUD overlap.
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
	-- A short screen (a landscape phone) shrinks the panel instead of letting
	-- the RETRY button fall off the bottom.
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
		kind = "dark",
		size = UDim2.new(1, -32, 0, 64),
		position = UDim2.fromOffset(16, 248),
		z = 63,
		onClick = function()
			local maps = openModule("MapSheet")
			if maps and type(maps.open) == "function" then
				local ok, err = pcall(maps.open)
				if not ok then
					warn("[PixelRollersTD] maps failed: " .. tostring(err))
				end
			end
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

	-- Coin pops fly to the coin chip. Effects owns the flight; this only says
	-- where the chip is on screen.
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
