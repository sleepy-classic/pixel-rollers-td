--[[
	Shop.lua (ModuleScript, client UI)
	--------------------------------------------------------------------------
	The shop panel: gem packs, game passes, the luck potion and the optional
	limited-time event banner. Every price and id comes from Config, so the
	owner edits one table after creating the products in the dashboard.

	Rules kept here:
	* A product or pass with id == 0 shows "SOON" and never errors.
	* The client only asks Roblox to open the purchase prompt. Gems and luck are
	  granted by the server inside MarketplaceService.ProcessReceipt, never by
	  this panel.
	* Nothing here is needed to progress: towers come from rolls that cost coins
	  earned in matches.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local UI = script.Parent
local Theme = require(UI:WaitForChild("Theme"))
local Screens = require(UI:WaitForChild("Screens"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Package:WaitForChild("Config"))
local Util = require(Package:WaitForChild("Util"))
local Net = require(Package:WaitForChild("Net"))

local COLORS = Config.Palette

local Shop = {
	visible = false,
	root = nil,
	refresh = nil,
}

-- ------------------------------------------------------------- UI helpers --
-- Thin wrappers over the shared Theme factory so every panel looks the same.
local function make(className, props)
	return Theme.make(className, props)
end

local function attachCorner(instance, radius)
	local uiCorner = Instance.new("UICorner")
	uiCorner.CornerRadius = UDim.new(0, radius or 8)
	uiCorner.Parent = instance
	return instance
end

local function attachStroke(instance, color, thickness, transparency)
	local stroke = Instance.new("UIStroke")
	stroke.Color = color or COLORS.goldDark
	stroke.Thickness = thickness or 2
	stroke.Transparency = transparency or 0
	stroke.Parent = instance
	return instance
end

-- Gold outline shown when a gamepad or keyboard focuses the button.
local function attachSelection(guiObject)
	local selection = make("Frame", {
		Name = "Selection",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
	})
	attachCorner(selection, 10)
	local stroke = Instance.new("UIStroke")
	stroke.Color = COLORS.gold
	stroke.Thickness = 4
	stroke.Parent = selection
	selection.Parent = guiObject
	guiObject.SelectionImageObject = selection
end

local function label(props)
	local textLabel = make("TextLabel", {
		BackgroundTransparency = 1,
		Font = Enum.Font.Arcade,
		Text = props.text or "",
		TextColor3 = props.color or COLORS.white,
		TextSize = props.textSize or 16,
		TextXAlignment = props.align or Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		TextWrapped = props.wrap or false,
		Size = props.size or UDim2.fromScale(1, 1),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		ZIndex = props.zIndex or 2,
	})
	textLabel.Parent = props.parent
	return textLabel
end

local function button(props)
	local textButton = make("TextButton", {
		Active = true,
		AutoButtonColor = false,
		BackgroundColor3 = props.color or COLORS.gold,
		BackgroundTransparency = props.disabled and 0.55 or 0,
		BorderSizePixel = 0,
		Font = Enum.Font.Arcade,
		Selectable = true,
		Size = props.size or UDim2.fromOffset(150, 48),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		Text = props.text or "BUY",
		TextColor3 = props.textColor or COLORS.ink,
		TextSize = props.textSize or 16,
		ZIndex = 3,
	})
	attachCorner(textButton, 8)
	attachSelection(textButton)
	textButton.Parent = props.parent
	if props.onClick and not props.disabled then
		textButton.Activated:Connect(props.onClick)
	end
	return textButton
end

-- The whole game shares one ScreenGui (Theme.gui finds or creates it) so the
-- panels sit in the same layer as the HUD instead of a second stacked Gui.
local function guiLayer()
	return Theme.gui()
end

local function sectionHeader(parent, text, order)
	local holder = make("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 34),
		LayoutOrder = order,
	})
	holder.Parent = parent
	label({
		parent = holder,
		text = text,
		textSize = 18,
		color = COLORS.gold,
		size = UDim2.new(1, 0, 1, 0),
	})
	local rule = make("Frame", {
		BackgroundColor3 = COLORS.goldDark,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 2),
		Position = UDim2.new(0, 0, 1, -3),
	})
	rule.Parent = holder
end

-- A horizontal card: icon block, title, description, note and one action button.
-- Returns the card and its note label so a countdown can update the note only.
local function makeCard(parent, options)
	local card = make("Frame", {
		BackgroundColor3 = COLORS.panel,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, options.height or 92),
		LayoutOrder = options.order or 1,
	})
	attachCorner(card, 10)
	attachStroke(card, options.accent or COLORS.goldDark, 2, 0.15)
	card.Parent = parent

	local badge = make("Frame", {
		BackgroundColor3 = options.accent or COLORS.gold,
		BorderSizePixel = 0,
		Size = UDim2.fromOffset(64, 64),
		Position = UDim2.fromOffset(14, 14),
	})
	attachCorner(badge, 8)
	badge.Parent = card
	label({
		parent = badge,
		text = options.badge or "?",
		textSize = options.badgeTextSize or 16,
		color = COLORS.ink,
		size = UDim2.fromScale(1, 1),
		align = Enum.TextXAlignment.Center,
	})

	label({
		parent = card,
		text = options.title or "",
		textSize = 18,
		color = COLORS.white,
		size = UDim2.new(1, -260, 0, 24),
		position = UDim2.fromOffset(92, 12),
	})
	label({
		parent = card,
		text = options.desc or "",
		textSize = 13,
		color = Color3.fromRGB(168, 178, 200),
		size = UDim2.new(1, -260, 0, 32),
		position = UDim2.fromOffset(92, 38),
		wrap = true,
	})
	local noteLabel = label({
		parent = card,
		text = options.note or "",
		textSize = 12,
		color = options.noteColor or COLORS.gold,
		size = UDim2.new(1, -260, 0, 18),
		position = UDim2.fromOffset(92, 70),
	})

	button({
		parent = card,
		text = options.buttonText or "BUY",
		disabled = options.disabled,
		color = options.buttonColor or COLORS.gold,
		textColor = options.buttonTextColor,
		size = UDim2.fromOffset(160, 52),
		position = UDim2.new(1, -176, 0.5, 0),
		anchor = Vector2.new(0, 0.5),
		onClick = options.onClick,
		textSize = 15,
	})

	return card, noteLabel
