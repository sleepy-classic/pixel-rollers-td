--[[
	Achievements (ModuleScript, client)
	--------------------------------------------------------------------------
	The achievements book, as a full-height phone sheet.

	Ready-to-claim first, then in progress, then claimed. The server stores the
	claimed ids and pays the reward, so claiming is idempotent. Rows are 140 px
	tall, text is 18 px or larger, the claim button is 56 px tall.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.Achievements: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config"))
local Util = require(Package:FindFirstChild("Util"))
local Net = require(Package:FindFirstChild("Net"))

local Achievements = { visible = false }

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

local function rewardText(entry)
	local reward = "+" .. Util.formatNumber(entry.coins) .. " coins"
	if (entry.gems or 0) > 0 then
		reward = reward .. "   +" .. tostring(entry.gems) .. " gems"
	end
	return reward
end

local function clearRows(scroll)
	for _, child in ipairs(scroll:GetChildren()) do
		if child:IsA("Frame") or child:IsA("TextLabel") or child:IsA("TextButton") then
			child:Destroy()
		end
	end
end

local function draw(scroll, header)
	clearRows(scroll)
	local snapshot = State.get() or {}
	local claimedMap = snapshot.achievements or {}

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

	if header then
		header.Text = string.format("CLAIMED %d / %d", claimedCount, #ACHIEVEMENTS)
	end

	for order, row in ipairs(rows) do
		local entry = row.data
		local card = Kit.panel(scroll, {
			name = "Ach_" .. entry.id,
			size = UDim2.new(1, 0, 0, 140),
			order = order,
			strokeColor = row.claimed and Kit.colors.stroke or (row.complete and Kit.colors.green or Kit.colors.goldDark),
		})

		Kit.text(card, {
			name = "Name",
			text = entry.name,
			size = UDim2.new(1, -160, 0, 26),
			position = UDim2.fromOffset(12, 8),
			color = row.claimed and Kit.colors.muted or Kit.colors.white,
		})
		Kit.text(card, {
			name = "Desc",
			text = entry.desc,
			size = UDim2.new(1, -160, 0, 24),
			position = UDim2.fromOffset(12, 36),
			color = Kit.colors.muted,
		})

		local barColor = Kit.colors.gold
		if row.claimed or row.complete then
			barColor = Kit.colors.green
		end
		local _, setFraction = Kit.bar(card, {
			size = UDim2.new(1, -160, 0, 12),
			position = UDim2.fromOffset(12, 66),
			color = barColor,
		})
		setFraction(row.value / math.max(1, entry.goal))

		Kit.text(card, {
			name = "Progress",
			text = string.format("%s / %s",
				Util.formatNumber(math.min(row.value, entry.goal)),
				Util.formatNumber(entry.goal)),
			size = UDim2.new(1, -160, 0, 24),
			position = UDim2.fromOffset(12, 86),
			color = Kit.colors.text,
		})
		Kit.text(card, {
			name = "Reward",
			text = rewardText(entry),
			size = UDim2.new(1, -160, 0, 24),
			position = UDim2.fromOffset(12, 110),
			color = row.claimed and Kit.colors.muted or Kit.colors.gold,
		})

		local achievementId = entry.id
		Kit.button(card, {
			name = "Claim",
			text = row.claimed and "CLAIMED" or (row.complete and "CLAIM" or "LOCKED"),
			kind = (row.complete and not row.claimed) and "gold" or "dark",
			size = UDim2.fromOffset(132, 56),
			position = UDim2.new(1, -144, 0.5, 0),
			anchor = Vector2.new(0, 0.5),
			onClick = function()
				if row.claimed or not row.complete then
					return
				end
				Net.fire(Config.Remotes.ClaimAchievement, achievementId)
			end,
		})
	end
end

function Achievements.open()
	if Sheet.isOpen() and Sheet.currentName() ~= "achievements" then
		Sheet.close()
	end
	Achievements.visible = true

	Sheet.open({
		name = "achievements",
		title = "ACHIEVEMENTS",
		onClose = function()
			Achievements.visible = false
		end,
		build = function(content, _close, sheet)
			local header = Kit.text(content, {
				name = "Header",
				text = "CLAIMED 0 / " .. tostring(#ACHIEVEMENTS),
				size = UDim2.new(1, 0, 0, 26),
				position = UDim2.fromOffset(2, 0),
				color = Kit.colors.gold,
			})
			local scroll = Kit.scroll(content, {
				name = "List",
				size = UDim2.new(1, 0, 1, -40),
				position = UDim2.fromOffset(0, 36),
				gap = 10,
			})

			draw(scroll, header)
			local disconnect = State.on(function()
				if Achievements.visible then
					draw(scroll, header)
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

function Achievements.close()
	if Sheet.currentName() == "achievements" then
		Sheet.close()
	end
end

function Achievements.start()
	-- Built on first open.
end

return Achievements
