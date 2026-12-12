--[[
	Tutorial (ModuleScript, client)
	--------------------------------------------------------------------------
	A three-step overlay for a first join: pick a map, roll a tower, place it.
	It can be skipped, and it only shows when the save has no rolls and no best
	wave, so a returning player never sees it again.

	It is a full-screen overlay, not a sheet: there is no game under it yet.
]]

local TweenService = game:GetService("TweenService")

local UI = script.Parent
local Theme = require(UI:WaitForChild("Theme"))
local Kit = require(UI:WaitForChild("Kit"))
local State = require(UI.Parent:WaitForChild("State"))

local Tutorial = {}

local STEPS = {
	{
		title = "PICK A MAP",
		body = "Three maps, each with its own path.\nTap PLAY and it builds in front of you.",
	},
	{
		title = "ROLL A TOWER",
		body = "Open ROLL and spend coins.\nEvery tower you own can be placed.",
	},
	{
		title = "PLACE IT",
		body = "Tap a green tile to build.\nPress START WAVE when you are ready.",
	},
}

local overlay = nil

local function destroy()
	if overlay then
		overlay:Destroy()
		overlay = nil
	end
end

local function goToMapSheet()
	destroy()
	local ok, err = pcall(function()
		local module = UI:FindFirstChild("MapSheet")
		if module then
			require(module).open()
		end
	end)
	if not ok then
		warn("[PixelRollersTD] Tutorial could not open the map list: " .. tostring(err))
	end
end

function Tutorial.open()
	if overlay then
		return
	end

	local gui = Theme.gui()
	gui.IgnoreGuiInset = false

	local root = Kit.make("Frame", {
		Name = "Tutorial",
		Size = UDim2.fromScale(1, 1),
		Position = UDim2.fromOffset(0, 0),
		BackgroundColor3 = Kit.colors.backdrop,
		BackgroundTransparency = 0.35,
		BorderSizePixel = 0,
		ZIndex = 80,
	})
	root.Parent = gui
	overlay = root

	local card = Kit.panel(root, {
		name = "Card",
		size = UDim2.new(0, 344, 0, 316),
		position = UDim2.fromScale(0.5, 0.5),
		anchor = Vector2.new(0.5, 0.5),
		color = Kit.colors.panel,
		z = 81,
	})

	local stepLabel = Kit.text(card, {
		name = "Step",
		text = "1/3",
		textSize = Kit.TEXT,
		color = Kit.colors.gold,
		size = UDim2.new(1, -32, 0, 24),
		position = UDim2.fromOffset(16, 12),
	})

	local titleLabel = Kit.text(card, {
		name = "Title",
		text = "",
		textSize = Kit.TEXT_HUGE,
		color = Kit.colors.white,
		size = UDim2.new(1, -32, 0, 44),
		position = UDim2.fromOffset(16, 42),
	})

	local bodyLabel = Kit.text(card, {
		name = "Body",
		text = "",
		textSize = 20,
		color = Kit.colors.muted,
		size = UDim2.new(1, -32, 0, 96),
		position = UDim2.fromOffset(16, 92),
		wrap = true,
		verticalAlign = Enum.TextYAlignment.Top,
	})

	local nextButton = Kit.action(card, {
		name = "Next",
		text = "NEXT",
		textSize = Kit.TEXT_BIG,
		size = UDim2.new(1, -32, 0, Kit.TALL_BIG),
		position = UDim2.new(0, 16, 1, -Kit.TALL_BIG - 60),
	})

	local skipButton = Kit.secondary(card, {
		name = "Skip",
		text = "SKIP",
		size = UDim2.new(1, -32, 0, Kit.TALL),
		position = UDim2.new(0, 16, 1, -Kit.TALL - 4),
		onClick = function()
			goToMapSheet()
		end,
	})

	local index = 1
	local function show()
		local step = STEPS[index]
		if not step then
			goToMapSheet()
			return
		end
		stepLabel.Text = string.format("%d/%d", index, #STEPS)
		titleLabel.Text = step.title
		bodyLabel.Text = step.body
		nextButton.Text = index == #STEPS and "LET'S BUILD" or "NEXT"
	end

	nextButton.Activated:Connect(function()
		index = index + 1
		show()
	end)

	show()

	-- Fade in so it never pops in front of a loading screen.
	root.BackgroundTransparency = 1
	TweenService:Create(root, TweenInfo.new(0.2), { BackgroundTransparency = 0.35 }):Play()
end

-- Runs only on a fresh save: no rolls and no best wave yet.
function Tutorial.maybeRun()
	local state = State.get() or {}
	local rolls = tonumber(state.totalRolls) or 0
	local best = tonumber(state.bestWave) or 0
	if rolls == 0 and best == 0 then
		Tutorial.open()
		return true
	end
	return false
end

-- Main.client.lua calls start() on every client module. Wait for a real
-- snapshot (coins above 0) so a returning player never sees the tutorial just
-- because the first snapshot had not arrived yet.
function Tutorial.start()
	local ran = false
	local disconnect = nil

	local function run()
		if ran then
			return
		end
		ran = true
		if disconnect then
			disconnect()
		end
		if overlay then
			return
		end
		local ok, err = pcall(Tutorial.maybeRun)
		if not ok then
			warn("[PixelRollersTD] Tutorial failed: " .. tostring(err))
		end
	end

	disconnect = State.on(function(snapshot)
		if type(snapshot) == "table" and (tonumber(snapshot.coins) or 0) > 0 then
			task.delay(0.4, run)
		end
	end)

	-- Fallback: never leave a first join without the help after 10 seconds.
	task.delay(10, run)
end

return Tutorial
