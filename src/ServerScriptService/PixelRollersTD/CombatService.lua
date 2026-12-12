--[[
	CombatService (ModuleScript, server)
	--------------------------------------------------------------------------
	Owns every tower in every match: targeting, firing, the 20 abilities,
	projectiles, passive auras and the small visuals that belong to a tower
	(range ring, name plate, beam flash).

	PlacementService builds the tower Model and calls `register`. This module
	then drives it. All damage goes through `WaveService.hurt`, so armor,
	shields, true damage and death rewards are handled in exactly one place.

	Pooling: projectile bolts, beam flashes, range rings and minion cubes come
	from PoolService. No steady-state Instance.new at all - only tower register
	(once per placement) and upgrade text updates create anything.

	Public API
		CombatService.register(record)
		CombatService.unregister(uid, keepModel)
		CombatService.clear(player)
		CombatService.towers                       -- [uid] = record
		CombatService.getTower(uid)
		CombatService.towersOf(player) -> array
		CombatService.setTargeting(player, uid, mode) -> boolean
		CombatService.upgrade(player, uid) -> boolean, string?
		CombatService.sell(player, uid) -> boolean, refund
		CombatService.select(player, uid)          -- shows one range ring
		CombatService.matchStats(player)           -- reserved for the tower panel
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.PixelRollersTD.Config)
local Util = require(ReplicatedStorage.PixelRollersTD.Util)
local Towers = require(ReplicatedStorage.PixelRollersTD.Towers)
local Rarities = require(ReplicatedStorage.PixelRollersTD.Rarities)
local PoolService = require(script.Parent.PoolService)
local WaveService = require(script.Parent.WaveService)
-- The map modifier (Candy Rush weakens towers, the others leave them alone).
-- A missing module must never take combat down, so it is optional.
local mapsOk, Maps = pcall(function()
	return require(ReplicatedStorage.PixelRollersTD:WaitForChild("Maps", 10))
end)
if not mapsOk then
	Maps = nil
end

local CombatService = {}

-- ------------------------------------------------------------------ state ---
CombatService.towers = {}          -- [uid] = tower record
local towersByPlayer = {}          -- [Player] = array of records
local selectedUid = {}             -- [Player] = uid with a visible range ring
local projectiles = {}             -- active projectile records
local beams = {}                   -- active beam flash records
local stunUntil = {}               -- [Player] = os.clock() deadline
local stunZones = {}               -- [Player] = { { untilAt, position, radius } }
local playerEnemyCache = {}        -- [Player] = array (reused every frame)

local NOW = 0
-- Support towers never fire: they run a passive tick and buff other towers.
local SUPPORT_ABILITIES = {
	buff = true,
	rangeBuff = true,
	income = true,
	slowField = true,
	haste = true,
	mark = true,
}

-- Lazy EconomyService: keeps the module graph free of require cycles.
local cachedEconomy
local function economy()
	if cachedEconomy == nil then
		local module = script.Parent:FindFirstChild("EconomyService")
		cachedEconomy = module and require(module) or false
	end
	return cachedEconomy or nil
end

-- -------------------------------------------------------------- visuals ---
local function buildProjectilePart()
	local part = Instance.new("Part")
	part.Name = "PixelBolt"
	part.Shape = Enum.PartType.Ball
	part.Size = Vector3.new(0.55, 0.55, 0.55)
	part.Material = Enum.Material.Neon
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	return part
end

local function buildBeamPart()
	local part = Instance.new("Part")
	part.Name = "PixelBeam"
	part.Size = Vector3.new(0.22, 0.22, 1)
	part.Material = Enum.Material.Neon
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	return part
end

local function buildRingPart()
	local part = Instance.new("Part")
	part.Name = "RangeRing"
	part.Shape = Enum.PartType.Cylinder
	part.Size = Vector3.new(0.16, 10, 10)
	part.Material = Enum.Material.Neon
	part.Color = Color3.fromRGB(255, 196, 64)
	part.Transparency = 0.85
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	return part
end

local function buildMinionPart()
	local part = Instance.new("Part")
	part.Name = "Minion"
	part.Size = Vector3.new(1.5, 1.5, 1.5)
	part.Material = Enum.Material.Neon
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	return part
end

PoolService.pool("projectile", buildProjectilePart, function(part)
	part.Parent = nil
	part.Transparency = 0
end, 40)

PoolService.pool("beam", buildBeamPart, function(part)
	part.Parent = nil
	part.Transparency = 0
end, 12)

PoolService.pool("ring", buildRingPart, function(part)
	part.Parent = nil
end, 8)

PoolService.pool("minion", buildMinionPart, function(part)
	part.Parent = nil
end, 8)

local visualFolder = nil
local function visuals()
	if visualFolder and visualFolder.Parent then
		return visualFolder
	end
	visualFolder = Instance.new("Folder")
	visualFolder.Name = "PixelRollersTD_CombatFx"
	visualFolder.Parent = workspace
	return visualFolder
end

-- --------------------------------------------------------- stats helpers ---
-- The single stat formula. `Towers.stats` is the shared source of truth used by
-- PlacementService too, so a tower's panel numbers always match the server.
-- The local fallback exists only in case the data module is replaced.
local function statsFor(tower)
	if type(Towers.stats) == "function" then
		local stats = Towers.stats(tower.base, tower.stars, tower.shiny, math.max(0, (tower.level or 1) - 1))
		return stats.damage, stats.range, stats.fireRate
	end
	local base = tower.base
	local level = tower.level or 1
	local damage = base.damage or 1
	local range = base.range or 10
	local fireRate = base.fireRate or 1
	if level > 1 then
		local upgrade = base.upgrades and base.upgrades[level - 1]
		if upgrade then
			damage = upgrade.damage or damage
			range = upgrade.range or range
			fireRate = upgrade.fireRate or fireRate
		end
	end
	local starBonus = 1 + Config.Economy.StarStatBonus * (tower.stars or 0)
	if tower.shiny then
		starBonus = starBonus + Config.Economy.ShinyStatBonus
	end
	return damage * starBonus, range * (1 + Config.Economy.StarStatBonus * 0.25 * (tower.stars or 0)), fireRate
end

-- Declared before applyStats so the stat pass can call them.
local maxLevel, mergedParams

local function applyStats(tower)
	local damage, range, fireRate = statsFor(tower)
	local special = tower.base.special
	local damageMult, rateMult, rangeBonus = 1, 1, 0
	if (tower.level or 1) >= maxLevel() then
		if type(special) == "table" then
			damageMult = tonumber(special.damageMult) or 1
			rateMult = tonumber(special.rateMult) or 1
			rangeBonus = tonumber(special.rangeBonus) or 0
		else
			-- Default max-level special: Overcharge, +15% damage.
			damageMult = 1.15
		end
	end
	tower.activeParams = mergedParams(tower)
	tower.damage = damage * damageMult
	tower.baseRange = range + rangeBonus
	tower.range = (range + rangeBonus) * (tower.buffRange or 1)
	tower.baseFireRate = fireRate * rateMult
	tower.fireRate = tower.baseFireRate * (tower.buffRate or 1)
	tower.maxed = (tower.level or 1) >= maxLevel()
end

CombatService.statsFor = statsFor

-- Level 4 (base + all three upgrades) is the max level. Only that level runs
-- the tower's named special.
function maxLevel()
	return (Config.Gameplay and Config.Gameplay.UpgradeLevels or 3) + 1
end

-- Ability params for the current level: base params, with the special's
-- overrides merged in at max level. Cached on the tower by applyStats.
function mergedParams(tower)
	local base = tower.base.params or {}
	if (tower.level or 1) < maxLevel() then
		return base
	end
	local special = tower.base.special
	if type(special) ~= "table" or type(special.params) ~= "table" then
		return base
	end
	local merged = {}
	for key, value in pairs(base) do
		merged[key] = value
	end
	for key, value in pairs(special.params) do
		merged[key] = value
	end
	return merged
end

local function ageOf(tower)
	return tower.activeParams or (tower.base.params and tower.base.params) or {}
end

-- Tower damage multiplier from the current map modifier (1 when there is none).
local function mapDamageMultiplier(player)
	if not Maps or type(Maps.modifierOf) ~= "function" then
		return 1
	end
	local ok, match = pcall(WaveService.matchOf, player)
	local mapId = ok and match and match.mapId or nil
	if not mapId then
		return 1
	end
	local okModifier, modifier = pcall(Maps.modifierOf, mapId)
	if not okModifier or type(modifier) ~= "table" then
		return 1
	end
	return tonumber(modifier.towerDamage) or 1
end

local function isAlive(tower)
	return CombatService.towers[tower.uid] == tower
end

local function ensurePlayerArray(player)
	local array = towersByPlayer[player]
	if not array then
		array = {}
		towersByPlayer[player] = array
	end
	return array
end

local function removeFromPlayerArray(tower)
	local array = towersByPlayer[tower.owner]
	if not array then
		return
	end
	for index = #array, 1, -1 do
		if array[index] == tower then
			table.remove(array, index)
		end
	end
end

-- ---------------------------------------------------------- name plates ---
local function updatePlate(tower)
	local plate = tower.plate
	if not plate then
		return
	end
	local stars = string.rep("*", math.min(5, tower.stars or 0))
	local label = plate:FindFirstChild("Text")
	if label then
		label.Text = string.format("%s  Lv%d %s", tower.base.name or tower.towerId, tower.level or 1, stars)
	end
	local sub = plate:FindFirstChild("Sub")
	if sub then
		sub.Text = string.format("%s  %s", tower.base.rarity or "Common", tower.targeting or "First")
	end
end

local function createPlate(tower)
	local anchor = tower.model and tower.model.PrimaryPart
	if not anchor then
		return
	end
	local gui = Instance.new("BillboardGui")
	gui.Name = "Plate"
	gui.Size = UDim2.fromOffset(150, 34)
	gui.StudsOffset = Vector3.new(0, 3.4, 0)
	gui.AlwaysOnTop = false
	gui.MaxDistance = 120
	gui.LightInfluence = 0

	local text = Instance.new("TextLabel")
	text.Name = "Text"
	text.Size = UDim2.new(1, 0, 0.6, 0)
	text.BackgroundTransparency = 1
	text.Font = Enum.Font.Arcade
	text.TextScaled = true
	text.TextColor3 = Color3.fromRGB(255, 236, 190)
	text.Text = tower.base.name or "Tower"
	text.Parent = gui

	local sub = Instance.new("TextLabel")
	sub.Name = "Sub"
	sub.Size = UDim2.new(1, 0, 0.4, 0)
	sub.Position = UDim2.new(0, 0, 0.6, 0)
	sub.BackgroundTransparency = 1
	sub.Font = Enum.Font.Arcade
	sub.TextScaled = true
	sub.TextColor3 = Rarities.get(tower.base.rarity).color
	sub.Text = tower.base.rarity or "Common"
	sub.Parent = gui

	gui.Adornee = anchor
	gui.Parent = anchor
	tower.plate = gui
	updatePlate(tower)
end

-- ----------------------------------------------------------- range rings ---
local function refreshRing(tower, visible)
	if not tower.ring then
		local ring = PoolService.acquire("ring")
		if not ring then
			return
		end
		ring.Color = (tower.base.colors and tower.base.colors.accent) or Color3.fromRGB(255, 196, 64)
		tower.ring = ring
	end
	local ring = tower.ring
	local diameter = math.max(2, (tower.range or 10) * 2)
	ring.Size = Vector3.new(0.16, diameter, diameter)
	ring.CFrame = CFrame.new(tower.position + Vector3.new(0, 0.3, 0)) * CFrame.Angles(0, 0, math.rad(90))
	ring.Transparency = visible and 0.72 or 0.95
	if ring.Parent ~= visuals() then
		ring.Parent = visuals()
	end
end

-- ------------------------------------------------------------- targeting ---
-- Every tower can hit flying enemies. The flag stays in the data so a future
-- air-only restriction is a one-line change, not a rewrite.
local function inRange(tower, enemy)
	local range = (tower.range or 10) * (tower.buffRange or 1)
	return Util.distance2D(tower.position, enemy.position) <= range
end

local function pickTarget(tower, enemies)
	local mode = tower.targeting or "First"
	local ability = tower.base.ability or "none"
	local params = ageOf(tower)
	-- A mortar cannot hit its own doorstep, so near enemies are skipped.
	local minRange = (ability == "mortar") and (tonumber(params.minRange) or 0) or 0
	local best = nil
	local bestScore = nil
	for _, enemy in ipairs(enemies) do
		if enemy.alive and enemy.owner == tower.owner and inRange(tower, enemy) then
			local distance = Util.distance2D(tower.position, enemy.position)
			if distance >= minRange then
				local score
				if mode == "Last" then
					score = -enemy.distance
				elseif mode == "Strongest" then
					score = enemy.health
				elseif mode == "Closest" then
					score = -distance
				else
					score = enemy.distance
				end
				-- Anti-air towers always look up first when something flies.
				if ability == "antiair" and enemy.flying then
					score = score + 100000
				end
				if bestScore == nil or score > bestScore then
					bestScore = score
					best = enemy
				end
			end
		end
	end
	return best
end

local function enemiesAround(position, radius, owner, limit)
	local found = {}
	for _, enemy in ipairs(WaveService.enemies) do
		if enemy.alive and enemy.owner == owner and Util.distance2D(position, enemy.position) <= radius then
			found[#found + 1] = enemy
			if limit and #found >= limit then
				break
			end
		end
	end
	return found
end

-- -------------------------------------------------------------- visuals ----
local function beamFlash(from, to, color)
	local part = PoolService.acquire("beam")
	if not part then
		return
	end
	local distance = (to - from).Magnitude
	if distance < 0.1 then
		PoolService.release("beam", part)
		return
	end
	part.Color = color or Color3.fromRGB(255, 220, 120)
	part.Size = Vector3.new(0.22, 0.22, distance)
	part.CFrame = CFrame.lookAt(from, to) * CFrame.new(0, 0, -distance / 2)
	part.Transparency = 0.15
	part.Parent = visuals()
	beams[#beams + 1] = { part = part, life = 0, maxLife = 0.14 }
end

local function spawnProjectile(tower, target, damage, options)
	options = options or {}
	local part = PoolService.acquire("projectile")
	if not part then
		return
	end
	local color = (tower.base.colors and tower.base.colors.accent) or Color3.fromRGB(255, 220, 140)
	part.Color = color
	local scale = options.size or 0.55
	part.Size = Vector3.new(scale, scale, scale)
	part.CFrame = CFrame.new(tower.position + Vector3.new(0, 2, 0))
	part.Parent = visuals()
	projectiles[#projectiles + 1] = {
		part = part,
		tower = tower,
		target = target,
		damage = damage,
		speed = options.speed or 70,
		options = options,
		lastPosition = target.position,
	}
end

-- ------------------------------------------------------------- abilities ----
-- Applied the moment a hit lands (projectile arrival or instant ability).
local function applyHit(tower, target, damage, options)
	options = options or {}
	if not target or not target.alive then
		return
	end
	local params = ageOf(tower)
	local ability = tower.base.ability or "none"
	local crit = options.crit == true
	local armorPierce = options.armorPierce or (ability == "sniper" and (params.armorPierce or 0.5)) or nil

	-- Mark beacons: every enemy in a beacon's ring takes extra damage from
	-- every tower. Read live, so selling the beacon removes the bonus at once.
	local markMultiplier = 1
	for _, source in pairs(CombatService.towers) do
		if source ~= tower and source.owner == tower.owner and source.base.ability == "mark" then
			local markParams = ageOf(source)
			if Util.distance2D(source.position, target.position) <= (markParams.radius or 16) then
				local bonus = 1 + (markParams.bonus or 0.30)
				if bonus > markMultiplier then
					markMultiplier = bonus
				end
			end
		end
	end
	damage = damage * markMultiplier

	if ability == "execute" then
		local threshold = params.threshold or 0.15
		if target.health / target.maxHealth <= threshold and not target.isBoss then
			WaveService.hurt(target, target.health + 1, tower, { trueDamage = true, crit = crit })
			return
		end
	end

	WaveService.hurt(target, damage, tower, {
		trueDamage = options.trueDamage == true or ability == "trueDamage",
		ignoreArmor = options.ignoreArmor == true,
		armorPierce = armorPierce,
		crit = crit,
	})

	-- Ability extras that need the target to still be alive.
	local now = NOW

	if ability == "splash" then
		local radius = params.radius or 6
		local mult = params.mult or 0.5
		for _, enemy in ipairs(enemiesAround(target.position, radius, tower.owner)) do
			if enemy ~= target and enemy.alive then
				WaveService.hurt(enemy, damage * mult, tower, {})
			end
		end
	elseif ability == "slow" then
		if target.alive then
			target.effects.slowUntil = now + (params.duration or 2)
			target.effects.slowFactor = params.slowFactor or 0.55
		end
	elseif ability == "poison" then
		if target.alive then
			target.effects.poison = {
				dps = params.dps or (tower.damage * 0.35),
				expiresAt = now + (params.duration or 4),
				source = tower,
			}
		end
	elseif ability == "burn" then
		if target.alive then
			target.effects.burn = {
				dps = params.dps or (tower.damage * 0.4),
				expiresAt = now + (params.duration or 3),
				source = tower,
			}
		end
	elseif ability == "chain" then
		local count = params.chainCount or 3
		local falloff = params.falloff or 0.65
		local radius = params.chainRange or 12
		local hit = { [target] = true }
		local chainDamage = damage
		local source = target
		for _ = 1, count do
			chainDamage = chainDamage * falloff
			local nextTarget = nil
			local bestDistance = math.huge
			for _, enemy in ipairs(enemiesAround(source.position, radius, tower.owner)) do
				if enemy.alive and not hit[enemy] then
					local distance = Util.distance2D(source.position, enemy.position)
					if distance < bestDistance then
						bestDistance = distance
						nextTarget = enemy
					end
				end
			end
			if not nextTarget then
				break
			end
			hit[nextTarget] = true
			beamFlash(source.position + Vector3.new(0, 2, 0), nextTarget.position + Vector3.new(0, 2, 0), Color3.fromRGB(150, 220, 255))
			WaveService.hurt(nextTarget, chainDamage, tower, {})
			source = nextTarget
		end
	elseif ability == "stun" then
		if target.alive and math.random() <= (params.chance or 1) then
			target.effects.stunUntil = now + (params.stunTime or params.stun or 0.55)
		end
	elseif ability == "shred" then
		-- Armour shred lasts for the rest of the wave (it is re-applied on the
		-- next hit). Enemies are pooled but their armour is reset on spawn.
		target.armor = math.max(0, (target.armor or 0) - (params.amount or 2))
	elseif ability == "knockback" then
		if not target.isBoss then
			WaveService.knockback(target, (params.force or 1.5) * 4)
		end
	elseif ability == "freeze" then
		if target.alive and math.random() <= (params.chance or 1) then
			target.effects.freezeUntil = now + (params.freezeTime or params.duration or 0.8)
		end
	elseif ability == "mortar" then
		-- Shell blast around the impact point. The target already took the
		-- full hit, so neighbours take a share.
		local radius = params.radius or 8
		local mult = params.mult or 0.7
		for _, enemy in ipairs(enemiesAround(target.position, radius, tower.owner)) do
			if enemy ~= target and enemy.alive then
				WaveService.hurt(enemy, damage * mult, tower, {})
			end
		end
	elseif ability == "trueDamage" then
		-- True damage towers pierce a short line of enemies.
		local pierce = math.max(0, (params.pierce or 0) - 1)
		if pierce > 0 then
			local extra = 0
			for _, enemy in ipairs(enemiesAround(target.position, 5, tower.owner)) do
				if enemy ~= target and enemy.alive and extra < pierce then
					extra = extra + 1
					WaveService.hurt(enemy, damage * 0.75, tower, { trueDamage = true })
				end
			end
		end
	end
end

-- Passive towers (buff auras, range auras, coin generators) never target.
local function tickPassive(tower, dt)
	local params = ageOf(tower)
	local ability = tower.base.ability
	if ability == "auraDamage" then
		-- Aura towers deal their authored damage as damage per second to every
		-- enemy in the ring, paid out in small ticks.
		tower.abilityClock = (tower.abilityClock or 0) + dt
		local every = params.tick or 0.5
		if tower.abilityClock >= every then
			tower.abilityClock = tower.abilityClock - every
			local radius = params.auraRadius or params.radius or 10
			local dps = params.dps or tower.damage
			for _, enemy in ipairs(enemiesAround(tower.position, radius, tower.owner)) do
				WaveService.hurt(enemy, dps * every, tower, {})
			end
		end
	elseif ability == "slowField" then
		-- Area slow: refresh the slow on every enemy in the ring.
		tower.abilityClock = (tower.abilityClock or 0) + dt
		local every = params.tick or 0.5
		if tower.abilityClock >= every then
			tower.abilityClock = tower.abilityClock - every
			local radius = params.radius or 12
			local factor = params.slowFactor or 0.55
			local duration = params.duration or 0.9
			for _, enemy in ipairs(enemiesAround(tower.position, radius, tower.owner)) do
				if enemy.alive then
					enemy.effects.slowUntil = NOW + duration
					enemy.effects.slowFactor = math.min(enemy.effects.slowFactor or 1, factor)
				end
			end
		end
	elseif ability == "summon" then
		tower.abilityClock = (tower.abilityClock or 0) + dt
		local every = params.every or 18
		if tower.abilityClock >= every then
			tower.abilityClock = 0
			CombatService.summonMinion(tower)
		end
	end
end

-- Create a temporary firing minion next to a summoner tower.
-- Spawn the summoner's helpers. Every minion is a normal, fully functional
-- tower record with a lifetime, a smaller model and its own targeting.
function CombatService.summonMinion(tower)
	if not isAlive(tower) then
		return false
	end
	local params = ageOf(tower)
	local count = math.max(1, params.summonCount or 1)
	local lifetime = params.lifetime or 20
	local spawned = 0
	for index = 1, count do
		local part = PoolService.acquire("minion")
		if not part then
			break
		end
		local angle = (index / count) * math.pi * 2
		local position = tower.position + Vector3.new(math.cos(angle) * 4, 0, math.sin(angle) * 4)
		part.Color = (tower.base.colors and tower.base.colors.accent) or Color3.fromRGB(170, 220, 255)
		part.CFrame = CFrame.new(position + Vector3.new(0, 1.5, 0))
		part.Parent = visuals()

		-- A minion is a normal tower record, so its synthetic definition must carry
		-- the same fields Towers.stats reads (damage/range/fireRate + upgrades).
		local minionBase = {
			id = "minion",
			name = "Minion",
			rarity = tower.base.rarity,
			damage = params.summonDamage or (tower.damage * 0.55),
			range = params.summonRange or tower.range,
			fireRate = tower.fireRate,
			cost = 0,
			upgrades = {},
			ability = "none",
			params = {},
			colors = tower.base.colors,
			targeting = tower.targeting,
		}
		local record = {
			uid = tower.uid .. "_minion_" .. tostring(index) .. "_" .. tostring(math.floor(NOW * 1000)),
			owner = tower.owner,
			towerId = "minion",
			base = minionBase,
			stars = tower.stars,
			shiny = tower.shiny,
			level = 1,
			cellKey = tower.cellKey,
			position = position,
			damage = params.summonDamage or (tower.damage * 0.55),
			baseRange = params.summonRange or tower.range,
			range = params.summonRange or tower.range,
			fireRate = tower.fireRate,
			costPaid = 0,
			targeting = tower.targeting,
			cooldown = 0,
			kills = 0,
			model = part,
			isMinion = true,
			parentTower = tower,
			expiresAt = NOW + lifetime,
			poolKey = "minion",
		}
		CombatService.register(record, true)
		spawned = spawned + 1
	end
	return spawned > 0
end

-- ------------------------------------------------------------------ fire ----
local function fire(tower, enemies)
	local params = ageOf(tower)
	local ability = tower.base.ability or "none"
	local target = pickTarget(tower, enemies)
	if not target then
		return
	end

	local damage = tower.damage * (tower.buffDamage or 1) * mapDamageMultiplier(tower.owner)
	if ability == "antiair" then
		damage = damage * (target.flying and (params.airMult or 2.2) or (params.groundMult or 0.6))
	end
	if ability == "sniper" then
		damage = damage * (params.damageMult or 1)
	end
	local crit = false
	if ability == "crit" then
		if math.random() <= (params.chance or 0.2) then
			crit = true
			damage = damage * (params.mult or 2.5)
		end
	end

	tower.lastTarget = target

	if ability == "beam" then
		-- A beam that holds one target ramps up its damage, then resets when
		-- the target changes or dies.
		if tower.beamTarget == target then
			tower.beamTime = (tower.beamTime or 0) + (1 / math.max(0.1, tower.fireRate or 1))
		else
			tower.beamTarget = target
			tower.beamTime = 0
		end
		local ramp = math.min(params.rampCap or 0.6, (params.rampPerSecond or 0.06) * (tower.beamTime or 0))
		local colour = (tower.base.colors and tower.base.colors.accent) or Color3.fromRGB(140, 240, 255)
		beamFlash(tower.position + Vector3.new(0, 3, 0), target.position + Vector3.new(0, 1.6, 0), colour)
		applyHit(tower, target, damage * (1 + ramp), { crit = crit, armorPierce = params.armorPierce or 0.25 })
		return
	end

	if ability == "sniper" then
		local muzzle = tower.position + Vector3.new(0, 2.4, 0)
		beamFlash(muzzle, target.position + Vector3.new(0, 1.6, 0), Color3.fromRGB(255, 240, 150))
		applyHit(tower, target, damage, { crit = crit, armorPierce = params.armorPierce or 0.5 })
		return
	end

	if ability == "multishot" then
		-- `shots` is the total number of targets; the first one is the primary.
		local shots = math.max(1, params.shots or params.extra or 3)
		local targets = { target }
		for _, enemy in ipairs(enemiesAround(target.position, params.spread or 14, tower.owner)) do
			if enemy ~= target and enemy.alive and #targets < shots then
				targets[#targets + 1] = enemy
			end
		end
		for _, enemy in ipairs(targets) do
			spawnProjectile(tower, enemy, damage, { crit = crit, speed = 95, size = 0.45 })
		end
		return
	end

	if ability == "auraDamage" or ability == "income" or ability == "buff" or ability == "rangeBuff" then
		return
	end

	spawnProjectile(tower, target, damage, { crit = crit })
end

-- ----------------------------------------------------------------- auras ----
-- Buff and range auras are recomputed only when the board changes.
local function recomputeAuras()
	for _, tower in pairs(CombatService.towers) do
		tower.buffDamage = 1
		tower.buffRange = 1
		tower.buffRate = 1
	end
	for _, source in pairs(CombatService.towers) do
		local ability = source.base.ability
		if ability == "buff" or ability == "rangeBuff" or ability == "haste" then
			local params = ageOf(source)
			local radius = params.radius or Config.Gameplay.BuffAuraRadius
			for _, tower in pairs(CombatService.towers) do
				if tower ~= source and tower.owner == source.owner then
					if Util.distance2D(tower.position, source.position) <= radius then
						if ability == "buff" then
							tower.buffDamage = (tower.buffDamage or 1) + (params.buffDamage or params.damageBonus or 0.15)
						elseif ability == "haste" then
							tower.buffRate = (tower.buffRate or 1) + (params.buffRate or 0.20)
						else
							tower.buffRange = (tower.buffRange or 1) + (params.buffRange or params.rangeBonus or 0.25)
						end
					end
				end
			end
		end
	end
	for _, tower in pairs(CombatService.towers) do
		tower.range = (tower.baseRange or tower.range) * (tower.buffRange or 1)
		tower.fireRate = (tower.baseFireRate or tower.fireRate) * (tower.buffRate or 1)
		if tower.ring then
			refreshRing(tower, selectedUid[tower.owner] == tower.uid)
		end
	end
end

CombatService.recomputeAuras = recomputeAuras

-- --------------------------------------------------------------- register ---
function CombatService.register(record, isMinion)
	assert(type(record) == "table" and record.uid, "tower record needs a uid")
	if CombatService.towers[record.uid] then
		return
	end
	if not isMinion then
		record.level = record.level or 1
	end
	record.cooldown = record.cooldown or 0
	record.targeting = record.targeting or (record.base.targeting or "First")
	record.kills = record.kills or 0
	applyStats(record)
	record.range = (record.baseRange or record.range) * (record.buffRange or 1)
	record.abilityClock = 0
	CombatService.towers[record.uid] = record
	local array = ensurePlayerArray(record.owner)
	array[#array + 1] = record

	if not record.isMinion then
		refreshRing(record, false)
		createPlate(record)
	end
	recomputeAuras()
end

function CombatService.unregister(uid, keepModel)
	local tower = CombatService.towers[uid]
	if not tower then
		return
	end
	CombatService.towers[uid] = nil
	removeFromPlayerArray(tower)
	if tower.plate then
		tower.plate:Destroy()
		tower.plate = nil
	end
	if tower.ring then
		PoolService.release("ring", tower.ring)
		tower.ring = nil
	end
	if tower.minion then
		local minion = tower.minion
		tower.minion = nil
		if CombatService.towers[minion.uid] then
			CombatService.unregister(minion.uid, false)
		end
	end
	if not keepModel and tower.model then
		if tower.poolKey then
			PoolService.release(tower.poolKey, tower.model)
		else
			tower.model:Destroy()
		end
		tower.model = nil
	end
	if selectedUid[tower.owner] == uid then
		selectedUid[tower.owner] = nil
	end
	recomputeAuras()
end

-- Alias kept for the module contract name used by RemoteService.
function CombatService.clearMatch(player)
	CombatService.clear(player)
end

function CombatService.clear(player)
	local array = towersByPlayer[player]
	if not array then
		return
	end
	for index = #array, 1, -1 do
		local tower = array[index]
		if tower then
			CombatService.unregister(tower.uid, false)
		end
	end
	towersByPlayer[player] = {}
	selectedUid[player] = nil
	stunUntil[player] = nil
end

function CombatService.getTower(uid)
	return CombatService.towers[uid]
end

function CombatService.towersOf(player)
	return towersByPlayer[player] or {}
end

function CombatService.setTargeting(player, uid, mode)
	local tower = CombatService.towers[uid]
	if not tower or tower.owner ~= player then
		return false
	end
	local valid = false
	for _, name in ipairs(Config.TargetingModes) do
		if name == mode then
			valid = true
			break
		end
	end
	if not valid then
		return false
	end
	tower.targeting = mode
	updatePlate(tower)
	return true
end

function CombatService.select(player, uid)
	local previous = selectedUid[player]
	if previous and CombatService.towers[previous] then
		refreshRing(CombatService.towers[previous], false)
	end
	selectedUid[player] = uid
	local tower = uid and CombatService.towers[uid]
	if tower and tower.owner == player then
		refreshRing(tower, true)
	end
end

-- --------------------------------------------------------------- upgrades ---
function CombatService.upgrade(player, uid)
	local tower = CombatService.towers[uid]
	if not tower or tower.owner ~= player then
		return false, "not yours"
	end
	if tower.isMinion then
		return false, "minion"
	end
	local maxLevel = Config.Gameplay.UpgradeLevels + 1
	if (tower.level or 1) >= maxLevel then
		return false, "maxed"
	end
	local upgrade = tower.base.upgrades and tower.base.upgrades[tower.level]
	if not upgrade then
		return false, "no upgrade"
	end
	-- Read the cost, never write to the shared tower table.
	local cost = tonumber(upgrade.cost)
	if not cost and type(Towers.upgradeCost) == "function" then
		cost = Towers.upgradeCost(tower.base, tower.level - 1)
	end
	cost = cost or 0
	local economyModule = economy()
	if not economyModule then
		return false, "economy"
	end
	if not economyModule.spendCoins(player, cost) then
		return false, "coins"
	end
	tower.level = tower.level + 1
	tower.costPaid = (tower.costPaid or 0) + cost
	applyStats(tower)
	recomputeAuras()
	updatePlate(tower)
	return true
end

function CombatService.sell(player, uid)
	local tower = CombatService.towers[uid]
	if not tower or tower.owner ~= player then
		return false, 0
	end
	if tower.isMinion then
		return false, 0
	end
	local refund = math.floor((tower.costPaid or 0) * Config.Economy.SellRefund)
	local economyModule = economy()
	if economyModule and refund > 0 then
		economyModule.addCoins(player, refund)
	end
	if tower.parentTower and CombatService.towers[tower.parentTower.uid] then
		tower.parentTower.minion = nil
	end
	CombatService.unregister(uid, false)
	return true, refund
end

function CombatService.matchStats(player)
	local array = towersByPlayer[player] or {}
	local kills = 0
	local damage = 0
	for _, tower in ipairs(array) do
		kills = kills + (tower.kills or 0)
		damage = damage + (tower.damage or 0)
	end
	return { count = #array, kills = kills, damage = damage }
end

-- ------------------------------------------------------------- main loop ----
local function matchRunning(player)
	local match = WaveService.matchOf(player)
	if not match then
		return false
	end
	return match.phase == "spawning"
end

local function updateProjectiles(dt)
	for index = #projectiles, 1, -1 do
		local projectile = projectiles[index]
		local target = projectile.target
		local finished = false
		if not target or not target.alive then
			finished = true
		else
			local destination = target.position + Vector3.new(0, 1.4, 0)
			local position = projectile.part.Position
			local delta = destination - position
			local distance = delta.Magnitude
			local step = projectile.speed * dt
			if distance <= math.max(step, 0.9) then
				applyHit(projectile.tower, target, projectile.damage, projectile.options)
				finished = true
			else
				projectile.part.CFrame = CFrame.new(position + delta.Unit * step)
			end
		end
		if finished then
			PoolService.release("projectile", projectile.part)
			table.remove(projectiles, index)
		end
	end
end

local function updateBeams(dt)
	for index = #beams, 1, -1 do
		local beam = beams[index]
		beam.life = beam.life + dt
		local alpha = beam.life / beam.maxLife
		beam.part.Transparency = 0.15 + alpha * 0.85
		if alpha >= 1 then
			PoolService.release("beam", beam.part)
			table.remove(beams, index)
		end
	end
end

-- Build a per-player enemy array once per frame instead of per tower.
local function rebuildEnemyCache()
	for player in pairs(playerEnemyCache) do
		playerEnemyCache[player] = nil
	end
	for _, enemy in ipairs(WaveService.enemies) do
		local owner = enemy.owner
		if owner then
			local array = playerEnemyCache[owner]
			if not array then
				array = {}
				playerEnemyCache[owner] = array
			end
			array[#array + 1] = enemy
		end
	end
end

RunService.Heartbeat:Connect(function(dt)
	local step = math.min(dt, 0.2)
	NOW = os.clock()
	rebuildEnemyCache()
	updateProjectiles(step)
	updateBeams(step)

	for uid, tower in pairs(CombatService.towers) do
		local owner = tower.owner
		local aliveOwner = owner and owner.Parent
		if not aliveOwner then
			CombatService.unregister(uid, false)
		else
			-- Minion lifetime.
			if tower.isMinion and NOW >= (tower.expiresAt or 0) then
				if tower.parentTower then
					tower.parentTower.minion = nil
				end
				CombatService.unregister(uid, false)
			elseif not tower.isMinion then
				local stunned = (stunUntil[owner] or 0) > NOW
				-- A jammer only disables towers inside its own ring. Older callers
				-- that pass no position keep the whole-board stun.
				local zones = stunZones[owner]
				if not stunned and zones then
					for index = #zones, 1, -1 do
						local zone = zones[index]
						if zone.untilAt <= NOW then
							table.remove(zones, index)
						elseif Util.distance2D(zone.position, tower.position) <= zone.radius then
							stunned = true
						end
					end
				end
				local running = matchRunning(owner)
				local ability = tower.base.ability
				-- 2x speed is owned by WaveService. Firing and passive ticks scale
				-- with the same multiplier the server already uses for enemies.
				local speed = 1
				if type(WaveService.speedOf) == "function" then
					speed = tonumber(WaveService.speedOf(owner)) or 1
				end
				local towerStep = step * math.max(1, speed)
				if not stunned and running then
					if SUPPORT_ABILITIES[ability] or ability == "auraDamage" then
						tickPassive(tower, towerStep)
					else
						tower.cooldown = (tower.cooldown or 0) - towerStep
						local interval = 1 / math.max(0.05, tower.fireRate or 1)
						if tower.cooldown <= 0 then
							local enemies = playerEnemyCache[owner]
							if enemies and #enemies > 0 then
								tower.cooldown = interval
								fire(tower, enemies)
							else
								tower.cooldown = 0
							end
						end
					end
				end
			end
		end
	end
end)

-- ---------------------------------------------------------- event wiring ----
WaveService.onTowersStunned.Event:Connect(function(player, seconds, position, radius)
	local duration = math.max(0, tonumber(seconds) or 0)
	if duration <= 0 then
		return
	end
	if typeof(position) == "Vector3" and tonumber(radius) then
		local zones = stunZones[player]
		if not zones then
			zones = {}
			stunZones[player] = zones
		end
		table.insert(zones, {
			untilAt = os.clock() + duration,
			position = position,
			radius = tonumber(radius),
		})
	else
		stunUntil[player] = os.clock() + duration
	end
end)

-- Income towers are paid on wave clear, which keeps the payout in one place and
-- makes the amount easy to read in the tower data (`incomePerWave`).
WaveService.onWaveCleared.Event:Connect(function(player)
	for _, tower in pairs(CombatService.towers) do
		if tower.owner == player and not tower.isMinion and tower.base.ability == "income" then
			local params = ageOf(tower)
			local economyModule = economy()
			if economyModule then
				economyModule.addCoins(player, math.floor((params.incomePerWave or 40) * (tower.level or 1)))
			end
		end
	end
end)

-- Bounty towers (Toll Booth) are paid for every kill inside their ring. The
-- kill event carries the enemy position; without one there is nothing to pay.
WaveService.onEnemyKilled.Event:Connect(function(player, _enemyId, isBoss, position)
	if not position or typeof(position) ~= "Vector3" then
		return
	end
	local economyModule = economy()
	if not economyModule then
		return
	end
	local total = 0
	for _, tower in pairs(CombatService.towers) do
		if tower.owner == player and not tower.isMinion and tower.base.ability == "bounty" then
			local params = ageOf(tower)
			local radius = params.radius or 14
			if Util.distance2D(tower.position, position) <= radius then
				local coins = params.coinsPerKill or 3
				total = total + coins * (isBoss and 5 or 1)
			end
		end
	end
	if total > 0 then
		economyModule.addCoins(player, total)
	end
end)

WaveService.onMatchEnded.Event:Connect(function(player)
	-- Towers stay on the board after a loss so the player can see the result,
	-- but nothing fires until a new match begins.
	selectedUid[player] = nil
end)

WaveService.onMatchStopped.Event:Connect(function(player)
	CombatService.clear(player)
end)

-- Clean up when a player leaves, even if the match already ended.
game:GetService("Players").PlayerRemoving:Connect(function(player)
	CombatService.clear(player)
end)

return CombatService
