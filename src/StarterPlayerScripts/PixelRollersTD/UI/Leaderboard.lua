--[[
	Leaderboard (ModuleScript, client)
	--------------------------------------------------------------------------
	Global best-wave leaderboard (top 50, OrderedDataStore on the server), as a
	full-height phone sheet.

	Opening invokes GetLeaderboard once. The server also pushes a fresh list
	after a personal best. Every call is guarded by a request id, so a slow or
	failed invoke shows a retry button instead of a broken list. Rows are 72 px
	tall and the sheet never shows a blank box.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.Leaderboard: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config"))
local Net = require(Package:FindFirstChild("Net"))

local Leaderboard = {
	visible = false,
	loading = false,
}

local requestSerial = 0
local scroll
local statusLabel
local ownLabel
local latestEntries = nil
local latestFailed = false

local RANK_COLORS = {
	[1] = Color3.fromRGB(255, 214, 92),
	[2] = Color3.fromRGB(206, 214, 226),
	[3] = Color3.fromRGB(214, 148, 92),
}

local function clearRows()
	if not scroll then
		return
	end
	for _, child in ipairs(scroll:GetChildren()) do
		if child:IsA("Frame") or child:IsA("TextLabel") or child:IsA("TextButton") then
			child:Destroy()
		end
	end
end

local function addStatus(text, color)
	Kit.text(scroll, {
		text = text,
		size = UDim2.new(1, 0, 0, 64),
		color = color or Kit.colors.muted,
		align = Enum.TextXAlignment.Center,
		wrap = true,
	})
end

local function setOwnLabel(rank)
	local best = tonumber((State.get() or {}).bestWave) or 0
	if not ownLabel then
		return
	end
	if rank then
		ownLabel.Text = string.format("Your best: wave %d   ·   global rank #%d", best, rank)
	else
		ownLabel.Text = string.format("Your best: wave %d   ·   not in the top 50 yet", best)
	end
end

local function render(entries, failed)
	if not scroll then
		return
	end
	clearRows()
	local localName = Players.LocalPlayer and Players.LocalPlayer.Name or ""
	local ownRank = nil
	latestEntries = entries
	latestFailed = failed == true

	if entries == nil or #entries == 0 then
		if failed then
			addStatus("Could not load the leaderboard. Check your connection.", Kit.colors.red)
			Kit.button(scroll, {
				name = "Retry",
				text = "TRY AGAIN",
				kind = "gold",
				size = UDim2.new(1, 0, 0, 60),
				onClick = function()
					Leaderboard.refresh()
				end,
			})
		else
			addStatus("No scores yet. Clear a wave and take first place!", Kit.colors.gold)
		end
		setOwnLabel(nil)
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

		local row = Kit.panel(scroll, {
			name = "Rank_" .. tostring(rank),
			size = UDim2.new(1, 0, 0, 72),
			order = order,
			color = isOwn and Color3.fromRGB(44, 52, 40) or Kit.colors.panel,
			strokeColor = RANK_COLORS[rank] or (isOwn and Kit.colors.green or Kit.colors.stroke),
		})

		Kit.text(row, {
			name = "Rank",
			text = "#" .. tostring(rank),
			size = UDim2.fromOffset(80, 72),
			position = UDim2.fromOffset(12, 0),
			color = RANK_COLORS[rank] or Kit.colors.gold,
		})
		Kit.text(row, {
			name = "Name",
			text = name .. (isOwn and "  (you)" or ""),
			size = UDim2.new(1, -240, 0, 72),
			position = UDim2.fromOffset(92, 0),
			color = isOwn and Kit.colors.green or Kit.colors.white,
		})
		Kit.text(row, {
			name = "Wave",
			text = "WAVE " .. tostring(wave),
			size = UDim2.fromOffset(130, 72),
			position = UDim2.new(1, -142, 0, 0),
			align = Enum.TextXAlignment.Right,
			color = RANK_COLORS[rank] or Kit.colors.gold,
		})
	end

	setOwnLabel(ownRank)
end

function Leaderboard.refresh()
	if Leaderboard.loading then
		return
	end
	Leaderboard.loading = true
	requestSerial = requestSerial + 1
	local serial = requestSerial

	if statusLabel then
		statusLabel.Text = "LOADING..."
	end
	if scroll then
		clearRows()
		addStatus("Loading...", Kit.colors.gold)
	end

	task.spawn(function()
		local ok, result = pcall(function()
			return Net.func(Config.Remotes.GetLeaderboard):InvokeServer()
		end)
		if serial ~= requestSerial then
			return
		end
		Leaderboard.loading = false
		if ok and type(result) == "table" then
			render(result, false)
			if statusLabel then
				statusLabel.Text = string.format("TOP %d BY BEST WAVE", #result)
			end
		else
			render(nil, true)
			if statusLabel then
				statusLabel.Text = "OFFLINE"
			end
		end
	end)
end

function Leaderboard.open()
	if Sheet.isOpen() and Sheet.currentName() ~= "leaderboard" then
		Sheet.close()
	end
	Leaderboard.visible = true

	Sheet.open({
		name = "leaderboard",
		title = "RANK",
		onClose = function()
			Leaderboard.visible = false
			requestSerial = requestSerial + 1
			scroll = nil
			statusLabel = nil
			ownLabel = nil
		end,
		build = function(content, _close, sheet)
			statusLabel = Kit.text(content, {
				name = "Status",
				text = "TOP 50 BY BEST WAVE",
				size = UDim2.new(1, -150, 0, 26),
				position = UDim2.fromOffset(2, 0),
				color = Kit.colors.gold,
			})
			ownLabel = Kit.text(content, {
				name = "OwnBest",
				text = "Your best: wave 0",
				size = UDim2.new(1, -150, 0, 26),
				position = UDim2.fromOffset(2, 26),
				color = Kit.colors.text,
			})
			Kit.secondary(content, {
				name = "Refresh",
				text = "REFRESH",
				size = UDim2.fromOffset(140, 56),
				position = UDim2.new(1, -140, 0, 0),
				onClick = function()
					Leaderboard.refresh()
				end,
			})

			scroll = Kit.scroll(content, {
				name = "Ranks",
				size = UDim2.new(1, 0, 1, -68),
				position = UDim2.fromOffset(0, 60),
				gap = 8,
			})

			local disconnect = State.on(function()
				if Leaderboard.visible and not Leaderboard.loading then
					local rank = nil
					if latestEntries then
						local name = Players.LocalPlayer and Players.LocalPlayer.Name or ""
						for index, entry in ipairs(latestEntries) do
							if tostring(entry.name or "") == name then
								rank = tonumber(entry.rank) or index
								break
							end
						end
					end
					setOwnLabel(rank)
				end
			end)
			sheet.onClose(function()
				if disconnect then
					disconnect()
				end
			end)

			if latestEntries then
				render(latestEntries, latestFailed)
			end
			Leaderboard.refresh()
		end,
	})
end

function Leaderboard.close()
	if Sheet.currentName() == "leaderboard" then
		Sheet.close()
	end
end

function Leaderboard.start()
	-- One push listener for the whole session; it refreshes an open sheet.
	Net.event(Config.Remotes.Leaderboard).OnClientEvent:Connect(function(entries)
		if type(entries) == "table" and Leaderboard.visible then
			render(entries, false)
		end
	end)
end

return Leaderboard
