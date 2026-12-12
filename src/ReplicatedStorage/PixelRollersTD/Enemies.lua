--[[
	Enemies (ModuleScript, shared)
	--------------------------------------------------------------------------
	Nine normal enemy types and four bosses. HP here is the wave-1 baseline;
	Waves.Build multiplies it, so a runner at wave 20 is much fatter than a
	runner at wave 1 without any change to this table.

	Speed is studs per second along the waypoint path. `leak` is the base damage
	the enemy deals to the player's base when it reaches the end of the path.

	Ability keys used by WaveService:
	  none       - walks forward
	  burst      - boss 1: doubles speed below 30% HP
	  summon     - boss 2: spawns 3 swarm every 6 s
	  stunTowers - boss 3: disables towers within 22 studs for 3 s
	  heal       - boss 4 and the healer: heals nearby enemies over time
]]

local Enemies = {}

local function rgb(r, g, b)
	return Color3.fromRGB(r, g, b)
end

Enemies.list = {
	-- =====================================================================
	-- NORMAL TYPES (9)
	-- =====================================================================
	{
		id = "runner",
		name = "Runner",
		hp = 34,
		speed = 9.5,
		reward = 2,
		armor = 0,
		flying = false,
		stealth = false,
		shield = 0,
		heal = 0,
		leak = 1,
		size = Vector3.new(1.6, 1.6, 1.6),
		colors = { base = rgb(230, 92, 72), accent = rgb(255, 210, 140) },
		shape = "cube",
		ability = "none",
		isBoss = false,
	},
	{
		id = "swarm",
		name = "Swarmling",
		hp = 18,
		speed = 7.5,
		reward = 1,
		armor = 0,
		flying = false,
		stealth = false,
		shield = 0,
		heal = 0,
		leak = 1,
		size = Vector3.new(1.1, 1.1, 1.1),
		colors = { base = rgb(240, 150, 60), accent = rgb(255, 230, 160) },
		shape = "cube",
		ability = "none",
		isBoss = false,
	},
	{
		id = "tank",
		name = "Tank",
		hp = 160,
		speed = 3.2,
		reward = 6,
		armor = 2,
		flying = false,
		stealth = false,
		shield = 0,
		heal = 0,
		leak = 2,
		size = Vector3.new(2.8, 2.4, 2.8),
		colors = { base = rgb(96, 108, 128), accent = rgb(200, 214, 230) },
		shape = "wide",
		ability = "none",
		isBoss = false,
	},
	{
		id = "flyer",
		name = "Flyer",
		hp = 60,
		speed = 7.0,
		reward = 4,
		armor = 0,
		flying = true,
		stealth = false,
		shield = 0,
		heal = 0,
		leak = 1,
		size = Vector3.new(1.8, 1.2, 1.8),
		colors = { base = rgb(120, 96, 220), accent = rgb(200, 180, 255) },
		shape = "orb",
		ability = "none",
		isBoss = false,
	},
	{
		id = "armored",
		name = "Armored",
		hp = 110,
		speed = 4.5,
		reward = 5,
		armor = 8,
		flying = false,
		stealth = false,
		shield = 0,
		heal = 0,
		leak = 2,
		size = Vector3.new(2.2, 2.2, 2.2),
		colors = { base = rgb(70, 78, 70), accent = rgb(150, 170, 140) },
		shape = "cube",
		ability = "none",
		isBoss = false,
	},
	{
		id = "healer",
		name = "Mender",
		hp = 80,
		speed = 4.5,
		reward = 4,
		armor = 1,
		flying = false,
		stealth = false,
		shield = 0,
		heal = 6,
		leak = 1,
		size = Vector3.new(1.8, 2.2, 1.8),
		colors = { base = rgb(60, 150, 110), accent = rgb(160, 255, 200) },
		shape = "tall",
		ability = "heal",
		isBoss = false,
	},
	{
		id = "stealth",
		name = "Shade",
		hp = 55,
		speed = 8.0,
		reward = 4,
		armor = 0,
		flying = false,
		stealth = true,
		shield = 0,
		heal = 0,
		leak = 1,
		size = Vector3.new(1.5, 1.9, 1.5),
		colors = { base = rgb(46, 40, 66), accent = rgb(150, 130, 220) },
		shape = "tall",
		ability = "none",
		isBoss = false,
	},
	{
		id = "shielded",
		name = "Bulwark",
		hp = 90,
		speed = 5.0,
		reward = 5,
		armor = 2,
		flying = false,
		stealth = false,
		shield = 60,
		heal = 0,
		leak = 2,
		size = Vector3.new(2.4, 2.4, 2.0),
		colors = { base = rgb(60, 110, 160), accent = rgb(150, 220, 255) },
		shape = "cube",
		ability = "none",
		isBoss = false,
	},
	{
		id = "brute",
		name = "Brute",
		hp = 240,
		speed = 3.8,
		reward = 8,
		armor = 4,
		flying = false,
		stealth = false,
		shield = 0,
		heal = 0,
		leak = 3,
		size = Vector3.new(3.0, 3.0, 3.0),
		colors = { base = rgb(140, 60, 70), accent = rgb(255, 170, 150) },
		shape = "wide",
		ability = "none",
		isBoss = false,
	},

	-- =====================================================================
	-- BOSSES (4) - one every 10 waves, each with a different mechanic.
	-- =====================================================================
	{
		id = "boss1",
		name = "Dread Roller",
		hp = 1400,
		bossBaseHp = 1400,
		speed = 4.0,
		reward = 60,
		armor = 5,
		flying = false,
		stealth = false,
		shield = 0,
		heal = 0,
		leak = 5,
		size = Vector3.new(5, 5, 5),
		colors = { base = rgb(90, 40, 60), accent = rgb(255, 90, 140) },
		shape = "wide",
		ability = "burst",         -- doubles speed below 30% HP
		isBoss = true,
	},
	{
		id = "boss2",
		name = "Swarm Queen",
		hp = 2200,
		bossBaseHp = 2200,
		speed = 3.6,
		reward = 90,
		armor = 8,
		flying = false,
		stealth = false,
		shield = 0,
		heal = 0,
		leak = 5,
		size = Vector3.new(5.5, 5.5, 5.5),
		colors = { base = rgb(60, 100, 50), accent = rgb(190, 255, 120) },
		shape = "tall",
		ability = "summon",        -- spawns 3 swarm every 6 s
		isBoss = true,
	},
	{
		id = "boss3",
		name = "Stun Colossus",
		hp = 3400,
		bossBaseHp = 3400,
		speed = 3.4,
		reward = 120,
		armor = 10,
		flying = false,
		stealth = false,
		shield = 0,
		heal = 0,
		leak = 6,
		size = Vector3.new(6, 6, 6),
		colors = { base = rgb(60, 60, 110), accent = rgb(160, 200, 255) },
		shape = "wide",
		ability = "stunTowers",    -- disables towers within 22 studs for 3 s
		isBoss = true,
	},
	{
		id = "boss4",
		name = "Rift Golem",
		hp = 5200,
		bossBaseHp = 5200,
		speed = 3.2,
		reward = 180,
		armor = 12,
		flying = false,
		stealth = false,
		shield = 300,
		heal = 20,
		leak = 8,
		size = Vector3.new(7, 7, 7),
		colors = { base = rgb(24, 24, 40), accent = rgb(120, 255, 240) },
		shape = "spike",
		ability = "heal",          -- heals nearby enemies and itself
		isBoss = true,
	},
}

Enemies.byId = {}
for _, enemy in ipairs(Enemies.list) do
	Enemies.byId[enemy.id] = enemy
end

-- Boss order used by Waves for waves 10 / 20 / 30 / 40.
Enemies.bossOrder = { "boss1", "boss2", "boss3", "boss4" }

function Enemies.exists(enemyId)
	return type(enemyId) == "string" and Enemies.byId[enemyId] ~= nil
end

-- Normal (non-boss) types, used by the endless wave mixer.
function Enemies.normalTypes()
	local result = {}
	for _, enemy in ipairs(Enemies.list) do
		if not enemy.isBoss then
			table.insert(result, enemy.id)
		end
	end
	return result
end

return Enemies
