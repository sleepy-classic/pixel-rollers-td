--[[
	Towers (ModuleScript, shared)
	--------------------------------------------------------------------------
	The full 24 tower roster. Pure data plus a few pure helpers, so the client
	can draw the index book and the server can resolve stats from the same table.

	Every tower covers exactly one ability key (the first 20 cover all 20 keys,
	the last 4 are high-rarity repeats). `CombatService` switches on
	`tower.ability` and reads the numbers from `tower.params`.

	Stat rules:
	  * `damage` is the damage of one shot. Damage 0 means the tower never
	    fires (pure support: buff, range buff, income).
	  * `fireRate` is shots per second. 0 means no shot.
	  * `range` is in studs, measured from the tower centre to the enemy.
	  * Three upgrade levels, each entry holds the absolute stats at that level.
	    Upgrade costs are about 1.9x the previous, stats about 1.65x.
	  * Stars (duplicates) and the shiny variant multiply stats in `Towers.stats`.
]]

local Config = require(script.Parent.Config)
local Rarities = require(script.Parent.Rarities)

local Towers = {}

-- Shorthand for the pixel colours used by the 3D builders and the 2D icons.
local function rgb(r, g, b)
	return Color3.fromRGB(r, g, b)
end

Towers.list = {
	-- =====================================================================
	-- COMMON (6) - cheap starters, one or two placed straight away.
	-- =====================================================================
	{
		id = "ember",
		name = "Ember Brick",
		rarity = "Common",
		cost = 50,
		damage = 8,
		range = 15,
		fireRate = 1.1,
		ability = "splash",
		params = { radius = 5, mult = 0.45 },       -- splash damage share in radius
		upgrades = {
			{ cost = 95, damage = 13, range = 16, fireRate = 1.25 },
			{ cost = 185, damage = 21, range = 17, fireRate = 1.4 },
			{ cost = 370, damage = 34, range = 18, fireRate = 1.55 },
		},
		colors = { base = rgb(196, 72, 48), accent = rgb(255, 156, 66) },
		shape = "cube",
		targeting = "First",
		desc = "Throws burning bricks that splash fire on nearby enemies.",
	},
	{
		id = "pebble",
		name = "Pebble Slinger",
		rarity = "Common",
		cost = 40,
		damage = 6,
		range = 14,
		fireRate = 1.5,
		ability = "none",
		params = {},
		upgrades = {
			{ cost = 76, damage = 10, range = 15, fireRate = 1.65 },
			{ cost = 148, damage = 16, range = 16, fireRate = 1.8 },
			{ cost = 296, damage = 26, range = 17, fireRate = 1.95 },
		},
		colors = { base = rgb(120, 128, 140), accent = rgb(190, 198, 210) },
		shape = "cube",
		targeting = "First",
		desc = "Cheap and fast. Reliable single-target damage for wave one.",
	},
	{
		id = "chiller",
		name = "Chill Post",
		rarity = "Common",
		cost = 60,
		damage = 5,
		range = 13,
		fireRate = 0.9,
		ability = "slow",
		params = { slowFactor = 0.62, duration = 1.8 },   -- 38% slower for 1.8 s
		upgrades = {
			{ cost = 114, damage = 8, range = 14, fireRate = 1.0 },
			{ cost = 222, damage = 13, range = 15, fireRate = 1.1 },
			{ cost = 444, damage = 21, range = 16, fireRate = 1.2 },
		},
		colors = { base = rgb(70, 150, 200), accent = rgb(180, 240, 255) },
		shape = "tall",
		targeting = "First",
		desc = "Frost bolts slow the target so the rest of the board can hit it.",
	},
	{
		id = "spark",
		name = "Spark Coil",
		rarity = "Common",
		cost = 75,
		damage = 7,
		range = 14,
		fireRate = 1.0,
		ability = "chain",
		params = { chainCount = 2, chainRange = 8, falloff = 0.6 }, -- hits 2 extra targets
		upgrades = {
			{ cost = 143, damage = 11, range = 15, fireRate = 1.15 },
			{ cost = 278, damage = 18, range = 16, fireRate = 1.3 },
			{ cost = 556, damage = 29, range = 17, fireRate = 1.45 },
		},
		colors = { base = rgb(58, 92, 168), accent = rgb(140, 226, 255) },
		shape = "ring",
		targeting = "First",
		desc = "Lightning arcs to two extra enemies for reduced damage.",
	},
	{
		id = "drumbot",
		name = "Drum Bot",
		rarity = "Common",
		cost = 80,
		damage = 0,
		range = 12,
		fireRate = 0,
		ability = "buff",
		params = { radius = 9, buffDamage = 0.15 },       -- +15% damage to towers in range
		upgrades = {
			{ cost = 152, damage = 0, range = 13, fireRate = 0 },
			{ cost = 296, damage = 0, range = 14, fireRate = 0 },
			{ cost = 592, damage = 0, range = 15, fireRate = 0 },
		},
		colors = { base = rgb(96, 84, 58), accent = rgb(255, 204, 96) },
		shape = "spike",
		targeting = "Closest",
		desc = "Beats a war drum that boosts the damage of nearby towers.",
	},
	{
		id = "coinpress",
		name = "Coin Press",
		rarity = "Common",
		cost = 90,
		damage = 0,
		range = 0,
		fireRate = 0,
		ability = "income",
		params = { incomePerWave = 45 },                  -- coins paid every cleared wave
		upgrades = {
			{ cost = 171, damage = 0, range = 0, fireRate = 0 },
			{ cost = 333, damage = 0, range = 0, fireRate = 0 },
			{ cost = 666, damage = 0, range = 0, fireRate = 0 },
		},
		colors = { base = rgb(94, 78, 34), accent = rgb(255, 216, 92) },
		shape = "ring",
		targeting = "Closest",
		desc = "Prints coins at the end of every wave. Pays for itself in 3 waves.",
	},

	-- =====================================================================
	-- UNCOMMON (6) - status effects and armour answers.
	-- =====================================================================
	{
		id = "thorn",
		name = "Thorn Bush",
		rarity = "Uncommon",
		cost = 140,
		damage = 9,
		range = 14,
		fireRate = 0.85,
		ability = "poison",
		params = { dps = 6, duration = 3 },
		upgrades = {
			{ cost = 266, damage = 14, range = 15, fireRate = 1.0 },
			{ cost = 518, damage = 22, range = 16, fireRate = 1.15 },
			{ cost = 1036, damage = 36, range = 17, fireRate = 1.3 },
		},
		colors = { base = rgb(64, 120, 62), accent = rgb(150, 226, 96) },
		shape = "spike",
		targeting = "First",
		desc = "Spits poison thorns. The poison keeps ticking after the hit.",
	},
	{
		id = "torcher",
		name = "Torch Post",
		rarity = "Uncommon",
		cost = 160,
		damage = 11,
		range = 15,
		fireRate = 1.1,
		ability = "burn",
		params = { dps = 5, duration = 2.5 },
		upgrades = {
			{ cost = 304, damage = 18, range = 16, fireRate = 1.25 },
			{ cost = 592, damage = 29, range = 17, fireRate = 1.4 },
			{ cost = 1184, damage = 47, range = 18, fireRate = 1.55 },
		},
		colors = { base = rgb(150, 60, 30), accent = rgb(255, 150, 50) },
		shape = "tall",
		targeting = "Strongest",
		desc = "Sets the target on fire. Burn stacks refresh on every hit.",
	},
	{
		id = "zapper",
		name = "Zap Peg",
		rarity = "Uncommon",
		cost = 170,
		damage = 10,
		range = 14,
		fireRate = 0.95,
		ability = "stun",
		params = { stunTime = 0.55, chance = 0.25 },
		upgrades = {
			{ cost = 323, damage = 16, range = 15, fireRate = 1.1 },
			{ cost = 630, damage = 26, range = 16, fireRate = 1.25 },
			{ cost = 1260, damage = 42, range = 17, fireRate = 1.4 },
		},
		colors = { base = rgb(120, 110, 40), accent = rgb(255, 250, 130) },
		shape = "spike",
		targeting = "Strongest",
		desc = "A static peg that stuns the target on 25% of its hits.",
	},
	{
		id = "shard",
		name = "Shard Spitter",
		rarity = "Uncommon",
		cost = 150,
		damage = 8,
		range = 16,
		fireRate = 1.2,
		ability = "shred",
		params = { amount = 2, duration = 3 },            -- removes flat armour
		upgrades = {
			{ cost = 285, damage = 13, range = 17, fireRate = 1.35 },
			{ cost = 555, damage = 21, range = 18, fireRate = 1.5 },
			{ cost = 1110, damage = 34, range = 19, fireRate = 1.65 },
		},
		colors = { base = rgb(70, 106, 120), accent = rgb(180, 232, 240) },
		shape = "twin",
		targeting = "First",
		desc = "Glass shards shred 2 armour for 3 s, so the whole board hits harder.",
	},
	{
		id = "dice",
		name = "Lucky Dice",
		rarity = "Uncommon",
		cost = 165,
		damage = 12,
		range = 14,
		fireRate = 1.0,
		ability = "crit",
		params = { chance = 0.25, mult = 2.0 },
		upgrades = {
			{ cost = 314, damage = 20, range = 15, fireRate = 1.15 },
			{ cost = 612, damage = 33, range = 16, fireRate = 1.3 },
			{ cost = 1224, damage = 54, range = 17, fireRate = 1.45 },
		},
		colors = { base = rgb(120, 64, 140), accent = rgb(255, 220, 120) },
		shape = "orb",
		targeting = "First",
		desc = "Rolls a crit on 25% of shots for double damage.",
	},
	{
		id = "frost",
		name = "Frost Cube",
		rarity = "Uncommon",
		cost = 180,
		damage = 7,
		range = 13,
		fireRate = 0.75,
		ability = "freeze",
		params = { freezeTime = 0.8, chance = 0.2 },
		upgrades = {
			{ cost = 342, damage = 11, range = 14, fireRate = 0.9 },
			{ cost = 666, damage = 18, range = 15, fireRate = 1.0 },
			{ cost = 1332, damage = 29, range = 16, fireRate = 1.1 },
		},
		colors = { base = rgb(110, 170, 210), accent = rgb(235, 250, 255) },
		shape = "cube",
		targeting = "First",
		desc = "Freezes the target solid for 0.8 s on 20% of hits.",
	},

	-- =====================================================================
	-- RARE (4) - range, spread and minions.
	-- =====================================================================
	{
		id = "longbow",
		name = "Longbow Tower",
		rarity = "Rare",
		cost = 240,
		damage = 45,
		range = 34,
		fireRate = 0.45,
		ability = "sniper",
		params = { armorPierce = 0.5 },                   -- ignores half of armour
		upgrades = {
			{ cost = 456, damage = 76, range = 36, fireRate = 0.55 },
			{ cost = 888, damage = 128, range = 38, fireRate = 0.65 },
			{ cost = 1776, damage = 215, range = 40, fireRate = 0.75 },
		},
		colors = { base = rgb(96, 72, 44), accent = rgb(240, 208, 140) },
		shape = "tall",
		targeting = "Strongest",
		desc = "Huge range sniper. Ignores half of enemy armour and hits the toughest.",
	},
	{
		id = "volt",
		name = "Volt Array",
		rarity = "Rare",
		cost = 260,
		damage = 12,
		range = 15,
		fireRate = 1.1,
		ability = "multishot",
		params = { shots = 3 },                           -- fires at up to 3 targets
		upgrades = {
			{ cost = 494, damage = 20, range = 16, fireRate = 1.25 },
			{ cost = 962, damage = 34, range = 17, fireRate = 1.4 },
			{ cost = 1924, damage = 57, range = 18, fireRate = 1.55 },
		},
		colors = { base = rgb(40, 70, 130), accent = rgb(120, 220, 255) },
		shape = "twin",
		targeting = "Closest",
		desc = "Fires three bolts at once, spread across the nearest three enemies.",
	},
	{
		id = "pulse",
		name = "Pulse Node",
		rarity = "Rare",
		cost = 280,
		damage = 10,
		range = 11,
		fireRate = 1.0,
		ability = "auraDamage",
		params = { auraRadius = 10 },                     -- damage is DPS to all in radius
		upgrades = {
			{ cost = 532, damage = 17, range = 11, fireRate = 1.15 },
			{ cost = 1036, damage = 29, range = 12, fireRate = 1.3 },
			{ cost = 2072, damage = 49, range = 12, fireRate = 1.45 },
		},
		colors = { base = rgb(60, 40, 110), accent = rgb(196, 130, 255) },
		shape = "orb",
		targeting = "Closest",
		desc = "Pulses damage to every enemy around it. No aiming needed.",
	},
	{
		id = "drone",
		name = "Drone Nest",
		rarity = "Rare",
		cost = 300,
		damage = 14,
		range = 16,
		fireRate = 0.8,
		ability = "summon",
		params = { summonCount = 2, summonDamage = 8, summonRange = 13 },
		upgrades = {
			{ cost = 570, damage = 23, range = 17, fireRate = 0.95 },
			{ cost = 1110, damage = 39, range = 18, fireRate = 1.1 },
			{ cost = 2220, damage = 66, range = 19, fireRate = 1.25 },
		},
		colors = { base = rgb(70, 70, 86), accent = rgb(120, 255, 190) },
		shape = "ring",
		targeting = "First",
		desc = "Builds two drones that orbit and shoot on their own.",
	},

	-- =====================================================================
	-- EPIC (4) - specialists that change how a lane works.
	-- =====================================================================
	{
		id = "railgun",
		name = "Railgun",
		rarity = "Epic",
		cost = 420,
		damage = 60,
		range = 30,
		fireRate = 0.5,
		ability = "trueDamage",
		params = { pierce = 3 },                          -- pierces 3 enemies in a line
		upgrades = {
			{ cost = 798, damage = 102, range = 32, fireRate = 0.6 },
			{ cost = 1554, damage = 173, range = 34, fireRate = 0.7 },
			{ cost = 3108, damage = 294, range = 36, fireRate = 0.8 },
		},
		colors = { base = rgb(52, 58, 74), accent = rgb(120, 240, 255) },
		shape = "twin",
		targeting = "Strongest",
		desc = "Piercing rail shot that ignores armour completely.",
	},
	{
		id = "bumper",
		name = "Bumper Wall",
		rarity = "Epic",
		cost = 380,
		damage = 16,
		range = 12,
		fireRate = 0.9,
		ability = "knockback",
		params = { force = 1.5 },                         -- studs pushed back along the path
		upgrades = {
			{ cost = 722, damage = 27, range = 13, fireRate = 1.05 },
			{ cost = 1406, damage = 45, range = 14, fireRate = 1.2 },
			{ cost = 2812, damage = 76, range = 15, fireRate = 1.35 },
		},
		colors = { base = rgb(90, 60, 40), accent = rgb(255, 190, 100) },
		shape = "spike",
		targeting = "Closest",
		desc = "Slams enemies back down the path, buying time for every lane.",
	},
	{
		id = "banner",
		name = "Banner Post",
		rarity = "Epic",
		cost = 400,
		damage = 0,
		range = 12,
		fireRate = 0,
		ability = "rangeBuff",
		params = { radius = 12, buffRange = 0.25 },       -- +25% range to towers in radius
		upgrades = {
			{ cost = 760, damage = 0, range = 14, fireRate = 0 },
			{ cost = 1480, damage = 0, range = 16, fireRate = 0 },
			{ cost = 2960, damage = 0, range = 18, fireRate = 0 },
		},
		colors = { base = rgb(70, 50, 100), accent = rgb(255, 210, 120) },
		shape = "tall",
		targeting = "Closest",
		desc = "A rally banner that extends the range of every tower around it.",
	},
	{
		id = "judge",
		name = "Judge Pillar",
		rarity = "Epic",
		cost = 460,
		damage = 45,
		range = 18,
		fireRate = 0.6,
		ability = "execute",
		params = { threshold = 0.15 },                    -- kills non-bosses below 15% HP
		upgrades = {
			{ cost = 874, damage = 76, range = 19, fireRate = 0.7 },
			{ cost = 1702, damage = 129, range = 20, fireRate = 0.8 },
			{ cost = 3404, damage = 219, range = 21, fireRate = 0.9 },
		},
		colors = { base = rgb(40, 40, 56), accent = rgb(255, 96, 120) },
		shape = "tall",
		targeting = "Strongest",
		desc = "Passes sentence: enemies under 15% health are destroyed at once.",
	},

	-- =====================================================================
	-- LEGENDARY (2)
	-- =====================================================================
	{
		id = "comet",
		name = "Comet Core",
		rarity = "Legendary",
		cost = 700,
		damage = 70,
		range = 20,
		fireRate = 0.8,
		ability = "splash",
		params = { radius = 10, mult = 0.7 },             -- big splash, 70% share
		upgrades = {
			{ cost = 1330, damage = 119, range = 21, fireRate = 0.95 },
			{ cost = 2590, damage = 202, range = 22, fireRate = 1.1 },
			{ cost = 5180, damage = 343, range = 23, fireRate = 1.25 },
		},
		colors = { base = rgb(40, 60, 120), accent = rgb(120, 255, 240) },
		shape = "orb",
		targeting = "First",
		desc = "Calls down a comet that explodes in a wide pixel blast.",
	},
	{
		id = "saint",
		name = "Saint Totem",
		rarity = "Legendary",
		cost = 750,
		damage = 0,
		range = 14,
		fireRate = 0,
		ability = "buff",
		params = { radius = 14, buffDamage = 0.35 },      -- +35% damage aura
		upgrades = {
			{ cost = 1425, damage = 0, range = 16, fireRate = 0 },
			{ cost = 2775, damage = 0, range = 18, fireRate = 0 },
			{ cost = 5550, damage = 0, range = 20, fireRate = 0 },
		},
		colors = { base = rgb(200, 180, 120), accent = rgb(255, 250, 200) },
		shape = "spike",
		targeting = "Closest",
		desc = "A golden totem that empowers every tower in a wide ring.",
	},

	-- =====================================================================
	-- MYTHIC (1) and SECRET (1)
	-- =====================================================================
	{
		id = "oracle",
		name = "Oracle Eye",
		rarity = "Mythic",
		cost = 1000,
		damage = 90,
		range = 26,
		fireRate = 1.2,
		ability = "crit",
		params = { chance = 0.5, mult = 3 },              -- half of shots, triple damage
		upgrades = {
			{ cost = 1900, damage = 153, range = 28, fireRate = 1.35 },
			{ cost = 3700, damage = 260, range = 30, fireRate = 1.5 },
			{ cost = 7400, damage = 442, range = 32, fireRate = 1.65 },
		},
		colors = { base = rgb(60, 20, 70), accent = rgb(255, 130, 220) },
		shape = "orb",
		targeting = "Strongest",
		desc = "A floating eye that crits on half its shots for triple damage.",
	},
	{
		id = "singularity",
		name = "Singularity",
		rarity = "Secret",
		cost = 1500,
		damage = 200,
		range = 32,
		fireRate = 0.7,
		ability = "trueDamage",
		params = { pierce = 5, threshold = 0.1 },
		upgrades = {
			{ cost = 2850, damage = 340, range = 34, fireRate = 0.85 },
			{ cost = 5550, damage = 578, range = 36, fireRate = 1.0 },
			{ cost = 11100, damage = 982, range = 38, fireRate = 1.15 },
		},
		colors = { base = rgb(12, 12, 20), accent = rgb(120, 255, 240) },
		shape = "orb",
		targeting = "Strongest",
		desc = "Collapses space: armour-ignoring shots that pierce and erase weak enemies.",
	},

	-- =====================================================================
	-- CONTENT PACK (7) - one new job each. Numbers live in BALANCE.md.
	-- Every tower here has a named `special` that runs at level 4.
	-- =====================================================================
	{
		id = "glacier",
		name = "Glacier Field",
		rarity = "Uncommon",
		cost = 190,
		damage = 0,
		range = 14,
		fireRate = 0,
		ability = "slowField",
		params = { radius = 12, slowFactor = 0.55, duration = 0.9, tick = 0.5 },
		upgrades = {
			{ cost = 361, damage = 0, range = 15, fireRate = 0 },
			{ cost = 686, damage = 0, range = 16, fireRate = 0 },
			{ cost = 1303, damage = 0, range = 17, fireRate = 0 },
		},
		colors = { base = rgb(96, 168, 210), accent = rgb(210, 246, 255) },
		shape = "dome",
		targeting = "Closest",
		desc = "A frozen dome that slows every enemy inside it. No aiming needed.",
		special = {
			name = "Deep Freeze",
			desc = "Slow 55% instead of 45%, and 2 studs more reach.",
			params = { slowFactor = 0.45 },
			rangeBonus = 2,
		},
	},
	{
		id = "flak",
		name = "Flak Nest",
		rarity = "Rare",
		cost = 230,
		damage = 14,
		range = 18,
		fireRate = 1.4,
		ability = "antiair",
		params = { airMult = 2.2, groundMult = 0.6 },
		upgrades = {
			{ cost = 437, damage = 23, range = 19, fireRate = 1.5 },
			{ cost = 830, damage = 38, range = 20, fireRate = 1.6 },
			{ cost = 1577, damage = 63, range = 21, fireRate = 1.7 },
		},
		colors = { base = rgb(70, 84, 70), accent = rgb(255, 170, 80) },
		shape = "twin",
		targeting = "First",
		desc = "Twin flak guns. Hits flying enemies for 2.2x and ground for 0.6x.",
		special = {
			name = "Skyfall",
			desc = "Flying enemies take 3x damage, and 2 studs more reach.",
			params = { airMult = 3.0 },
			rangeBonus = 2,
		},
	},
	{
		id = "till",
		name = "Toll Booth",
		rarity = "Rare",
		cost = 210,
		damage = 6,
		range = 14,
		fireRate = 1.0,
		ability = "bounty",
		params = { radius = 14, coinsPerKill = 3 },
		upgrades = {
			{ cost = 399, damage = 10, range = 15, fireRate = 1.1 },
			{ cost = 758, damage = 16, range = 16, fireRate = 1.2 },
			{ cost = 1440, damage = 27, range = 17, fireRate = 1.3 },
		},
		colors = { base = rgb(120, 96, 40), accent = rgb(255, 220, 100) },
		shape = "cube",
		targeting = "First",
		desc = "Pays 3 coins for every kill inside its ring. Kill it, get paid.",
		special = {
			name = "Tollgate",
			desc = "Pays 6 coins per kill and covers 4 studs more.",
			params = { coinsPerKill = 6, radius = 18 },
		},
	},
	{
		id = "metronome",
		name = "Tempo Post",
		rarity = "Epic",
		cost = 360,
		damage = 0,
		range = 11,
		fireRate = 0,
		ability = "haste",
		params = { radius = 11, buffRate = 0.20 },
		upgrades = {
			{ cost = 684, damage = 0, range = 12, fireRate = 0 },
			{ cost = 1300, damage = 0, range = 13, fireRate = 0 },
			{ cost = 2470, damage = 0, range = 14, fireRate = 0 },
		},
		colors = { base = rgb(90, 60, 120), accent = rgb(180, 255, 190) },
		shape = "spike",
		targeting = "Closest",
		desc = "Keeps the beat: nearby towers fire 20% faster.",
		special = {
			name = "Downbeat",
			desc = "Nearby towers fire 32% faster, with 2 studs more reach.",
			params = { buffRate = 0.32 },
			rangeBonus = 2,
		},
	},
	{
		id = "lance",
		name = "Lance Array",
		rarity = "Epic",
		cost = 400,
		damage = 22,
		range = 17,
		fireRate = 1.6,
		ability = "beam",
		params = { armorPierce = 0.25, rampPerSecond = 0.06, rampCap = 0.6 },
		upgrades = {
			{ cost = 760, damage = 36, range = 18, fireRate = 1.7 },
			{ cost = 1444, damage = 60, range = 19, fireRate = 1.8 },
			{ cost = 2744, damage = 99, range = 20, fireRate = 1.9 },
		},
		colors = { base = rgb(40, 62, 92), accent = rgb(140, 240, 255) },
		shape = "tall",
		targeting = "Strongest",
		desc = "A cutting beam that grows stronger the longer it holds one target.",
		special = {
			name = "Overcharge",
			desc = "The beam ramps to +90% instead of +60%, and 2 studs more reach.",
			params = { rampCap = 0.9 },
			rangeBonus = 2,
		},
	},
	{
		id = "mortar",
		name = "Mortar Pit",
		rarity = "Rare",
		cost = 260,
		damage = 55,
		range = 30,
		fireRate = 0.45,
		ability = "mortar",
		params = { minRange = 8, radius = 8, mult = 0.7 },
		upgrades = {
			{ cost = 494, damage = 91, range = 32, fireRate = 0.5 },
			{ cost = 939, damage = 151, range = 34, fireRate = 0.55 },
			{ cost = 1784, damage = 250, range = 36, fireRate = 0.6 },
		},
		colors = { base = rgb(88, 74, 60), accent = rgb(255, 150, 70) },
		shape = "wide",
		targeting = "Strongest",
		desc = "Lobs shells far down the lane. Cannot hit enemies closer than 8 studs.",
		special = {
			name = "Siege",
			desc = "Blast radius 11 and 4 studs more reach.",
			params = { radius = 11 },
			rangeBonus = 4,
		},
	},
	{
		id = "beacon",
		name = "Mark Beacon",
		rarity = "Legendary",
		cost = 620,
		damage = 0,
		range = 16,
		fireRate = 0,
		ability = "mark",
		params = { radius = 16, bonus = 0.30 },
		upgrades = {
			{ cost = 1178, damage = 0, range = 17, fireRate = 0 },
			{ cost = 2238, damage = 0, range = 18, fireRate = 0 },
			{ cost = 4253, damage = 0, range = 19, fireRate = 0 },
		},
		colors = { base = rgb(60, 40, 80), accent = rgb(255, 120, 200) },
		shape = "orb",
		targeting = "Closest",
		desc = "Paints every enemy in its ring: all towers deal 30% more to them.",
		special = {
			name = "Beacon Lock",
			desc = "Marked enemies take 45% more damage, and 4 studs more reach.",
			params = { bonus = 0.45 },
			rangeBonus = 4,
		},
	},
}

