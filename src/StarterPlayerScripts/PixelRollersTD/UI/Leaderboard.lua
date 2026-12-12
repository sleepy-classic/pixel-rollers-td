--[[
	Leaderboard.lua (ModuleScript, client UI)
	--------------------------------------------------------------------------
	Global best-wave leaderboard (top 50, OrderedDataStore on the server).

	Data flow:
	* Opening the panel invokes the GetLeaderboard RemoteFunction once.
	* The server also pushes a Leaderboard event after a personal best, which
	  refreshes the open panel for free.
	* Every call is wrapped in a pcall and guarded by a request id, so a slow or
	  failed invoke shows a retry button instead of a broken list.

	The panel is read-only: the client never writes a score.
]]

local Players = game:GetService("Players")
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

local Leaderboard = {
	visible = false,
	root = nil,
	loading = false,
	requestId = 0,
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
		TextTruncate = Enum.TextTruncate.AtEnd,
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
		Text = props.text or "REFRESH",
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
	if Screens.current() == "leaderboard" then
		Screens.close()
	else
		Leaderboard.visible = false
		if Leaderboard.root then
			Leaderboard.root.Visible = false
		end
	end
end

-- ------------------------------------------------------------------ state --
local scroll
local statusLabel
local ownLabel
local refreshButton
local requestSerial = 0

local RANK_COLORS = {
	[1] = Color3.fromRGB(255, 214, 92),
	[2] = Color3.fromRGB(206, 214, 226),
	[3] = Color3.fromRGB(214, 148, 92),
}

-- Remove rows but keep the layout and padding instances alive.
local function clearRows()
	if not scroll then
		return
	end
	for _, child in ipairs(scroll:GetChildren()) do
		if child:IsA("Frame") or child:IsA("TextLabel") then
			child:Destroy()
		end
	end
end

local function addStatus(text, color)
	local status = label({
		parent = scroll,
		text = text,
		textSize = 15,
		color = color or Color3.fromRGB(168, 178, 200),
		size = UDim2.new(1, 0, 0, 32),
		wrap = false,
		align = Enum.TextXAlignment.Center,
	})
	status.LayoutOrder = 1
end

local function render(entries, failed)
	clearRows()
	local localName = Players.LocalPlayer.Name
	local ownRank = nil

	if entries == nil or #entries == 0 then
		if failed then
			addStatus("Could not load the leaderboard. Check your connection.", COLORS.red)
			button({
				parent = scroll,
				text = "TRY AGAIN",
				size = UDim2.fromOffset(180, 50),
				position = UDim2.new(0.5, 0, 0, 44),
				anchor = Vector2.new(0.5, 0),
				onClick = function()
					Leaderboard.refresh()
				end,
			})
		else
			addStatus("No scores yet. Clear a wave and take first place!", COLORS.gold)
		end
		if ownLabel then
			ownLabel.Text = string.format("Your best: wave %d", tonumber((State.get() or {}).bestWave) or 0)
		end
		return
	end

	for order, entry in ipairs(entries) do
		local rank = tonumber(entry.rank) or order
		local wave = tonumber(entry.wave) or 0
		local name = tostring(entry.name or "?")
		local isOwn = name == localName
		if isOwn then
			ownRank = rank
		end

		local row = make("Frame", {
			BackgroundColor3 = isOwn and Color3.fromRGB(44, 52, 40) or COLORS.panel,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, 46),
			LayoutOrder = order,
		})
		attachCorner(row, 8)
		attachStroke(row, RANK_COLORS[rank] or (isOwn and COLORS.green or Color3.fromRGB(46, 52, 74)), 2, isOwn and 0 or 0.35)
		row.Parent = scroll

		label({
			parent = row,
			text = "#" .. tostring(rank),
			textSize = 16,
			color = RANK_COLORS[rank] or COLORS.gold,
			size = UDim2.fromOffset(70, 46),
			position = UDim2.fromOffset(12, 0),
			align = Enum.TextXAlignment.Left,
		})
		label({
			parent = row,
			text = name .. (isOwn and "  (you)" or ""),
			textSize = 15,
			color = isOwn and COLORS.green or COLORS.white,
			size = UDim2.new(1, -240, 1, 0),
			position = UDim2.fromOffset(84, 0),
		})
		label({
			parent = row,
			text = "WAVE " .. tostring(wave),
			textSize = 15,
			color = RANK_COLORS[rank] or COLORS.gold,
			size = UDim2.fromOffset(140, 46),
			position = UDim2.new(1, -152, 0, 0),
			align = Enum.TextXAlignment.Right,
		})
	end

	if ownLabel then
		local best = tonumber((State.get() or {}).bestWave) or 0
		if ownRank then
			ownLabel.Text = string.format("Your best: wave %d   •   global rank #%d", best, ownRank)
		else
			ownLabel.Text = string.format("Your best: wave %d   •   not in the top 50 yet", best)
		end
	end
