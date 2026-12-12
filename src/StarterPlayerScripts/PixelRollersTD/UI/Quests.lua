--[[
	Quests.lua (ModuleScript, client UI)
	--------------------------------------------------------------------------
	The three daily quests. The server owns the quest list, the progress and the
	claim rule; this panel only draws the list from the State snapshot and asks
	to claim.

	Quest ids come from the server (kills, waves, rolls, place, upgrade). Titles
	and rewards are derived from those ids so the panel never shows a raw id.
	Unclaimed quests show a progress bar; completed ones show a gold CLAIM
	button. The list refreshes itself at the next UTC midnight.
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

local Quests = {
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
	if Screens.current() == "quests" then
		Screens.close()
	else
		Quests.visible = false
		if Quests.root then
			Quests.root.Visible = false
		end
	end
end

-- ------------------------------------------------------- quest definitions --
-- Ids are the ones the server writes into profile.quests.list.
local QUEST_INFO = {
	kills = { title = "Kill %d enemies", coins = 150, gems = 2 },
	waves = { title = "Clear %d waves", coins = 200, gems = 3 },
	rolls = { title = "Roll %d times", coins = 120, gems = 1 },
	place = { title = "Place %d towers", coins = 160, gems = 2 },
	upgrade = { title = "Upgrade towers %d times", coins = 180, gems = 2 },
}

local function infoFor(questId)
	return QUEST_INFO[questId] or { title = "Complete %d steps", coins = 100, gems = 1 }
end

-- Seconds until 00:00 UTC, when the server rolls a new quest set.
local function secondsUntilReset()
	local day = 24 * 60 * 60
	return day - (os.time() % day)
end

-- ------------------------------------------------------------------ state --
local scroll
local resetLabel
local tickAccumulator = 0
local claimCooldown = {}

local function makeProgressBar(parent, ratio, done)
	local track = make("Frame", {
		BackgroundColor3 = Color3.fromRGB(38, 44, 64),
		BorderSizePixel = 0,
		Size = UDim2.new(1, -200, 0, 12),
		Position = UDim2.fromOffset(14, 58),
	})
	attachCorner(track, 6)
	track.Parent = parent
	local fill = make("Frame", {
		BackgroundColor3 = done and COLORS.green or COLORS.gold,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(math.clamp(ratio, 0, 1), 1),
	})
	attachCorner(fill, 6)
	fill.Parent = track
	return track, fill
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
	local questState = snapshot.quests or {}
	local list = questState.list or {}
	local order = 0

	if #list == 0 then
		local empty = label({
			parent = scroll,
			text = "Your quests are loading. Check back in a moment.",
			textSize = 15,
			color = Color3.fromRGB(170, 180, 200),
			size = UDim2.new(1, 0, 0, 40),
			wrap = true,
		})
		empty.LayoutOrder = 1
		return
	end

	for _, quest in ipairs(list) do
		order = order + 1
		local info = infoFor(quest.id)
		local target = math.max(1, tonumber(quest.target) or 1)
		local progress = math.clamp(tonumber(quest.progress) or 0, 0, target)
		local complete = progress >= target
		local claimed = quest.claimed == true

		local card = make("Frame", {
			BackgroundColor3 = COLORS.panel,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, 118),
			LayoutOrder = order,
		})
		attachCorner(card, 10)
		attachStroke(card, claimed and Color3.fromRGB(70, 78, 98) or (complete and COLORS.green or COLORS.goldDark), 2, 0.1)
		card.Parent = scroll

		label({
			parent = card,
			text = string.format(info.title, target),
			textSize = 17,
			color = claimed and Color3.fromRGB(150, 158, 178) or COLORS.white,
			size = UDim2.new(1, -190, 0, 24),
			position = UDim2.fromOffset(14, 10),
			wrap = true,
		})

		local rewardText = "+" .. Util.formatNumber(info.coins) .. " coins"
		if (info.gems or 0) > 0 then
			rewardText = rewardText .. "   +" .. tostring(info.gems) .. " gems"
		end
		label({
			parent = card,
			text = rewardText,
			textSize = 13,
			color = COLORS.gold,
			size = UDim2.new(1, -190, 0, 20),
			position = UDim2.fromOffset(14, 36),
		})

		makeProgressBar(card, progress / target, complete)

		label({
			parent = card,
			text = string.format("%d / %d", progress, target),
			textSize = 12,
			color = Color3.fromRGB(168, 178, 200),
			size = UDim2.new(1, -190, 0, 16),
			position = UDim2.fromOffset(14, 78),
		})
		label({
			parent = card,
			text = claimed and "Claimed" or (complete and "Ready!" or "In progress"),
			textSize = 12,
			color = claimed and Color3.fromRGB(150, 158, 178) or (complete and COLORS.green or COLORS.gold),
			size = UDim2.new(1, -190, 0, 16),
			position = UDim2.fromOffset(14, 96),
		})

		local questId = quest.id
		button({
			parent = card,
			text = claimed and "CLAIMED" or (complete and "CLAIM" or "LOCKED"),
			disabled = claimed or not complete,
			color = claimed and Color3.fromRGB(52, 58, 78) or COLORS.gold,
			textColor = claimed and COLORS.white or COLORS.ink,
			size = UDim2.fromOffset(160, 52),
			position = UDim2.new(1, -176, 0.5, 0),
			anchor = Vector2.new(0, 0.5),
			textSize = 15,
			onClick = function()
				if claimCooldown[questId] and os.clock() < claimCooldown[questId] then
					return
				end
				-- Short local guard; the server re-checks progress and rate limits.
				claimCooldown[questId] = os.clock() + 2
				Net.fire(Config.Remotes.ClaimQuest, questId)
			end,
		})
	end
end

local function tick(deltaTime)
	if not Quests.visible then
		return
	end
	tickAccumulator = tickAccumulator + deltaTime
	if tickAccumulator < 1 then
		return
	end
	tickAccumulator = 0
	if resetLabel then
		resetLabel.Text = "New quests in " .. Util.formatClock(secondsUntilReset())
	end
	-- Ask for a fresh snapshot when the UTC day rolls over so the list is never stale.
	local snapshot = State.get() or {}
	local questDay = snapshot.quests and snapshot.quests.day
	if questDay and questDay ~= os.date("!%Y-%m-%d") then
		Net.fire(Config.Remotes.RequestState)
	end
end

-- --------------------------------------------------------------- build UI --
local function build()
	local root = make("Frame", {
		Name = "QuestsPanel",
		BackgroundColor3 = COLORS.ink,
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		ZIndex = 20,
	})
	root.Parent = guiLayer()
	Quests.root = root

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
	sizeLimit.MaxSize = Vector2.new(840, 640)
	sizeLimit.MinSize = Vector2.new(300, 320)
	sizeLimit.Parent = panel

	label({
		parent = panel,
		text = "DAILY QUESTS",
		textSize = 26,
		color = COLORS.gold,
		size = UDim2.new(1, -100, 0, 36),
		position = UDim2.fromOffset(20, 12),
	})
	resetLabel = label({
		parent = panel,
		text = "New quests in " .. Util.formatClock(secondsUntilReset()),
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
		Name = "Content",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 8,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		Size = UDim2.new(1, -32, 1, -96),
		Position = UDim2.fromOffset(16, 84),
		ZIndex = 21,
	})
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 12)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = scroll
	local padding = Instance.new("UIPadding")
	padding.PaddingBottom = UDim.new(0, 20)
	padding.PaddingRight = UDim.new(0, 8)
	padding.Parent = scroll
	scroll.Parent = panel

	Screens.register("quests", {
		open = function()
			Quests.visible = true
			Quests.root.Visible = true
			render()
			-- Ask for a fresh state: progress may have changed since the last sync.
			Net.fire(Config.Remotes.RequestState)
		end,
		close = function()
			Quests.visible = false
			if Quests.root then
				Quests.root.Visible = false
			end
		end,
	})
end

function Quests.start()
	build()
	State.on(function()
		if Quests.visible then
			render()
		end
	end)
	RunService.Heartbeat:Connect(tick)
end

return Quests
