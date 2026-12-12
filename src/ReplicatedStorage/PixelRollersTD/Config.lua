--[[
	Config (ModuleScript, shared)
	--------------------------------------------------------------------------
	Single source of truth for tuning values, economy, limits, monetization ids
	and remote names. Nothing here touches Instances at runtime, so both the
	server and the client can require it.

	Monetization ids are 0 by default. Every purchase path checks for 0 and
	disables itself cleanly, so the game runs fine before the owner creates the
	passes / products in the Roblox dashboard.
]]

local Config = {}

Config.GameName = "Pixel Rollers TD"
Config.Version = "1.0.0"

-- ---------------------------------------------------------------- economy --
Config.Economy = {
	StartingCoins = 500,
	StartingGems = 25,

	-- Rolls cost coins. Roll x10 is 10% cheaper than ten single rolls.
	RollCost = 100,
	Roll10Multiplier = 0.9,

	-- Coins paid for clearing a wave. Grows with the wave number.
	WaveRewardBase = 40,
	WaveRewardPerWave = 12,
	EndlessWaveRewardBase = 900,
	EndlessWaveRewardPerWave = 55,

	-- Per-kill trickle so early waves still allow the first placement.
	KillCoinBase = 1,
	KillCoinPerWaveDivisor = 6,

	-- Selling a tower gives back this share of everything spent on it.
	SellRefund = 0.6,

	-- Duplicates: each duplicate adds one star. Stars boost damage and range.
	MaxStars = 5,
	StarStatBonus = 0.12,
	ShinyStatBonus = 0.25, -- Shiny / Golden variant, 1% chance on every roll

	-- XP and levels. Level ups are cosmetic + give gems.
	XPPerWave = 25,
	XPPerKill = 2,
	XPPerRoll = 4,
	XPPerLevelBase = 120,
	XPPerLevelExponent = 1.25,
	GemsPerLevel = 2,
}

-- ------------------------------------------------------------------ rolls --
Config.Roll = {
	PityRolls = 50,          -- guaranteed Epic or better on this roll
	PityMinRarity = "Epic",
	ShinyChance = 0.01,      -- 1% chance for the golden variant
	AutoRollDelay = 1.1,     -- seconds between automatic rolls
	AutoRollMaxPerMinute = 40,
}

-- ---------------------------------------------------------------- gameplay --
Config.Gameplay = {
	MaxTowers = 16,                 -- per player, per match
	BaseHealth = 20,                -- base hearts; an enemy leak costs 1 (boss 5)
	MaxWave = 40,                   -- endless starts after this
	MaxAliveEnemies = 120,          -- hard cap for mobile performance
	TowerCountForCap = 120,
	IntermissionSeconds = 15,       -- time to build between waves
	FirstWaveDelay = 8,
	UpgradeLevels = 3,
	SpeedOptions = { 1, 2 },        -- the 2x button only offers these values
	AutoNextDelay = 2,             -- seconds to the next wave when auto-start is on
	DamageVariance = 0.06,          -- only used for visual number variety
	BuffAuraRadius = 10,
	MaxMatchMinutes = 45,
}

-- Limits for the rate limiter: tokens per second and burst capacity per key.
Config.RateLimits = {
	default = { rate = 6, burst = 12 },
	Roll = { rate = 2, burst = 4 },
	Place = { rate = 4, burst = 6 },
	Upgrade = { rate = 4, burst = 8 },
	Sell = { rate = 3, burst = 5 },
	Targeting = { rate = 5, burst = 10 },
	SetLoadout = { rate = 2, burst = 4 },
	BuyProduct = { rate = 1, burst = 2 },
	ClaimQuest = { rate = 1, burst = 3 },
	ClaimDaily = { rate = 0.5, burst = 1 },
	StartWave = { rate = 1, burst = 2 },
	SetMap = { rate = 1, burst = 2 },
	SetSpeed = { rate = 2, burst = 4 },
	AutoNext = { rate = 1, burst = 3 },
}

