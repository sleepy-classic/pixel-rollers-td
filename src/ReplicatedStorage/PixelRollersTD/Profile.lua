--[[
	Profile (ModuleScript, shared)
	--------------------------------------------------------------------------
	The persisted player profile: default values, repair of old / broken data,
	XP curve and small pure helpers. DataService owns the DataStore calls; this
	module only describes the shape so server and client agree.

	Profiles are plain Lua tables with only string keys and primitive values so
	that DataStore JSON encoding never fails.
]]

local Config = require(script.Parent.Config)
local Towers = require(script.Parent.Towers)

local Profile = {}

Profile.VERSION = 1

local function today()
	return os.date("!%Y-%m-%d")
end

Profile.today = today

function Profile.new()
	return {
		version = Profile.VERSION,
		coins = Config.Economy.StartingCoins,
		gems = Config.Economy.StartingGems,
		xp = 0,
		level = 1,
		inventory = {},          -- [towerId] = { stars = 0, shiny = false, count = 0 }
		loadout = { "", "", "", "", "" },
		mapId = "neon",
		purchases = {},           -- [PurchaseId] = true, keeps receipts idempotent
		pity = 0,
		bestWave = 0,
		-- Highest designed wave per map, and highest endless wave per map.
		mapBests = {},
		endlessBests = {},
		totalRolls = 0,
		totalKills = 0,
		luckUntil = 0,
		luckMult = 1,
		daily = { streak = 0, lastClaim = 0 },
		quests = { day = today(), list = {} },
		achievements = {},
		settings = { music = true, sfx = true, effects = true },
		ownedPasses = {
			double_coins = false,
			auto_roll = false,
			extra_slot = false,
			vip = false,
		},
	}
end

-- XP needed to go from `level` to `level + 1`.
function Profile.xpNeeded(level)
	return math.floor(Config.Economy.XPPerLevelBase * math.pow(math.max(1, level), Config.Economy.XPPerLevelExponent))
end

-- Fill in anything a DataStore round trip lost. Never throws on bad data.
function Profile.repair(raw)
	local profile = Profile.new()
	if type(raw) ~= "table" then
		return profile
	end

	local function number(key, fallback, minimum, maximum)
		local value = tonumber(raw[key])
		if value == nil or value ~= value then
			profile[key] = fallback
			return
		end
		if minimum and value < minimum then
			value = minimum
		end
		if maximum and value > maximum then
			value = maximum
		end
		profile[key] = value
	end

	number("coins", profile.coins, 0)
	number("gems", profile.gems, 0)
	number("xp", profile.xp, 0)
	number("level", profile.level, 1, 1000)
	number("pity", profile.pity, 0, Config.Roll.PityRolls)
	number("bestWave", profile.bestWave, 0)
	number("totalRolls", profile.totalRolls, 0)
	number("totalKills", profile.totalKills, 0)
	number("luckUntil", profile.luckUntil, 0)
	number("luckMult", profile.luckMult, 1, 10)

	-- Per-map bests: string keys (map ids), whole numbers clamped to a sane
	-- range. Junk entries are dropped instead of failing the whole load.
	local function repairBests(key)
		local source = raw[key]
		if type(source) ~= "table" then
			return
		end
		local count = 0
		for mapId, value in pairs(source) do
			if type(mapId) == "string" and #mapId > 0 and #mapId <= 16 and count < 20 then
				local best = tonumber(value)
				if best and best == best then
					profile[key][mapId] = math.clamp(math.floor(best), 0, 10000)
					count += 1
				end
			end
		end
	end
	repairBests("mapBests")
	repairBests("endlessBests")

	if type(raw.inventory) == "table" then
		for towerId, entry in pairs(raw.inventory) do
			if type(towerId) == "string" and Towers.byId[towerId] and type(entry) == "table" then
				profile.inventory[towerId] = {
					stars = math.clamp(tonumber(entry.stars) or 0, 0, Config.Economy.MaxStars),
					shiny = entry.shiny == true,
					count = math.max(1, math.floor(tonumber(entry.count) or 1)),
				}
			end
		end
	end

	if type(raw.loadout) == "table" then
		-- Up to six slots: the sixth needs the extra-slot game pass, but keeping
		-- the id here means the player does not lose it when the pass lapses.
		for index = 1, 6 do
			local towerId = raw.loadout[index]
			if type(towerId) == "string" and profile.inventory[towerId] then
				profile.loadout[index] = towerId
			end
		end
	end

	if type(raw.mapId) == "string" then
		profile.mapId = raw.mapId
	end

	if type(raw.purchases) == "table" then
		local count = 0
		for id, value in pairs(raw.purchases) do
			if type(id) == "string" and value == true and count < 100 then
				profile.purchases[id] = true
				count += 1
			end
		end
	end

	if type(raw.settings) == "table" then
		for _, key in ipairs({ "music", "sfx", "effects" }) do
			if type(raw.settings[key]) == "boolean" then
				profile.settings[key] = raw.settings[key]
			end
		end
	end

	if type(raw.ownedPasses) == "table" then
		for key, value in pairs(raw.ownedPasses) do
			if profile.ownedPasses[key] ~= nil and type(value) == "boolean" then
				profile.ownedPasses[key] = value
			end
		end
	end

	if type(raw.daily) == "table" then
		profile.daily.streak = math.clamp(tonumber(raw.daily.streak) or 0, 0, 7)
		profile.daily.lastClaim = tonumber(raw.daily.lastClaim) or 0
	end

	if type(raw.quests) == "table" then
		profile.quests.day = type(raw.quests.day) == "string" and raw.quests.day or today()
		profile.quests.list = {}
		if type(raw.quests.list) == "table" then
			for _, entry in ipairs(raw.quests.list) do
				if type(entry) == "table" and type(entry.id) == "string" then
					table.insert(profile.quests.list, {
						id = entry.id,
						target = math.max(1, math.floor(tonumber(entry.target) or 1)),
						progress = math.max(0, math.floor(tonumber(entry.progress) or 0)),
						claimed = entry.claimed == true,
					})
				end
			end
		end
	end

	if type(raw.achievements) == "table" then
		for id, value in pairs(raw.achievements) do
			if type(id) == "string" and value == true then
				profile.achievements[id] = true
			end
		end
	end

	return profile
end

-- Inventory helpers used by both sides.
function Profile.ownedCount(profile, towerId)
	local entry = profile.inventory[towerId]
	return entry and (entry.count or 1) or 0
end

-- The five (or six) towers the player can place, in slot order, no blanks.
function Profile.loadoutTowers(profile)
	local list = {}
	for index = 1, #profile.loadout do
		local towerId = profile.loadout[index]
		if towerId and towerId ~= "" and profile.inventory[towerId] then
			table.insert(list, towerId)
		end
	end
	return list
end

-- Total rolls of a tower converted into star level.
function Profile.starsFor(profile, towerId)
	local entry = profile.inventory[towerId]
	return entry and entry.stars or 0
end

return Profile
