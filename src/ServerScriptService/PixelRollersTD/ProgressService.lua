--[[
	ProgressService (ModuleScript, server only)
	--------------------------------------------------------------------------
	Daily streak, three rotating daily quests and 13 achievements.

	The quest ids and the reward numbers here match the client panels exactly
	(UI/Quests.lua, UI/Achievements.lua, UI/Daily.lua) so the player sees the
	reward they receive. Claim calls are validated here: the server checks that
	the quest is complete and unclaimed before it pays.

	`ProgressService.onChanged` fires whenever something the client displays
	changed, so RemoteService can push one fresh snapshot.
]]

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Towers = require(Shared:WaitForChild("Towers"))
local DataService = require(script.Parent.DataService)
local EconomyService = require(script.Parent.EconomyService)

local ProgressService = {}

ProgressService.onChanged = Instance.new("BindableEvent")

local function today()
	return os.date("!%Y-%m-%d")
end

local function dayNumber()
	local stamp = os.date("!*t")
	return stamp.year * 10000 + (stamp.month - 1) * 100 + stamp.day
end

local function changed(player)
	DataService.markDirty(player)
	ProgressService.onChanged:Fire(player)
end

-- ------------------------------------------------------------------ quests --
-- Five quest templates. Three are picked per UTC day, deterministically, so the
-- whole server shows the same quests and a rejoin never rerolls them.
local QUEST_DEFS = {
	kills = { target = 25, coins = 150, gems = 2, title = "Kill %d enemies" },
	waves = { target = 5, coins = 200, gems = 3, title = "Clear %d waves" },
	rolls = { target = 10, coins = 120, gems = 1, title = "Roll %d times" },
	place = { target = 5, coins = 160, gems = 2, title = "Place %d towers" },
	upgrade = { target = 3, coins = 180, gems = 2, title = "Upgrade towers %d times" },
}

local QUEST_ORDER = { "kills", "waves", "rolls", "place", "upgrade" }

ProgressService.QuestDefs = QUEST_DEFS

