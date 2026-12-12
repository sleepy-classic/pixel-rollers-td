--[[
	RollService (ModuleScript, server only)
	--------------------------------------------------------------------------
	Server-authoritative gacha:

	  * rarity odds come from Rarities.weightedEntries (never from the client)
	  * luck multiplies the weight of the rarer tiers while the potion is active
	  * pity: 50 rolls without an Epic+ result forces the next result to Epic+
	  * shiny: 1% chance, +25% stats, separate flag on the inventory entry
	  * duplicates become star levels (capped), extra duplicates pay coins

	The client only asks for a roll count and animates the results that come back
	on the RollResult remote. Randomness never leaves this module.
]]

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Util = require(Shared:WaitForChild("Util"))
local Rarities = require(Shared:WaitForChild("Rarities"))
local Towers = require(Shared:WaitForChild("Towers"))
local DataService = require(script.Parent.DataService)
local EconomyService = require(script.Parent.EconomyService)

local RollService = {}

-- One Random object per server. Random.new() is seeded by the engine and is not
-- predictable from the client, unlike math.random without a seed call.
local rng = Random.new()
local autoRollActive = {}   -- [Player] = true
local autoRollTasks = {}    -- [Player] = thread

-- Fired with (player, results) after a successful roll batch.
RollService.onRolled = Instance.new("BindableEvent")

local function remotes()
	return game:GetService("ReplicatedStorage"):FindFirstChild(Config.Remotes.Folder)
end

local function notify(player, text, kind)
	local folder = remotes()
	local remote = folder and folder:FindFirstChild(Config.Remotes.Notify)
	if remote then
		remote:FireClient(player, { text = text, kind = kind or "info" })
	end
end

-- --------------------------------------------------------------- roll math --
local function luckMultiplier(profile)
	if not profile then
		return 1
	end
	if (profile.luckUntil or 0) > os.time() then
		return math.max(1, tonumber(profile.luckMult) or 1)
	end
	return 1
end

RollService.luckMultiplier = luckMultiplier

-- Pick a tower inside one rarity. The limited-time event tower gets a weight
-- boost, which is the only place Config.Event changes roll behaviour.
local function pickTower(rarityName)
	local pool = Towers.byRarity(rarityName)
	if not pool or #pool == 0 then
		-- Defensive fallback: never leave a roll without a tower.
		pool = Towers.list
	end
	local entries = {}
	for _, tower in ipairs(pool) do
		local weight = 1
		if Config.Event.enabled and Config.Event.towerId == tower.id then
			weight = weight * math.max(1, Config.Event.weightBoost or 1)
		end
		table.insert(entries, { tower = tower, weight = weight })
	end
	local picked = Util.weightedPick(entries, rng)
	return picked and picked.tower or pool[1]
end

-- One roll. Returns a result table and also applies the inventory change.
local function rollOnce(player, profile)
	-- Pity check happens before the rarity pick: at 50 rolls the counter stands
	-- at 49 and this roll is forced.
	local forced = (profile.pity or 0) >= (Config.Roll.PityRolls - 1)
	local entry
	if forced then
		entry = Util.weightedPick(Rarities.pityEntries(), rng)
	else
		entry = Util.weightedPick(Rarities.weightedEntries(luckMultiplier(profile)), rng)
	end
	if not entry then
		return nil
	end

	local rarityName = entry.name
	local tower = pickTower(rarityName)
	local shiny = rng:NextNumber() < Config.Roll.ShinyChance

	-- Pity bookkeeping: Epic or better resets, everything else advances.
	if Rarities.isAtLeast(rarityName, Config.Roll.PityMinRarity) then
		profile.pity = 0
	else
		profile.pity = math.min(Config.Roll.PityRolls - 1, (profile.pity or 0) + 1)
	end

	local inv = profile.inventory
	local record = inv[tower.id]
	local isNew = record == nil
	local stars = 0
	local bonusCoins = 0

	if isNew then
		record = { stars = 0, shiny = shiny, count = 1 }
		inv[tower.id] = record
	else
		record.count = (record.count or 1) + 1
		-- Duplicate: one star level. At max stars the duplicate pays coins
		-- instead so a late-game roll is never worthless.
		if (record.stars or 0) < Config.Economy.MaxStars then
			record.stars = (record.stars or 0) + 1
		else
			bonusCoins = math.floor((tower.cost or 50) * 0.75) + 25
		end
		if shiny then
			record.shiny = true
		end
		stars = record.stars or 0
	end

	profile.totalRolls = (profile.totalRolls or 0) + 1

	return {
		towerId = tower.id,
		rarity = tower.rarity,
		shiny = shiny or (record.shiny == true),
		isNew = isNew,
		stars = stars,
		bonusCoins = bonusCoins,
	}
