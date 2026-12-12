--[[
	Daily (ModuleScript, client)
	--------------------------------------------------------------------------
	The 7-day daily reward ladder, as a full-height phone sheet.

	The server owns the streak and the claim (once per UTC day). This sheet
	draws the ladder, marks today, and sends ClaimDaily. Rows are 72 px tall and
	the claim button is 64 px tall.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.Daily: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config"))
local Util = require(Package:FindFirstChild("Util"))
local Net = require(Package:FindFirstChild("Net"))

local Daily = { visible = false }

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

local function todayIndex(streak, canClaim)
	if canClaim then
		return (math.max(0, streak) % 7) + 1
	end
	if streak <= 0 then
		return 0
	end
	return math.min(streak, 7)
end

local function clearRows(scroll)
	for _, child in ipairs(scroll:GetChildren()) do
		if child:IsA("Frame") or child:IsA("TextLabel") or child:IsA("TextButton") then
			child:Destroy()
		end
	end
end

function Daily.open()
	if Sheet.isOpen() and Sheet.currentName() ~= "daily" then
		Sheet.close()
	end
	Daily.visible = true

	Sheet.open({
		name = "daily",
		title = "DAILY REWARDS",
		subtitle = "Day 7 pays 1,000 coins and 10 gems",
		onClose = function()
			Daily.visible = false
		end,
		build = function(content, _close, sheet)
			local scroll = Kit.scroll(content, {
				name = "Ladder",
				size = UDim2.new(1, 0, 1, -116),
				gap = 8,
			})

			local countdown = Kit.text(content, {
				name = "Countdown",
				text = "Next reward in " .. Util.formatClock(secondsUntilReset()),
				size = UDim2.new(1, 0, 0, 24),
				position = UDim2.new(0, 0, 1, -92),
				align = Enum.TextXAlignment.Center,
				color = Kit.colors.muted,
			})

			local claimButton
			claimButton = Kit.action(content, {
				name = "ClaimDaily",
				text = "CLAIM",
				size = UDim2.new(1, 0, 0, 64),
				position = UDim2.new(0, 0, 1, -64),
				onClick = function()
					local snapshot = State.get() or {}
					if not (snapshot.daily and snapshot.daily.canClaim) then
						return
					end
					-- The server owns the once-per-day rule.
					Net.fire(Config.Remotes.ClaimDaily)
				end,
			})

			local function draw()
				clearRows(scroll)
				local snapshot = State.get() or {}
				local daily = snapshot.daily or {}
				local streak = math.max(0, tonumber(daily.streak) or 0)
				local canClaim = daily.canClaim == true
				local currentDay = todayIndex(streak, canClaim)

				for index, entry in ipairs(LADDER) do
					local isToday = canClaim and entry.day == currentDay
					local isClaimed = (not canClaim) and entry.day <= currentDay
					local locked = not isToday and not isClaimed

					local row = Kit.panel(scroll, {
						name = "Day_" .. tostring(entry.day),
						size = UDim2.new(1, 0, 0, 76),
						order = index,
						color = isToday and Color3.fromRGB(48, 42, 24) or Kit.colors.panel,
						strokeColor = isToday and Kit.colors.gold or (isClaimed and Kit.colors.green or Kit.colors.stroke),
					})

					local badge = Kit.panel(row, {
						name = "Badge",
						size = UDim2.fromOffset(48, 48),
						position = UDim2.fromOffset(12, 14),
						color = isToday and Kit.colors.gold or (isClaimed and Kit.colors.green or Kit.colors.panelLight),
					})
					Kit.text(badge, {
						name = "Day",
						text = tostring(entry.day),
						size = UDim2.fromScale(1, 1),
						align = Enum.TextXAlignment.Center,
						color = (isToday or isClaimed) and Kit.colors.ink or Kit.colors.white,
					})

					Kit.text(row, {
						name = "Label",
						text = "DAY " .. tostring(entry.day),
						size = UDim2.new(1, -280, 0, 26),
						position = UDim2.fromOffset(72, 10),
						color = locked and Kit.colors.muted or Kit.colors.white,
					})
					Kit.text(row, {
						name = "Reward",
						text = rewardText(entry),
						size = UDim2.new(1, -280, 0, 26),
						position = UDim2.fromOffset(72, 38),
						color = locked and Kit.colors.muted or Kit.colors.gold,
					})

					local status = isClaimed and "CLAIMED" or (isToday and "TODAY" or "LOCKED")
					local statusColor = isClaimed and Kit.colors.green or (isToday and Kit.colors.gold or Kit.colors.muted)
					Kit.text(row, {
						name = "Status",
						text = status,
						size = UDim2.fromOffset(150, 76),
						position = UDim2.new(1, -162, 0, 0),
						align = Enum.TextXAlignment.Right,
						color = statusColor,
					})
				end

				local nextDay = LADDER[currentDay] or LADDER[1]
				if canClaim then
					claimButton.Text = "CLAIM DAY " .. tostring(nextDay.day)
					claimButton.BackgroundColor3 = Kit.colors.gold
					claimButton.TextColor3 = Kit.colors.ink
				else
					claimButton.Text = "COME BACK TOMORROW"
					claimButton.BackgroundColor3 = Kit.colors.panelLight
					claimButton.TextColor3 = Kit.colors.text
				end
				countdown.Text = "Next reward in " .. Util.formatClock(secondsUntilReset())
			end

			draw()
			local disconnect = State.on(function()
				if Daily.visible then
					draw()
				end
			end)
			sheet.onClose(function()
				if disconnect then
					disconnect()
				end
			end)

			Net.fire(Config.Remotes.RequestState)
		end,
	})
end

function Daily.close()
	if Sheet.currentName() == "daily" then
		Sheet.close()
	end
end

function Daily.start()
	-- Built on first open.
end

return Daily
