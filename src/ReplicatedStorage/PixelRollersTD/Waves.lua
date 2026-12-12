--[[
	Waves (ModuleScript, shared)
	--------------------------------------------------------------------------
	Data-driven wave design. All of the difficulty lives in `Waves.Scaling` and
	`Waves.Composition`; `Waves.Build` only reads those tables and Config, so no
	magic numbers are hidden in code.

	Wave 1..40 are the main match. Waves 10, 20, 30 and 40 are boss waves.
	After wave 40 the endless cycle repeats `Waves.EndlessMix` with exponential
	HP growth, so the same map keeps escalating until the base falls.

	Group fields produced by Build:
	  enemy      - enemy id
	  count      - number of enemies after count scaling (bosses never scale)
	  delay      - seconds to wait before this group starts spawning
	  gap        - seconds between two spawns of this group
	  hpScale    - absolute HP multiplier applied to the enemy definition
	  speedScale - absolute speed multiplier
	  armorBonus - flat armour added on top of the definition
	  bonusHp    - extra relative HP on top of hpScale for later groups
	  bonusSpeed - extra relative speed
	  isBoss     - true for the single boss entry
]]

local Config = require(script.Parent.Config)
local Enemies = require(script.Parent.Enemies)

local Waves = {}

Waves.MAX = 40

-- ------------------------------------------------------------- scaling ----
Waves.Scaling = {
	hpBase = 0.8,                 -- wave 1 HP multiplier on top of the enemy base
	hpGrowthPerWave = 0.13,       -- +13% compounded per wave
	endlessHpGrowth = 1.32,       -- x1.32 per wave after 40
	bossHpGrowthPerWave = 0.09,   -- bosses grow slower than trash mobs
	endlessBossGrowth = 1.25,

	speedGrowthPerWave = 0.008,   -- +0.8% per wave
	maxSpeedMultiplier = 1.55,
	armorPerWave = 0.25,          -- flat armour added per wave

	countGrowthPerWave = 0.02,    -- group sizes grow 2% per wave
	maxCountMultiplier = 2.0,
	groupHpStep = 0.06,           -- each later group in the same wave +6% HP

	rewardBase = Config.Economy.WaveRewardBase,
	rewardPerWave = Config.Economy.WaveRewardPerWave,
	bossRewardBonus = 400,
	endlessRewardBase = Config.Economy.EndlessWaveRewardBase,
	endlessRewardPerWave = Config.Economy.EndlessWaveRewardPerWave,
}

