--[[
	Settings (ModuleScript, client)
	--------------------------------------------------------------------------
	Settings as a full-height phone sheet: three big toggles (music, sound
	effects, battle effects), the published roll odds, the pity counter and the
	build version.

	Toggles send SetSetting to the server, which is the source of truth and
	echoes the new values back in the next State snapshot.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.Settings: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config"))
local Net = require(Package:FindFirstChild("Net"))

local raritiesOk, Rarities = pcall(function()
	return require(Package:FindFirstChild("Rarities"))
end)

local Panel = { visible = false }

local send = function(key, value)
	Net.fire(Config.Remotes.SetSetting, key, value)
end

local function toggleRow(parent, key, label, order)
	local row = Kit.panel(parent, {
		name = key,
		size = UDim2.new(1, 0, 0, 76),
		order = order,
	})
	Kit.text(row, {
		name = "Label",
		text = label,
		size = UDim2.new(1, -136, 0, 76),
		position = UDim2.fromOffset(16, 0),
	})

	local pill = Kit.button(row, {
		name = "Toggle",
		text = "ON",
		size = UDim2.fromOffset(104, 56),
		position = UDim2.new(1, -120, 0.5, 0),
		anchor = Vector2.new(0, 0.5),
		onClick = function()
			local settings = (State.get() or {}).settings or {}
			local current = settings[key] ~= false
			send(key, not current)
		end,
	})

	local function refresh(snapshot)
		local settings = snapshot.settings or {}
		local on = settings[key] ~= false
		pill.Text = on and "ON" or "OFF"
		pill.BackgroundColor3 = on and Kit.colors.gold or Kit.colors.panelLight
		pill.TextColor3 = on and Kit.colors.ink or Kit.colors.text
	end

	return refresh
end

function Panel.open()
	if Sheet.isOpen() and Sheet.currentName() ~= "settings" then
		Sheet.close()
	end
	Panel.visible = true

	Sheet.open({
		name = "settings",
		title = "SETTINGS",
		onClose = function()
			Panel.visible = false
		end,
		build = function(content, _close, sheet)
			local scroll = Kit.scroll(content, {
				name = "SettingsList",
				size = UDim2.fromScale(1, 1),
				gap = 12,
			})

			local refreshers = {
				toggleRow(scroll, "music", "MUSIC", 1),
				toggleRow(scroll, "sfx", "SOUND EFFECTS", 2),
				toggleRow(scroll, "effects", "BATTLE EFFECTS", 3),
			}

			Kit.text(scroll, {
				name = "Controls",
				text = "Drag with the right mouse button, Q/E or the left stick to orbit. Scroll, pinch or R/F to zoom. Tap a green tile to place a tower.",
				size = UDim2.new(1, 0, 0, 96),
				order = 4,
				wrap = true,
				color = Kit.colors.muted,
			})

			Kit.text(scroll, {
				name = "OddsTitle",
				text = "ROLL ODDS",
				size = UDim2.new(1, 0, 0, 26),
				order = 5,
				color = Kit.colors.gold,
				textSize = Kit.TEXT_BIG,
			})

			if raritiesOk and Rarities then
				local order = 6
				local ok, odds = pcall(Rarities.odds)
				if ok and type(odds) == "table" then
					for _, entry in ipairs(odds) do
						local row = Kit.make("Frame", {
							Name = "Odds_" .. tostring(entry.name),
							Size = UDim2.new(1, 0, 0, 30),
							BackgroundTransparency = 1,
							LayoutOrder = order,
						})
						row.Parent = scroll
						Kit.text(row, {
							text = tostring(entry.name),
							size = UDim2.new(0.6, 0, 1, 0),
							color = entry.color or Kit.colors.text,
						})
						Kit.text(row, {
							text = string.format("%.1f%%", entry.weight),
							size = UDim2.new(0.4, 0, 1, 0),
							position = UDim2.fromScale(0.6, 0),
							align = Enum.TextXAlignment.Right,
						})
						order = order + 1
					end
				end
			end

			local pityLabel = Kit.text(scroll, {
				name = "Pity",
				text = "",
				size = UDim2.new(1, 0, 0, 64),
				order = 90,
				wrap = true,
				color = Kit.colors.text,
			})

			Kit.text(scroll, {
				name = "Version",
				text = string.format("%s  v%s  ·  pity %d  ·  1%% shiny (+25%% stats)",
					Config.GameName, Config.Version, Config.Roll.PityRolls),
				size = UDim2.new(1, 0, 0, 48),
				order = 91,
				wrap = true,
				color = Kit.colors.muted,
			})

			local function refresh(snapshot)
				for _, apply in ipairs(refreshers) do
					apply(snapshot)
				end
				pityLabel.Text = string.format(
					"Pity counter: %d / %d rolls. An Epic or better is guaranteed when the counter is full.",
					tonumber(snapshot.pity) or 0,
					Config.Roll.PityRolls
				)
			end

			refresh(State.get() or {})
			local disconnect = State.on(function(snapshot)
				if Panel.visible then
					refresh(snapshot)
				end
			end)
			sheet.onClose(function()
				if disconnect then
					disconnect()
				end
			end)
		end,
	})
end

function Panel.close()
	if Sheet.currentName() == "settings" then
		Sheet.close()
	end
end

function Panel.start()
	-- Built on first open.
end

return Panel
