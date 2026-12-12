--[[
	Achievements.lua (ModuleScript, client UI)
	--------------------------------------------------------------------------
	The achievements book. Every achievement is defined in one table below with
	an id, a goal and a metric that exists in the State snapshot. The server
	stores the claimed ids in profile.achievements and pays the reward when the
	client asks to claim, so claiming is idempotent and cannot be faked.

	Sorting: ready-to-claim first, then in progress, then claimed.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = script.Parent
local Theme = require(UI:WaitForChild("Theme"))
local Screens = require(UI:WaitForChild("Screens"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Package:WaitForChild("Config"))
local Util = require(Package:WaitForChild("Util"))
local Net = require(Package:WaitForChild("Net"))

local COLORS = Config.Palette

local Achievements = {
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
	if Screens.current() == "achievements" then
		Screens.close()
	else
		Achievements.visible = false
		if Achievements.root then
			Achievements.root.Visible = false
		end
	end
end

-- ----------------------------------------------------------- achievement data --
-- Total tower count comes from the shared Towers table when it is available.
local totalTowers = 24
do
	local towersModule = Package:FindFirstChild("Towers")
	if towersModule then
		local ok, towers = pcall(require, towersModule)
		if ok and type(towers) == "table" and type(towers.byId) == "table" then
			local count = 0
			for _ in pairs(towers.byId) do
				count = count + 1
			end
			if count > 0 then
				totalTowers = count
			end
		end
	end
end

-- metric: which State value the goal is compared against.
local ACHIEVEMENTS = {
	{ id = "first_roll", name = "First Roll", desc = "Roll your first tower.", metric = "totalRolls", goal = 1, coins = 100, gems = 1 },
	{ id = "first_win", name = "First Victory", desc = "Clear wave 1 on any map.", metric = "bestWave", goal = 1, coins = 120, gems = 1 },
	{ id = "kill_100", name = "Pest Control", desc = "Defeat 100 enemies.", metric = "totalKills", goal = 100, coins = 150, gems = 2 },
	{ id = "level_10", name = "Rising Star", desc = "Reach level 10.", metric = "level", goal = 10, coins = 300, gems = 3 },
	{ id = "own_10", name = "Collector", desc = "Own 10 different towers.", metric = "ownedTowers", goal = 10, coins = 400, gems = 5 },
	{ id = "wave_10", name = "Holding On", desc = "Reach wave 10.", metric = "bestWave", goal = 10, coins = 200, gems = 2 },
	{ id = "wave_25", name = "Deep Run", desc = "Reach wave 25.", metric = "bestWave", goal = 25, coins = 500, gems = 5 },
	{ id = "roll_50", name = "Roll Machine", desc = "Roll 50 times.", metric = "totalRolls", goal = 50, coins = 250, gems = 3 },
	{ id = "kill_1000", name = "Exterminator", desc = "Defeat 1000 enemies.", metric = "totalKills", goal = 1000, coins = 600, gems = 8 },
	{ id = "level_25", name = "Veteran", desc = "Reach level 25.", metric = "level", goal = 25, coins = 900, gems = 10 },
	{ id = "roll_500", name = "Slot Master", desc = "Roll 500 times.", metric = "totalRolls", goal = 500, coins = 1500, gems = 15 },
	{ id = "wave_40", name = "Wave Breaker", desc = "Survive all 40 waves.", metric = "bestWave", goal = 40, coins = 1500, gems = 20 },
	{ id = "own_all", name = "Full Index", desc = "Own every tower in the game.", metric = "ownedTowers", goal = totalTowers, coins = 3000, gems = 40 },
}

local function ownedTowerCount(inventory)
	local count = 0
	if type(inventory) ~= "table" then
		return 0
	end
	for _, entry in pairs(inventory) do
		if type(entry) == "table" and (tonumber(entry.count) or 0) > 0 then
			count = count + 1
		end
	end
	return count
end

local function metricValue(snapshot, metric)
	if metric == "ownedTowers" then
		return ownedTowerCount(snapshot.inventory)
	elseif metric == "totalRolls" then
		return tonumber(snapshot.totalRolls) or 0
	elseif metric == "totalKills" then
		return tonumber(snapshot.totalKills) or 0
	elseif metric == "bestWave" then
		return tonumber(snapshot.bestWave) or 0
	elseif metric == "level" then
		return tonumber(snapshot.level) or 1
	end
	return 0
end

-- ------------------------------------------------------------------ render --
local scroll
local headerLabel
local claimCooldown = {}

local function makeProgressBar(parent, ratio, done)
	local track = make("Frame", {
		BackgroundColor3 = Color3.fromRGB(38, 44, 64),
		BorderSizePixel = 0,
		Size = UDim2.new(1, -280, 0, 10),
		Position = UDim2.fromOffset(84, 54),
	})
	attachCorner(track, 5)
	track.Parent = parent
	local fill = make("Frame", {
		BackgroundColor3 = done and COLORS.green or COLORS.gold,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(math.clamp(ratio, 0, 1), 1),
	})
	attachCorner(fill, 5)
	fill.Parent = track
	return track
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
	local claimedMap = snapshot.achievements or {}

	-- Build a render list sorted ready -> in progress -> claimed.
	local rows = {}
	local claimedCount = 0
	for index, entry in ipairs(ACHIEVEMENTS) do
		local value = metricValue(snapshot, entry.metric)
		local claimed = claimedMap[entry.id] == true
		local complete = value >= entry.goal
		if claimed then
			claimedCount = claimedCount + 1
		end
		table.insert(rows, {
			data = entry,
			index = index,
			value = value,
			claimed = claimed,
			complete = complete,
			rank = claimed and 3 or (complete and 1 or 2),
		})
	end
	table.sort(rows, function(a, b)
		if a.rank ~= b.rank then
			return a.rank < b.rank
		end
		return a.index < b.index
	end)

	if headerLabel then
		headerLabel.Text = string.format("Claimed %d / %d", claimedCount, #ACHIEVEMENTS)
	end

	for order, row in ipairs(rows) do
		local entry = row.data
		local card = make("Frame", {
			BackgroundColor3 = COLORS.panel,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, 96),
			LayoutOrder = order,
		})
		attachCorner(card, 10)
		local accent = row.claimed and Color3.fromRGB(70, 78, 98) or (row.complete and COLORS.green or COLORS.goldDark)
		attachStroke(card, accent, 2, 0.1)
		card.Parent = scroll

		-- Square badge: a tick when claimed, a lock bar while locked.
		local badge = make("Frame", {
			BackgroundColor3 = row.claimed and COLORS.green or (row.complete and COLORS.gold or Color3.fromRGB(52, 58, 78)),
			BorderSizePixel = 0,
			Size = UDim2.fromOffset(56, 56),
			Position = UDim2.fromOffset(14, 20),
		})
		attachCorner(badge, 8)
		badge.Parent = card
		label({
			parent = badge,
			text = row.claimed and "OK" or (row.complete and "!" or "?"),
			textSize = 20,
			color = row.claimed and COLORS.ink or (row.complete and COLORS.ink or COLORS.white),
			size = UDim2.fromScale(1, 1),
			align = Enum.TextXAlignment.Center,
		})

		label({
			parent = card,
			text = entry.name,
			textSize = 17,
			color = row.claimed and Color3.fromRGB(150, 158, 178) or COLORS.white,
			size = UDim2.new(1, -280, 0, 22),
			position = UDim2.fromOffset(84, 12),
		})
		label({
			parent = card,
			text = entry.desc,
			textSize = 12,
			color = Color3.fromRGB(168, 178, 200),
			size = UDim2.new(1, -280, 0, 18),
			position = UDim2.fromOffset(84, 34),
		})

		makeProgressBar(card, row.value / math.max(1, entry.goal), row.claimed or row.complete)
		label({
			parent = card,
			text = string.format("%s / %s", Util.formatNumber(math.min(row.value, entry.goal)), Util.formatNumber(entry.goal)),
			textSize = 11,
			color = Color3.fromRGB(168, 178, 200),
			size = UDim2.new(1, -280, 0, 16),
			position = UDim2.fromOffset(84, 60),
		})

		local reward = "+" .. Util.formatNumber(entry.coins) .. " coins"
		if (entry.gems or 0) > 0 then
			reward = reward .. "  +" .. tostring(entry.gems) .. " gems"
		end
		label({
			parent = card,
			text = reward,
			textSize = 12,
			color = row.claimed and Color3.fromRGB(120, 128, 148) or COLORS.gold,
			size = UDim2.new(1, -280, 0, 16),
			position = UDim2.fromOffset(84, 76),
		})

		local achievementId = entry.id
		button({
			parent = card,
			text = row.claimed and "CLAIMED" or (row.complete and "CLAIM" or "LOCKED"),
			disabled = row.claimed or not row.complete,
			color = row.claimed and Color3.fromRGB(52, 58, 78) or COLORS.gold,
			textColor = row.claimed and COLORS.white or COLORS.ink,
			size = UDim2.fromOffset(160, 50),
			position = UDim2.new(1, -176, 0.5, 0),
			anchor = Vector2.new(0, 0.5),
			textSize = 14,
			onClick = function()
				if claimCooldown[achievementId] and os.clock() < claimCooldown[achievementId] then
					return
				end
				claimCooldown[achievementId] = os.clock() + 2
				Net.fire(Config.Remotes.ClaimAchievement, achievementId)
			end,
		})
	end
end

-- --------------------------------------------------------------- build UI --
local function build()
	local root = make("Frame", {
		Name = "AchievementsPanel",
		BackgroundColor3 = COLORS.ink,
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		ZIndex = 20,
	})
	root.Parent = guiLayer()
	Achievements.root = root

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
	sizeLimit.MaxSize = Vector2.new(900, 660)
	sizeLimit.MinSize = Vector2.new(300, 320)
	sizeLimit.Parent = panel

	label({
		parent = panel,
		text = "ACHIEVEMENTS",
		textSize = 26,
		color = COLORS.gold,
		size = UDim2.new(1, -100, 0, 36),
		position = UDim2.fromOffset(20, 12),
	})
	headerLabel = label({
		parent = panel,
		text = "Claimed 0 / 0",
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
	list.Padding = UDim.new(0, 8)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = scroll
	local padding = Instance.new("UIPadding")
	padding.PaddingBottom = UDim.new(0, 20)
	padding.PaddingRight = UDim.new(0, 8)
	padding.Parent = scroll
	scroll.Parent = panel

	Screens.register("achievements", {
		open = function()
			Achievements.visible = true
			Achievements.root.Visible = true
			render()
		end,
		close = function()
			Achievements.visible = false
			if Achievements.root then
				Achievements.root.Visible = false
			end
		end,
	})
end

function Achievements.start()
	build()
	State.on(function()
		if Achievements.visible then
			render()
		end
	end)
end

return Achievements