end

-- --------------------------------------------------------------- actions --
local function buyProduct(product)
	if type(product.id) ~= "number" or product.id <= 0 then
		-- Tell the server anyway: it answers with a clean, rate-limited message.
		Net.fire(Config.Remotes.BuyProduct, product.key)
		return
	end
	local ok, err = pcall(function()
		MarketplaceService:PromptProductPurchase(Players.LocalPlayer, product.id)
	end)
	if not ok then
		warn("[PixelRollersTD] product prompt failed: " .. tostring(err))
	end
end

local function buyPass(passInfo)
	if type(passInfo.id) ~= "number" or passInfo.id <= 0 then
		return
	end
	local ok, err = pcall(function()
		MarketplaceService:PromptGamePassPurchase(Players.LocalPlayer, passInfo.id)
	end)
	if not ok then
		warn("[PixelRollersTD] pass prompt failed: " .. tostring(err))
	end
end

local function closePanel()
	-- Screens.close() runs our own registered close() callback, which hides us.
	if Screens.current() == "shop" then
		Screens.close()
	else
		Shop.visible = false
		if Shop.root then
			Shop.root.Visible = false
		end
	end
end

-- ----------------------------------------------------------------- render --
local scroll
local luckNote
local luckDeadline = 0
local luckRate = 1
local tickAccumulator = 0

local function luckProduct()
	for _, product in ipairs(Config.Monetization.Products) do
		if product.luckMult then
			return product
		end
	end
	return nil
end