-- --------------------------------------------------------- composition ----
-- One row per wave. `gap` is seconds between spawns inside a group, `delay`
-- is the wait before the group starts. The rows are the level design; the
-- scaling table above makes each row harder than the last.
Waves.Composition = {
	-- 1-5: single type, slow enough to place and learn the towers.
	[1] = { enemies = { { id = "runner", count = 4, delay = 0, gap = 1.4 } } },
	[2] = { enemies = { { id = "runner", count = 6, delay = 0, gap = 1.2 } } },
	[3] = {
		enemies = {
			{ id = "runner", count = 5, delay = 0, gap = 1.1 },
			{ id = "swarm", count = 4, delay = 3, gap = 0.7 },
		},
	},
	[4] = {
		enemies = {
			{ id = "runner", count = 6, delay = 0, gap = 1.0 },
			{ id = "tank", count = 1, delay = 4, gap = 2.0 },
		},
	},
	[5] = {
		enemies = {
			{ id = "runner", count = 7, delay = 0, gap = 0.9 },
			{ id = "flyer", count = 2, delay = 3, gap = 1.5 },
		},
	},

	-- 6-9: mixed groups, first armoured and healer pressure.
	[6] = {
		enemies = {
			{ id = "swarm", count = 8, delay = 0, gap = 0.5 },
			{ id = "tank", count = 2, delay = 2, gap = 2.5 },
		},
	},
	[7] = {
		enemies = {
			{ id = "runner", count = 8, delay = 0, gap = 0.8 },
			{ id = "armored", count = 2, delay = 3, gap = 2.0 },
			{ id = "splitter", count = 1, delay = 6, gap = 2.0 },   -- first splitter
		},
	},
	[8] = {
		enemies = {
			{ id = "flyer", count = 4, delay = 0, gap = 1.2 },
			{ id = "runner", count = 6, delay = 2, gap = 0.9 },
		},
	},
	[9] = {
		enemies = {
			{ id = "healer", count = 2, delay = 0, gap = 3.0 },
			{ id = "tank", count = 3, delay = 1, gap = 2.0 },
			{ id = "runner", count = 6, delay = 2, gap = 0.8 },
			{ id = "leech", count = 1, delay = 5, gap = 2.0 },      -- first leech
		},
	},

	-- 10: first boss. Escorts keep the towers busy while it walks.
	[10] = {
		enemies = { { id = "swarm", count = 6, delay = 0, gap = 0.6 } },
		bossId = "boss1",
	},

	-- 11-19: new types one at a time, then combined.
	[11] = {
		enemies = {
			{ id = "stealth", count = 3, delay = 0, gap = 1.5 },
			{ id = "runner", count = 8, delay = 1, gap = 0.8 },
		},
	},
	[12] = {
		enemies = {
			{ id = "shielded", count = 3, delay = 0, gap = 2.0 },
			{ id = "flyer", count = 4, delay = 1, gap = 1.2 },
			{ id = "wisp", count = 4, delay = 3, gap = 0.8 },       -- first wisp
		},
	},
	[13] = {
		enemies = {
			{ id = "brute", count = 2, delay = 0, gap = 3.0 },
			{ id = "runner", count = 8, delay = 1, gap = 0.8 },
		},
	},
	[14] = {
		enemies = {
			{ id = "armored", count = 4, delay = 0, gap = 1.6 },
			{ id = "swarm", count = 10, delay = 1, gap = 0.4 },
			{ id = "juggernaut", count = 1, delay = 5, gap = 2.0 },  -- first juggernaut
		},
	},
	[15] = {
		enemies = {
			{ id = "flyer", count = 6, delay = 0, gap = 1.0 },
			{ id = "healer", count = 3, delay = 1, gap = 2.5 },
			{ id = "tank", count = 3, delay = 2, gap = 2.0 },
		},
	},
	[16] = {
		enemies = {
			{ id = "stealth", count = 4, delay = 0, gap = 1.2 },
			{ id = "runner", count = 10, delay = 1, gap = 0.7 },
		},
	},
	[17] = {
		enemies = {
			{ id = "shielded", count = 4, delay = 0, gap = 1.6 },
			{ id = "brute", count = 3, delay = 1, gap = 2.5 },
			{ id = "warden", count = 1, delay = 4, gap = 2.0 },      -- first warden
		},
	},
	[18] = {
		enemies = {
			{ id = "swarm", count = 14, delay = 0, gap = 0.35 },
			{ id = "armored", count = 4, delay = 1, gap = 1.5 },
		},
	},
	[19] = {
		enemies = {
			{ id = "runner", count = 8, delay = 0, gap = 0.6 },
			{ id = "tank", count = 3, delay = 1, gap = 2.0 },
			{ id = "flyer", count = 4, delay = 2, gap = 1.0 },
		},
	},

	-- 20: second boss (summoner) with a flying shield line.
	[20] = {
		enemies = {
			{ id = "flyer", count = 6, delay = 0, gap = 1.0 },
			{ id = "shielded", count = 2, delay = 2, gap = 2.0 },
		},
		bossId = "boss2",
	},

	-- 21-29: sustained pressure.
	[21] = {
		enemies = {
			{ id = "stealth", count = 5, delay = 0, gap = 1.0 },
			{ id = "healer", count = 4, delay = 1, gap = 2.0 },
			{ id = "splitter", count = 2, delay = 3, gap = 1.6 },
		},
	},
	[22] = {
		enemies = {
			{ id = "brute", count = 4, delay = 0, gap = 2.0 },
			{ id = "swarm", count = 12, delay = 1, gap = 0.35 },
		},
	},
	[23] = {
		enemies = {
			{ id = "shielded", count = 5, delay = 0, gap = 1.4 },
			{ id = "armored", count = 5, delay = 1, gap = 1.4 },
			{ id = "wisp", count = 6, delay = 3, gap = 0.6 },
		},
	},
	[24] = {
		enemies = {
			{ id = "flyer", count = 8, delay = 0, gap = 0.8 },
			{ id = "runner", count = 10, delay = 1, gap = 0.6 },
		},
	},
	[25] = {
		enemies = {
			{ id = "tank", count = 6, delay = 0, gap = 1.5 },
			{ id = "healer", count = 5, delay = 1, gap = 1.8 },
		},
	},
	[26] = {
		enemies = {
			{ id = "stealth", count = 6, delay = 0, gap = 0.9 },
			{ id = "shielded", count = 4, delay = 1, gap = 1.5 },
			{ id = "warden", count = 2, delay = 3, gap = 2.0 },
		},
	},
	[27] = {
		enemies = {
			{ id = "brute", count = 5, delay = 0, gap = 1.8 },
			{ id = "swarm", count = 16, delay = 1, gap = 0.3 },
		},
	},
	[28] = {
		enemies = {
			{ id = "armored", count = 8, delay = 0, gap = 1.1 },
			{ id = "flyer", count = 6, delay = 1, gap = 1.0 },
			{ id = "juggernaut", count = 2, delay = 3, gap = 2.0 },
		},
	},
	[29] = {
		enemies = {
			{ id = "runner", count = 12, delay = 0, gap = 0.4 },
			{ id = "tank", count = 5, delay = 1, gap = 1.5 },
			{ id = "stealth", count = 4, delay = 2, gap = 1.0 },
		},
	},

	-- 30: third boss (tower stunner) with a brute escort.
	[30] = {
		enemies = {
			{ id = "brute", count = 2, delay = 0, gap = 3.0 },
			{ id = "shielded", count = 4, delay = 1, gap = 1.5 },
		},
		bossId = "boss3",
	},

	-- 31-39: the last stretch before the final boss.
	[31] = {
		enemies = {
			{ id = "runner", count = 14, delay = 0, gap = 0.35 },
			{ id = "stealth", count = 6, delay = 1, gap = 0.9 },
			{ id = "wisp", count = 8, delay = 2, gap = 0.5 },
		},
	},
	[32] = {
		enemies = {
			{ id = "tank", count = 8, delay = 0, gap = 1.2 },
			{ id = "healer", count = 6, delay = 1, gap = 1.6 },
		},
	},
	[33] = {
		enemies = {
			{ id = "flyer", count = 10, delay = 0, gap = 0.7 },
			{ id = "shielded", count = 6, delay = 1, gap = 1.2 },
			{ id = "leech", count = 3, delay = 3, gap = 2.0 },
		},
	},
	[34] = {
		enemies = {
			{ id = "brute", count = 6, delay = 0, gap = 1.5 },
			{ id = "armored", count = 8, delay = 1, gap = 1.0 },
		},
	},
	[35] = {
		enemies = {
			{ id = "swarm", count = 20, delay = 0, gap = 0.25 },
			{ id = "runner", count = 12, delay = 1, gap = 0.4 },
		},
	},
	[36] = {
		enemies = {
			{ id = "stealth", count = 8, delay = 0, gap = 0.8 },
			{ id = "flyer", count = 8, delay = 1, gap = 0.8 },
			-- Wave 35 is a light swarm wave; keep this step under 3x its health.
			{ id = "brute", count = 3, delay = 2, gap = 2.0 },
			{ id = "splitter", count = 2, delay = 3, gap = 1.4 },
		},
	},
	[37] = {
		enemies = {
			{ id = "shielded", count = 8, delay = 0, gap = 1.0 },
			{ id = "tank", count = 8, delay = 1, gap = 1.1 },
			{ id = "healer", count = 6, delay = 2, gap = 1.5 },
		},
	},
	[38] = {
		enemies = {
			{ id = "armored", count = 10, delay = 0, gap = 0.9 },
			{ id = "brute", count = 6, delay = 1, gap = 1.4 },
			{ id = "flyer", count = 8, delay = 2, gap = 0.8 },
		},
	},
	[39] = {
		enemies = {
			{ id = "runner", count = 16, delay = 0, gap = 0.3 },
			{ id = "tank", count = 8, delay = 1, gap = 1.0 },
			{ id = "shielded", count = 8, delay = 2, gap = 1.0 },
			{ id = "healer", count = 6, delay = 3, gap = 1.5 },
			{ id = "juggernaut", count = 2, delay = 3, gap = 2.0 },
		},
	},

	-- 40: final boss, shield wall and brutes.
	[40] = {
		enemies = {
			{ id = "brute", count = 6, delay = 0, gap = 2.5 },
			{ id = "shielded", count = 10, delay = 1, gap = 1.2 },
			{ id = "healer", count = 4, delay = 2, gap = 2.0 },
		},
		bossId = "boss4",
	},
}

