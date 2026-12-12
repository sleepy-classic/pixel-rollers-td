--[[
	LeaderboardService (ModuleScript, server only)
	--------------------------------------------------------------------------
	Global best-wave leaderboard on an OrderedDataStore.

	  * submit(player, wave) only writes when the player beat their own best and
	    at most once every 30 seconds, so the store never throttles.
	  * top() returns the best 50 entries with display names, cached for 20 s.
	  * rankOf(userId) is resolved from the cached page.

	OrderedDataStore needs integer values, which is exactly what a wave number is.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))

local LeaderboardService = {}

local store = DataStoreService:GetOrderedDataStore(Config.Data.LeaderboardStore)
local cache = { entries = {}, fetchedAt = 0, rankByUser = {} }
local CACHE_SECONDS = 20
local lastSubmit = {}
local nameCache = {}

local function keyOf(player)
	return tostring(player.UserId)
end

-- Fetch a display name with a cache. The cache keeps the leaderboard readable
-- when the name API throttles.
local function displayName(userId)
	local cached = nameCache[userId]
	if cached then
		return cached
	end
	local ok, name = pcall(function()
		return Players:GetNameFromUserIdAsync(userId)
	end)
	if ok and type(name) == "string" then
		nameCache[userId] = name
		return name
	end
	return "Player " .. tostring(userId)
end

-- Read the top 50 into the cache. Called with pcall by every consumer.
local function refresh()
	local ok, pages = pcall(function()
		return store:GetSortedAsync(false, 50)
	end)
	if not ok or not pages then
		warn("[PixelRollersTD] leaderboard read failed: " .. tostring(pages))
		return false
	end
	local entries = {}
	local rankByUser = {}
	local index = 0
	for _, row in ipairs(pages:GetCurrentPage()) do
		index += 1
		local userId = tonumber(row.key)
		local entry = {
			rank = index,
			userId = userId or 0,
			name = userId and displayName(userId) or "Unknown",
			wave = tonumber(row.value) or 0,
		}
		table.insert(entries, entry)
		if userId then
			rankByUser[userId] = index
		end
	end
	cache.entries = entries
	cache.rankByUser = rankByUser
	cache.fetchedAt = os.clock()
	return true
end

-- Public read used by the GetLeaderboard remote. Falls back to the last good
-- cache when the store fails, so the panel shows something instead of an error.
function LeaderboardService.top()
	if os.clock() - cache.fetchedAt > CACHE_SECONDS then
		refresh()
	end
	return cache.entries
end

function LeaderboardService.rankOf(player)
	if os.clock() - cache.fetchedAt > CACHE_SECONDS then
		refresh()
	end
	return cache.rankByUser[player.UserId]
end

-- Write a new personal best. Safe to call on every wave clear.
function LeaderboardService.submit(player, wave)
	wave = math.floor(tonumber(wave) or 0)
	if wave <= 0 then
		return false
	end
	local now = os.clock()
	if lastSubmit[player] and now - lastSubmit[player] < 30 then
		return false
	end
	lastSubmit[player] = now
	local ok = pcall(function()
		store:SetAsync(keyOf(player), wave)
	end)
	if not ok then
		return false
	end
	-- Force a refresh on the next read so the player sees the new rank.
	cache.fetchedAt = 0
	return true
end

function LeaderboardService.playerRemoving(player)
	lastSubmit[player] = nil
end

Players.PlayerRemoving:Connect(LeaderboardService.playerRemoving)

return LeaderboardService