end

-- ------------------------------------------------------------- public rolls --
-- roll(player, count) -> results, errorString. Spends coins before rolling and
-- refunds nothing on a partial batch: the roll is atomic.
function RollService.roll(player, count)
	local profile = DataService.get(player)
	if not profile then
		return nil, "Your save is still loading."
	end

	count = math.floor(tonumber(count) or 0)
	if count ~= 1 and count ~= 10 then
		return nil, "Bad roll count."
	end

	local cost
	if count == 10 then
		cost = math.floor(Config.Economy.RollCost * 10 * Config.Economy.Roll10Multiplier)
	else
		cost = Config.Economy.RollCost
	end
	if not EconomyService.spendCoins(player, cost) then
		return nil, "Not enough coins. Clear a wave to earn more."
	end

	local results = {}
	for _ = 1, count do
		local result = rollOnce(player, profile)
		if result then
			if result.bonusCoins > 0 then
				EconomyService.addCoins(player, result.bonusCoins)
			end
			table.insert(results, result)
		end
	end

	DataService.markDirty(player)
	EconomyService.addXP(player, Config.Economy.XPPerRoll * count)
	RollService.onRolled:Fire(player, results)
	return results
end

-- Auto-roll. Requires the Auto-Roll game pass only when the owner has created
-- the pass (id ~= 0). With id 0 the feature is free, which keeps the game
-- playable before the dashboard work is done.
function RollService.autoAllowed(player)
	local passId = 0
	for _, pass in ipairs(Config.Monetization.GamePasses) do
		if pass.key == "auto_roll" then
			passId = tonumber(pass.id) or 0
		end
	end
	if passId == 0 then
		return true
	end
	local profile = DataService.get(player)
	return profile ~= nil and profile.ownedPasses.auto_roll == true
end

function RollService.setAuto(player, enabled)
	if type(enabled) ~= "boolean" then
		return false
	end
	if not enabled then
		autoRollActive[player] = nil
		return true
	end
	if not RollService.autoAllowed(player) then
		notify(player, "Auto-Roll needs the Auto-Roll game pass.", "bad")
		return false
	end
	autoRollActive[player] = true
	if autoRollTasks[player] then
		return true
	end

	-- One task per player while the toggle is on. It stops itself as soon as the
	-- toggle is off, the player leaves, or coins run out three times in a row.
	autoRollTasks[player] = task.spawn(function()
		local failures = 0
		while autoRollActive[player] and player.Parent do
			local results, err = RollService.roll(player, 1)
			if results then
				-- RemoteService listens to RollService.onRolled and sends the
				-- RollResult remote, so the reveal is fired in exactly one place.
				failures = 0
			else
				failures += 1
				notify(player, err or "Auto-roll stopped.", "bad")
				if failures >= 1 then
					autoRollActive[player] = nil
					break
				end
			end
			task.wait(Config.Roll.AutoRollDelay)
		end
		autoRollTasks[player] = nil
		autoRollActive[player] = nil
	end)
	return true
end

function RollService.isAuto(player)
	return autoRollActive[player] == true
end

function RollService.playerRemoving(player)
	autoRollActive[player] = nil
	autoRollTasks[player] = nil
end

-- Cost helpers for the state snapshot and the UI.
function RollService.costs()
	return Config.Economy.RollCost,
		math.floor(Config.Economy.RollCost * 10 * Config.Economy.Roll10Multiplier)
end

return RollService