-- Endless mode cycles through these four mixes, one per wave after 40.
Waves.EndlessMix = {
	{
		enemies = {
			{ id = "runner", count = 18, delay = 0, gap = 0.3 },
			{ id = "flyer", count = 10, delay = 1, gap = 0.7 },
			{ id = "wisp", count = 12, delay = 2, gap = 0.4 },
		},
	},
	{
		enemies = {
			{ id = "tank", count = 10, delay = 0, gap = 1.0 },
			{ id = "healer", count = 8, delay = 1, gap = 1.4 },
			{ id = "armored", count = 10, delay = 2, gap = 0.9 },
			{ id = "juggernaut", count = 3, delay = 3, gap = 2.0 },
		},
	},
	{
		enemies = {
			{ id = "swarm", count = 26, delay = 0, gap = 0.2 },
			{ id = "stealth", count = 10, delay = 1, gap = 0.7 },
			{ id = "splitter", count = 6, delay = 2, gap = 1.2 },
		},
	},
	{
		enemies = {
			{ id = "brute", count = 10, delay = 0, gap = 1.2 },
			{ id = "shielded", count = 10, delay = 1, gap = 1.0 },
			{ id = "flyer", count = 8, delay = 2, gap = 0.8 },
			{ id = "warden", count = 4, delay = 3, gap = 1.6 },
			{ id = "leech", count = 4, delay = 4, gap = 1.6 },
		},
	},
}

