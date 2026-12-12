--[[
	Quests (ModuleScript, client)
	--------------------------------------------------------------------------
	The three daily quests, as a full-height phone sheet.

	The server owns the list, the progress and the claim. This sheet only draws
	what the State snapshot says and asks to claim. Rows are 120 px tall, text is
	18 px or larger, and the claim button is 56 px tall.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.Quests: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config"))
local Util = require(Package:FindFirstChild("Util"))
local Net = require(Package:FindFirstChild("Net"))

local Quests = { visible = false }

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

local function secondsUntilReset()
	local day = 24 * 60 * 60
	return day - (os.time() % day)
end

local function rewardText(info)
	local text = "+" .. Util.formatNumber(info.coins) .. " coins"
	if (info.gems or 0) > 0 then
		text = text .. "   +" .. tostring(info.gems) .. " gems"
	end
	return text
end

local function clearRows(scroll)
	for _, child in ipairs(scroll:GetChildren()) do
		if child:IsA("Frame") or child:IsA("TextLabel") or child:IsA("TextButton") then
			child:Destroy()
		end
	end
end

local function draw(scroll)
	clearRows(scroll)
	local snapshot = State.get() or {}
	local list = (snapshot.quests or {}).list or {}

	if #list == 0 then
		Kit.text(scroll, {
			text = "Your quests are loading. Play a wave to start progress.",
			size = UDim2.new(1, 0, 0, 72),
			color = Kit.colors.gold,
			wrap = true,
		})
		return
	end

	for index, quest in ipairs(list) do
		local info = infoFor(quest.id)
		local target = math.max(1, tonumber(quest.target) or 1)
		local progress = math.clamp(tonumber(quest.progress) or 0, 0, target)
		local complete = progress >= target
		local claimed = quest.claimed == true

		local card = Kit.panel(scroll, {
			name = "Quest_" .. tostring(quest.id),
			size = UDim2.new(1, 0, 0, 124),
			order = index,
			strokeColor = claimed and Kit.colors.stroke or (complete and Kit.colors.green or Kit.colors.goldDark),
		})

		Kit.text(card, {
			name = "Title",
			text = string.format(info.title, target),
			size = UDim2.new(1, -160, 0, 26),
			position = UDim2.fromOffset(12, 8),
			color = claimed and Kit.colors.muted or Kit.colors.white,
		})
		Kit.text(card, {
			name = "Reward",
			text = rewardText(info),
			textSize = Kit.TEXT,
			size = UDim2.new(1, -160, 0, 24),
			position = UDim2.fromOffset(12, 36),
			color = Kit.colors.gold,
		})

		local _, setFraction = Kit.bar(card, {
			size = UDim2.new(1, -160, 0, 12),
			position = UDim2.fromOffset(12, 66),
			color = complete and Kit.colors.green or Kit.colors.gold,
		})
		setFraction(progress / target)

		Kit.text(card, {
			name = "Progress",
			text = string.format("%d / %d   %s", progress, target,
				claimed and "CLAIMED" or (complete and "READY" or "IN PROGRESS")),
			size = UDim2.new(1, -160, 0, 24),
			position = UDim2.fromOffset(12, 86),
			color = claimed and Kit.colors.muted or (complete and Kit.colors.green or Kit.colors.text),
		})

		local questId = quest.id
		Kit.button(card, {
			name = "Claim",
			text = claimed and "CLAIMED" or (complete and "CLAIM" or "LOCKED"),
			kind = (complete and not claimed) and "gold" or "dark",
			size = UDim2.fromOffset(132, 56),
			position = UDim2.new(1, -144, 0.5, 0),
			anchor = Vector2.new(0, 0.5),
			onClick = function()
				if claimed or not complete then
					return
				end
				-- The server re-checks progress and rate limits the claim.
				Net.fire(Config.Remotes.ClaimQuest, questId)
			end,
		})
	end
end

function Quests.open()
	if Sheet.isOpen() and Sheet.currentName() ~= "quests" then
		Sheet.close()
	end
	Quests.visible = true
	Sheet.open({
		name = "quests",
		title = "DAILY QUESTS",
		subtitle = "New quests in " .. Util.formatClock(secondsUntilReset()),
		onClose = function()
			Quests.visible = false
		end,
		build = function(content, _close, sheet)
			local scroll = Kit.scroll(content, {
				name = "QuestList",
				size = UDim2.fromScale(1, 1),
				gap = 10,
			})
			draw(scroll)

			local disconnect = State.on(function()
				if Quests.visible then
					draw(scroll)
				end
			end)
			sheet.onClose(function()
				if disconnect then
					disconnect()
				end
			end)

			-- Progress may have changed since the last snapshot.
			Net.fire(Config.Remotes.RequestState)
		end,
	})
end

function Quests.close()
	if Sheet.currentName() == "quests" then
		Sheet.close()
	end
end

function Quests.start()
	-- Nothing to build up front: the sheet is created on first open.
end

return Quests