end

function Leaderboard.refresh()
	if Leaderboard.loading then
		return
	end
	Leaderboard.loading = true
	requestSerial = requestSerial + 1
	local serial = requestSerial
	if statusLabel then
		statusLabel.Text = "Loading..."
	end
	if refreshButton then
		refreshButton.AutoButtonColor = false
	end
	clearRows()
	addStatus("Loading...", COLORS.gold)

	task.spawn(function()
		local ok, result = pcall(function()
			return Net.func(Config.Remotes.GetLeaderboard):InvokeServer()
		end)
		-- A newer request may have started while this one yielded.
		if serial ~= requestSerial then
			return
		end
		Leaderboard.loading = false
		if not Leaderboard.visible then
			return
		end
		if ok and type(result) == "table" then
			render(result, false)
			if statusLabel then
				statusLabel.Text = string.format("Top %d players by best wave", #result)
			end
		else
			render(nil, true)
			if statusLabel then
				statusLabel.Text = "Offline"
			end
		end
	end)
end

-- --------------------------------------------------------------- build UI --
local function build()
	local root = make("Frame", {
		Name = "LeaderboardPanel",
		BackgroundColor3 = COLORS.ink,
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		ZIndex = 20,
	})
	root.Parent = guiLayer()
	Leaderboard.root = root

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
	sizeLimit.MaxSize = Vector2.new(860, 680)
	sizeLimit.MinSize = Vector2.new(300, 320)
	sizeLimit.Parent = panel

	label({
		parent = panel,
		text = "LEADERBOARD",
		textSize = 26,
		color = COLORS.gold,
		size = UDim2.new(1, -220, 0, 36),
		position = UDim2.fromOffset(20, 12),
	})
	statusLabel = label({
		parent = panel,
		text = "Top 50 players by best wave",
		textSize = 13,
		color = Color3.fromRGB(168, 178, 200),
		size = UDim2.new(1, -220, 0, 20),
		position = UDim2.fromOffset(20, 46),
	})
	ownLabel = label({
		parent = panel,
		text = "Your best: wave 0",
		textSize = 13,
		color = COLORS.gold,
		size = UDim2.new(1, -220, 0, 20),
		position = UDim2.fromOffset(20, 66),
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
	refreshButton = button({
		parent = panel,
		text = "REFRESH",
		size = UDim2.fromOffset(140, 48),
		position = UDim2.new(1, -216, 0, 14),
		color = COLORS.gold,
		textColor = COLORS.ink,
		textSize = 14,
		onClick = function()
			Leaderboard.refresh()
		end,
	})

	scroll = make("ScrollingFrame", {
		Name = "Content",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 8,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		Size = UDim2.new(1, -32, 1, -112),
		Position = UDim2.fromOffset(16, 100),
		ZIndex = 21,
	})
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 6)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = scroll
	local padding = Instance.new("UIPadding")
	padding.PaddingBottom = UDim.new(0, 20)
	padding.PaddingRight = UDim.new(0, 8)
	padding.Parent = scroll
	scroll.Parent = panel

	Screens.register("leaderboard", {
		open = function()
			Leaderboard.visible = true
			Leaderboard.root.Visible = true
			Leaderboard.refresh()
		end,
		close = function()
			Leaderboard.visible = false
			requestSerial = requestSerial + 1
			if Leaderboard.root then
				Leaderboard.root.Visible = false
			end
		end,
	})
end

function Leaderboard.start()
	build()
	-- The server pushes a fresh list when a personal best is saved.
	Net.event(Config.Remotes.Leaderboard).OnClientEvent:Connect(function(entries)
		if type(entries) == "table" then
			render(entries, false)
		end
	end)
	State.on(function()
		local snapshot = State.get() or {}
		if ownLabel and not Leaderboard.loading then
			local best = tonumber(snapshot.bestWave) or 0
			if not string.find(ownLabel.Text, "rank") then
				ownLabel.Text = string.format("Your best: wave %d", best)
			end
		end
	end)
end

return Leaderboard