-- -------------------------------------------------------------- scaling ---
-- HP multiplier for normal enemies on a given wave.
function Waves.hpMultiplier(wave)
	local scaling = Waves.Scaling
	if wave <= Waves.MAX then
		return scaling.hpBase * math.pow(1 + scaling.hpGrowthPerWave, wave - 1)
	end
	local atMax = scaling.hpBase * math.pow(1 + scaling.hpGrowthPerWave, Waves.MAX - 1)
	return atMax * math.pow(scaling.endlessHpGrowth, wave - Waves.MAX)
end

-- Bosses grow more slowly so late bosses stay killable.
function Waves.bossHpMultiplier(wave)
	local scaling = Waves.Scaling
	if wave <= Waves.MAX then
		return scaling.hpBase * math.pow(1 + scaling.bossHpGrowthPerWave, wave - 1)
	end
	local atMax = scaling.hpBase * math.pow(1 + scaling.bossHpGrowthPerWave, Waves.MAX - 1)
	return atMax * math.pow(scaling.endlessBossGrowth, wave - Waves.MAX)
end

function Waves.speedMultiplier(wave)
	local scaling = Waves.Scaling
	local multiplier = 1 + scaling.speedGrowthPerWave * (wave - 1)
	return math.min(multiplier, scaling.maxSpeedMultiplier)
end

function Waves.armorBonus(wave)
	return Waves.Scaling.armorPerWave * (wave - 1)
end

function Waves.countMultiplier(wave)
	local scaling = Waves.Scaling
	return math.min(1 + scaling.countGrowthPerWave * (wave - 1), scaling.maxCountMultiplier)
end

-- Coin reward for clearing a wave. Boss waves add a flat bonus on top.
function Waves.rewardFor(wave, isBoss)
	local scaling = Waves.Scaling
	local reward
	if wave <= Waves.MAX then
		reward = scaling.rewardBase + scaling.rewardPerWave * (wave - 1)
	else
		reward = scaling.endlessRewardBase + scaling.endlessRewardPerWave * (wave - Waves.MAX)
	end
	if isBoss then
		reward = reward + scaling.bossRewardBonus
	end
	return math.floor(reward)
