--[[
	WaveService (ModuleScript, server)
	--------------------------------------------------------------------------
	Owns the match for every player: the wave state machine, enemy records,
	enemy movement, damage application, base health and rewards.

	Design notes
	* One RunService.Heartbeat loop drives every match, every enemy and every
	  timed effect. There is no per-enemy or per-wave `while true` loop.
	* Enemies are pooled Models (see PoolService) that hold a single anchored
	  pixel body. They move with a stepped CFrame walk along the map waypoints,
	  never with Humanoids, so 120 of them stay cheap.
	* Movement is stored as distance along the path (segment index + progress),
	  not as a raw position. Slow, freeze, stun and knockback therefore scale
	  the exact same value and can never desync.
	* The server decides every outcome. CombatService calls `hurt`; the client
	  only receives cosmetic `Damage` numbers and wave events.

	Public API
		WaveService.start(player, mapInstance) -> boolean, string?
		WaveService.stop(player)
		WaveService.stateOf(player) -> table | nil
		WaveService.enemies -> array of active enemy records
		WaveService.hurt(enemy, amount, source, opts)
		WaveService.knockback(enemy, studs)
		WaveService.damageBase(enemy)
		WaveService.onWaveStarted   (BindableEvent: player, wave, isBoss)
		WaveService.onWaveCleared   (BindableEvent: player, wave, endless)
		WaveService.onMatchEnded    (BindableEvent: player, wave, victory)
		WaveService.onMatchStopped  (BindableEvent: player)
		WaveService.onTowersStunned (BindableEvent: player, seconds)
		WaveService.onEnemyKilled   (BindableEvent: player, enemyId, isBoss)
	Map contract: { mapId, waypoints = {Vector3...}, startPos?, basePos?, folder? }
]]

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.PixelRollersTD.Config)
local Util = require(ReplicatedStorage.PixelRollersTD.Util)
local Enemies = require(ReplicatedStorage.PixelRollersTD.Enemies)
local Waves = require(ReplicatedStorage.PixelRollersTD.Waves)
local Maps = require(ReplicatedStorage.PixelRollersTD.Maps)
local PoolService = require(script.Parent.PoolService)

local WaveService = {}

-- ------------------------------------------------------------- tunables ----
local BASE_HEALTH = Config.Gameplay.BaseHealth or 20
local SPAWN_MIN_GAP = 0.12          -- safety floor so data cannot spawn 1000/s
local FLY_HEIGHT = 6
local STEALTH_ALPHA = 0.55
local HEALTH_BAR_WIDTH = 54
local POISON_TICK_FLOOR = 0.25      -- seconds between effect ticks per enemy

-- --------------------------------------------------------------- events ----
WaveService.onWaveStarted = Instance.new("BindableEvent")
WaveService.onWaveCleared = Instance.new("BindableEvent")
WaveService.onMatchEnded = Instance.new("BindableEvent")
WaveService.onMatchStopped = Instance.new("BindableEvent")
WaveService.onTowersStunned = Instance.new("BindableEvent")
WaveService.onEnemyKilled = Instance.new("BindableEvent")

-- ---------------------------------------------------------------- state ----
WaveService.enemies = {}            -- flat array of every live enemy record
local matches = {}                  -- [Player] = match record
local enemyByModel = {}             -- [Model] = enemy record (for cleanup)
local damageBudget = {}             -- [Player] = { count, resetAt }
local uidCounter = 0

local enemyFolder = nil             -- single Workspace folder for all enemies

-- Lazy accessors. Requiring these at module load could create a require cycle
-- (DataService -> RemoteService -> WaveService), so they resolve on first use.
local cachedEconomy, cachedData, cachedProgress

local function economy()
	if cachedEconomy == nil then
		local module = script.Parent:FindFirstChild("EconomyService")
		cachedEconomy = module and require(module) or false
	end
	return cachedEconomy or nil
end

local function data()
	if cachedData == nil then
		local module = script.Parent:FindFirstChild("DataService")
		cachedData = module and require(module) or false
	end
	return cachedData or nil
end

local function progress()
	if cachedProgress == nil then
		local module = script.Parent:FindFirstChild("ProgressService")
		cachedProgress = module and require(module) or false
	end
	return cachedProgress or nil
end

local function remoteEvent(name)
	local folder = game:GetService("ReplicatedStorage"):FindFirstChild("Remotes")
	local remote = folder and folder:FindFirstChild(name)
	return remote
end

local function notify(player, text, kind)
	local remote = remoteEvent(Config.Remotes.Notify)
	if remote then
		remote:FireClient(player, { text = text, kind = kind or "info" })
	end
end

local function waveEvent(player, payload)
	local remote = remoteEvent(Config.Remotes.WaveEvent)
	if remote then
		remote:FireClient(player, payload)
	end
end

local function shake(player, power)
	local remote = remoteEvent(Config.Remotes.Shake)
	if remote then
		remote:FireClient(player, power)
	end
end

-- Damage numbers are cosmetic, so they are rate limited per player. Without a
-- cap a 16 tower board firing into 120 enemies floods the network.
local function sendDamage(player, position, amount, crit)
	local now = os.clock()
	local budget = damageBudget[player]
	if not budget or now >= budget.resetAt then
		budget = { count = 0, resetAt = now + 1 }
		damageBudget[player] = budget
	end
	if budget.count >= 45 then
		return
	end
	budget.count = budget.count + 1
	local remote = remoteEvent(Config.Remotes.Damage)
	if remote then
		remote:FireClient(player, { pos = position, amount = amount, crit = crit == true })
	end
end

-- Coins multiplier from the double-coins pass, VIP, or a per-player attribute
-- that MonetizationService may set. Defaults to 1, never errors.
local function coinMultiplier(player)
	local attribute = player:GetAttribute("CoinMultiplier")
	local multiplier = tonumber(attribute) or 1
	local profileModule = data()
	if profileModule then
		local profile = profileModule.get(player)
		if profile and profile.ownedPasses then
			if profile.ownedPasses.double_coins then
				multiplier = multiplier * 2
			end
			if profile.ownedPasses.vip then
				multiplier = multiplier * Config.Monetization.VipCoinBonus
			end
		end
	end
	return multiplier
end

-- ----------------------------------------------------------- enemy pools ----
local function ensureEnemyFolder()
	if enemyFolder and enemyFolder.Parent then
		return enemyFolder
	end
	enemyFolder = Instance.new("Folder")
	enemyFolder.Name = "PixelRollersTD_Enemies"
	enemyFolder.Parent = workspace
	return enemyFolder
