--[[
	DataService (ModuleScript, server only)
	--------------------------------------------------------------------------
	Owns the player profile lifecycle:

	  * session lock so two servers never save the same profile at once
	  * DataStore load with retries and backoff
	  * autosave every Config.Data.AutosaveSeconds while the player is in game
	  * a forced save on PlayerRemoving and on BindToClose (server shutdown)
	  * leaderstats for the default Roblox player list

	Every other module reads the live profile with DataService.get(player) and
	calls DataService.markDirty(player) after a change. A profile is a plain
	table (see Profile.lua), never a custom object, so it saves cleanly.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Profile = require(Shared:WaitForChild("Profile"))

local DataService = {}

-- Fires (player, profile) once the profile is loaded and safe to use.
DataService.onLoaded = Instance.new("BindableEvent")

local profileStore = DataStoreService:GetDataStore(Config.Data.ProfileStore)
local lockStore = DataStoreService:GetDataStore(Config.Data.LockStore)

local profiles = {}        -- [Player] = profile table
local dirty = {}           -- [Player] = true when unsaved changes exist
local loading = {}         -- [Player] = true while a load is in flight
local stopping = false     -- true during BindToClose
-- Studio test sessions without "Enable Studio Access to API Services" cannot
-- reach DataStores. The save loop stops warning for those players after the
-- first failure, so a local play test stays readable.
local studioNoSave = {}

local function keyOf(player)
	return Config.Data.KeyPrefix .. tostring(player.UserId)
end

-- DataStore calls can fail for reasons outside our control (throttling, outage).
-- Retry with a linear backoff so a slow store never loses a save.
local function withRetry(label, callback)
	local attempt = 0
	local lastError
	while attempt < Config.Data.RetryAttempts do
		attempt += 1
		local ok, result = pcall(callback)
		if ok then
			return true, result
		end
		lastError = result
		warn(string.format("[PixelRollersTD] %s attempt %d failed: %s", label, attempt, tostring(result)))
		if attempt < Config.Data.RetryAttempts then
			task.wait(Config.Data.RetryBaseDelay * attempt)
		end
	end
	return false, lastError
end

-- ------------------------------------------------------------ session lock --
local function acquireLock(player)
	local key = keyOf(player)
	local ok, existing = withRetry("lock read", function()
		return lockStore:GetAsync(key)
	end)
	if not ok then
		-- The lock store being down must not block play: fall through and try
		-- to take the lock anyway. Saving is still written last-wins.
		warn("[PixelRollersTD] lock read failed for " .. player.Name)
	elseif type(existing) == "table" then
		local owner = tonumber(existing.owner)
		local age = os.time() - (tonumber(existing.time) or 0)
		if owner and owner ~= player.UserId and age < Config.Data.LockLifetime then
			return false
		end
	end
	local wrote = withRetry("lock write", function()
		lockStore:SetAsync(key, { owner = player.UserId, time = os.time() })
		return true
	end)
	-- A failed lock write is not fatal; the profile save still happens. The
	-- player only stops here when another live server holds the lock.
	if not wrote then
		warn("[PixelRollersTD] could not write the session lock for " .. player.Name)
	end
	return true
end

local function refreshLock(player)
	if not profiles[player] then
		return
	end
	pcall(function()
		lockStore:SetAsync(keyOf(player), { owner = player.UserId, time = os.time() })
	end)
end

local function releaseLock(player)
	pcall(function()
		lockStore:RemoveAsync(keyOf(player))
	end)
end

-- --------------------------------------------------------------- leaderstats --
local function createLeaderstats(player, profile)
	local folder = player:FindFirstChild("leaderstats")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "leaderstats"
		folder.Parent = player
	end
	local function value(name, amount)
		local object = folder:FindFirstChild(name)
		if not object then
			object = Instance.new("IntValue")
			object.Name = name
			object.Parent = folder
		end
		object.Value = math.floor(tonumber(amount) or 0)
		return object
	end
	value("Coins", profile.coins)
	value("Gems", profile.gems)
	value("Best Wave", profile.bestWave)
end

function DataService.updateLeaderstats(player)
	local profile = profiles[player]
	if not profile then
		return
	end
	createLeaderstats(player, profile)
end

-- -------------------------------------------------------------------- public --
function DataService.get(player)
	return profiles[player]
end

function DataService.markDirty(player)
	if profiles[player] then
		dirty[player] = true
	end
end

function DataService.isLoaded(player)
	return profiles[player] ~= nil
end

-- Save one profile. `releaseLock` is only true when the player is leaving.
function DataService.save(player, releaseLock)
	local profile = profiles[player]
	if not profile then
		return false
	end
	if not dirty[player] and not releaseLock then
		return true
	end
	local ok = withRetry("save", function()
		profileStore:SetAsync(keyOf(player), profile)
		return true
	end)
	if ok then
		dirty[player] = false
	elseif RunService:IsStudio() then
		-- Local play test with API services off: keep playing, warn once.
		if not studioNoSave[player] then
			studioNoSave[player] = true
			warn("[PixelRollersTD] Studio cannot save (API access is off). This session is temporary.")
		end
	else
		warn("[PixelRollersTD] save failed for " .. player.Name .. " (will retry on autosave)")
	end
	if releaseLock then
		releaseLock(player)
	end
	return ok
end

function DataService.saveAll(releaseLocks)
	local pending = 0
	for player in pairs(profiles) do
		pending += 1
		task.spawn(function()
			DataService.save(player, releaseLocks)
			pending -= 1
		end)
	end
	return pending
end

-- Load the profile for one player. Kicks when the data cannot be loaded, so a
-- failed load never overwrites a real save with a fresh profile.
function DataService.load(player)
	if profiles[player] or loading[player] then
		return
	end
	loading[player] = true

	local studio = RunService:IsStudio()

	-- In a Studio play test without API services, skip the session lock so the
	-- game is testable offline. A published server always locks.
	local locked = true
	if not studio then
		locked = acquireLock(player)
		if not locked then
			task.wait(3)
			locked = acquireLock(player)
		end
		if not locked then
			loading[player] = nil
			player:Kick("Your save is open in another server. Please rejoin in a moment.")
			return
		end
	end

	local ok, raw = withRetry("load", function()
		return profileStore:GetAsync(keyOf(player))
	end)
	if not ok then
		loading[player] = nil
		releaseLock(player)
		if studio then
			-- Playable local test with a fresh profile instead of a kick.
			warn("[PixelRollersTD] Studio data load failed; starting a temporary profile.")
			local fallback = Profile.new()
			profiles[player] = fallback
			dirty[player] = false
			createLeaderstats(player, fallback)
			DataService.onLoaded:Fire(player, fallback)
			return
		end
		player:Kick("We could not load your save. Please rejoin.")
		return
	end

	local profile = Profile.repair(raw)
	profiles[player] = profile
	dirty[player] = false
	loading[player] = nil

	createLeaderstats(player, profile)
	DataService.onLoaded:Fire(player, profile)
end

-- ------------------------------------------------------------------ lifecycle --
Players.PlayerAdded:Connect(function(player)
	DataService.load(player)
end)

-- Players who joined before this script connected (Studio play test).
for _, player in ipairs(Players:GetPlayers()) do
	task.spawn(DataService.load, player)
end

Players.PlayerRemoving:Connect(function(player)
	-- Save before the player object goes away. Release the session lock last.
	DataService.save(player, true)
	profiles[player] = nil
	dirty[player] = nil
	loading[player] = nil
	studioNoSave[player] = nil
end)

-- One timer for autosave and the session-lock heartbeat. This is a single
-- server-wide task (not one per player, not per frame).
task.spawn(function()
	while not stopping do
		task.wait(Config.Data.AutosaveSeconds)
		for player in pairs(profiles) do
			if player.Parent then
				task.spawn(function()
					DataService.save(player)
					refreshLock(player)
				end)
			end
		end
	end
end)

-- Roblox gives a server about 30 seconds to shut down. Save everything and
-- release every lock inside that window.
game:BindToClose(function()
	stopping = true
	local pending = 0
	for player in pairs(profiles) do
		pending += 1
		task.spawn(function()
			DataService.save(player, true)
			pending -= 1
		end)
	end
	-- Wait for every save to finish, but never longer than Roblox allows.
	local started = os.clock()
	while pending > 0 and os.clock() - started < 20 do
		task.wait(0.2)
	end
end)

return DataService
