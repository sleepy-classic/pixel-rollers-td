--[[
	RemoteService (ModuleScript, server only)
	--------------------------------------------------------------------------
	The single place where the client and the server talk.

	Responsibilities:
	  * create the remotes (Net.setup)
	  * a token-bucket rate limit per player per remote, checked before every
	    handler, so a spammer only wastes their own budget
	  * validate payload types (Schema) and delegate to the owning service
	  * build and push the State snapshot the whole client UI reads
	  * coalesce pushes: a busy wave pushes at most a few snapshots per second

	No handler ever trusts a client value for cost, damage, ownership or state.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Net = require(Shared:WaitForChild("Net"))
local Util = require(Shared:WaitForChild("Util"))
local Profile = require(Shared:WaitForChild("Profile"))
local Schema = require(Shared:WaitForChild("Schema"))
local Maps = require(Shared:WaitForChild("Maps"))

local DataService = require(script.Parent.DataService)
local EconomyService = require(script.Parent.EconomyService)
local RollService = require(script.Parent.RollService)
local PlacementService = require(script.Parent.PlacementService)
local CombatService = require(script.Parent.CombatService)
local WaveService = require(script.Parent.WaveService)
local ProgressService = require(script.Parent.ProgressService)
local LeaderboardService = require(script.Parent.LeaderboardService)
local MonetizationService = require(script.Parent.MonetizationService)
local MapService = require(script.Parent.MapService)

local RemoteService = {}

-- ------------------------------------------------------------- rate limiting --
local buckets = {}      -- [Player] = { [key] = { tokens, updatedAt } }
local scheduled = {}    -- [Player] = true while a snapshot push is queued

local function limit(player, key, cost)
	local spec = Config.RateLimits[key] or Config.RateLimits.default
	cost = cost or 1
	local now = os.clock()
	local playerBuckets = buckets[player]
	if not playerBuckets then
		playerBuckets = {}
		buckets[player] = playerBuckets
	end
	local bucket = playerBuckets[key]
	if not bucket then
		bucket = { tokens = spec.burst, updatedAt = now }
		playerBuckets[key] = bucket
	end
	bucket.tokens = math.min(spec.burst, bucket.tokens + (now - bucket.updatedAt) * spec.rate)
	bucket.updatedAt = now
	if bucket.tokens < cost then
		return false
	end
	bucket.tokens -= cost
	return true
end

RemoteService.limit = limit

-- ------------------------------------------------------------------- helpers --
local function notify(player, text, kind)
	Net.event(Config.Remotes.Notify):FireClient(player, { text = tostring(text), kind = kind or "info" })
end

RemoteService.notify = notify

local function loadoutSlots(player)
	local profile = DataService.get(player)
	local slots = 5
	if profile and profile.ownedPasses.extra_slot then
		slots = math.min(Config.Monetization.MaxLoadoutSlots, 6)
	end
	return slots
end

RemoteService.loadoutSlots = loadoutSlots

-- --------------------------------------------------------------- state build --
local function towersFor(player)
	local list = {}
	for _, tower in ipairs(CombatService.towersOf(player)) do
		if not tower.isMinion then
			table.insert(list, {
				uid = tower.uid,
				towerId = tower.towerId,
				stars = tower.stars or 0,
				shiny = tower.shiny == true,
				level = tower.level or 1,
				cellKey = tower.cellKey,
				-- World position: the client draws a sell puff there. Read only.
				position = tower.position,
				kills = tower.kills or 0,
				targeting = tower.targeting or "First",
				costPaid = tower.costPaid or 0,
				damage = math.floor((tower.damage or 0) + 0.5),
				range = tower.range or 0,
				fireRate = tower.fireRate or 0,
			})
		end
	end
	return list
end

local function buildState(player)
	local profile = DataService.get(player)
	if not profile then
		return nil
	end

	ProgressService.ensureQuests(profile)
	local rollCost, roll10Cost = RollService.costs()
	local luckSeconds = math.max(0, (profile.luckUntil or 0) - os.time())
	local daily = ProgressService.dailyState(profile)

	local state = {
		coins = profile.coins,
		gems = profile.gems,
		xp = profile.xp,
		level = profile.level,
		xpNeeded = Profile.xpNeeded(profile.level),
		inventory = profile.inventory,
		loadout = profile.loadout,
		loadoutSlots = loadoutSlots(player),
		pity = profile.pity,
		bestWave = profile.bestWave,
		mapBests = profile.mapBests or {},
		endlessBests = profile.endlessBests or {},
		totalRolls = profile.totalRolls,
		totalKills = profile.totalKills,
		luckMult = luckSeconds > 0 and (profile.luckMult or 1) or 1,
		luckSecondsLeft = luckSeconds,
		daily = daily,
		quests = profile.quests,
		achievements = profile.achievements,
		settings = profile.settings,
		ownedPasses = profile.ownedPasses,
		mapId = profile.mapId,
		autoRoll = RollService.isAuto(player),
		rollCost = rollCost,
		roll10Cost = roll10Cost,
	}

	local matchState = WaveService.stateOf(player)
	if matchState then
		local board = MapService.current(player)
		local mapCenter = nil
		if board then
			local width = MapService.gridSize(board)
			if width <= 0 then
				width = board.map and board.map.width or 26
			end
			local size = width * (board.cellSize or 8)
			mapCenter = board.origin + Vector3.new(size / 2, 0, size / 2)
		end

		state.match = {
			mapId = matchState.mapId,
			mapCenter = mapCenter,
			wave = matchState.wave,
			phase = matchState.phase,
			running = matchState.running,
			intermission = matchState.intermission,
			timer = matchState.timer,
			alive = matchState.alive,
			baseHp = matchState.baseHp,
			maxBaseHp = matchState.maxBaseHp,
			bossActive = matchState.bossActive,
			endless = matchState.endless,
			waveReward = matchState.waveReward,
			nextWave = matchState.nextWave,
			-- In-match controls. WaveService owns these; copy them only when
			-- they exist so an older match record cannot invent a value.
			speed = matchState.speed,
			autoNext = matchState.autoNext,
			preview = matchState.preview,
			modifier = matchState.modifier,
			towers = towersFor(player),
		}
	else
		state.match = nil
	end

	return state
end

function RemoteService.pushState(player)
	if not player.Parent then
		return
	end
	local state = buildState(player)
	if not state then
		return
	end
	Net.event(Config.Remotes.State):FireClient(player, state)
end

-- Coalesce pushes: a kill, a quest tick and a coin payout in the same second
-- produce one snapshot, not three.
local function schedule(player, delay)
	if scheduled[player] then
		return
	end
	scheduled[player] = true
	task.delay(delay or 0.4, function()
		scheduled[player] = nil
		RemoteService.pushState(player)
	end)
end

RemoteService.schedule = schedule

-- --------------------------------------------------------------- match setup --
local function ensureBoard(player, mapId)
	local profile = DataService.get(player)
	if not profile then
		return nil, "Your save is still loading."
	end
	mapId = mapId or profile.mapId or Maps.default
	local board, err = MapService.buildFor(player, mapId)
	if not board then
		return nil, err or "Could not build your map."
	end
	profile.mapId = mapId
	DataService.markDirty(player)
	return board
end

local function startMatch(player)
	local board = MapService.current(player)
	if not board then
		local profile = DataService.get(player)
		board = ensureBoard(player, profile and profile.mapId)
	end
	if not board then
		notify(player, "Could not build your map. Try another map.", "bad")
		return
	end
	local ok, err = WaveService.start(player, board)
	if not ok and err and err ~= "match running" then
		notify(player, err, "bad")
	elseif err == "match running" then
		notify(player, "A wave is already running.", "info")
	end
	schedule(player, 0.2)
end

-- -------------------------------------------------------------- event wiring --
local function handler(remoteName, limitKey, callback)
	Net.event(remoteName).OnServerEvent:Connect(function(player, ...)
		if not DataService.get(player) then
			return
		end
		if not limit(player, limitKey) then
			return
		end
		local ok, err = pcall(callback, player, ...)
		if not ok then
			warn("[PixelRollersTD] handler error on " .. tostring(remoteName) .. ": " .. tostring(err))
		end
	end)
end

-- Every player gets a board on join, so the world is never empty grey. The
-- board is only geometry: no match, no towers, no wave. A wave still starts
-- only through startMatch, which also ensures the board exists.
local function ensureJoinBoard(player)
	if not player or MapService.current(player) then
		return
	end
	task.spawn(function()
		for _ = 1, 80 do
			if DataService.get(player) then
				break
			end
			task.wait(0.25)
		end
		local profile = DataService.get(player)
		if not profile or not player.Parent or MapService.current(player) then
			return
		end
		local board, err = ensureBoard(player, profile.mapId)
		if board then
			schedule(player, 0.3)
		else
			warn("[PixelRollersTD] could not build the join board: " .. tostring(err))
		end
	end)
end

function RemoteService.init()
	Net.setup()

	-- Build the default board as soon as a save is loaded, so ground, path,
	-- spawn and base exist before the first wave and before any menu opens.
	game:GetService("Players").PlayerAdded:Connect(ensureJoinBoard)
	for _, existing in ipairs(game:GetService("Players"):GetPlayers()) do
		ensureJoinBoard(existing)
	end

	-- ------------------------------------------------------------- rolling --
	handler(Config.Remotes.Roll, "Roll", function(player, count)
		local results, err = RollService.roll(player, count)
		if not results then
			notify(player, err or "Roll failed.", "bad")
			return
		end
		-- The reveal is fired once, from RollService.onRolled below.
		schedule(player, 0.2)
	end)

	handler(Config.Remotes.AutoRoll, "AutoRoll", function(player, enabled)
		if type(enabled) ~= "boolean" then
			return
		end
		local ok = RollService.setAuto(player, enabled)
		if not ok then
			notify(player, "Auto-Roll is locked.", "bad")
		end
		schedule(player, 0.2)
	end)

	-- ------------------------------------------------------------ placement --
	handler(Config.Remotes.Place, "Place", function(player, towerId, cellKey)
		if not Schema.isTowerId(towerId) or not Schema.isCellKey(cellKey) then
			return
		end
		local ok, message = PlacementService.place(player, towerId, cellKey)
		notify(player, message, ok and "good" or "bad")
		schedule(player, 0.2)
	end)

	handler(Config.Remotes.Upgrade, "Upgrade", function(player, uid)
		if not Schema.isUid(uid) then
			return
		end
		local ok, message = PlacementService.upgrade(player, tonumber(uid))
		notify(player, message, ok and "good" or "bad")
		schedule(player, 0.2)
	end)

	handler(Config.Remotes.Sell, "Sell", function(player, uid)
		if not Schema.isUid(uid) then
			return
		end
		local ok, message = PlacementService.sell(player, tonumber(uid))
		notify(player, message, ok and "good" or "bad")
		schedule(player, 0.2)
	end)

	handler(Config.Remotes.Targeting, "Targeting", function(player, uid, mode)
		if not Schema.isUid(uid) or not Schema.isTargetingMode(mode) then
			return
		end
		local ok, message = PlacementService.setTargeting(player, tonumber(uid), mode)
		if not ok then
			notify(player, message, "bad")
		end
		schedule(player, 0.2)
	end)

	-- --------------------------------------------------------------- loadout --
	handler(Config.Remotes.SetLoadout, "SetLoadout", function(player, slots)
		if type(slots) ~= "table" then
			return
		end
		local profile = DataService.get(player)
		if not profile then
			return
		end
		local maxSlots = loadoutSlots(player)
		local clean = { "", "", "", "", "", "" }
		local seen = {}
		for index = 1, maxSlots do
			local towerId = slots[index]
			if type(towerId) == "string" and towerId ~= "" and profile.inventory[towerId] and not seen[towerId] then
				seen[towerId] = true
				clean[index] = towerId
			end
		end
		profile.loadout = clean
		DataService.markDirty(player)
		notify(player, "Loadout saved.", "good")
		schedule(player, 0.2)
	end)

	-- ---------------------------------------------------------------- match --
	handler(Config.Remotes.StartWave, "StartWave", function(player)
		startMatch(player)
	end)

	handler(Config.Remotes.SetSpeed, "SetSpeed", function(player, speed)
		local value = tonumber(speed)
		if not value then
			return
		end
		local allowed = false
		for _, option in ipairs(Config.Gameplay.SpeedOptions or { 1, 2 }) do
			if value == option then
				allowed = true
				break
			end
		end
		if not allowed or type(WaveService.setSpeed) ~= "function" then
			return
		end
		local ok, message = WaveService.setSpeed(player, value)
		if not ok then
			notify(player, message or "Speed not changed.", "bad")
		end
		schedule(player, 0.15)
	end)

	handler(Config.Remotes.AutoNext, "AutoNext", function(player, enabled)
		if type(enabled) ~= "boolean" or type(WaveService.setAutoNext) ~= "function" then
			return
		end
		local ok, message = WaveService.setAutoNext(player, enabled)
		if not ok then
			notify(player, message or "Auto-start not changed.", "bad")
		end
		schedule(player, 0.15)
	end)

	handler(Config.Remotes.SetMap, "SetMap", function(player, mapId)
		if not Schema.isMapId(mapId) then
			return
		end
		local match = WaveService.matchOf(player)
		if match and match.phase ~= "ended" then
			notify(player, "Finish this match before you switch maps.", "bad")
			return
		end
		-- Clear the old board's towers before the new map replaces it.
		PlacementService.clear(player)
		local board, err = ensureBoard(player, mapId)
		if not board then
			notify(player, err or "Could not build that map.", "bad")
			return
		end
		notify(player, "Map set: " .. tostring(Maps.get(mapId).name), "info")
		schedule(player, 0.2)
	end)

	-- ------------------------------------------------------------- progress --
	handler(Config.Remotes.ClaimDaily, "ClaimDaily", function(player)
		local ok, message = ProgressService.claimDaily(player)
		notify(player, message, ok and "gold" or "bad")
		schedule(player, 0.2)
	end)

	handler(Config.Remotes.ClaimQuest, "ClaimQuest", function(player, questId)
		if type(questId) ~= "string" then
			return
		end
		local ok, message = ProgressService.claimQuest(player, questId)
		notify(player, message, ok and "gold" or "bad")
		schedule(player, 0.2)
	end)

	handler(Config.Remotes.ClaimAchievement, "ClaimQuest", function(player, achievementId)
		if type(achievementId) ~= "string" then
			return
		end
		local ok, message = ProgressService.claimAchievement(player, achievementId)
		notify(player, message, ok and "gold" or "bad")
		schedule(player, 0.2)
	end)

	-- ---------------------------------------------------------- monetization --
	handler(Config.Remotes.BuyProduct, "BuyProduct", function(player, key)
		if type(key) ~= "string" then
			return
		end
		local ok, message = MonetizationService.promptProduct(player, key)
		notify(player, message, ok and "gold" or "info")
	end)

	handler(Config.Remotes.SetSetting, "SetSetting", function(player, key, value)
		local profile = DataService.get(player)
		if not profile then
			return
		end
		if key ~= "music" and key ~= "sfx" and key ~= "effects" then
			return
		end
		if type(value) ~= "boolean" then
			return
		end
		profile.settings[key] = value
		DataService.markDirty(player)
		schedule(player, 0.5)
	end)

	handler(Config.Remotes.RequestState, "default", function(player)
		RemoteService.pushState(player)
	end)

	-- ------------------------------------------------------------ functions --
	Net.func(Config.Remotes.GetLeaderboard).OnServerInvoke = function(player)
		if not DataService.get(player) or not limit(player, "default") then
			return {}
		end
		local ok, entries = pcall(LeaderboardService.top)
		if not ok or type(entries) ~= "table" then
			return {}
		end
		return entries
	end

	-- ------------------------------------------------------ service listeners --
	DataService.onLoaded.Event:Connect(function(player, profile)
		-- Give the player a board to look at straight away, then push state.
		task.spawn(function()
			local board, err = MapService.buildFor(player, profile.mapId or Maps.default)
			if not board then
				warn("[PixelRollersTD] could not build the board for " .. player.Name .. ": " .. tostring(err))
			end
			RemoteService.pushState(player)
		end)
	end)

	RollService.onRolled.Event:Connect(function(player, results)
		if type(results) ~= "table" or #results == 0 then
			return
		end
		Net.event(Config.Remotes.RollResult):FireClient(player, results)
		schedule(player, 0.2)
	end)

	ProgressService.onChanged.Event:Connect(function(player)
		schedule(player, 1.0)
	end)

	WaveService.onWaveCleared.Event:Connect(function(player, wave)
		EconomyService.noteWave(player, wave)
		LeaderboardService.submit(player, wave)
		schedule(player, 0.3)
	end)

	WaveService.onWaveStarted.Event:Connect(function(player)
		schedule(player, 0.2)
	end)

	WaveService.onMatchEnded.Event:Connect(function(player, wave, victory)
		LeaderboardService.submit(player, wave)
		local message = victory and "You survived all 40 waves!" or "Your base fell at wave " .. tostring(wave) .. "."
		notify(player, message, victory and "gold" or "bad")
		schedule(player, 0.3)
	end)

	WaveService.onMatchStopped.Event:Connect(function(player)
		schedule(player, 0.3)
	end)

	WaveService.onEnemyKilled.Event:Connect(function(player)
		EconomyService.noteKill(player)
	end)

	-- A slow state tick keeps the wave timer and base hearts alive between
	-- events. One accumulator for all players, not one loop per player.
	local accumulator = 0
	RunService.Heartbeat:Connect(function(delta)
		accumulator += delta
		if accumulator < 1 then
			return
		end
		accumulator = 0
		for _, player in ipairs(Players:GetPlayers()) do
			if WaveService.matchOf(player) then
				RemoteService.pushState(player)
			end
		end
	end)

	-- Players whose profile finished loading before init ran still need a state.
	for _, player in ipairs(Players:GetPlayers()) do
		if DataService.get(player) then
			task.spawn(function()
				if not MapService.current(player) then
					MapService.buildFor(player, DataService.get(player).mapId or Maps.default)
				end
				RemoteService.pushState(player)
			end)
		end
	end

	Players.PlayerRemoving:Connect(function(player)
		buckets[player] = nil
		scheduled[player] = nil
		RollService.playerRemoving(player)
		PlacementService.playerRemoving(player)
	end)
end

return RemoteService