local function render()
	if not scroll then
		return
	end
	for _, child in ipairs(scroll:GetChildren()) do
		if child:IsA("Frame") or child:IsA("TextLabel") then
			child:Destroy()
		end
	end
	luckNote = nil

	local snapshot = State.get() or {}
	local events = Config.Event
	local order = 0

	-- Limited-time event banner.
	if events.enabled then
		order = order + 1
		local banner = make("Frame", {
			BackgroundColor3 = COLORS.purple,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, 76),
			LayoutOrder = order,
		})
		attachCorner(banner, 10)
		banner.Parent = scroll
		label({
			parent = banner,
			text = events.title,
			textSize = 20,
			color = COLORS.white,
			size = UDim2.new(1, -24, 0, 24),
			position = UDim2.fromOffset(14, 10),
		})
		label({
			parent = banner,
			text = events.desc,
			textSize = 13,
			color = Color3.fromRGB(235, 226, 255),
			size = UDim2.new(1, -24, 0, 34),
			position = UDim2.fromOffset(14, 36),
			wrap = true,
		})
	end

	-- Gem packs -----------------------------------------------------------
	order = order + 1
	sectionHeader(scroll, "GEM PACKS", order)
	local packCount = 0
	for _, product in ipairs(Config.Monetization.Products) do
		if not product.luckMult then
			packCount = packCount + 1
			order = order + 1
			local ready = type(product.id) == "number" and product.id > 0
			makeCard(scroll, {
				order = order,
				accent = ready and COLORS.purple or Color3.fromRGB(70, 78, 98),
				badge = "+" .. Util.formatNumber(product.gems or 0),
				badgeTextSize = 14,
				title = product.name,
				desc = product.desc or "",
				note = ready and "Tap BUY to open the Roblox purchase window." or "Not set up yet (id 0).",
				noteColor = ready and COLORS.gold or Color3.fromRGB(150, 158, 178),
				buttonText = ready and "BUY" or "SOON",
				disabled = not ready,
				buttonColor = ready and COLORS.gold or Color3.fromRGB(70, 78, 98),
				buttonTextColor = ready and COLORS.ink or COLORS.white,
				onClick = function()
					buyProduct(product)
				end,
			})
		end
	end
	if packCount == 0 then
		order = order + 1
		local empty = label({
			parent = scroll,
			text = "No gem packs are configured yet.",
			textSize = 13,
			color = Color3.fromRGB(150, 158, 178),
			size = UDim2.new(1, 0, 0, 24),
		})
		empty.LayoutOrder = order
	end

	-- Game passes ----------------------------------------------------------
	order = order + 1
	sectionHeader(scroll, "GAME PASSES", order)
	for _, passInfo in ipairs(Config.Monetization.GamePasses) do
		order = order + 1
		local owned = snapshot.ownedPasses ~= nil and snapshot.ownedPasses[passInfo.key] == true
		local ready = type(passInfo.id) == "number" and passInfo.id > 0
		local buttonText = "BUY"
		local disabled = false
		local note = "One-time purchase. Always optional."
		if owned then
			buttonText = "OWNED"
			disabled = true
			note = "Active on this account."
		elseif not ready then
			buttonText = "SOON"
			disabled = true
			note = "Not set up yet (id 0)."
		end
		makeCard(scroll, {
			order = order,
			accent = owned and COLORS.green or COLORS.gold,
			badge = "PASS",
			badgeTextSize = 13,
			title = passInfo.name,
			desc = passInfo.desc or "",
			note = note,
			noteColor = owned and COLORS.green or COLORS.gold,
			buttonText = buttonText,
			disabled = disabled,
			buttonColor = owned and COLORS.green or (ready and COLORS.gold or Color3.fromRGB(70, 78, 98)),
			buttonTextColor = (owned or not ready) and COLORS.white or COLORS.ink,
			onClick = function()
				buyPass(passInfo)
			end,
		})
	end

	-- Luck potion ----------------------------------------------------------
	order = order + 1
	sectionHeader(scroll, "LUCK", order)
	local luck = luckProduct()
	if luck then
		order = order + 1
		local ready = type(luck.id) == "number" and luck.id > 0
		local seconds = tonumber(snapshot.luckSecondsLeft) or 0
		local mult = tonumber(snapshot.luckMult) or 1
		luckRate = mult
		luckDeadline = os.clock() + seconds
		local active = seconds > 0 and mult > 1
		local noteText = "Not active."
		if active then
			noteText = string.format("Active: %sx luck, %s left.", tostring(mult), Util.formatClock(seconds))
		elseif ready then
			noteText = string.format("%sx luck for %s.", tostring(luck.luckMult or 2), Util.formatTime(luck.luckSeconds or 600))
		end
		makeCard(scroll, {
			order = order,
			height = 100,
			accent = COLORS.blue,
			badge = "LUCK",
			badgeTextSize = 13,
			title = luck.name,
			desc = luck.desc or "",
			note = noteText,
			noteColor = active and COLORS.green or COLORS.gold,
			buttonText = ready and (active and "BUY MORE" or "BUY") or "SOON",
			disabled = not ready,
			buttonColor = ready and COLORS.blue or Color3.fromRGB(70, 78, 98),
			buttonTextColor = ready and COLORS.ink or COLORS.white,
			onClick = function()
				buyProduct(luck)
			end,
		})
		-- Grab the note label of the card we just made (last child added).
		local cards = scroll:GetChildren()
		for index = #cards, 1, -1 do
			local child = cards[index]
			if child:IsA("Frame") and child.LayoutOrder == order then
				for _, inner in ipairs(child:GetChildren()) do
					if inner:IsA("TextLabel") and inner.TextSize == 12 then
						luckNote = inner
					end
				end
				break
			end
		end
	end

	-- Fairness note --------------------------------------------------------
	order = order + 1
	local fairness = label({
		parent = scroll,
		text = "Everything here is optional. Towers come from rolls bought with coins you earn in matches, so every tower is reachable without spending Robux.",
		textSize = 12,
		color = Color3.fromRGB(150, 158, 178),
		size = UDim2.new(1, 0, 0, 40),
		wrap = true,
	})
	fairness.LayoutOrder = order
