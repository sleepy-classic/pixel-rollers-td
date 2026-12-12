--[[
	RollScreen (ModuleScript, client)
	--------------------------------------------------------------------------
	The gacha sheet, rebuilt for phones.

	Layout inside the full-height sheet (one screen, no floating lists):
	  * balance row: coins and gems
	  * pity line with a bar, and the luck timer when it is running
	  * two big gold buttons: ROLL x1 and ROLL x10
	  * results grid with art, rarity colour, NEW / GOLDEN / star tags
	  * a DONE button that closes the sheet

	The server still owns every result. This module only draws what the
	`RollResult` remote sends and asks for a roll. Odds, pity and cost come from
	Config and Rarities, so they cannot drift from the server math.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local UI = script.Parent
local Theme = require(UI:WaitForChild("Theme"))
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local State = require(UI.Parent:WaitForChild("State"))
local Notify = require(UI:WaitForChild("Notify"))

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.RollScreen: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config") or Package:WaitForChild("Config", 10))
local Util = require(Package:FindFirstChild("Util") or Package:WaitForChild("Util", 10))
local Rarities = require(Package:FindFirstChild("Rarities") or Package:WaitForChild("Rarities", 10))
local Towers = require(Package:FindFirstChild("Towers") or Package:WaitForChild("Towers", 10))
local Net = require(Package:FindFirstChild("Net") or Package:WaitForChild("Net", 10))

local COLORS = Kit.colors
local RollScreen = {}

local open = false
local started = false
local connecting = false

-- Sheet widgets, rebuilt every time the sheet opens.
local labels = {}        -- coins, gems, pity, luck
local pityFill = nil
local roll1 = nil
local roll10 = nil
local autoButton = nil
local resultsScroll = nil
local statusLabel = nil
local doneButton = nil

local connections = {}
local rollSound = nil

-- Auto-Roll is free while its game pass id is 0, and needs the pass after that.
-- This mirrors the server rule in RollService.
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
		rollSound = Instance.new("Sound")
		rollSound.SoundId = "rbxasset://sounds/electronicpingshort.wav"
		rollSound.Volume = 0.5
		rollSound.Parent = SoundService
	end
	rollSound.TimePosition = 0
	rollSound:Play()
end

--------------------------------------------------------------------------------
-- Tower art
--------------------------------------------------------------------------------

local function towerArt(parent, tower, pixels, shiny)
	local holder = Kit.make("Frame", {
		Name = "Art",
		Size = UDim2.fromOffset(pixels, pixels),
		Position = UDim2.new(0.5, 0, 0, 6),
		AnchorPoint = Vector2.new(0.5, 0),
		BackgroundTransparency = 1,
	})
	local ok, icon = pcall(Theme.towerIcon, tower, pixels, shiny == true)
	if ok and icon then
		icon.Parent = holder
	else
		Kit.make("Frame", {
			Size = UDim2.fromScale(0.7, 0.7),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = tower.colors and tower.colors.base or COLORS.blue,
			BorderSizePixel = 0,
		}).Parent = holder
	end
	holder.Parent = parent
	return holder
end

--------------------------------------------------------------------------------
-- Summary and buttons
--------------------------------------------------------------------------------

local function refresh()
	local state = State.get() or {}
	local coins = tonumber(state.coins) or 0
	local gems = tonumber(state.gems) or 0
	local pity = tonumber(state.pity) or 0
	local limit = tonumber(Config.Roll.PityRolls) or 50

	if labels.coins then
		labels.coins.Text = Util.formatNumber(coins) .. " COINS"
	end
	if labels.gems then
		labels.gems.Text = Util.formatNumber(gems) .. " GEMS"
	end
	if labels.pity then
		labels.pity.Text = string.format("PITY %d/%d", math.min(pity, limit), limit)
	end
	if pityFill then
		pityFill.Size = UDim2.fromScale(math.clamp(pity / limit, 0, 1), 1)
	end
	if labels.luck then
		local seconds = tonumber(state.luckSecondsLeft) or 0
		local mult = tonumber(state.luckMult) or 1
		if seconds > 0 and mult > 1 then
			labels.luck.Text = string.format("LUCK x%.1f  %s", mult, Util.formatTime(seconds))
			labels.luck.Visible = true
		else
			labels.luck.Visible = false
		end
	end

	local rollCost = tonumber(state.rollCost) or Config.Economy.RollCost
	local roll10Cost = tonumber(state.roll10Cost)
		or math.floor(Config.Economy.RollCost * 10 * Config.Economy.Roll10Multiplier)

	if roll1 then
		roll1.Text = string.format("ROLL x1\n%d", rollCost)
		roll1.BackgroundColor3 = coins >= rollCost and COLORS.gold or COLORS.panelLight
		roll1.TextColor3 = coins >= rollCost and COLORS.ink or COLORS.muted
	end
	if roll10 then
		roll10.Text = string.format("ROLL x10\n%d", roll10Cost)
		roll10.BackgroundColor3 = coins >= roll10Cost and COLORS.gold or COLORS.panelLight
		roll10.TextColor3 = coins >= roll10Cost and COLORS.ink or COLORS.muted
	end

	if autoButton then
		local allowed = autoRollAllowed(state.ownedPasses or {})
		local on = state.autoRoll == true
		autoButton.Text = allowed and (on and "AUTO-ROLL: ON" or "AUTO-ROLL: OFF") or "AUTO-ROLL (PASS)"
		autoButton.BackgroundColor3 = (allowed and on) and COLORS.green or COLORS.panelLight
		autoButton.TextColor3 = (allowed and on) and COLORS.ink or COLORS.text
	end
end

local function requestRoll(count)
	local state = State.get() or {}
	local coins = tonumber(state.coins) or 0
	local cost = count == 10
		and (tonumber(state.roll10Cost) or math.floor(Config.Economy.RollCost * 10 * Config.Economy.Roll10Multiplier))
		or (tonumber(state.rollCost) or Config.Economy.RollCost)
	if coins < cost then
		Notify.show(string.format("Need %d coins. Clear waves to earn more.", cost), "bad")
		return
	end
	if connecting then
		return
	end
	connecting = true
	Net.fire(Config.Remotes.Roll, count)
	task.delay(0.9, function()
		connecting = false
	end)
	if statusLabel then
		statusLabel.Text = "Rolling..."
	end
end

local function toggleAuto()
	local state = State.get() or {}
	if not autoRollAllowed(state.ownedPasses or {}) then
		Notify.show("Auto-Roll needs the Auto-Roll game pass.", "bad")
		return
	end
	local nextValue = state.autoRoll ~= true
	Net.fire(Config.Remotes.AutoRoll, nextValue)
	refresh()
end

--------------------------------------------------------------------------------
-- Results
--------------------------------------------------------------------------------

local function clearResults()
	if not resultsScroll then
		return
	end
	for _, child in ipairs(resultsScroll:GetChildren()) do
		if child:IsA("Frame") or child:IsA("TextLabel") or child:IsA("UIGridLayout") then
			child:Destroy()
		end
	end
end

local function resultCard(result, order, cells)
	local tower = Towers.byId[result.towerId]
	if not tower then
		return
	end
	local rarity = Rarities.get(result.rarity)
	local accent = rarity and rarity.color or COLORS.gold

	local card = Kit.panel(resultsScroll, {
		name = tower.id,
		size = UDim2.fromScale(1, 1),
		color = COLORS.panelLight,
		radius = 10,
		strokeColor = accent,
		strokeThickness = 3,
		order = order,
		z = 4,
	})
	Kit.make("UIScale", { Scale = cells or 1 }).Parent = card

	towerArt(card, tower, 52, result.shiny)

	local name = Kit.text(card, {
		name = "Name",
		text = tower.name or tower.id,
		textSize = Kit.TEXT,
		color = COLORS.text,
		size = UDim2.new(1, -8, 0, 40),
		position = UDim2.new(0, 4, 0, 62),
		wrap = true,
		align = Enum.TextXAlignment.Center,
	})
	name.TextYAlignment = Enum.TextYAlignment.Top

	Kit.text(card, {
		name = "Rarity",
		text = result.rarity or "Common",
		textSize = Kit.TEXT,
		color = accent,
		size = UDim2.new(1, -8, 0, 22),
		position = UDim2.new(0, 4, 0, 106),
		align = Enum.TextXAlignment.Center,
	})

	local tags = {}
	if result.isNew then
		table.insert(tags, "NEW")
	end
	if result.shiny then
		table.insert(tags, "GOLDEN")
	end
	if (result.stars or 0) > 0 then
		table.insert(tags, "+" .. tostring(result.stars) .. " STAR")
	end
	if #tags > 0 then
		Kit.text(card, {
			name = "Tags",
			text = table.concat(tags, "  "),
			textSize = Kit.TEXT,
			color = COLORS.gold,
			size = UDim2.new(1, -8, 0, 24),
			position = UDim2.new(0, 4, 0, 130),
			align = Enum.TextXAlignment.Center,
		})
	end
end

local function showResults(list)
	if not resultsScroll then
		return
	end
	clearResults()

	local columns = 3
	local cellWidth = math.floor((resultsScroll.AbsoluteSize.X > 0 and resultsScroll.AbsoluteSize.X or 340) / columns) - 10
	local cellHeight = 160
	local grid = Kit.make("UIGridLayout", {
		CellSize = UDim2.fromOffset(math.max(96, cellWidth), cellHeight),
		CellPadding = UDim2.fromOffset(8, 8),
		FillDirectionMaxCells = columns,
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	grid.Parent = resultsScroll

	for index, result in ipairs(list) do
		resultCard(result, index, 1)
		-- Short shimmer on high rarity: a gold border pulse, 0.4 s, no spin.
		if result.rarity == "Legendary" or result.rarity == "Mythic" or result.rarity == "Secret" then
			local cell = resultsScroll:FindFirstChild(tostring(result.towerId))
			if cell then
				TweenService:Create(cell, TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
					BackgroundColor3 = COLORS.goldDark,
				}):Play()
				TweenService:Create(cell, TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
					BackgroundColor3 = COLORS.panelLight,
				}):Play()
			end
		end
		playRaritySound(result.rarity)
	end

	if statusLabel then
		statusLabel.Text = string.format("%d rolled. Tap DONE to keep playing.", #list)
	end
	if doneButton then
		doneButton.Visible = true
	end
end

local function normalise(results)
	local list = {}
	if type(results) ~= "table" then
		return list
	end
	for _, raw in ipairs(results) do
		if type(raw) == "table" then
			table.insert(list, {
				towerId = raw.towerId or raw.id,
				rarity = raw.rarity or "Common",
				shiny = raw.shiny == true,
				isNew = raw.isNew == true or raw.new == true,
				stars = tonumber(raw.stars) or 0,
			})
		end
	end
	return list
end

--------------------------------------------------------------------------------
-- Sheet
--------------------------------------------------------------------------------

function RollScreen.open()
	if open then
		return
	end
	open = true
	local opened = Sheet.open({
		name = "roll",
		title = "ROLL",
		build = function(content, close)
			labels = {}
			local camera = workspace.CurrentCamera
			local viewport = camera and camera.ViewportSize or Vector2.new(390, 844)
			local compact = viewport.Y < 520
			local summaryH = compact and 64 or 108
			local rowH = 64
			local autoH = compact and 0 or 56
			local doneH = 68

			local summary = Kit.panel(content, {
				name = "Summary",
				size = UDim2.new(1, 0, 0, summaryH),
				color = COLORS.panel,
				z = 4,
			})

			labels.coins = Kit.text(summary, {
				name = "Coins",
				text = "0 COINS",
				textSize = Kit.TEXT,
				color = COLORS.gold,
				size = UDim2.new(0.5, -12, 0, 24),
				position = UDim2.fromOffset(10, 8),
			})
			labels.gems = Kit.text(summary, {
				name = "Gems",
				text = "0 GEMS",
				textSize = Kit.TEXT,
				color = COLORS.blue,
				size = UDim2.new(0.5, -12, 0, 24),
				position = UDim2.new(0.5, 4, 0, 8),
			})
			labels.pity = Kit.text(summary, {
				name = "Pity",
				text = "PITY 0/50",
				textSize = Kit.TEXT,
				color = COLORS.muted,
				size = UDim2.new(1, -20, 0, 22),
				position = UDim2.fromOffset(10, 34),
			})
			local pityHolder = Kit.make("Frame", {
				Name = "PityBar",
				Size = UDim2.new(1, -20, 0, 10),
				Position = UDim2.fromOffset(10, summaryH - 18),
				BackgroundColor3 = COLORS.ink,
				BorderSizePixel = 0,
				ZIndex = 4,
			})
			pityHolder.Parent = summary
			Kit.corner(pityHolder, 5)
			pityFill = Kit.make("Frame", {
				Name = "Fill",
				Size = UDim2.fromScale(0, 1),
				BackgroundColor3 = COLORS.gold,
				BorderSizePixel = 0,
				ZIndex = 5,
			})
			Kit.corner(pityFill, 5)
			pityFill.Parent = pityHolder

			labels.luck = Kit.text(summary, {
				name = "Luck",
				text = "",
				textSize = Kit.TEXT,
				color = COLORS.green,
				size = UDim2.new(1, -20, 0, 22),
				position = UDim2.fromOffset(10, compact and 0 or 58),
				visible = false,
			})
			labels.luck.Visible = false
			if compact then
				labels.luck.Position = UDim2.fromOffset(10, 34)
				labels.pity.Position = UDim2.fromOffset(10, 8)
				labels.pity.Size = UDim2.new(0.5, -12, 0, 24)
				labels.pity.Position = UDim2.new(0.5, 4, 0, 8)
				pityHolder.Position = UDim2.new(1, -140, 0, 40)
				pityHolder.Size = UDim2.fromOffset(120, 10)
			end

			local rollRow = Kit.make("Frame", {
				Name = "RollRow",
				Size = UDim2.new(1, 0, 0, rowH),
				Position = UDim2.fromOffset(0, summaryH + 8),
				BackgroundTransparency = 1,
				ZIndex = 4,
			})
			rollRow.Parent = content

			roll1 = Kit.action(rollRow, {
				name = "Roll1",
				text = "ROLL x1",
				textSize = Kit.TEXT,
				size = UDim2.new(0.5, -6, 1, 0),
				position = UDim2.fromOffset(0, 0),
				onClick = function()
					requestRoll(1)
				end,
			})
			roll10 = Kit.action(rollRow, {
				name = "Roll10",
				text = "ROLL x10",
				textSize = Kit.TEXT,
				size = UDim2.new(0.5, -6, 1, 0),
				position = UDim2.new(0.5, 6, 0, 0),
				onClick = function()
					requestRoll(10)
				end,
			})

			if autoH > 0 then
				autoButton = Kit.secondary(content, {
					name = "Auto",
					text = "AUTO-ROLL: OFF",
					textSize = Kit.TEXT,
					size = UDim2.new(1, 0, 0, 48),
					position = UDim2.fromOffset(0, summaryH + rowH + 16),
					onClick = toggleAuto,
				})
			end

			local resultsTop = summaryH + rowH + 16 + autoH + (autoH > 0 and 8 or 0)
			statusLabel = Kit.text(content, {
				name = "Status",
				text = "Roll for a tower. Odds are fixed by the server.",
				textSize = Kit.TEXT,
				color = COLORS.muted,
				size = UDim2.new(1, 0, 0, 24),
				position = UDim2.fromOffset(0, resultsTop),
			})

			resultsScroll = Kit.scroll(content, {
				name = "Results",
				size = UDim2.new(1, 0, 1, -(resultsTop + 30 + doneH)),
				position = UDim2.fromOffset(0, resultsTop + 30),
				gap = 8,
				padding = 4,
			})

			doneButton = Kit.action(content, {
				name = "Done",
				text = "DONE",
				textSize = Kit.TEXT_BIG,
				size = UDim2.new(1, 0, 0, 60),
				position = UDim2.new(0, 0, 1, -60),
				onClick = function()
					close()
				end,
			})
			doneButton.Visible = false

			refresh()
		end,
		onClose = function()
			open = false
			labels = {}
			pityFill = nil
			roll1 = nil
			roll10 = nil
			autoButton = nil
			resultsScroll = nil
			statusLabel = nil
			doneButton = nil
		end,
	})
	if not opened then
		open = false
	end
end

function RollScreen.close()
	Sheet.close()
	open = false
end

function RollScreen.toggle()
	if open then
		RollScreen.close()
	else
		RollScreen.open()
	end
end

function RollScreen.isOpen()
	return open
end

function RollScreen.start()
	if started then
		return
	end
	started = true

	table.insert(connections, State.on(function()
		refresh()
	end))

	table.insert(connections, Net.event(Config.Remotes.RollResult).OnClientEvent:Connect(function(results)
		local list = normalise(results)
		if #list == 0 then
			return
		end
		-- Auto-roll can deliver results while this sheet is closed.
		if not open then
			RollScreen.open()
		end
		if resultsScroll then
			showResults(list)
		end
	end))
end

return RollScreen
