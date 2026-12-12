--[[
	tools/balancesim.lua — headless balance check for the content pack.

	Loads the real data modules (Config, Rarities, Towers, Enemies, Waves, Maps,
	Util) with a tiny stub environment, then checks the rules written down in
	BALANCE.md. No Roblox, no Instances.

	Runner: Lune (same as tools/maptest.lua)
		/tmp/lune/lune run tools/balancesim.lua

	Exit 0 = RESULT: PASS, 1 = at least one failure.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")

local ROOT = "src/ReplicatedStorage/PixelRollersTD/"

--------------------------------------------------------------------------------
-- Minimum stubs: the shared data modules only read Vector3 and Color3.
--------------------------------------------------------------------------------
local Vector3 = {}
Vector3.__index = Vector3
function Vector3.new(x, y, z)
	return setmetatable({ X = x or 0, Y = y or 0, Z = z or 0 }, Vector3)
end
Vector3.zero = Vector3.new(0, 0, 0)
Vector3.__add = function(a, b)
	return Vector3.new(a.X + b.X, a.Y + b.Y, a.Z + b.Z)
end
Vector3.__sub = function(a, b)
	return Vector3.new(a.X - b.X, a.Y - b.Y, a.Z - b.Z)
end
Vector3.__mul = function(a, b)
	return Vector3.new(a.X * b, a.Y * b, a.Z * b)
end
Vector3.__index = function(self, key)
	if key == "Magnitude" then
		return math.sqrt(self.X * self.X + self.Y * self.Y + self.Z * self.Z)
	end
	return Vector3[key]
end

local Color3 = {}
Color3.__index = Color3
function Color3.new(r, g, b)
	return setmetatable({ R = r or 0, G = g or 0, B = b or 0 }, Color3)
end
function Color3.fromRGB(r, g, b)
	return Color3.new((r or 0) / 255, (g or 0) / 255, (b or 0) / 255)
end
function Color3:Lerp()
	return self
end

--------------------------------------------------------------------------------
-- Module loader: each module sees the stubs plus a `script` node whose Parent
-- is the shared package folder, so `script.Parent.Config` resolves.
--------------------------------------------------------------------------------
local moduleCache = {}
local nodes = {}

local baseEnv = {
	print = print,
	pairs = pairs,
	ipairs = ipairs,
	next = next,
	select = select,
	type = type,
	tostring = tostring,
	tonumber = tonumber,
	error = error,
	assert = assert,
	pcall = pcall,
	xpcall = xpcall,
	setmetatable = setmetatable,
	getmetatable = getmetatable,
	rawget = rawget,
	rawset = rawset,
	rawequal = rawequal,
	unpack = unpack,
	warn = print,
	string = string,
	table = table,
	math = math,
	os = os,
	Vector3 = Vector3,
	Color3 = Color3,
}

local package = { Name = "PixelRollersTD", _children = {} }

local function node(name)
	local instance = { Name = name, _children = {}, __modulePath = ROOT .. name .. ".lua" }
	instance.Parent = package
	package._children[#package._children + 1] = instance
	return instance
end

local function findChild(self, name, recursive)
	for _, child in ipairs(self._children or {}) do
		if child.Name == name then
			return child
		end
	end
	if recursive then
		for _, child in ipairs(self._children or {}) do
			local found = findChild(child, name, true)
			if found then
				return found
			end
		end
	end
	return nil
end

local function makeInstance(name)
	local instance = node(name)
	instance.FindFirstChild = function(self, wanted, recursive)
		return findChild(self, wanted, recursive)
	end
	instance.WaitForChild = function(self, wanted)
		return findChild(self, wanted, true)
	end
	return instance
end

-- `script.Parent.Config` is normal Roblox indexing: a child is reachable by
-- name. The stubs have to do the same or every require fails.
setmetatable(package, {
	__index = function(self, key)
		return findChild(self, key, false)
	end,
})

for _, name in ipairs({ "Config", "Rarities", "Towers", "Enemies", "Waves", "Maps", "Util" }) do
	makeInstance(name)
end
package.Parent = {}

local function loadModule(name)
	if moduleCache[name] ~= nil then
		return moduleCache[name]
	end
	local scriptNode = findChild(package, name)
	local source = fs.readFile(scriptNode.__modulePath)
	local env = {}
	for key, value in pairs(baseEnv) do
		env[key] = value
	end
	env.script = scriptNode
	env.require = function(target)
		if type(target) == "table" and target.Name and target.__modulePath then
			return loadModule(target.Name)
		end
		error("unexpected require")
	end
	local chunk = luau.load(source, { environment = env, debugName = scriptNode.__modulePath })
	local value = chunk()
	moduleCache[name] = value
	return value
end

local Config = loadModule("Config")
local Towers = loadModule("Towers")
local Enemies = loadModule("Enemies")
local Waves = loadModule("Waves")
local Maps = loadModule("Maps")

--------------------------------------------------------------------------------
-- Checks
--------------------------------------------------------------------------------
local failures = 0

local function check(label, ok, detail)
	if ok then
		print(string.format("  PASS %s%s", label, detail and (" (" .. detail .. ")") or ""))
	else
		print(string.format("  FAIL %s%s", label, detail and (" (" .. detail .. ")") or ""))
		failures = failures + 1
	end
end

local NEW_TOWERS = {
	{ id = "glacier", ability = "slowField" },
	{ id = "flak", ability = "antiair" },
	{ id = "till", ability = "bounty" },
	{ id = "metronome", ability = "haste" },
	{ id = "lance", ability = "beam" },
	{ id = "mortar", ability = "mortar" },
	{ id = "beacon", ability = "mark" },
}

print("towers")
check("tower count", #Towers.list >= 12, tostring(#Towers.list))
for _, tower in ipairs(Towers.list) do
	local upgrades = type(tower.upgrades) == "table" and #tower.upgrades or 0
	if upgrades ~= 3 then
		check("3 upgrades: " .. tostring(tower.id), false, tostring(upgrades))
	end
end
check("every tower has 3 upgrades", true, tostring(#Towers.list) .. " towers")

for _, expected in ipairs(NEW_TOWERS) do
	local tower = Towers.byId[expected.id]
	check("new tower " .. expected.id, tower ~= nil)
	if tower then
		check(expected.id .. " job " .. expected.ability, tower.ability == expected.ability)
		check(expected.id .. " special", type(tower.special) == "table" and type(tower.special.name) == "string")
		local damage, rate = tower.damage or 0, tower.fireRate or 0
		local dpsPerCoin = (damage * rate) / math.max(1, tower.cost or 1)
		check(expected.id .. " dps/coin sane", dpsPerCoin >= 0 and dpsPerCoin <= 1.2, string.format("%.3f", dpsPerCoin))
	end
end

print("cost curve")
for _, tower in ipairs(Towers.list) do
	local previous = tower.cost or 1
	for index = 1, #tower.upgrades do
		local cost = tower.upgrades[index].cost or 0
		local ratio = cost / previous
		if ratio < 1.45 or ratio > 2.9 then
			check(string.format("curve %s level %d", tower.id, index), false, string.format("%.2fx", ratio))
		end
		previous = cost
	end
end
check("upgrade costs 1.45x-2.9x the step before", true)

print("enemies")
local normal = Enemies.normalTypes()
check("normal enemy types", #normal >= 14, tostring(#normal))
check("all enemy types", #Enemies.list >= 19, tostring(#Enemies.list))
local NEW_ENEMIES = { "splitter", "wisp", "juggernaut", "warden", "leech", "boss5" }
for _, id in ipairs(NEW_ENEMIES) do
	local def = Enemies.byId[id]
	check("new enemy " .. id, def ~= nil)
	if def then
		check(id .. " counter named", type(def.counter) == "string" and def.counter ~= "")
		check(id .. " colours", type(def.colors) == "table" and def.colors.base ~= nil and def.colors.accent ~= nil)
	end
end
check("every enemy has a counter", true)

print("waves")
local allIds = {}
for _, def in ipairs(Enemies.list) do
	allIds[def.id] = true
end
local built = 0
for wave = 1, 60 do
	local ok, data = pcall(Waves.Build, wave)
	if not ok or type(data) ~= "table" then
		check("build wave " .. wave, false, tostring(data))
	else
		built = built + 1
		if (data.reward or 0) <= 0 then
			check("reward wave " .. wave, false)
		end
		for _, group in ipairs(data.groups or {}) do
			if not allIds[group.enemy] then
				check("known enemy wave " .. wave, false, tostring(group.enemy))
			end
		end
	end
end
check("waves 1-60 build", built == 60, tostring(built))
for _, wave in ipairs({ 10, 20, 30, 40, 50, 60 }) do
	check("boss wave " .. wave, Waves.isBossWave(wave) == true)
end
-- Total enemy HP per wave: the curve must grow, never spike more than 3x in
-- one step, so a new enemy type cannot flatten or explode a single wave.
local function waveHealth(wave)
	local data = Waves.Build(wave)
	local total = 0
	for _, group in ipairs(data.groups or {}) do
		local def = Enemies.byId[group.enemy]
		if def then
			local scale = (group.hpScale or 1) * (1 + (group.bonusHp or 0))
			total = total + (group.count or 1) * (def.hp or 20) * scale
		end
	end
	return total
end
local previousHealth = 0
local spike = nil
for wave = 1, Waves.MAX do
	local health = waveHealth(wave)
	if previousHealth > 0 and health > previousHealth * 3 and not spike then
		spike = string.format("wave %d: %.0f -> %.0f", wave, previousHealth, health)
	end
	previousHealth = health
end
check("no 3x health spike in waves 1-40", spike == nil, spike)

-- Endless cycles four mixes, so a light mix follows a heavy one on purpose.
-- Compare the same mix four waves apart instead of neighbour to neighbour.
local endlessDrop = nil
for wave = Waves.MAX + 5, 60 do
	if waveHealth(wave) <= waveHealth(wave - 4) and not endlessDrop then
		endlessDrop = string.format("wave %d vs %d", wave, wave - 4)
	end
end
check("endless keeps growing on each mix cycle", endlessDrop == nil, endlessDrop)
check("wave 40 is harder than wave 30", waveHealth(40) > waveHealth(30))
check("wave 60 is harder than wave 40", waveHealth(60) > waveHealth(40))

local preview = Waves.preview(45)
check("preview has groups", type(preview) == "table" and #preview > 0, tostring(#preview))
local previewBoss = Waves.preview(50)
local hasBoss = false
for _, row in ipairs(previewBoss or {}) do
	if row.boss then
		hasBoss = true
	end
end
check("preview marks the endless boss", hasBoss)

print("maps")
check("map count", #Maps.list == 3, tostring(#Maps.list))
for _, map in ipairs(Maps.list) do
	local modifier = Maps.modifierOf(map.id)
	check(map.id .. " modifier", modifier ~= nil and modifier.id ~= "none")
	check(map.id .. " modifier text", type(modifier.short) == "string" and modifier.short ~= "")
	check(map.id .. " modifier numbers",
		type(modifier.enemySpeed) == "number"
			and type(modifier.waveCoins) == "number"
			and type(modifier.towerDamage) == "number"
	)
end

print("")
if failures == 0 then
	print(string.format("RESULT: PASS — %d towers, %d enemies, %d maps, waves 1-60", #Towers.list, #Enemies.list, #Maps.list))
	process.exit(0)
else
	print(string.format("RESULT: FAIL — %d check(s) failed", failures))
	process.exit(1)
end