end

-- Refresh only the luck note once per second while the panel is open.
local function tick(deltaTime)
	if not Shop.visible or not luckNote then
		return
	end
	tickAccumulator = tickAccumulator + deltaTime
	if tickAccumulator < 1 then
		return
	end
	tickAccumulator = 0
	local remaining = math.max(0, luckDeadline - os.clock())
	if remaining > 0 then
		luckNote.Text = string.format("Active: %sx luck, %s left.", tostring(luckRate), Util.formatClock(remaining))
		luckNote.TextColor3 = COLORS.green
	elseif luckNote.TextColor3 == COLORS.green then
		luckNote.Text = "Not active."
		luckNote.TextColor3 = COLORS.gold
	end
end

-- --------------------------------------------------------------- build UI --
local function build()
	local root = make("Frame", {
		Name = "ShopPanel",
		BackgroundColor3 = COLORS.ink,
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		ZIndex = 20,
	})
	root.Parent = guiLayer()
	Shop.root = root

	local panel = make("Frame", {
		Name = "Card",
		BackgroundColor3 = COLORS.panel,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.94, 0.9),
		ZIndex = 21,
	})
	attachCorner(panel, 12)
	attachStroke(panel, COLORS.goldDark, 3)
	panel.Parent = root
	local sizeLimit = Instance.new("UISizeConstraint")
	sizeLimit.MaxSize = Vector2.new(940, 680)
	sizeLimit.MinSize = Vector2.new(300, 320)
	sizeLimit.Parent = panel

	label({
		parent = panel,
		text = "SHOP",
		textSize = 26,
		color = COLORS.gold,
		size = UDim2.new(1, -100, 0, 36),
		position = UDim2.fromOffset(20, 12),
	})
	button({
		parent = panel,
		text = "X",
		size = UDim2.fromOffset(52, 52),
		position = UDim2.new(1, -66, 0, 10),
		color = Color3.fromRGB(46, 52, 74),
		textColor = COLORS.white,
		textSize = 20,
		onClick = closePanel,
	})

	scroll = make("ScrollingFrame", {
		Name = "Content",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 8,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		Size = UDim2.new(1, -32, 1, -84),
		Position = UDim2.fromOffset(16, 72),
		ZIndex = 21,
	})
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 10)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = scroll
	local padding = Instance.new("UIPadding")
	padding.PaddingBottom = UDim.new(0, 20)
	padding.PaddingRight = UDim.new(0, 8)
	padding.Parent = scroll
	scroll.Parent = panel

	Shop.refresh = render

	Screens.register("shop", {
		open = function()
			Shop.visible = true
			Shop.root.Visible = true
			tickAccumulator = 1
			render()
		end,
		close = function()
			Shop.visible = false
			if Shop.root then
				Shop.root.Visible = false
			end
		end,
	})
end

function Shop.start()
	build()
	-- Re-render on every state change while the panel is open: owned passes,
	-- gems and the luck timer all arrive through the State snapshot.
	State.on(function()
		if Shop.visible and Shop.refresh then
			Shop.refresh()
		end
	end)
	RunService.Heartbeat:Connect(tick)
end

return Shop
