--[[
	EconomyService (ModuleScript, server only)
	--------------------------------------------------------------------------
	The only place that changes coins, gems and XP. Every function validates the
	amount, rejects NaN and negatives, marks the profile dirty and keeps the
	leaderstats in sync. Callers never write to profile.coins directly.
]]

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Profile = require(Shared:WaitForChild("Profile"))
local DataService = require(script.Parent.DataService)

local EconomyService = {}

-- ProgressService is loaded lazily: it also reads EconomyService, so a hard
-- require at module load would create a cycle.
local cachedProgress
local function progressService()
	if cachedProgress == nil then
		local module = script.Parent:FindFirstChild("ProgressService")
		cachedProgress = module and require(module) or false
	end
	return cachedProgress or nil
end

local function validAmount(amount)
	amount = tonumber(amount)
	if not amount or amount ~= amount or amount == math.huge or amount == -math.huge then
		return nil
	end
	return math.floor(amount)
end

local function touch(player)
	DataService.markDirty(player)
	DataService.updateLeaderstats(player)
end

-- --------------------------------------------------------------- coin flows --
function EconomyService.addCoins(player, amount)
	local profile = DataService.get(player)
	local value = validAmount(amount)
	if not profile or not value or value <= 0 then
		return false
	end
	profile.coins = math.max(0, profile.coins + value)
	touch(player)
	return true
end

function EconomyService.spendCoins(player, amount)
	local profile = DataService.get(player)
	local value = validAmount(amount)
	if not profile or not value or value < 0 then
		return false
	end
	if profile.coins < value then
		return false
	end
	profile.coins = profile.coins - value
	touch(player)
	return true
end

-- The multiplier used for wave rewards: 2x Coins pass and a small VIP bonus.
function EconomyService.coinMultiplier(player)
	local profile = DataService.get(player)
	if not profile then
		return 1
	end
	local multiplier = 1
	if profile.ownedPasses.double_coins then
		multiplier *= 2
	end
	if profile.ownedPasses.vip then
		multiplier *= Config.Monetization.VipCoinBonus
	end
	local attribute = player:GetAttribute("CoinMultiplier")
	if tonumber(attribute) then
		multiplier *= math.max(1, tonumber(attribute))
	end
	return multiplier
end

-- --------------------------------------------------------------- gem flows --
function EconomyService.addGems(player, amount)
	local profile = DataService.get(player)
	local value = validAmount(amount)
	if not profile or not value or value <= 0 then
		return false
	end
	profile.gems = math.max(0, profile.gems + value)
	touch(player)
	return true
end

function EconomyService.spendGems(player, amount)
	local profile = DataService.get(player)
	local value = validAmount(amount)
	if not profile or not value or value < 0 then
		return false
	end
	if profile.gems < value then
		return false
	end
	profile.gems = profile.gems - value
	touch(player)
	return true
end

-- ---------------------------------------------------------------- XP / level --
function EconomyService.addXP(player, amount)
	local profile = DataService.get(player)
	local value = validAmount(amount)
	if not profile or not value or value <= 0 then
		return false
	end
	profile.xp = (profile.xp or 0) + value
	local leveled = 0
	-- The XP curve lives in Profile.xpNeeded, so it is shared with the client.
	while profile.level < 1000 do
		local needed = Profile.xpNeeded(profile.level)
		if profile.xp < needed then
			break
		end
		profile.xp = profile.xp - needed
		profile.level = profile.level + 1
		leveled += 1
		profile.gems = profile.gems + Config.Economy.GemsPerLevel
	end
	touch(player)

	if leveled > 0 then
		local progress = progressService()
		if progress then
			progress.checkAchievements(player)
		end
	end
	return true, leveled
end

-- Quest progress and achievements are driven by these three small wrappers so
-- feature modules do not need to know about ProgressService internals.
function EconomyService.noteRoll(player, count)
	local progress = progressService()
	if progress then
		progress.addProgress(player, "rolls", count or 1)
		progress.checkAchievements(player)
	end
end

function EconomyService.notePlace(player)
	local progress = progressService()
	if progress then
		progress.addProgress(player, "place", 1)
	end
end

function EconomyService.noteUpgrade(player)
	local progress = progressService()
	if progress then
		progress.addProgress(player, "upgrade", 1)
	end
end

function EconomyService.noteWave(player, wave)
	local progress = progressService()
	if progress then
		progress.addProgress(player, "waves", 1)
		progress.checkAchievements(player)
	end
end

function EconomyService.noteKill(player)
	local progress = progressService()
	if progress then
		progress.addProgress(player, "kills", 1)
	end
end

return EconomyService