-- ------------------------------------------------------------ card icons --
-- One 8x8 mosaic per tower, drawn by Theme.towerIcon. The same symbols as the
-- shape patterns above: 'b' base colour, 'a' accent, 'd' shaded base, 'w'
-- white. Every tower has its own silhouette so a card reads at 40 px on a
-- phone without a label. `Towers.iconSignature` is checked by
-- tools/juicetest.lua: 8 rows, 8 columns, no repeats.
Towers.icons = {
	ember = {
		"........",
		"...a....",
		"..aaa...",
		"..aba...",
		".bbabb..",
		".bbbbb..",
		".bbbbb..",
		"..ddd...",
	},
	pebble = {
		"........",
		"...aa...",
		"..a..a..",
		"..a..a..",
		".bbbbbb.",
		".b....b.",
		".bbbbbb.",
		"..dddd..",
	},
	chiller = {
		"...a....",
		"..aba...",
		"..aba...",
		".bbbbb..",
		"..bbb...",
		"..bbb...",
		"..bbb...",
		"..ddd...",
	},
	spark = {
		".a....a.",
		"..a..a..",
		"...aa...",
		"..abba..",
		"..abba..",
		"...aa...",
		"..a..a..",
		".a....a.",
	},
	drumbot = {
		"........",
		".aaaaaa.",
		".abbbba.",
		".bbbbbb.",
		".bbbbbb.",
		".bbbbbb.",
		".abbbba.",
		"..dddd..",
	},
	coinpress = {
		"........",
		"..aaaa..",
		".abbbba.",
		".abwwba.",
		".abbwba.",
		".abwwba.",
		"..aaaa..",
		"........",
	},
	thorn = {
		"..a.....",
		".aaa..a.",
		"..b..aa.",
		".aabba..",
		"..bbb...",
		".bbbbb..",
		"..bbb...",
		"..ddd...",
	},
	torcher = {
		"...a....",
		"..aaa...",
		"..awa...",
		"..aba...",
		"..bbb...",
		"..bbb...",
		".bbbbb..",
		"..ddd...",
	},
	zapper = {
		"...aa...",
		"..a..a..",
		".a.aa.a.",
		"..aaaa..",
		"...bb...",
		"...bb...",
		"..bbbb..",
		"...dd...",
	},
	shard = {
		"..a..a..",
		".a.a.a.a",
		".aab.a.a",
		"..abaa..",
		"...aa...",
		"..b..b..",
		".bb..bb.",
		"..d..d..",
	},
	dice = {
		"..aaaa..",
		".abbwba.",
		".abbbba.",
		".abwbba.",
		".abbbwa.",
		".abbwba.",
		"..aaaa..",
		"........",
	},
	frost = {
		"...a....",
		".a.a.a..",
		"..aaa...",
		".aaaaaa.",
		"..aaa...",
		".a.a.a..",
		"...a....",
		"........",
	},
	longbow = {
		"....aa..",
		"...a....",
		"..ab....",
		".ab.....",
		".ab.....",
		"..ab....",
		"...a....",
		"....aa..",
	},
	volt = {
		".a...a..",
		".a.a.a..",
		"..a.a...",
		"..aaa...",
		".a.a.a..",
		".a...a..",
		"........",
		"........",
	},
	pulse = {
		"..aaaa..",
		".a....a.",
		"a..bb..a",
		"a.bbbb.a",
		"a.bbbb.a",
		"a..bb..a",
		".a....a.",
		"..aaaa..",
	},
	drone = {
		".a....a.",
		"..aaaa..",
		".bbbbbb.",
		".bbwwbb.",
		".bbwwbb.",
		".bbbbbb.",
		"..dddd..",
		"........",
	},
	railgun = {
		"........",
		".aaaaaa.",
		".bbbbbb.",
		".a....a.",
		".a....a.",
		"..aaaa..",
		"..d..d..",
		"........",
	},
	bumper = {
		"..a..a..",
		"..a..a..",
		".bbbbbb.",
		".b.bb.b.",
		".bbbbbb.",
		"..a..a..",
		"..a..a..",
		"..dddd..",
	},
	banner = {
		"..aaa...",
		"..abbb..",
		"..abbw..",
		"..abbb..",
		"..aaa...",
		"..b.....",
		"..b.....",
		"..dd....",
	},
	judge = {
		"..aaaa..",
		"...bb...",
		"..bbbb..",
		"..bwwb..",
		"..bwwb..",
		"..bbbb..",
		"..bbbb..",
		"..dddd..",
	},
	comet = {
		".....aa.",
		"....aaa.",
		"...aaba.",
		"..aab...",
		".abb....",
		".bb.....",
		".dd.....",
		"........",
	},
	saint = {
		"...aa...",
		"..aaaa..",
		"...bb...",
		"..bbbb..",
		"...bb...",
		"..bbbb..",
		"..bbbb..",
		"..dddd..",
	},
	oracle = {
		"........",
		"..aaaa..",
		".abbbba.",
		"abwwwwba",
		"abwwwwba",
		".abbbba.",
		"..aaaa..",
		"........",
	},
	singularity = {
		"..aaaa..",
		".a....a.",
		"a..ww..a",
		"a.wwww.a",
		"a.wwww.a",
		"a..ww..a",
		".a....a.",
		"..aaaa..",
	},
	glacier = {
		"...aa...",
		"..a..a..",
		".abbbba.",
		".bbbbbb.",
		".bbaabb.",
		".bbbbbb.",
		"..dddd..",
		"........",
	},
	flak = {
		".a....a.",
		".ab..ba.",
		".ab..ba.",
		".bbbbbb.",
		"..bbbb..",
		"..bbbb..",
		"..dddd..",
		"........",
	},
	till = {
		"..aaaa..",
		".abbbba.",
		".abwwba.",
		".abwwba.",
		".abbbba.",
		".bbbbbb.",
		"..dddd..",
		"........",
	},
	metronome = {
		"...aa...",
		"...aa...",
		"..a.a...",
		"..a.a...",
		".a...a..",
		".a...a..",
		"aaaaaaa.",
		"..ddd...",
	},
	lance = {
		"......a.",
		".....aa.",
		"....ab..",
		"...ab...",
		"..ab....",
		".ab.....",
		"ab......",
		"a.......",
	},
	mortar = {
		"........",
		"....a...",
		"...aa...",
		".aaaaaa.",
		".bbbbbb.",
		".abbbba.",
		"..dddd..",
		"........",
	},
	beacon = {
		"...aa...",
		"..a..a..",
		"..a..a..",
		"...bb...",
		"...bb...",
		"..bbbb..",
		".bbbbbb.",
		"........",
	},
}