local function questsForToday()
	local seed = dayNumber()
	local list = {}
	-- Rotate the start index by day and take three consecutive definitions.
	local start = (seed % #QUEST_ORDER) + 1
	for offset = 0, 2 do
		local id = QUEST_ORDER[((start + offset - 1) % #QUEST_ORDER) + 1]
		local def = QUEST_DEFS[id]
		table.insert(list, { id = id, target = def.target, progress = 0, claimed = false })
	end
	return list
end

-- Reset the quest list when the UTC day changed (or the list is missing).
local function ensureQuests(profile)
	local day = today()
	if profile.quests.day ~= day or type(profile.quests.list) ~= "table" or #profile.quests.list == 0 then
		profile.quests.day = day
		profile.quests.list = questsForToday()
	end
end

ProgressService.ensureQuests = ensureQuests

function ProgressService.addProgress(player, kind, amount)
	local profile = DataService.get(player)
	if not profile then
		return
	end
	ensureQuests(profile)
	local value = math.max(1, math.floor(tonumber(amount) or 1))
	local touched = false
	for _, quest in ipairs(profile.quests.list) do
		if quest.id == kind and not quest.claimed and quest.progress < quest.target then
			quest.progress = math.min(quest.target, quest.progress + value)
			touched = true
		end
	end
	if touched then
		changed(player)
	end
end

function ProgressService.claimQuest(player, questId)
	local profile = DataService.get(player)
	if not profile or type(questId) ~= "string" then
		return false, "Bad request."
	end
	ensureQuests(profile)
	for _, quest in ipairs(profile.quests.list) do
		if quest.id == questId then
			if quest.claimed then
				return false, "Already claimed."
			end
			if quest.progress < quest.target then
				return false, "Quest not complete yet."
			end
			local def = QUEST_DEFS[quest.id]
			if not def then
				return false, "Unknown quest."
			end
			quest.claimed = true
			EconomyService.addCoins(player, def.coins)
			EconomyService.addGems(player, def.gems)
			changed(player)
			return true, string.format("+%d coins, +%d gems", def.coins, def.gems)
		end
	end
	return false, "Unknown quest."
end

-- ------------------------------------------------------------ achievements --
-- Rewards and goals match UI/Achievements.lua line for line.
local ACHIEVEMENTS = {
	{ id = "first_roll", metric = "totalRolls", goal = 1, coins = 100, gems = 1 },
	{ id = "first_win", metric = "bestWave", goal = 1, coins = 120, gems = 1 },
	{ id = "kill_100", metric = "totalKills", goal = 100, coins = 150, gems = 2 },
	{ id = "level_10", metric = "level", goal = 10, coins = 300, gems = 3 },
	{ id = "own_10", metric = "ownedTowers", goal = 10, coins = 400, gems = 5 },
	{ id = "wave_10", metric = "bestWave", goal = 10, coins = 200, gems = 2 },
	{ id = "wave_25", metric = "bestWave", goal = 25, coins = 500, gems = 5 },
	{ id = "roll_50", metric = "totalRolls", goal = 50, coins = 250, gems = 3 },
	{ id = "kill_1000", metric = "totalKills", goal = 1000, coins = 600, gems = 8 },
	{ id = "level_25", metric = "level", goal = 25, coins = 900, gems = 10 },
	{ id = "roll_500", metric = "totalRolls", goal = 500, coins = 1500, gems = 15 },
	{ id = "wave_40", metric = "bestWave", goal = 40, coins = 1500, gems = 20 },
	{ id = "own_all", metric = "ownedTowers", goal = #Towers.list, coins = 3000, gems = 40 },
}

local achievementById = {}
for _, entry in ipairs(ACHIEVEMENTS) do
	achievementById[entry.id] = entry
end

ProgressService.Achievements = ACHIEVEMENTS

local function metricValue(profile, metric)
	if metric == "ownedTowers" then
		local owned = 0
		for _ in pairs(profile.inventory) do
			owned += 1
		end
		return owned
	end
	return tonumber(profile[metric]) or 0
end

ProgressService.metricValue = metricValue

-- Called after anything that could complete an achievement. It never pays out
-- on its own: the player claims, so the reward feels earned and the UI shows it.
function ProgressService.checkAchievements(player)
	local profile = DataService.get(player)
	if not profile then
		return
	end
	for _, entry in ipairs(ACHIEVEMENTS) do
		if not profile.achievements[entry.id] then
			if metricValue(profile, entry.metric) >= entry.goal then
				ProgressService.onChanged:Fire(player)
				return
			end
		end
	end
end

function ProgressService.claimAchievement(player, achievementId)
	local profile = DataService.get(player)
	local entry = type(achievementId) == "string" and achievementById[achievementId] or nil
	if not profile or not entry then
		return false, "Unknown achievement."
	end
	if profile.achievements[entry.id] then
		return false, "Already claimed."
	end
	if metricValue(profile, entry.metric) < entry.goal then
		return false, "Not complete yet."
	end
	profile.achievements[entry.id] = true
	EconomyService.addCoins(player, entry.coins)
	EconomyService.addGems(player, entry.gems)
	changed(player)
	return true, string.format("+%d coins, +%d gems", entry.coins, entry.gems)
end

-- ------------------------------------------------------------------- daily --
-- Seven-day ladder, identical to UI/Daily.lua.
local DAILY_LADDER = {
	{ coins = 150, gems = 0 },
	{ coins = 200, gems = 0 },
	{ coins = 300, gems = 2 },
	{ coins = 400, gems = 0 },
	{ coins = 500, gems = 3 },
	{ coins = 700, gems = 0 },
	{ coins = 1000, gems = 10 },
}

ProgressService.DailyLadder = DAILY_LADDER

local function utcDay(seconds)
	return math.floor((seconds or os.time()) / 86400)
end

-- Daily state for the snapshot: streak, whether the reward is claimable and
-- which ladder step the next claim pays.
function ProgressService.dailyState(profile)
	local streak = math.clamp(tonumber(profile.daily.streak) or 0, 0, 7)
	local lastDay = utcDay(profile.daily.lastClaim)
	local nowDay = utcDay(os.time())
	local canClaim = lastDay < nowDay
	local nextStreak
	if not canClaim then
		nextStreak = streak
	elseif lastDay == nowDay - 1 and streak > 0 then
		nextStreak = streak % 7 + 1
	else
		nextStreak = 1
	end
	local reward = DAILY_LADDER[math.clamp(nextStreak, 1, 7)]
	return {
		streak = streak,
		canClaim = canClaim,
		nextStreak = nextStreak,
		nextCoins = reward.coins,
		nextGems = reward.gems,
	}
end

function ProgressService.claimDaily(player)
	local profile = DataService.get(player)
	if not profile then
		return false, "Your save is still loading."
	end
	local state = ProgressService.dailyState(profile)
	if not state.canClaim then
		return false, "Come back tomorrow!"
	end
	local reward = DAILY_LADDER[math.clamp(state.nextStreak, 1, 7)]
	profile.daily.streak = state.nextStreak
	profile.daily.lastClaim = os.time()
	EconomyService.addCoins(player, reward.coins)
	EconomyService.addGems(player, reward.gems)
	changed(player)
	local text = string.format("Daily reward: +%d coins", reward.coins)
	if reward.gems > 0 then
		text = text .. string.format(", +%d gems", reward.gems)
	end
	return true, text
end

-- ------------------------------------------------------------ achievements feed --
-- WaveService fires per kill; that is the only high-frequency progress source and
-- it is already rate shaped by the wave engine (max ~120 alive).
game:GetService("Players").PlayerAdded:Connect(function(player)
	-- Make sure a fresh day's quests exist as soon as the profile loads.
	local connection
	connection = DataService.onLoaded.Event:Connect(function(loadedPlayer, profile)
		if loadedPlayer ~= player then
			return
		end
		ensureQuests(profile)
		connection:Disconnect()
	end)
end)

return ProgressService
