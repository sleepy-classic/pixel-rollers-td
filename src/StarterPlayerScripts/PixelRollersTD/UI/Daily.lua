--[[
	Daily.lua (ModuleScript, client UI)
	--------------------------------------------------------------------------
	The 7-day daily reward calendar. The server owns the streak and the claim;
	this panel shows the ladder, marks today's reward and asks to claim once a
	day (UTC midnight reset).

	Streak rule shown to the player:
	* Day 1..7 pay out in order. Missing a day restarts the ladder at day 1.
	* After day 7 the ladder restarts at day 1 with the streak kept.
]]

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

local Daily = {
	visible = false,
	root = nil,
}

-- ------------------------------------------------------------- UI helpers --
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
		Text = props.text or "CLAIM",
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

-- The whole game shares one ScreenGui (Theme.gui finds or creates it).
local function guiLayer()
	return Theme.gui()
end

local function closePanel()
	-- Screens.close() runs our own registered close() callback, which hides us.
	if Screens.current() == "daily" then
		Screens.close()
	else
		Daily.visible = false
		if Daily.root then
			Daily.root.Visible = false
		end
	end
end

-- ------------------------------------------------------- reward ladder data --
-- Day 7 is the big one: a gem bonus keeps the streak worth protecting.
local LADDER = {
	{ day = 1, coins = 150, gems = 0 },
	{ day = 2, coins = 200, gems = 0 },
	{ day = 3, coins = 300, gems = 2 },
	{ day = 4, coins = 400, gems = 0 },
	{ day = 5, coins = 500, gems = 3 },
	{ day = 6, coins = 700, gems = 0 },
	{ day = 7, coins = 1000, gems = 10 },
}

local function rewardText(entry)
	if (entry.gems or 0) > 0 then
		return string.format("+%s coins  +%d gems", Util.formatNumber(entry.coins), entry.gems)
	end
	return string.format("+%s coins", Util.formatNumber(entry.coins))
end

local function secondsUntilReset()
	local day = 24 * 60 * 60
	return day - (os.time() % day)
end

-- ------------------------------------------------------------------ state --
local scroll
local streakLabel
local countdownLabel
local claimButton
local claimCooldownUntil = 0
local tickAccumulator = 0

local function todayIndex(streak, canClaim)
	if canClaim then
		-- The next claim lands on this day of the ladder.
		return (math.max(0, streak) % 7) + 1
	end
	if streak <= 0 then
		return 0
	end
	return math.min(streak, 7)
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

	local snapshot = State.get() or {}
	local daily = snapshot.daily or {}
	local streak = math.max(0, tonumber(daily.streak) or 0)
	local canClaim = daily.canClaim == true
	local currentDay = todayIndex(streak, canClaim)

	if streakLabel then
		local shownStreak = math.min(streak, 7)
		streakLabel.Text = string.format("Streak: %d / 7", shownStreak)
	end

	for index, entry in ipairs(LADDER) do
		local isToday = canClaim and entry.day == currentDay
		local isClaimed = (not canClaim) and entry.day <= currentDay
		local locked = not isToday and not isClaimed

		local card = make("Frame", {
			BackgroundColor3 = isToday and Color3.fromRGB(48, 42, 24) or COLORS.panel,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, 62),
			LayoutOrder = index,
		})
		attachCorner(card, 10)
		attachStroke(card, isToday and COLORS.gold or (isClaimed and COLORS.green or Color3.fromRGB(46, 52, 74)), 2, isToday and 0 or 0.25)
		card.Parent = scroll

		-- Day badge.
		local badge = make("Frame", {
			BackgroundColor3 = isToday and COLORS.gold or (isClaimed and COLORS.green or Color3.fromRGB(52, 58, 78)),
			BorderSizePixel = 0,
			Size = UDim2.fromOffset(46, 46),
			Position = UDim2.fromOffset(12, 8),
		})
		attachCorner(badge, 8)
		badge.Parent = card
		label({
			parent = badge,
			text = tostring(entry.day),
			textSize = 18,
			color = (isToday or isClaimed) and COLORS.ink or COLORS.white,
			size = UDim2.fromScale(1, 1),
			align = Enum.TextXAlignment.Center,
		})

		label({
			parent = card,
			text = "DAY " .. tostring(entry.day),
			textSize = 15,
			color = locked and Color3.fromRGB(150, 158, 178) or COLORS.white,
			size = UDim2.new(1, -220, 0, 20),
			position = UDim2.fromOffset(70, 10),
		})
		label({
			parent = card,
			text = rewardText(entry),
			textSize = 12,
			color = locked and Color3.fromRGB(120, 128, 148) or COLORS.gold,
			size = UDim2.new(1, -220, 0, 18),
			position = UDim2.fromOffset(70, 34),
		})

		local statusText = "LOCKED"
		local statusColor = Color3.fromRGB(150, 158, 178)
		if isClaimed then
			statusText = "CLAIMED"
			statusColor = COLORS.green
		elseif isToday then
			statusText = "TODAY"
			statusColor = COLORS.gold
		end
		label({
			parent = card,
			text = statusText,
			textSize = 14,
			color = statusColor,
			size = UDim2.fromOffset(130, 62),
			position = UDim2.new(1, -146, 0, 0),
			align = Enum.TextXAlignment.Right,
		})
	end

	if claimButton then
		local nextEntry = LADDER[currentDay] or LADDER[1]
		if canClaim then
			claimButton.Text = "CLAIM DAY " .. tostring(nextEntry.day)
			claimButton.BackgroundColor3 = COLORS.gold
			claimButton.TextColor3 = COLORS.ink
			claimButton.BackgroundTransparency = 0
		else
			claimButton.Text = "COME BACK TOMORROW"
			claimButton.BackgroundColor3 = Color3.fromRGB(52, 58, 78)
			claimButton.TextColor3 = COLORS.white
			claimButton.BackgroundTransparency = 0
		end
	end
	if countdownLabel then
		countdownLabel.Text = "Next reward in " .. Util.formatClock(secondsUntilReset())
	end