-- ------------------------------------------------------------ persistence --
Config.Data = {
	ProfileStore = "PixelRollersTD_Profile_v1",
	LockStore = "PixelRollersTD_SessionLock_v1",
	LeaderboardStore = "PixelRollersTD_BestWave_v1",
	KeyPrefix = "plr_",
	AutosaveSeconds = 60,
	RetryAttempts = 5,
	RetryBaseDelay = 1.5,
	LockLifetime = 120,     -- seconds a session lock survives without a heartbeat
	LockHeartbeat = 30,
}

-- ----------------------------------------------------------- monetization --
-- Fill these in the dashboard, then paste the numbers here. 0 = disabled.
Config.Monetization = {
	GamePasses = {
		{ key = "double_coins", name = "2x Coins", id = 0, desc = "Earn double coins from every wave." },
		{ key = "auto_roll", name = "Auto-Roll", id = 0, desc = "Unlock the auto-roll toggle." },
		{ key = "extra_slot", name = "6th Loadout Slot", id = 0, desc = "Equip one more tower." },
		{ key = "vip", name = "VIP", id = 0, desc = "Gold name, +10% coins, VIP badge." },
	},
	Products = {
		{ key = "gems_small", name = "Pocket of Gems", id = 0, gems = 100, desc = "+100 gems." },
		{ key = "gems_medium", name = "Bag of Gems", id = 0, gems = 550, desc = "+550 gems." },
		{ key = "gems_large", name = "Chest of Gems", id = 0, gems = 1200, desc = "+1200 gems." },
		{ key = "gems_mega", name = "Vault of Gems", id = 0, gems = 3000, desc = "+3000 gems." },
		{ key = "luck_potion", name = "Luck Potion", id = 0, gems = 0, luckMult = 2, luckSeconds = 600, desc = "2x luck for 10 minutes." },
	},
	VipCoinBonus = 1.10,
	MaxLoadoutSlots = 6,
}

-- Limited-time event flag. When enabled, one tower gets a rarity weight boost
-- and a banner shows in the client. Roll math stays server-side.
Config.Event = {
	enabled = false,
	towerId = "comet",        -- must exist in Towers.lua
	weightBoost = 3,          -- multiplies that tower's pick weight
	title = "Comet Season",
	desc = "The Comet Core is easier to find this week!",
	endsAt = 0,               -- os.time() value, 0 = no timer shown
}

-- ---------------------------------------------------------------- remotes --
Config.Remotes = {
	Folder = "Remotes",
	-- client -> server
	Roll = "Roll",
	AutoRoll = "AutoRoll",
	Place = "Place",
	Upgrade = "Upgrade",
	Sell = "Sell",
	Targeting = "Targeting",
	SetLoadout = "SetLoadout",
	StartWave = "StartWave",
	SetMap = "SetMap",
	SetSpeed = "SetSpeed",
	AutoNext = "AutoNext",
	ClaimDaily = "ClaimDaily",
	ClaimQuest = "ClaimQuest",
	ClaimAchievement = "ClaimAchievement",
	BuyProduct = "BuyProduct",
	SetSetting = "SetSetting",
	RequestState = "RequestState",
	-- functions
	GetLeaderboard = "GetLeaderboard",
	-- server -> client
	State = "State",
	RollResult = "RollResult",
	Notify = "Notify",
	WaveEvent = "WaveEvent",
	Damage = "Damage",
	Shake = "Shake",
	Leaderboard = "Leaderboard",
}

-- Targeting modes, in the order shown in the tower panel.
Config.TargetingModes = { "First", "Last", "Strongest", "Closest" }

-- Pixel palette used by both the 3D builders and the client UI accents.
Config.Palette = {
	ink = Color3.fromRGB(10, 12, 20),
	panel = Color3.fromRGB(20, 24, 38),
	gold = Color3.fromRGB(255, 196, 64),
	goldDark = Color3.fromRGB(170, 116, 16),
	white = Color3.fromRGB(238, 242, 255),
	green = Color3.fromRGB(88, 230, 140),
	red = Color3.fromRGB(255, 96, 96),
	blue = Color3.fromRGB(96, 176, 255),
	purple = Color3.fromRGB(178, 116, 255),
}

return Config