-- Paint the per-tower icon onto the tower record, so Theme.towerIcon reads
-- `tower.icon` and no other module needs to know this table exists.
for _, tower in ipairs(Towers.list) do
	tower.icon = Towers.icons[tower.id]
end

-- --------------------------------------------------------------- indexes --
Towers.byId = {}
for _, tower in ipairs(Towers.list) do
	Towers.byId[tower.id] = tower
end

Towers.abilityKeys = {
	"splash", "slow", "poison", "chain", "buff", "sniper", "income", "burn", "stun",
	"shred", "crit", "summon", "knockback", "trueDamage", "multishot", "auraDamage",
	"rangeBuff", "freeze", "execute", "none",
	-- content pack
	"slowField", "antiair", "bounty", "haste", "beam", "mortar", "mark",
}

function Towers.byRarity(rarityName)
	local result = {}
	for _, tower in ipairs(Towers.list) do
		if tower.rarity == rarityName then
			table.insert(result, tower)
		end
	end
	return result
end

function Towers.exists(towerId)
	return type(towerId) == "string" and Towers.byId[towerId] ~= nil
end

-- --------------------------------------------------------------- helpers --
-- Total coins invested in a tower at a given upgrade level (0 = not upgraded).
function Towers.invested(tower, upgradeLevel)
	local total = tower.cost
	for level = 1, math.clamp(upgradeLevel or 0, 0, #tower.upgrades) do
		total = total + tower.upgrades[level].cost
	end
	return total
end

function Towers.upgradeCost(tower, upgradeLevel)
	local nextLevel = (upgradeLevel or 0) + 1
	local entry = tower.upgrades[nextLevel]
	return entry and entry.cost or nil
end

function Towers.upgradeStats(tower, upgradeLevel)
	local entry = tower.upgrades[math.clamp(upgradeLevel or 0, 1, #tower.upgrades)]
	if not entry then
		return { damage = tower.damage, range = tower.range, fireRate = tower.fireRate }
	end
	return { damage = entry.damage, range = entry.range, fireRate = entry.fireRate }
end

-- Base stats before star / shiny bonuses. One source for placement and upgrades.
local function towersBaseStats(tower, upgradeLevel)
	local level = math.clamp(upgradeLevel or 0, 0, #tower.upgrades)
	if level > 0 then
		local entry = tower.upgrades[level]
		return { damage = entry.damage, range = entry.range, fireRate = entry.fireRate }
	end
	return { damage = tower.damage, range = tower.range, fireRate = tower.fireRate }
end

--[[
	Final stats after star levels (duplicates) and the shiny variant.

	`upgradeLevel` is 0 for a freshly placed tower, 1..3 after upgrades.
	Damage and fire rate get the full star bonus, range gets a quarter of it so
	star levels never turn a short-range tower into a sniper.
]]
function Towers.stats(tower, stars, shiny, upgradeLevel)
	local base = towersBaseStats(tower, upgradeLevel)
	local starCount = math.clamp(tonumber(stars) or 0, 0, Config.Economy.MaxStars)
	local starDamage = 1 + starCount * Config.Economy.StarStatBonus
	local starRange = 1 + starCount * Config.Economy.StarStatBonus * 0.25
	local shinyDamage = 1
	if shiny then
		shinyDamage = 1 + Config.Economy.ShinyStatBonus
	end
	local range = base.range * starRange
	local damage = base.damage * starDamage * shinyDamage
	local rate = base.fireRate * (shiny and (1 + Config.Economy.ShinyStatBonus * 0.5) or 1)
	return {
		damage = damage,
		range = range,
		fireRate = rate,
		upgradeLevel = math.clamp(upgradeLevel or 0, 0, #tower.upgrades),
	}
end

-- Gradient colour for the index book: the rarity colour from Rarities.
function Towers.rarityColor(tower)
	return Rarities.get(tower.rarity).color
end

return Towers