end

local function tick(deltaTime)
	if not Daily.visible then
		return
	end
	tickAccumulator = tickAccumulator + deltaTime
	if tickAccumulator < 1 then
		return
	end
	tickAccumulator = 0
	if countdownLabel then
		countdownLabel.Text = "Next reward in " .. Util.formatClock(secondsUntilReset())
	end
	-- The claim opens at UTC midnight; ask for a fresh snapshot when it passes.
	local snapshot = State.get() or {}
	local canClaim = snapshot.daily and snapshot.daily.canClaim == true
	if not canClaim and secondsUntilReset() >= 24 * 60 * 60 - 1 then
		Net.fire(Config.Remotes.RequestState)
	end
end

-- --------------------------------------------------------------- build UI --
local function build()
	local root = make("Frame", {
		Name = "DailyPanel",
		BackgroundColor3 = COLORS.ink,
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		ZIndex = 20,
	})
	root.Parent = guiLayer()
	Daily.root = root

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
	sizeLimit.MaxSize = Vector2.new(720, 660)
	sizeLimit.MinSize = Vector2.new(300, 320)
	sizeLimit.Parent = panel

	label({
		parent = panel,
		text = "DAILY REWARDS",
		textSize = 26,
		color = COLORS.gold,
		size = UDim2.new(1, -100, 0, 36),
		position = UDim2.fromOffset(20, 12),
	})
	streakLabel = label({
		parent = panel,
		text = "Streak: 0 / 7",
		textSize = 13,
		color = Color3.fromRGB(168, 178, 200),
		size = UDim2.new(1, -100, 0, 20),
		position = UDim2.fromOffset(20, 46),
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
		Name = "Ladder",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 8,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		Size = UDim2.new(1, -32, 0, 0),
		Position = UDim2.fromOffset(16, 78),
		ZIndex = 21,
	})
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 6)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = scroll
	local padding = Instance.new("UIPadding")
	padding.PaddingBottom = UDim.new(0, 10)
	padding.PaddingRight = UDim.new(0, 8)
	padding.Parent = scroll
	-- Leave room for the claim row at the bottom of the panel.
	scroll.Size = UDim2.new(1, -32, 1, -170)
	scroll.Parent = panel

	countdownLabel = label({
		parent = panel,
		text = "Next reward in 0:00",
		textSize = 13,
		color = Color3.fromRGB(168, 178, 200),
		size = UDim2.new(1, -32, 0, 20),
		position = UDim2.new(0, 16, 1, -72),
		align = Enum.TextXAlignment.Center,
	})

	claimButton = button({
		parent = panel,
		text = "CLAIM",
		size = UDim2.new(1, -32, 0, 56),
		position = UDim2.new(0, 16, 1, -128),
		onClick = function()
			if os.clock() < claimCooldownUntil then
				return
			end
			local snapshot = State.get() or {}
			if not (snapshot.daily and snapshot.daily.canClaim) then
				return
			end
			-- Local guard only; the server owns the real once-per-day check.
			claimCooldownUntil = os.clock() + 2
			Net.fire(Config.Remotes.ClaimDaily)
		end,
	})

	Screens.register("daily", {
		open = function()
			Daily.visible = true
			Daily.root.Visible = true
			tickAccumulator = 1
			render()
			Net.fire(Config.Remotes.RequestState)
		end,
		close = function()
			Daily.visible = false
			if Daily.root then
				Daily.root.Visible = false
			end
		end,
	})
end

function Daily.start()
	build()
	State.on(function()
		if Daily.visible then
			render()
		end
	end)
	RunService.Heartbeat:Connect(tick)
end

return Daily