end

-- Enemy classes are read from data that already exists (size, armor, flying,
-- stealth, ability, boss). No new gameplay fields, no balance change.
local function enemyClass(def)
	local size = def.size or Vector3.new(1.6, 1.6, 1.6)
	local id = tostring(def.id or "")
	if def.isBoss == true or def.boss == true or string.match(id, "^boss") then
		return "boss"
	end
	-- Content-pack classes first: each one needs its own silhouette.
	if def.ability == "split" then
		return "splitter"
	end
	if def.ability == "jam" then
		return "jammer"
	end
	if def.ability == "regen" then
		return "leech"
	end
	if def.flying == true then
		return (size.X <= 1.4) and "wisp" or "flyer"
	end
	if (def.armor or 0) >= 10 then
		return "juggernaut"
	end
	if def.ability == "heal" then
		return "mender"
	end
	if def.stealth == true then
		return "shade"
	end
	if (def.armor or 0) >= 2 or size.X >= 2.2 then
		return "heavy"
	end
	return "runner"
end

-- Build one readable pixel enemy: body, head, one neon accent, plus a few class
-- parts (shoulders, wings, hood, fin), the existing shield bubble, the boss
-- crown and a billboard health bar. Every part is anchored and non-collidable,
-- so this is pure presentation. Worst case is 11 parts per model: the pool
-- reuses them, nothing is created per spawn.
local function buildEnemyModel(def)
	local model = Instance.new("Model")
	model.Name = "Enemy_" .. tostring(def.id)

	local class = enemyClass(def)
	local size = def.size or Vector3.new(1.6, 1.6, 1.6)
	local baseColor = (def.colors and def.colors.base) or Color3.fromRGB(220, 80, 80)
	local accent = (def.colors and def.colors.accent) or Color3.fromRGB(255, 240, 200)
	local heavy = class == "heavy" or class == "boss" or class == "juggernaut"
	local bodyMaterial = heavy and Enum.Material.Metal or Enum.Material.Slate

	local function part(name, partSize, offset, color, material, transparency)
		local piece = Instance.new("Part")
		piece.Name = name
		piece.Size = partSize
		piece.Color = color
		piece.Material = material or bodyMaterial
		piece.Anchored = true
		piece.CanCollide = false
		piece.CanQuery = false
		piece.CanTouch = false
		-- Only the mass casts a shadow, so a pool of enemies stays cheap.
		piece.CastShadow = (name == "Body" or name == "Head")
		piece.TopSurface = Enum.SurfaceType.Smooth
		piece.BottomSurface = Enum.SurfaceType.Smooth
		piece.Transparency = transparency or 0
		piece.CFrame = CFrame.new(offset)
		piece.Parent = model
		return piece
	end

	local body = part("Body", size, Vector3.zero, baseColor, bodyMaterial)
	model.PrimaryPart = body

	-- Head sits on the body with a small overlap so it reads as one shape.
	local headSize = Vector3.new(size.X * 0.66, size.Y * 0.42, size.Z * 0.66)
	local headY = size.Y * 0.5 + headSize.Y * 0.5 - 0.15
	local head = part("Head", headSize, Vector3.new(0, headY, 0), baseColor:Lerp(Color3.new(1, 1, 1), 0.08), bodyMaterial)

	-- A dark face plate under the eye, so the head has a front and the eye
	-- glow reads as a face instead of a floating strip.
	part(
		"Face",
		Vector3.new(headSize.X * 0.84, headSize.Y * 0.68, 0.12),
		Vector3.new(0, headY, -headSize.Z * 0.5 - 0.03),
		baseColor:Lerp(Color3.new(0, 0, 0), 0.38),
		Enum.Material.Slate
	)
	-- The one coloured accent: a neon visor strip on the front of the head.
	part(
		"Eye",
		Vector3.new(headSize.X * 0.74, headSize.Y * 0.26, 0.16),
		Vector3.new(0, headY, -headSize.Z * 0.5 - 0.04),
		accent,
		Enum.Material.Neon
	)

	if class == "heavy" or class == "boss" or class == "juggernaut" then
		local shoulderSize = Vector3.new(size.X * 0.30, size.Y * 0.34, size.Z * 0.86)
		part("ShoulderL", shoulderSize, Vector3.new(-size.X * 0.55, size.Y * 0.12, 0), baseColor:Lerp(Color3.new(0, 0, 0), 0.25), Enum.Material.Metal)
		part("ShoulderR", shoulderSize, Vector3.new(size.X * 0.55, size.Y * 0.12, 0), baseColor:Lerp(Color3.new(0, 0, 0), 0.25), Enum.Material.Metal)
		-- Helmet crest: one shape piece that says "heavy" from far away.
		part(
			"Crest",
			Vector3.new(headSize.X * 0.2, headSize.Y * 0.7, headSize.Z * 0.9),
			Vector3.new(0, headY + headSize.Y * 0.42, 0.08),
			accent,
			Enum.Material.Neon
		)
	end

	if class == "juggernaut" then
		-- A full front slab, so it reads as the armoured wall it is.
		part(
			"Plate",
			Vector3.new(size.X * 0.92, size.Y * 0.6, 0.3),
			Vector3.new(0, 0, -size.Z * 0.5 - 0.12),
			baseColor:Lerp(Color3.new(1, 1, 1), 0.18),
			Enum.Material.Metal
		)
	elseif class == "splitter" then
		-- Two pods that look ready to pop off.
		local podSize = Vector3.new(size.X * 0.32, size.X * 0.32, size.X * 0.32)
		part("PodL", podSize, Vector3.new(-size.X * 0.58, 0, 0), accent, Enum.Material.Neon, 0.15)
		part("PodR", podSize, Vector3.new(size.X * 0.58, 0, 0), accent, Enum.Material.Neon, 0.15)
	elseif class == "jammer" then
		-- A tall antenna that bends light: the jamming silhouette.
		part("Antenna", Vector3.new(0.2, size.Y * 0.8, 0.2), Vector3.new(0, size.Y * 0.85, 0), accent, Enum.Material.Neon)
	elseif class == "leech" then
		-- A round belly sac, glowing with stolen health.
		local sac = part("Sac", Vector3.new(size.X * 0.7, size.X * 0.5, size.Z * 0.7), Vector3.new(0, -size.Y * 0.32, 0), accent, Enum.Material.Glass, 0.3)
		sac.Shape = Enum.PartType.Ball
	elseif class == "wisp" then
		-- Tiny glass fins instead of full wings.
		local finSize = Vector3.new(size.X * 0.5, 0.12, size.Z * 0.4)
		part("FinL", finSize, Vector3.new(-size.X * 0.7, 0.15, 0), accent, Enum.Material.Glass, 0.4)
		part("FinR", finSize, Vector3.new(size.X * 0.7, 0.15, 0), accent, Enum.Material.Glass, 0.4)
	end

	if class == "boss" then
		-- A glowing core on the chest, so a boss reads at a glance.
		part(
			"Core",
			Vector3.new(size.X * 0.34, size.X * 0.34, 0.24),
			Vector3.new(0, 0, -size.Z * 0.5 - 0.02),
			accent,
			Enum.Material.Neon
		)
	elseif class == "mender" then
		-- Hood and a soft glow orb: the healer silhouette.
		part(
			"Hood",
			Vector3.new(headSize.X * 1.18, headSize.Y * 0.6, headSize.Z * 1.18),
			Vector3.new(0, headY + headSize.Y * 0.36, 0.08),
			baseColor:Lerp(Color3.new(0, 0, 0), 0.18)
		)
		part(
			"Glow",
			Vector3.new(size.X * 0.26, size.X * 0.26, 0.22),
			Vector3.new(0, 0, -size.Z * 0.5 - 0.02),
			accent,
			Enum.Material.Neon
		)
	elseif class == "shade" then
		-- A thin cloak plate behind the body.
		part(
			"Cloak",
			Vector3.new(size.X * 0.95, size.Y * 0.92, 0.22),
			Vector3.new(0, 0, size.Z * 0.55),
			baseColor:Lerp(Color3.new(0, 0, 0), 0.1),
			Enum.Material.Slate,
			0.15
		)
	elseif class == "flyer" then
		-- Two glass wings, held out from the body.
		local wingSize = Vector3.new(size.X * 0.85, 0.18, size.Z * 0.55)
		local left = part("WingL", wingSize, Vector3.new(-size.X * 0.82, 0.2, 0.1), accent, Enum.Material.Glass, 0.35)
		local right = part("WingR", wingSize, Vector3.new(size.X * 0.82, 0.2, 0.1), accent, Enum.Material.Glass, 0.35)
		left.CFrame = left.CFrame * CFrame.Angles(0, 0, math.rad(16))
		right.CFrame = right.CFrame * CFrame.Angles(0, 0, math.rad(-16))
	else
		-- Runner: a speed fin on the back and a thin tail, so it reads at speed.
		part(
			"Fin",
			Vector3.new(0.22, size.Y * 0.5, size.Z * 0.85),
			Vector3.new(0, size.Y * 0.1, size.Z * 0.58),
			accent,
			Enum.Material.Metal,
			0.15
		)
		part(
			"Tail",
			Vector3.new(0.18, 0.18, size.Z * 0.8),
			Vector3.new(0, -size.Y * 0.1, size.Z * 0.9),
			accent,
			Enum.Material.Neon,
			0.2
		)
	end

	local shield = Instance.new("Part")
	shield.Name = "Shield"
	shield.Shape = Enum.PartType.Ball
	shield.Size = size * 1.35
	shield.Color = Color3.fromRGB(130, 210, 255)
	shield.Material = Enum.Material.ForceField
	shield.Anchored = true
	shield.CanCollide = false
	shield.CanQuery = false
	shield.CanTouch = false
	shield.Transparency = 1
	shield.CFrame = CFrame.new(0, size.Y * 0.1, 0)
	shield.Parent = model

	local gui = Instance.new("BillboardGui")
	gui.Name = "HealthBar"
	gui.Size = UDim2.fromOffset(HEALTH_BAR_WIDTH, 7)
	gui.StudsOffset = Vector3.new(0, headY + headSize.Y * 0.7 + 0.6, 0)
	gui.AlwaysOnTop = true
	gui.MaxDistance = 180
	gui.LightInfluence = 0
	gui.Adornee = body
	gui.Parent = body

	local background = Instance.new("Frame")
	background.Name = "Back"
	background.Size = UDim2.fromScale(1, 1)
	background.BackgroundColor3 = Color3.fromRGB(10, 12, 20)
	background.BorderSizePixel = 0
	background.Parent = gui

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = Color3.fromRGB(96, 226, 130)
	fill.BorderSizePixel = 0
	fill.Parent = background

	local bossCrown = Instance.new("Part")
	bossCrown.Name = "Crown"
	bossCrown.Size = Vector3.new(size.X * 0.9, 0.35, size.X * 0.35)
	bossCrown.Color = Color3.fromRGB(255, 196, 64)
	bossCrown.Material = Enum.Material.Neon
	bossCrown.Anchored = true
	bossCrown.CanCollide = false
	bossCrown.CanQuery = false
	bossCrown.CanTouch = false
	bossCrown.CFrame = CFrame.new(0, headY + headSize.Y * 0.6, 0)
	bossCrown.Transparency = 1
	bossCrown.Parent = model

	-- Stored so the spawn path can keep the head in step with the body.
	if head then
		model:SetAttribute("HeadY", headY)
	end

	return model