end

-- ---------------------------------------------------------------- build ---
local function rowFor(wave)
	if wave <= Waves.MAX then
		return Waves.Composition[wave], false
	end
	local over = wave - Waves.MAX
	local index = ((over - 1) % #Waves.EndlessMix) + 1
	return Waves.EndlessMix[index], true
end

--[[
	Build one wave. Never returns nil: an unknown wave number falls back to the
	last designed row. `reward` already includes the boss bonus.
]]
function Waves.Build(number)
	local wave = math.max(1, math.floor(tonumber(number) or 1))
	local row, endless = rowFor(wave)
	if not row then
		row = Waves.Composition[Waves.MAX]
		wave = Waves.MAX
	end

	local normalHp = Waves.hpMultiplier(wave)
	local bossHp = Waves.bossHpMultiplier(wave)
	local speedScale = Waves.speedMultiplier(wave)
	local armorBonus = Waves.armorBonus(wave)
	local countScale = Waves.countMultiplier(wave)
	local groupStep = Waves.Scaling.groupHpStep

	local groups = {}
	local enemyTotal = 0

	for index, group in ipairs(row.enemies or {}) do
		local count = math.max(1, math.floor((group.count or 1) * countScale + 0.5))
		local relative = groupStep * (index - 1)
		table.insert(groups, {
			enemy = group.id,
			count = count,
			delay = group.delay or 0,
			gap = group.gap or 1.0,
			hpScale = normalHp,
			speedScale = speedScale,
			armorBonus = armorBonus,
			bonusHp = relative,
			bonusSpeed = 0,
			isBoss = false,
		})
		enemyTotal = enemyTotal + count
	end

	-- Endless keeps a climax: every 10th wave after 40 brings the Rift Warden.
	local bossId = row.bossId
	if not bossId and endless and wave % 10 == 0 then
		bossId = Enemies.endlessBossId or "boss5"
	end
	if bossId then
		table.insert(groups, {
			enemy = bossId,
			count = 1,
			delay = 2.5,               -- the boss walks in behind the escorts
			gap = 1.0,
			hpScale = bossHp,
			speedScale = speedScale,
			armorBonus = armorBonus,
			bonusHp = 0,
			bonusSpeed = 0,
			isBoss = true,
		})
		enemyTotal = enemyTotal + 1
	end

	return {
		number = wave,
		groups = groups,
		reward = Waves.rewardFor(wave, bossId ~= nil),
		boss = bossId ~= nil,
		bossId = bossId,
		endless = endless,
		total = enemyTotal,
		hpMultiplier = normalHp,
		speedMultiplier = speedScale,
		armorBonus = armorBonus,
	}
end

function Waves.totalEnemies(number)
	local built = Waves.Build(number)
	return built.total
end

-- Ordered, de-duplicated summary of one wave for the HUD preview.
-- Returns { { id, name, count, boss }, ... } in first-seen order.
function Waves.preview(number)
	local built = Waves.Build(number)
	local order = {}
	local seen = {}
	for _, group in ipairs(built.groups or {}) do
		local enemyId = group.enemy
		local def = Enemies.byId[enemyId]
		if def then
			local entry = seen[enemyId]
			if not entry then
				entry = {
					id = enemyId,
					name = def.name or enemyId,
					count = 0,
					boss = group.isBoss == true or def.isBoss == true,
				}
				seen[enemyId] = entry
				table.insert(order, entry)
			end
			entry.count = entry.count + math.max(1, tonumber(group.count) or 1)
		end
	end
	return order
end

-- True for 10, 20, 30, 40 and every 10th endless wave.
function Waves.isBossWave(number)
	local wave = math.max(1, math.floor(tonumber(number) or 1))
	if wave <= Waves.MAX then
		return Waves.Composition[wave] ~= nil and Waves.Composition[wave].bossId ~= nil
	end
	return wave % 10 == 0
end

return Waves
