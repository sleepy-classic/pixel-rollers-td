--[[
	Settings (ModuleScript, client)
	--------------------------------------------------------------------------
	The settings panel: three switches (music, sound effects, battle effects),
	the published roll odds, the pity counter and the build version.

	Switches send `SetSetting` to the server. The server is the source of truth
	and echoes the new values back in the next State snapshot.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local GuiService = game:GetService("GuiService")

local Shared = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Net = require(Shared:WaitForChild("Net"))
local State = require(script.Parent.Parent.State)
local Theme = require(script.Parent.Theme)
local Screens = require(script.Parent.Screens)

local raritiesOk, Rarities = pcall(require, Shared:WaitForChild("Rarities", 10))

local Settings = {}

local panel
local musicButton
local sfxButton
local effectsButton
local pityLabel
local firstButton

local function switchText(label, value)
	return label .. ": " .. (value and "ON" or "OFF")
end

local function styleSwitch(button, value)
	button.TextColor3 = value and Theme.colors.green or Theme.colors.muted
end

local function send(key, value)
	Net.fire(Config.Remotes.SetSetting, key, value)
end

local function build()
	local gui = Theme.gui()
	local existing = gui:FindFirstChild("SettingsPanel")
	if existing then
		existing:Destroy()
	end

	panel = Theme.panel({
		Name = "SettingsPanel",
		size = UDim2.new(0.62, 0, 0.78, 0),
		position = UDim2.fromScale(0.5, 0.5),
		parent = gui,
		zIndex = 20,
	})
	panel.Visible = false

	Theme.label({
		text = "SETTINGS",
		size = UDim2.new(1, -24, 0, 34),
		position = UDim2.fromOffset(12, 10),
		textSize = 26,
		textColor = Theme.colors.gold,
		align = Enum.TextXAlignment.Left,
		parent = panel,
		zIndex = 21,
	})

	local close = Theme.button({
		text = "X",
		size = UDim2.fromOffset(44, 44),
		position = UDim2.new(1, -56, 0, 10),
		color = Theme.colors.panelLight,
		textColor = Theme.colors.gold,
		parent = panel,
		zIndex = 22,
		onClick = function()
			Screens.close()
		end,
	})

	local scroll = Theme.scroll({
		size = UDim2.new(1, -24, 1, -74),
		position = UDim2.fromOffset(12, 62),
		parent = panel,
		zIndex = 21,
		padding = 8,
		gap = 8,
	})

	-- ------------------------------------------------------------- switches --
	local settings = State.get().settings or {}
	musicButton = Theme.button({
		Name = "MusicSwitch",
		text = switchText("MUSIC", settings.music ~= false),
		size = UDim2.new(1, -18, 0, 46),
		color = Theme.colors.panelLight,
		parent = scroll,
		zIndex = 22,
		onClick = function()
			local current = (State.get().settings or {}).music ~= false
			send("music", not current)
		end,
	})
	musicButton.TextXAlignment = Enum.TextXAlignment.Left
	styleSwitch(musicButton, settings.music ~= false)

	sfxButton = Theme.button({
		Name = "SoundSwitch",
		text = switchText("SOUND EFFECTS", settings.sfx ~= false),
		size = UDim2.new(1, -18, 0, 46),
		color = Theme.colors.panelLight,
		parent = scroll,
		zIndex = 22,
		onClick = function()
			local current = (State.get().settings or {}).sfx ~= false
			send("sfx", not current)
		end,
	})
	sfxButton.TextXAlignment = Enum.TextXAlignment.Left
	styleSwitch(sfxButton, settings.sfx ~= false)

	effectsButton = Theme.button({
		Name = "EffectsSwitch",
		text = switchText("BATTLE EFFECTS", settings.effects ~= false),
		size = UDim2.new(1, -18, 0, 46),
		color = Theme.colors.panelLight,
		parent = scroll,
		zIndex = 22,
		onClick = function()
			local current = (State.get().settings or {}).effects ~= false
			send("effects", not current)
		end,
	})
	effectsButton.TextXAlignment = Enum.TextXAlignment.Left
	styleSwitch(effectsButton, settings.effects ~= false)

	Theme.label({
		text = "Controls: drag with the right mouse button, Q/E or the left stick to orbit. Scroll, pinch or R/F to zoom. Left click / tap a build tile to place a tower.",
		size = UDim2.new(1, -18, 0, 54),
		textSize = 12,
		transparent = true,
		textColor = Theme.colors.muted,
		align = Enum.TextXAlignment.Left,
		wrap = true,
		parent = scroll,
		zIndex = 22,
	})

	-- ----------------------------------------------------------------- odds --
	Theme.label({
		text = "ROLL ODDS",
		size = UDim2.new(1, -18, 0, 24),
		textSize = 16,
		transparent = true,
		textColor = Theme.colors.gold,
		align = Enum.TextXAlignment.Left,
		parent = scroll,
		zIndex = 22,
	})

	if raritiesOk and Rarities then
		for _, entry in ipairs(Rarities.odds()) do
			local row = Theme.make("Frame", {
				Name = "Odds_" .. entry.name,
				Size = UDim2.new(1, -18, 0, 22),
				BackgroundTransparency = 1,
				parent = scroll,
				zIndex = 22,
			})
			Theme.label({
				text = entry.name,
				size = UDim2.new(0.6, 0, 1, 0),
				textSize = 14,
				transparent = true,
				textColor = entry.color,
				align = Enum.TextXAlignment.Left,
				parent = row,
				zIndex = 23,
			})
			Theme.label({
				text = string.format("%.1f%%", entry.weight),
				size = UDim2.new(0.4, 0, 1, 0),
				position = UDim2.fromScale(0.6, 0),
				textSize = 14,
				transparent = true,
				textColor = Theme.colors.text,
				align = Enum.TextXAlignment.Right,
				parent = row,
				zIndex = 23,
			})
		end
	end

	pityLabel = Theme.label({
		text = "",
		size = UDim2.new(1, -18, 0, 34),
		textSize = 13,
		transparent = true,
		textColor = Theme.colors.muted,
		align = Enum.TextXAlignment.Left,
		wrap = true,
		parent = scroll,
		zIndex = 22,
	})

	Theme.label({
		text = Config.GameName .. "  v" .. Config.Version .. "  -  pity " .. tostring(Config.Roll.PityRolls) .. "  -  1% shiny chance (+25% stats)",
		size = UDim2.new(1, -18, 0, 34),
		textSize = 11,
		transparent = true,
		textColor = Theme.colors.muted,
		align = Enum.TextXAlignment.Left,
		wrap = true,
		parent = scroll,
		zIndex = 22,
	})

	firstButton = musicButton

	-- Keep the switches in sync with the server echo.
	State.on(function(snapshot)
		local current = snapshot.settings or {}
		if musicButton then
			musicButton.Text = switchText("MUSIC", current.music ~= false)
			styleSwitch(musicButton, current.music ~= false)
		end
		if sfxButton then
			sfxButton.Text = switchText("SOUND EFFECTS", current.sfx ~= false)
			styleSwitch(sfxButton, current.sfx ~= false)
		end
		if effectsButton then
			effectsButton.Text = switchText("BATTLE EFFECTS", current.effects ~= false)
			styleSwitch(effectsButton, current.effects ~= false)
		end
		if pityLabel then
			pityLabel.Text = string.format(
				"Pity counter: %d / %d rolls. An Epic or better is guaranteed on the next roll when the counter is full.",
				snapshot.pity or 0,
				Config.Roll.PityRolls
			)
		end
	end)

	-- Close with the gamepad B button or Escape.
	local input = game:GetService("UserInputService")
	input.InputBegan:Connect(function(instance, processed)
		if processed then
			return
		end
		if Screens.current() ~= "settings" then
			return
		end
		if instance.KeyCode == Enum.KeyCode.ButtonB or instance.KeyCode == Enum.KeyCode.Escape then
			Screens.close()
		end
	end)

	return close
end

local Panel = {}

function Panel.start()
	pcall(build)
	Screens.register("settings", Panel)
end

function Panel.open()
	if not panel then
		return
	end
	panel.Visible = true
	panel.Parent = Theme.gui()
	if firstButton then
		GuiService.SelectedObject = firstButton
	end
end

function Panel.close()
	if panel then
		panel.Visible = false
	end
	GuiService.SelectedObject = nil
end

return Panel