end

local function resetEnemyModel(model)
	model:PivotTo(CFrame.new(0, -60, 0))
	model.Parent = nil
	local body = model:FindFirstChild("Body")
	if body then
		body.Transparency = 0
	end
	local head = model:FindFirstChild("Head")
	if head then
		head.Transparency = 0
	end
	local shield = model:FindFirstChild("Shield")
	if shield then
		shield.Transparency = 1
	end
	local crown = model:FindFirstChild("Crown")
	if crown then
		crown.Transparency = 1
	end
end

local function poolFor(enemyId, def)
	local name = "enemy_" .. enemyId
	return PoolService.pool(name, function()
		return buildEnemyModel(def)
	end, resetEnemyModel, 12)
end

-- ------------------------------------------------------- path utilities ----
local function buildSegments(waypoints)
	local segments = {}
	local total = 0
	for index = 1, #waypoints - 1 do
		local a = waypoints[index]
		local b = waypoints[index + 1]
		local length = (b - a).Magnitude
		if length > 0.01 then
			segments[#segments + 1] = { a = a, b = b, length = length, startAt = total }
			total = total + length
		end
	end
	return segments, total
end

-- Distance along the path -> world position and facing.
local function samplePath(segments, distance)
	local count = #segments
	if count == 0 then
		return Vector3.new(0, 0, 0), Vector3.new(0, 0, 1)
	end
	local node = segments[1]
	for index = 1, count do
		node = segments[index]
		if distance <= node.startAt + node.length or index == count then
			local alpha = Util.clamp((distance - node.startAt) / node.length, 0, 1)
			local position = node.a:Lerp(node.b, alpha)
			return position, (node.b - node.a).Unit
		end
	end
	return node.b, (node.b - node.a).Unit
end

-- Move an enemy along its path by `delta` studs (negative = knockback).
local function advanceEnemy(enemy, delta)
	local segments = enemy.segments
	if not segments or #segments == 0 then
		return
	end
	enemy.distance = enemy.distance + delta
	local total = enemy.pathLength
	if enemy.distance >= total then
		enemy.distance = total
		enemy.atEnd = true
	elseif enemy.distance < 0 then
		enemy.distance = 0
	end
	local position, direction = samplePath(segments, enemy.distance)
	if enemy.flying then
		position = position + Vector3.new(0, FLY_HEIGHT, 0)
	end
	enemy.position = position
	enemy.direction = direction
	if enemy.model and enemy.model.PrimaryPart then
		-- Living motion only: a walk bob, a small lean, and the existing float
		-- for flying enemies. `enemy.position` (used by every rule) never moves,
		-- so this cannot change balance.
		local clock = os.clock()
		local phase = (enemy.uid or 0) * 0.7
		local bob
		if enemy.flying then
			bob = enemy.bobOffset or 0
		else
			bob = math.abs(math.sin(clock * 6 + phase)) * 0.16
		end
		local lean = math.sin(clock * 2.2 + phase) * 0.055
		enemy.model:PivotTo(
			CFrame.lookAt(position + Vector3.new(0, bob, 0), position + direction) * CFrame.Angles(lean, 0, 0)
		)
	end
end

local function modifyVisualFor(def, body, shield, crown, head)
	if body then
		body.Color = (def.colors and def.colors.base) or body.Color
		body.Transparency = def.stealth and STEALTH_ALPHA or 0
		body.Size = def.size or body.Size
	end
	if head then
		-- A stealth enemy fades as a whole shape, not just its body.
		head.Transparency = def.stealth and STEALTH_ALPHA or 0
	end
	if crown then
		crown.Transparency = def.boss and 0 or 1
	end
	if shield then
		shield.Transparency = (def.shield and def.shield > 0) and 0.72 or 1
	end
end

-- --------------------------------------------------------- enemy records ----
local function aliveCount(match)
	return match.alive
end

local function removeEnemyFromArrays(enemy)
	local match = enemy.match
	if match then
		local list = match.enemyList
		for index = #list, 1, -1 do
			if list[index] == enemy then
				table.remove(list, index)
				break
			end
		end
		match.alive = math.max(0, match.alive - 1)
	end
	for index = #WaveService.enemies, 1, -1 do
		if WaveService.enemies[index] == enemy then
			table.remove(WaveService.enemies, index)
			break
		end
	end
	if enemy.model then
		enemyByModel[enemy.model] = nil
	end
end

local function spawnEnemy(match, enemyId, opts)
	opts = opts or {}
	local def = Enemies.byId[enemyId] or Enemies.byId.runner
	if not def then
		return nil
	end
	if match.alive >= Config.Gameplay.MaxAliveEnemies then
		return nil
	end

	local pool = poolFor(def.id, def)
	local model = PoolService.acquire(pool.name)
	if not model then
		return nil
	end

	uidCounter = uidCounter + 1
	local boss = def.isBoss == true or def.boss == true or string.match(def.id, "^boss") ~= nil
	local hpScale = opts.hpScale or 1
	local speedScale = opts.speedScale or 1
	local armorBonus = opts.armorBonus or 0
	local maxHealth = math.max(1, (def.hp or 20) * hpScale)
	-- Map modifier: Neon overclocks enemy speed. Read once per spawn.
	local enemySpeed = tonumber(match.modifier and match.modifier.enemySpeed) or 1
	local enemy = {
		uid = uidCounter,
		enemyId = def.id,
		def = def,
		owner = match.player,
		match = match,
		health = maxHealth,
		maxHealth = maxHealth,
		baseSpeed = math.max(1, (def.speed or 4) * speedScale * enemySpeed),
		speed = math.max(1, (def.speed or 4) * speedScale * enemySpeed),
		armor = (def.armor or 0) + armorBonus,
		shield = def.shield or 0,
		maxShield = def.shield or 0,
		flying = def.flying == true,
		stealth = def.stealth == true,
		isBoss = boss,
		reward = def.reward or 1,
		alive = true,
		distance = opts.distance or 0,
		segments = match.segments,
		pathLength = match.pathLength,
		effects = {
			slowUntil = 0,
			slowFactor = 1,
			freezeUntil = 0,
			stunUntil = 0,
			poison = nil,
			burn = nil,
			shred = 0,
			mark = 0,
		},
		model = model,
		bossTimer = 0,
		burstActive = false,
		lastHealthRatio = 1,
	}

	-- Map modifier: the Volcano caldera sets every enemy alight on spawn.
	local burn = match.modifier and match.modifier.burn
	if type(burn) == "table" and (tonumber(burn.dps) or 0) > 0 then
		enemy.effects.burn = {
			dps = tonumber(burn.dps),
			expiresAt = os.clock() + (tonumber(burn.duration) or 3),
			source = nil,
		}
	end

	local body = model:FindFirstChild("Body")
	local head = model:FindFirstChild("Head")
	local shield = model:FindFirstChild("Shield")
	local crown = model:FindFirstChild("Crown")
	local gui = body and body:FindFirstChild("HealthBar")
	local back = gui and gui:FindFirstChild("Back")
	local fill = back and back:FindFirstChild("Fill")
	enemy.body = body
	enemy.shieldModel = shield
	enemy.healthFill = fill

	modifyVisualFor(def, body, shield, crown, head)
	if fill then
		fill.Size = UDim2.fromScale(1, 1)
		fill.BackgroundColor3 = enemy.isBoss and Color3.fromRGB(255, 130, 96) or Color3.fromRGB(96, 226, 130)
	end
	if gui then
		gui.Enabled = true
	end
	model.Parent = ensureEnemyFolder()

	table.insert(WaveService.enemies, enemy)
	table.insert(match.enemyList, enemy)
	enemyByModel[model] = enemy
	match.alive = match.alive + 1

	advanceEnemy(enemy, 0)
	return enemy
end

-- ------------------------------------------------------------- rewards ----
local function grantKillRewards(enemy)
	local player = enemy.owner
	if not player or not player.Parent then
		return 0
	end
	local match = enemy.match
	local economyModule = economy()
	if economyModule then
		local coins = Config.Economy.KillCoinBase
		if match then
			coins = coins + math.floor(match.wave / Config.Economy.KillCoinPerWaveDivisor)
		end
		if enemy.isBoss then
			coins = coins * 8
		end
		coins = math.floor(coins * coinMultiplier(player))
		if coins > 0 then
			economyModule.addCoins(player, coins)
		end
		economyModule.addXP(player, Config.Economy.XPPerKill * (enemy.isBoss and 12 or 1))
		-- The client shows a coin pop for this exact amount when the enemy dies.
		enemy.paidCoins = coins
	end
	local profileModule = data()
	if profileModule then
		local profile = profileModule.get(player)
		if profile then
			profile.totalKills = (profile.totalKills or 0) + 1
			profileModule.markDirty(player)
		end
	end
	-- Position is the fourth argument: bounty towers pay for kills in range.
	WaveService.onEnemyKilled:Fire(player, enemy.enemyId, enemy.isBoss, enemy.position)
	return enemy.paidCoins or 0
end

-- ---------------------------------------------------------------- damage ----
-- The single authoritative damage entry point. Armor, shields, true damage,
-- crit display and death handling all live here so every ability behaves the
-- same way.
function WaveService.hurt(enemy, amount, source, opts)
	if not enemy or not enemy.alive then
		return 0
	end
	opts = opts or {}
	amount = tonumber(amount) or 0
	if amount <= 0 then
		return 0
	end

	local ignoreArmor = opts.trueDamage == true or opts.ignoreArmor == true
	local armor = enemy.armor or 0
	local pierce = math.clamp(tonumber(opts.armorPierce) or 0, 0, 1)
	if not ignoreArmor and armor > 0 then
		-- Armor is soft reduction (never fully blocks a hit). Sniper towers
		-- pierce a share of it; true damage ignores it completely.
		armor = armor * (1 - pierce)
		amount = math.max(amount * (100 / (100 + armor)), amount * 0.1)
	end

	-- Shields soak damage first and are not healed by anything except a boss.
	if enemy.shield > 0 then
		local absorbed = math.min(enemy.shield, amount)
		enemy.shield = enemy.shield - absorbed
		amount = amount - absorbed
		if enemy.shield <= 0 and enemy.shieldModel then
			enemy.shieldModel.Transparency = 1
		end
	end

	if amount <= 0 then
		sendDamage(enemy.owner, enemy.position + Vector3.new(0, 2, 0), 0, false)
		return 0
	end

	enemy.health = enemy.health - amount
	local player = enemy.owner
	if player then
		sendDamage(player, enemy.position + Vector3.new(0, 2, 0), amount, opts.crit == true)
	end
	if enemy.healthFill then
		enemy.healthFill.Size = UDim2.fromScale(Util.clamp(enemy.health / enemy.maxHealth, 0, 1), 1)
	end

	-- Boss phase behaviour that reacts to damage.
	local ability = enemy.def.ability
	if enemy.isBoss and ability == "burst" and not enemy.burstActive and enemy.health <= enemy.maxHealth * 0.3 then
		enemy.burstActive = true
		enemy.baseSpeed = enemy.baseSpeed * 1.8
		enemy.body.Color = Color3.fromRGB(255, 96, 96)
		waveEvent(player, { kind = "boss_enrage", wave = enemy.match and enemy.match.wave or 0 })
		notify(player, "The boss is enraged!", "bad")
		shake(player, 3)
	end

	if enemy.health <= 0 then
		enemy.health = 0
		enemy.alive = false
		-- Splitters break into smaller enemies at the same point on the path.
		if enemy.def.ability == "split" and not enemy.isBoss and enemy.match then
			local childId = enemy.def.splitId or "swarm"
			local childCount = math.max(1, math.floor(tonumber(enemy.def.splitCount) or 2))
			local waveScale = math.max(1, (Waves.hpMultiplier(enemy.match.wave) or 1) * 0.5)
			for _ = 1, childCount do
				spawnEnemy(enemy.match, childId, {
					hpScale = waveScale,
					speedScale = 1,
					distance = enemy.distance,
				})
			end
		end
		-- Kill credit belongs to the tower that landed the blow.
		if source and type(source.kills) == "number" then
			source.kills = source.kills + 1
		end
		-- Pay first, so the one death event can carry the coins for the pop.
		local paid = grantKillRewards(enemy)
		-- One small event per kill: the client turns it into flying pieces.
		if enemy.owner then
			local colors = enemy.def and enemy.def.colors or {}
			waveEvent(enemy.owner, {
				kind = "death",
				pos = enemy.position,
				color = colors.accent or colors.base,
				boss = enemy.isBoss == true,
				coins = paid,
			})
		end
		removeEnemyFromArrays(enemy)
		if enemy.model then
			PoolService.release("enemy_" .. enemy.enemyId, enemy.model)
			enemy.model = nil
		end
		if enemy.isBoss and enemy.match then
			notify(player, "Boss defeated!", "good")
			shake(player, 4)
		end
	end
	return amount
end

function WaveService.knockback(enemy, studs)
	if not enemy or not enemy.alive then
		return
	end
	advanceEnemy(enemy, -math.abs(studs))
end

-- ------------------------------------------------------------ base damage ----
function WaveService.damageBase(enemy)
	if not enemy or not enemy.alive then
		return
	end
	local match = enemy.match
	if not match then
		return
	end
	enemy.alive = false
	removeEnemyFromArrays(enemy)
	if enemy.model then
		PoolService.release("enemy_" .. enemy.enemyId, enemy.model)
		enemy.model = nil
	end

	-- `leak` is authored per enemy: 5-8 for bosses, 1 by default.
	local damage = tonumber(enemy.def.leak) or (enemy.isBoss and 5 or 1)
	match.baseHp = math.max(0, match.baseHp - damage)
	shake(match.player, enemy.isBoss and 5 or 1.4)
	if match.player then
		notify(match.player, string.format("Base -%d HP", damage), "bad")
	end
	if match.baseHp <= 0 then
		WaveService.endMatch(match, false)
	end
end

-- ------------------------------------------------------- wave life cycle ----
local function clearEnemies(match)
	for index = #match.enemyList, 1, -1 do
		local enemy = match.enemyList[index]
		enemy.alive = false
		if enemy.model then
			PoolService.release("enemy_" .. enemy.enemyId, enemy.model)
			enemy.model = nil
		end
	end
	match.enemyList = {}
	match.alive = 0
	for index = #WaveService.enemies, 1, -1 do
		local enemy = WaveService.enemies[index]
		if not enemy.alive then
			table.remove(WaveService.enemies, index)
		end
	end
end

-- Waves.Build carries the designed reward. Config values are the fallback for
-- endless waves and for any wave table that omits a reward.
local function rewardForWave(match, waveNumber, waveData)
	local designed = waveData and tonumber(waveData.reward)
	if designed and designed > 0 then
		return designed
	end
	local economyConfig = Config.Economy
	if match.endless then
		return economyConfig.EndlessWaveRewardBase + waveNumber * economyConfig.EndlessWaveRewardPerWave
	end
	return economyConfig.WaveRewardBase + waveNumber * economyConfig.WaveRewardPerWave
end

-- Turn Waves.Build output into a flat, time-sorted spawn queue.
-- Waves.Build owns the difficulty tables. A group carries an absolute HP
-- multiplier (`hpScale`), a relative extra on top of it (`bonusHp`, e.g. 0.1
-- for +10% for the second group of a wave), a speed multiplier and a flat
-- armor bonus. The spawn queue resolves all of that once, per wave.
local function buildSpawnQueue(waveData)
	local queue = {}
	local clock = 0
	for _, group in ipairs(waveData.groups or {}) do
		local gap = math.max(SPAWN_MIN_GAP, group.gap or group.delay or 0.6)
		local startDelay = group.delay or 0.4
		local hpScale = math.max(0.05, tonumber(group.hpScale) or 1) * (1 + (tonumber(group.bonusHp) or 0))
		local speedScale = math.max(0.1, tonumber(group.speedScale) or 1)
		local armorBonus = tonumber(group.armorBonus) or 0
		for index = 1, (group.count or 1) do
			if index == 1 then
				clock = clock + startDelay
			else
				clock = clock + gap
			end
			queue[#queue + 1] = {
				enemy = group.enemy,
				time = clock,
				hpScale = hpScale,
				speedScale = speedScale,
				armorBonus = armorBonus,
			}
		end
	end
	return queue
end

-- Candy Rush pays more coins per wave. Applied on the server only.
local function waveCoinMultiplier(match)
	return tonumber(match.modifier and match.modifier.waveCoins) or 1
end

local function beginWave(match, waveNumber)
	local waveData = Waves.Build(waveNumber)
	match.wave = waveNumber
	match.waveData = waveData
	match.queue = buildSpawnQueue(waveData)
	match.queueIndex = 0
	match.spawnClock = 0
	match.phase = "spawning"
	match.timer = 0
	match.bossActive = waveData.boss == true
	match.waveReward = math.floor(
		rewardForWave(match, waveNumber, waveData) * coinMultiplier(match.player) * waveCoinMultiplier(match)
	)
	match.startedAt = os.clock()
	match.waveClock = 0

	local payload = {
		kind = match.bossActive and "boss" or "started",
		wave = waveNumber,
		endless = match.endless,
		boss = match.bossActive,
	}
	waveEvent(match.player, payload)
	WaveService.onWaveStarted:Fire(match.player, waveNumber, match.bossActive)
	if match.bossActive then
		notify(match.player, string.format("BOSS WAVE %d", waveNumber), "bad")
		shake(match.player, 3)
	else
		notify(match.player, string.format("Wave %d", waveNumber), "info")
	end
end

local function completeWave(match)
	local waveNumber = match.wave
	local reward = match.waveReward
		or math.floor(rewardForWave(match, waveNumber, match.waveData) * waveCoinMultiplier(match))
	local economyModule = economy()
	if economyModule then
		if reward > 0 then
			economyModule.addCoins(match.player, reward)
		end
		economyModule.addXP(match.player, Config.Economy.XPPerWave)
	end

	-- Personal bests: one global best, one per map and one endless best per map.
	local profileModule = data()
	if profileModule then
		local profile = profileModule.get(match.player)
		if profile then
			local changed = false
			if waveNumber > (profile.bestWave or 0) then
				profile.bestWave = waveNumber
				changed = true
			end
			local mapId = match.mapId or "neon"
			if match.endless then
				profile.endlessBests = type(profile.endlessBests) == "table" and profile.endlessBests or {}
				if waveNumber > (tonumber(profile.endlessBests[mapId]) or 0) then
					profile.endlessBests[mapId] = waveNumber
					changed = true
				end
			else
				profile.mapBests = type(profile.mapBests) == "table" and profile.mapBests or {}
				if waveNumber > (tonumber(profile.mapBests[mapId]) or 0) then
					profile.mapBests[mapId] = waveNumber
					changed = true
				end
			end
			if changed then
				profileModule.markDirty(match.player)
			end
		end
	end

	local progressModule = progress()
	if progressModule and progressModule.recordWave then
		progressModule.recordWave(match.player, waveNumber)
	end

	WaveService.onWaveCleared:Fire(match.player, waveNumber, match.endless)
	waveEvent(match.player, {
		kind = "cleared",
		wave = waveNumber,
		reward = reward,
		endless = match.endless,
	})
	notify(match.player, string.format("Wave %d cleared  +%d coins", waveNumber, reward), "good")

	if waveNumber == Config.Gameplay.MaxWave and not match.endless then
		match.endless = true
		waveEvent(match.player, { kind = "endless", wave = waveNumber })
		notify(match.player, "VICTORY! Endless mode unlocked", "good")
		WaveService.onMatchEnded:Fire(match.player, waveNumber, true)
	end

	match.phase = "intermission"
	-- Auto-start means the next countdown is short, not that the player skipped
	-- the ability to build: they can still press START to go at once.
	match.timer = match.autoNext and Config.Gameplay.AutoNextDelay or Config.Gameplay.IntermissionSeconds
	match.bossActive = false
end

function WaveService.endMatch(match, victory)
	if not match or match.phase == "ended" then
		return
	end
	match.phase = "ended"
	clearEnemies(match)
	local waveNumber = match.wave
	WaveService.onMatchEnded:Fire(match.player, waveNumber, victory)
	waveEvent(match.player, {
		kind = victory and "victory" or "lost",
		wave = waveNumber,
		best = (data() and data().get(match.player) and data().get(match.player).bestWave) or waveNumber,
	})
	if not victory then
		notify(match.player, string.format("Base destroyed on wave %d", waveNumber), "bad")
		shake(match.player, 6)
	end
end

-- --------------------------------------------------------------- boss AI ----
local function updateBoss(match, enemy, dt)
	local def = enemy.def
	local ability = def.ability
	if ability == "summon" then
		enemy.bossTimer = enemy.bossTimer + dt
		if enemy.bossTimer >= 6 then
			enemy.bossTimer = 0
			local count = 3
			for _ = 1, count do
				local minion = spawnEnemy(match, "swarm", {
					hpScale = 1,
					speedScale = 1,
					distance = enemy.distance,
				})
				if minion then
					minion.distance = enemy.distance
					advanceEnemy(minion, 0)
				end
			end
		end
	elseif ability == "stunTowers" then
		enemy.bossTimer = enemy.bossTimer + dt
		if enemy.bossTimer >= 6 then
			enemy.bossTimer = 0
			WaveService.onTowersStunned:Fire(match.player, 3)
			notify(match.player, "The boss disabled your towers!", "bad")
		end
	elseif ability == "heal" then
		-- `heal` is authored hit points per second, shared with nearby enemies.
		local radius = 20
		local perSecond = tonumber(def.heal) or 20
		for _, other in ipairs(match.enemyList) do
			if other.alive and Util.distance2D(other.position, enemy.position) <= radius then
				other.health = math.min(other.maxHealth, other.health + perSecond * dt)
				if other.healthFill then
					other.healthFill.Size = UDim2.fromScale(Util.clamp(other.health / other.maxHealth, 0, 1), 1)
				end
			end
		end
	end
end

-- --------------------------------------------------- enemy abilities ----
-- Jam and regen are not boss-only: a normal Warden or Leech runs them too.
local function updateAbility(enemy, dt)
	local def = enemy.def
	local ability = def.ability
	if ability == "jam" then
		enemy.jamTimer = (enemy.jamTimer or 0) + dt
		local interval = tonumber(def.jamInterval) or 7
		if enemy.jamTimer >= interval then
			enemy.jamTimer = 0
			local seconds = tonumber(def.jamTime) or 2
			local radius = tonumber(def.jamRadius) or 20
			WaveService.onTowersStunned:Fire(enemy.owner, seconds, enemy.position, radius)
			notify(enemy.owner, "A Warden jammed your towers!", "bad")
		end
	elseif ability == "regen" then
		enemy.regenTimer = (enemy.regenTimer or 0) + dt
		if enemy.regenTimer >= 1 then
			enemy.regenTimer = 0
			local amount = math.max(1, tonumber(def.heal) or 8)
			enemy.health = math.min(enemy.maxHealth, enemy.health + amount)
			if enemy.healthFill then
				enemy.healthFill.Size = UDim2.fromScale(Util.clamp(enemy.health / enemy.maxHealth, 0, 1), 1)
			end
			local radius = 16
			for _, other in ipairs(enemy.match.enemyList) do
				if other ~= enemy and other.alive and Util.distance2D(other.position, enemy.position) <= radius then
					other.health = math.min(other.maxHealth, other.health + amount)
					if other.healthFill then
						other.healthFill.Size = UDim2.fromScale(Util.clamp(other.health / other.maxHealth, 0, 1), 1)
					end
				end
			end
		end
	end
end

-- ----------------------------------------------------------- match loop ----
local function updateMatch(match, dt)
	local now = os.clock()
	local phase = match.phase

	if phase == "countdown" then
		match.timer = match.timer - dt
		if match.timer <= 0 then
			beginWave(match, 1)
		end
		return
	elseif phase == "intermission" then
		match.timer = match.timer - dt
		if match.timer <= 0 then
			beginWave(match, match.wave + 1)
		end
		return
	elseif phase == "spawning" then
		match.spawnClock = match.spawnClock + dt
		local queue = match.queue
		while match.queueIndex < #queue do
			local entry = queue[match.queueIndex + 1]
			if entry.time > match.spawnClock then
				break
			end
			if match.alive >= Config.Gameplay.MaxAliveEnemies then
				-- Hold the queue; it resumes as soon as enemies die.
				break
			end
			match.queueIndex = match.queueIndex + 1
			spawnEnemy(match, entry.enemy, {
				hpScale = entry.hpScale,
				speedScale = entry.speedScale,
				armorBonus = entry.armorBonus,
			})
		end
		local remaining = #queue - match.queueIndex
		if remaining <= 0 and match.alive <= 0 then
			completeWave(match)
			return
		end
	elseif phase == "ended" then
		return
	end
end

-- Effects (slow, freeze, stun, poison, burn) tick per enemy but from the same
-- single heartbeat loop. Poison/burn are applied at most every 0.25 s so a
-- long DoT does not turn into hundreds of damage events per second.
local function updateEnemy(enemy, dt, now)
	if not enemy.alive then
		return
	end
	local effects = enemy.effects
	local function active(deadline)
		return type(deadline) == "number" and deadline > now
	end

	local slowFactor = 1
	if effects.slowUntil > now then
		slowFactor = math.clamp(effects.slowFactor or 1, 0.1, 1)
	end

	local frozen = active(effects.freezeUntil)
	local stunned = active(effects.stunUntil)
	if frozen or stunned then
		slowFactor = 0
	end

	if enemy.flying then
		enemy.bobOffset = math.sin(now * 3 + enemy.uid) * 0.35
	else
		enemy.bobOffset = 0
	end

	local speed = enemy.speed * slowFactor
	if speed > 0 then
		advanceEnemy(enemy, speed * dt)
	end

	-- DoT processing with a per-enemy accumulator.
	if effects.poison and effects.poison.expiresAt > now then
		enemy.poisonClock = (enemy.poisonClock or 0) + dt
		if enemy.poisonClock >= POISON_TICK_FLOOR then
			local ticks = enemy.poisonClock / POISON_TICK_FLOOR
			enemy.poisonClock = 0
			WaveService.hurt(enemy, effects.poison.dps * POISON_TICK_FLOOR * ticks, effects.poison.source, {
				trueDamage = true,
				poison = true,
			})
		end
	else
		enemy.poisonClock = 0
	end

	if effects.burn and effects.burn.expiresAt > now then
		enemy.burnClock = (enemy.burnClock or 0) + dt
		if enemy.burnClock >= POISON_TICK_FLOOR then
			local ticks = enemy.burnClock / POISON_TICK_FLOOR
			enemy.burnClock = 0
			WaveService.hurt(enemy, effects.burn.dps * POISON_TICK_FLOOR * ticks, effects.burn.source, {
				trueDamage = false,
				burn = true,
			})
		end
	end

	updateAbility(enemy, dt)

	if enemy.isBoss then
		updateBoss(enemy.match, enemy, dt)
	end

	-- Reach the base.
	if enemy.distance >= enemy.pathLength - 0.5 then
		WaveService.damageBase(enemy)
	end
end

-- Single heartbeat for the whole system.
RunService.Heartbeat:Connect(function(dt)
	-- Clamp dt so a server hitch cannot teleport enemies through the base.
	local step = math.min(dt, 0.2)
	local now = os.clock()

	for _, match in pairs(matches) do
		updateMatch(match, step * (match.speed or 1))
	end

	for index = #WaveService.enemies, 1, -1 do
		local enemy = WaveService.enemies[index]
		if enemy.alive then
			-- 2x speed scales movement and ability ticks for that player only.
			local match = enemy.match
			updateEnemy(enemy, step * (match and match.speed or 1), now)
		end
	end

	-- Safety net: a match whose enemies all vanished must never stall.
	for _, match in pairs(matches) do
		if match.phase == "spawning" and match.alive <= 0 and match.queueIndex >= #match.queue then
			completeWave(match)
		end
	end
end)

-- ---------------------------------------------------------- public entry ----
function WaveService.start(player, mapInstance)
	if not player then
		return false, "no player"
	end
	-- Compatibility shim: callers may pass the map, or rely on the board that
	-- MapService already built for this player.
	if not mapInstance then
		local mapModule = script.Parent:FindFirstChild("MapService")
		if mapModule then
			local ok, mapService = pcall(require, mapModule)
			if ok and mapService and mapService.current then
				mapInstance = mapService.current(player)
			end
		end
	end
	if not mapInstance then
		return false, "no map"
	end
	local waypoints = mapInstance.waypoints
	if type(waypoints) ~= "table" or #waypoints < 2 then
		return false, "bad path"
	end

	local existing = matches[player]
	if existing then
		if existing.phase == "intermission" or existing.phase == "countdown" then
			-- "Start now" during the build phase: skip the wait.
			existing.timer = 0
			return true
		end
		if existing.phase == "spawning" then
			-- Mid-wave: queue the next wave the moment this one clears.
			existing.autoNext = true
			notify(player, "Next wave starts automatically.", "info")
			return true
		end
		if existing.phase ~= "ended" then
			return false, "match running"
		end
		WaveService.stop(player)
	end

	local segments, total = buildSegments(waypoints)
	if total <= 0 then
		return false, "bad path"
	end

	-- Map modifier: cached on the match, never read from the client.
	local okModifier, modifier = pcall(Maps.modifierOf, mapInstance.mapId)
	if not okModifier or type(modifier) ~= "table" then
		modifier = Maps.NO_MODIFIER
	end

	local match = {
		player = player,
		mapId = mapInstance.mapId,
		map = mapInstance,
		segments = segments,
		pathLength = total,
		wave = 0,
		phase = "countdown",
		timer = Config.Gameplay.FirstWaveDelay,
		alive = 0,
		enemyList = {},
		queue = {},
		queueIndex = 0,
		spawnClock = 0,
		baseHp = BASE_HEALTH,
		maxBaseHp = BASE_HEALTH,
		bossActive = false,
		endless = false,
		waveReward = 0,
		speed = 1,
		autoNext = false,
		modifier = modifier,
	}
	matches[player] = match
	waveEvent(player, {
		kind = "countdown",
		wave = 1,
		seconds = Config.Gameplay.FirstWaveDelay,
		mapId = match.mapId,
	})
	return true
end

function WaveService.stop(player)
	local match = matches[player]
	if not match then
		return
	end
	match.phase = "ended"
	clearEnemies(match)
	matches[player] = nil
	damageBudget[player] = nil
	WaveService.onMatchStopped:Fire(player)
end

function WaveService.stateOf(player)
	local match = matches[player]
	if not match then
		return nil
	end
	-- The preview is always for the next wave the player will face.
	local nextWave
	if match.phase == "ended" then
		nextWave = match.wave
	else
		nextWave = math.max(1, match.wave + 1)
	end
	local okPreview, preview = pcall(Waves.preview, nextWave)
	if not okPreview or type(preview) ~= "table" then
		preview = {}
	end
	local modifier = match.modifier or Maps.NO_MODIFIER
	return {
		mapId = match.mapId,
		wave = match.wave,
		phase = match.phase,
		running = match.phase == "spawning" or match.phase == "intermission" or match.phase == "countdown",
		started = true,
		intermission = match.phase == "intermission" or match.phase == "countdown",
		timer = match.timer,
		alive = match.alive,
		maxBaseHp = match.maxBaseHp,
		baseHp = match.baseHp,
		bossActive = match.bossActive,
		endless = match.endless,
		waveReward = match.waveReward,
		nextWave = nextWave,
		speed = match.speed or 1,
		autoNext = match.autoNext == true,
		preview = preview,
		modifier = { id = modifier.id, name = modifier.name, short = modifier.short },
	}
end

-- 2x button. Server-owned: the client only asks, the match decides.
function WaveService.setSpeed(player, speed)
	local match = matches[player]
	if not match then
		return false, "No match running."
	end
	local wanted = tonumber(speed)
	local allowed = false
	for _, value in ipairs(Config.Gameplay.SpeedOptions or { 1, 2 }) do
		if wanted == value then
			allowed = true
			break
		end
	end
	if not allowed then
		return false, "Bad speed."
	end
	match.speed = wanted
	return true, string.format("Speed %dx", wanted)
end

function WaveService.speedOf(player)
	local match = matches[player]
	return match and (match.speed or 1) or 1
end

-- Auto-start toggle: short intermission after every clear while it is on.
function WaveService.setAutoNext(player, enabled)
	local match = matches[player]
	if not match then
		return false, "No match running."
	end
	match.autoNext = enabled == true
	return true, match.autoNext and "Auto-start on." or "Auto-start off."
end

function WaveService.enemiesFor(player)
	local match = matches[player]
	return match and match.enemyList or nil
end

function WaveService.matchOf(player)
	return matches[player]
end

-- Called when a player leaves: stop the match and free every pooled model.
function WaveService.playerRemoving(player)
	WaveService.stop(player)
end

Players.PlayerRemoving:Connect(function(player)
	WaveService.playerRemoving(player)
end)

-- Clean up on server shutdown so a BindToClose save is never blocked.
game:BindToClose(function()
	for player in pairs(matches) do
		WaveService.stop(player)
	end
end)

return WaveService
