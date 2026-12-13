--[[
	Effects (ModuleScript, client)
	--------------------------------------------------------------------------
	Battle juice: pooled damage numbers, pooled pixel particles, hit flashes and
	camera shake. Everything is created once and reused, so a 100-enemy wave
	does not create Instances every frame.

	Main.client.lua adds Effects.shakeOffset() to its camera CFrame, so shake
	works without fighting the camera controller.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Util = require(Shared:WaitForChild("Util"))
local Theme = require(script.Parent.UI.Theme)
local Net = require(Shared:WaitForChild("Net"))

local Effects = {}

local DAMAGE_POOL = 34
local PARTICLE_POOL = 72
local FLASH_POOL = 12
local RIPPLE_POOL = 6
local COIN_POOL = 8

local enabled = true
local soundEnabled = true
local started = false

local shakeAmount = 0

local damagePool = {}
local damageIndex = 0
local particlePool = {}
local particleIndex = 0
local flashPool = {}
local flashIndex = 0
local activeFlashes = {}
local ripplePool = {}
local rippleIndex = 0
local activeRipples = {}
local coinPool = {}
local coinIndex = 0
local effectFolder = nil

-- The coin counter's screen position. Hud sets it once; the coin pop flies
-- toward it. A safe default keeps the effect working on its own.
local coinTarget = nil

function Effects.setCoinTarget(fn)
	coinTarget = type(fn) == "function" and fn or nil
end

-- Built-in Roblox sounds only: no uploaded assets, nothing to moderate.
local SOUNDS = {
	click = { id = "rbxasset://sounds/electronicpingshort.wav", volume = 0.25 },
	hit = { id = "rbxasset://sounds/electronicpingshort.wav", volume = 0.12 },
	crit = { id = "rbxasset://sounds/snap.mp3", volume = 0.35 },
	kaching = { id = "rbxasset://sounds/electronicpingshort.wav", volume = 0.4 },
}

local function ensureFolder()
	if effectFolder and effectFolder.Parent then
		return effectFolder
	end
	effectFolder = workspace:FindFirstChild("PRTD_Effects")
	if not effectFolder then
		effectFolder = Instance.new("Folder")
		effectFolder.Name = "PRTD_Effects"
		effectFolder.Parent = workspace
	end
	return effectFolder
end

-- ------------------------------------------------------- damage number pool --
local function newDamageNumber()
	local folder = ensureFolder()
	local part = Instance.new("Part")
	part.Name = "DamageAnchor"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Transparency = 1
	part.Size = Vector3.new(0.2, 0.2, 0.2)
	part.Position = Vector3.new(0, -600, 0)
	part.Parent = folder

	local billboard = Instance.new("BillboardGui")
	billboard.Name = "Damage"
	billboard.Size = UDim2.fromOffset(120, 34)
	billboard.StudsOffset = Vector3.new(0, 3, 0)
	billboard.AlwaysOnTop = true
	billboard.Enabled = false
	billboard.MaxDistance = 400
	billboard.LightInfluence = 0
	billboard.Adornee = part

	local label = Instance.new("TextLabel")
	label.Name = "Amount"
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.Arcade
	label.TextSize = 22
	label.TextColor3 = Theme.colors.white
	label.TextStrokeTransparency = 0.4
	label.TextStrokeColor3 = Theme.colors.ink
	label.Text = ""
	label.Parent = billboard
	billboard.Parent = part

	return { part = part, billboard = billboard, label = label }
end

local function damageNumber(worldPosition, amount, crit)
	if not enabled then
		return
	end
	if #damagePool == 0 then
		for _ = 1, DAMAGE_POOL do
			table.insert(damagePool, newDamageNumber())
		end
	end
	damageIndex = damageIndex % #damagePool + 1
	local entry = damagePool[damageIndex]
	if not entry.part.Parent then
		return
	end

	local jitter = Vector3.new(
		(math.random() - 0.5) * 1.6,
		math.random() * 1.2,
		(math.random() - 0.5) * 1.6
	)
	entry.part.Position = worldPosition + jitter
	entry.label.Text = (crit and "!" or "") .. Util.formatNumber(amount)
	entry.label.TextColor3 = crit and Theme.colors.gold or Theme.colors.white
	entry.label.TextSize = crit and 26 or 20
	entry.label.TextTransparency = 0
	entry.billboard.Enabled = true
	entry.billboard.StudsOffset = Vector3.new(0, 3, 0)

	local tween = TweenService:Create(
		entry.billboard,
		TweenInfo.new(0.55, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ StudsOffset = Vector3.new(0, 7, 0) }
	)
	tween:Play()
	TweenService:Create(
		entry.label,
		TweenInfo.new(0.55, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ TextTransparency = 1 }
	):Play()
	task.delay(0.6, function()
		if entry.billboard then
			entry.billboard.Enabled = false
			entry.part.Position = Vector3.new(0, -600, 0)
		end
	end)
end

-- ---------------------------------------------------------- pixel particles --
local function newParticle()
	local folder = ensureFolder()
	local part = Instance.new("Part")
	part.Name = "Pixel"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Material = Enum.Material.Neon
	part.Size = Vector3.new(0.55, 0.55, 0.55)
	part.Transparency = 1
	part.Position = Vector3.new(0, -600, 0)
	part.Parent = folder
	return part
end

local function burst(worldPosition, color, count)
	if not enabled then
		return
	end
	if #particlePool == 0 then
		for _ = 1, PARTICLE_POOL do
			table.insert(particlePool, newParticle())
		end
	end
	count = math.min(count or 6, 10)
	local used = 0
	while used < count do
		particleIndex = particleIndex % #particlePool + 1
		local part = particlePool[particleIndex]
		if part and part.Parent then
			used = used + 1
			part.Size = Vector3.new(0.5, 0.5, 0.5)
			part.Color = color or Theme.colors.gold
			part.Transparency = 0
			part.Position = worldPosition
			local direction = Vector3.new(
				(math.random() - 0.5) * 2,
				math.random() * 1.4 + 0.4,
				(math.random() - 0.5) * 2
			).Unit
			local distance = 2 + math.random() * 3
			TweenService:Create(
				part,
				TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{
					Position = worldPosition + direction * distance,
					Transparency = 1,
					Size = Vector3.new(0.15, 0.15, 0.15),
				}
			):Play()
		end
	end
end

-- Hit flash: a pooled neon ball, driven by the one effect heartbeat below.
-- The old version made a Part per hit and a Debris timer per hit.
local function newFlash()
	local part = Instance.new("Part")
	part.Name = "HitFlash"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = Enum.Material.Neon
	part.Shape = Enum.PartType.Ball
	part.Size = Vector3.new(1, 1, 1)
	part.Transparency = 1
	part.Position = Vector3.new(0, -600, 0)
	part.Parent = ensureFolder()
	return part
end

local function hitFlash(worldPosition, color)
	if not enabled then
		return
	end
	if #flashPool == 0 then
		for _ = 1, FLASH_POOL do
			table.insert(flashPool, newFlash())
		end
	end
	flashIndex = flashIndex % #flashPool + 1
	local part = flashPool[flashIndex]
	if not part or not part.Parent then
		return
	end
	part.Color = color or Theme.colors.gold
	part.Size = Vector3.new(1, 1, 1)
	part.Transparency = 0.25
	part.CFrame = CFrame.new(worldPosition)
	table.insert(activeFlashes, { part = part, life = 0, maxLife = 0.22, size = 1 })
end

-- A flat ring that ripples out from a placement or a sell. Pooled, six at most.
local function newRipple()
	local part = Instance.new("Part")
	part.Name = "Ripple"
	part.Shape = Enum.PartType.Cylinder
	part.Size = Vector3.new(0.16, 4, 4)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = Enum.Material.Neon
	part.Transparency = 1
	part.Position = Vector3.new(0, -600, 0)
	part.Parent = ensureFolder()
	return part
end

local function ripple(worldPosition, color, size)
	if not enabled then
		return
	end
	if #ripplePool == 0 then
		for _ = 1, RIPPLE_POOL do
			table.insert(ripplePool, newRipple())
		end
	end
	rippleIndex = rippleIndex % #ripplePool + 1
	local part = ripplePool[rippleIndex]
	if not part or not part.Parent then
		return
	end
	local diameter = math.max(2, tonumber(size) or 6)
	part.Color = color or Theme.colors.gold
	part.Size = Vector3.new(0.16, diameter, diameter)
	part.Transparency = 0.2
	part.CFrame = CFrame.new(worldPosition + Vector3.new(0, 0.25, 0)) * CFrame.Angles(0, 0, math.rad(90))
	table.insert(activeRipples, { part = part, life = 0, maxLife = 0.34, size = diameter })
end

-- Placement feel: the ring ripple under a tower that lands, and a short puff
-- when one is sold.
function Effects.placeRipple(worldPosition, color)
	ripple(worldPosition, color, 7)
end

function Effects.towerPop(worldPosition, color)
	ripple(worldPosition, color, 5)
	burst(worldPosition + Vector3.new(0, 1, 0), color, 8)
end

-- ------------------------------------------------------------ death pieces --
-- A kill makes a few pooled pieces fly out and fade in under 0.3 s. A wave
-- clear can remove many enemies at once, so the burst is capped per quarter
-- second: a phone never draws hundreds of pieces.
local deathWindowStart = 0
local deathWindowCount = 0

local function deathBurst(worldPosition, color, boss)
	if not enabled then
		return
	end
	local now = os.clock()
	if now - deathWindowStart > 0.25 then
		deathWindowStart = now
		deathWindowCount = 0
	end
	deathWindowCount = deathWindowCount + 1
	if deathWindowCount > 12 then
		return
	end

	if #particlePool == 0 then
		for _ = 1, PARTICLE_POOL do
			table.insert(particlePool, newParticle())
		end
	end

	local pieces = boss and 10 or 6
	local tint = color or Theme.colors.white
	for piece = 1, pieces do
		particleIndex = particleIndex % #particlePool + 1
		local part = particlePool[particleIndex]
		if part and part.Parent then
			part.Size = Vector3.new(0.65, 0.65, 0.65)
			part.Color = tint
			part.Material = Enum.Material.Neon
			part.Transparency = 0
			part.Position = worldPosition

			local angle = (piece / pieces) * math.pi * 2 + math.random() * 0.6
			local spread = 2.2 + math.random() * 2.2
			local direction = Vector3.new(math.cos(angle) * spread, 2 + math.random() * 2, math.sin(angle) * spread)
			TweenService:Create(
				part,
				TweenInfo.new(0.26, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{
					Position = worldPosition + direction,
					Transparency = 1,
					Size = Vector3.new(0.18, 0.18, 0.18),
				}
			):Play()
		end
	end
end

-- ------------------------------------------------------- juice overlays ----
-- Everything here lives in its own ScreenGui, so the HUD layout check never
-- sees it and the HUD rects never move. Each layer is built once and reused.
local function playerGui()
	local player = Players.LocalPlayer
	if not player then
		return nil
	end
	return player:FindFirstChildOfClass("PlayerGui")
end

local function overlay(name, displayOrder)
	local parent = playerGui()
	if not parent then
		return nil
	end
	local layer = parent:FindFirstChild(name)
	if layer then
		return layer
	end
	layer = Instance.new("ScreenGui")
	layer.Name = name
	layer.IgnoreGuiInset = true
	layer.ResetOnSpawn = false
	layer.DisplayOrder = displayOrder
	layer.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	layer.Parent = parent
	return layer
end

local flashLayer, flashFrame = nil, nil

-- A red wash over the screen when the base takes a hit. One frame, reused.
function Effects.screenFlash(color)
	if not enabled then
		return
	end
	local ok = pcall(function()
		if not flashLayer or not flashLayer.Parent then
			flashLayer = overlay("PRTD_HitFlash", 200)
			if not flashLayer then
				return
			end
			flashFrame = Instance.new("Frame")
			flashFrame.Name = "Flash"
			flashFrame.Size = UDim2.fromScale(1, 1)
			flashFrame.BackgroundColor3 = Color3.fromRGB(255, 60, 60)
			flashFrame.BackgroundTransparency = 1
			flashFrame.BorderSizePixel = 0
			flashFrame.Active = false
			flashFrame.Parent = flashLayer
		end
		if not flashFrame then
			return
		end
		flashFrame.BackgroundColor3 = color or Color3.fromRGB(255, 60, 60)
		flashFrame.BackgroundTransparency = 0.55
		TweenService:Create(
			flashFrame,
			TweenInfo.new(0.26, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ BackgroundTransparency = 1 }
		):Play()
	end)
end

-- A short wave-start banner: in 0.14 s, hold 0.15 s, out 0.14 s.
local bannerLayer, bannerFrame, bannerTitle, bannerSub = nil, nil, nil, nil

function Effects.waveBanner(title, subtitle)
	if not enabled then
		return
	end
	pcall(function()
		if not bannerLayer or not bannerLayer.Parent then
			bannerLayer = overlay("PRTD_Juice", 40)
			if not bannerLayer then
				return
			end
			bannerFrame = Instance.new("Frame")
			bannerFrame.Name = "WaveBanner"
			bannerFrame.AnchorPoint = Vector2.new(0.5, 0.5)
			bannerFrame.Size = UDim2.new(0, 320, 0, 64)
			bannerFrame.Position = UDim2.fromScale(0.5, 0.34)
			bannerFrame.BackgroundColor3 = Theme.colors.ink
			bannerFrame.BackgroundTransparency = 0.1
			bannerFrame.BorderSizePixel = 0
			bannerFrame.Parent = bannerLayer
			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(0, 12)
			corner.Parent = bannerFrame
			local stroke = Instance.new("UIStroke")
			stroke.Color = Theme.colors.gold
			stroke.Thickness = 2
			stroke.Parent = bannerFrame
			bannerTitle = Instance.new("TextLabel")
			bannerTitle.Name = "Title"
			bannerTitle.BackgroundTransparency = 1
			bannerTitle.Size = UDim2.new(1, -20, 0, 28)
			bannerTitle.Position = UDim2.fromOffset(10, 6)
			bannerTitle.Font = Enum.Font.Arcade
			bannerTitle.TextSize = 22
			bannerTitle.TextScaled = true
			bannerTitle.TextColor3 = Theme.colors.gold
			bannerTitle.Parent = bannerFrame
			bannerSub = Instance.new("TextLabel")
			bannerSub.Name = "Sub"
			bannerSub.BackgroundTransparency = 1
			bannerSub.Size = UDim2.new(1, -20, 0, 20)
			bannerSub.Position = UDim2.fromOffset(10, 36)
			bannerSub.Font = Enum.Font.Arcade
			bannerSub.TextSize = 14
			bannerSub.TextScaled = true
			bannerSub.TextColor3 = Theme.colors.muted
			bannerSub.Parent = bannerFrame
		end
		if not bannerFrame then
			return
		end
		bannerTitle.Text = tostring(title or "")
		bannerSub.Text = tostring(subtitle or "")
		bannerFrame.Position = UDim2.fromScale(0.5, 0.30)
		bannerFrame.BackgroundTransparency = 1
		bannerTitle.TextTransparency = 1
		bannerSub.TextTransparency = 1
		TweenService:Create(
			bannerFrame,
			TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Position = UDim2.fromScale(0.5, 0.34), BackgroundTransparency = 0.1 }
		):Play()
		TweenService:Create(bannerTitle, TweenInfo.new(0.14), { TextTransparency = 0 }):Play()
		TweenService:Create(bannerSub, TweenInfo.new(0.14), { TextTransparency = 0 }):Play()
		task.delay(0.29, function()
			if not bannerFrame then
				return
			end
			TweenService:Create(
				bannerFrame,
				TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ Position = UDim2.fromScale(0.5, 0.38), BackgroundTransparency = 1 }
			):Play()
			TweenService:Create(bannerTitle, TweenInfo.new(0.14), { TextTransparency = 1 }):Play()
			TweenService:Create(bannerSub, TweenInfo.new(0.14), { TextTransparency = 1 }):Play()
		end)
	end)
end

-- A coin pop: a gold token flies from the kill to the coin counter. Pooled
-- labels in their own ScreenGui; at most eight are in the air at once.
local coinLayer = nil

local function buildCoin()
	local parent = overlay("PRTD_CoinPop", 150)
	if not parent then
		return nil
	end
	coinLayer = parent
	local label = Instance.new("TextLabel")
	label.Name = "Coin"
	label.AnchorPoint = Vector2.new(0.5, 0.5)
	label.Size = UDim2.fromOffset(48, 22)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.Arcade
	label.TextSize = 16
	label.TextColor3 = Theme.colors.gold
	label.TextStrokeTransparency = 0.3
	label.TextStrokeColor3 = Theme.colors.ink
	label.Text = ""
	label.Visible = false
	label.Parent = parent
	return label
end

function Effects.coinPop(worldPosition, amount)
	if not enabled then
		return
	end
	local value = tonumber(amount) or 0
	if value <= 0 then
		return
	end
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	local screen, onScreen = camera:WorldToViewportPoint(worldPosition)
	if not onScreen then
		return
	end
	if #coinPool == 0 then
		for _ = 1, COIN_POOL do
			local label = buildCoin()
			if label then
				table.insert(coinPool, label)
			end
		end
	end
	if #coinPool == 0 then
		return
	end
	coinIndex = coinIndex % #coinPool + 1
	local label = coinPool[coinIndex]
	if not label or not label.Parent then
		return
	end
	label.Text = "+" .. Util.formatNumber(value)
	label.Position = UDim2.fromOffset(screen.X, screen.Y)
	label.TextTransparency = 0
	label.Visible = true
	local target = Vector2.new(90, 34)
	if coinTarget then
		local ok, point = pcall(coinTarget)
		if ok and typeof(point) == "Vector2" then
			target = point
		end
	end
	TweenService:Create(
		label,
		TweenInfo.new(0.42, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ Position = UDim2.fromOffset(target.X, target.Y), TextTransparency = 0.15 }
	):Play()
	task.delay(0.44, function()
		if label and label.Parent then
			label.Visible = false
		end
	end)
end

-- -------------------------------------------------------------- camera shake --
-- Adds a temporary random offset. Main.client.lua applies it while it owns the
-- Scriptable camera, so the shake never fights the camera controller.
function Effects.shake(power)
	if not enabled then
		return
	end
	shakeAmount = math.min(3.5, shakeAmount + (tonumber(power) or 0.4))
end

function Effects.shakeOffset()
	if shakeAmount <= 0.001 then
		return Vector3.zero
	end
	local magnitude = shakeAmount
	return Vector3.new(
		(math.random() - 0.5) * magnitude,
		(math.random() - 0.5) * magnitude,
		(math.random() - 0.5) * magnitude
	)
end

-- -------------------------------------------------------------------- sounds --
function Effects.play(name)
	if not soundEnabled then
		return
	end
	local info = SOUNDS[name]
	if not info then
		return
	end
	local sound = Instance.new("Sound")
	sound.SoundId = info.id
	sound.Volume = info.volume
	sound.RollOffMode = Enum.RollOffMode.Inverse
	sound.Parent = SoundService
	sound:Play()
	Debris:AddItem(sound, 2.5)
end

function Effects.setSoundEnabled(value)
	soundEnabled = value ~= false
end

function Effects.setEnabled(value)
	enabled = value ~= false
	if not enabled then
		shakeAmount = 0
		for _, entry in ipairs(damagePool) do
			if entry.billboard then
				entry.billboard.Enabled = false
			end
		end
	end
end

function Effects.isEnabled()
	return enabled
end

-- --------------------------------------------------------------------- start --
function Effects.start()
	if started then
		return
	end
	started = true
	ensureFolder()

	-- One heartbeat for the whole effect layer: shake decay, hit flashes and
	-- ring ripples. No Instance is created here, ever.
	RunService.Heartbeat:Connect(function(delta)
		if shakeAmount > 0 then
			shakeAmount = math.max(0, shakeAmount - delta * 9)
		end
		for index = #activeFlashes, 1, -1 do
			local flash = activeFlashes[index]
			flash.life = flash.life + delta
			local alpha = flash.life / flash.maxLife
			flash.part.Size = Vector3.new(1 + alpha * 2.6, 1 + alpha * 2.6, 1 + alpha * 2.6)
			flash.part.Transparency = 0.25 + alpha * 0.75
			if alpha >= 1 then
				flash.part.Transparency = 1
				flash.part.Position = Vector3.new(0, -600, 0)
				table.remove(activeFlashes, index)
			end
		end
		for index = #activeRipples, 1, -1 do
			local ripple = activeRipples[index]
			ripple.life = ripple.life + delta
			local alpha = ripple.life / ripple.maxLife
			local diameter = ripple.size * (1 + alpha * 1.6)
			ripple.part.Size = Vector3.new(0.16, diameter, diameter)
			ripple.part.Transparency = 0.2 + alpha * 0.8
			if alpha >= 1 then
				ripple.part.Transparency = 1
				ripple.part.Position = Vector3.new(0, -600, 0)
				table.remove(activeRipples, index)
			end
		end
	end)

	-- Damage numbers come from the server, which owns every hit.
	local ok, damageRemote = pcall(function()
		return Net.event(Config.Remotes.Damage)
	end)
	if ok and damageRemote then
		damageRemote.OnClientEvent:Connect(function(payload)
			if type(payload) ~= "table" then
				return
			end
			local position = payload.pos
			if typeof(position) ~= "Vector3" then
				return
			end
			damageNumber(position, payload.amount or 0, payload.crit == true)
			-- Impact reads even when the number is small: a quick flash at the hit.
			hitFlash(position, payload.crit and Theme.colors.gold or Theme.colors.white)
			if payload.crit then
				burst(position, Theme.colors.gold, 4)
			end
		end)
	end

	local shakeOk, shakeRemote = pcall(function()
		return Net.event(Config.Remotes.Shake)
	end)
	if shakeOk and shakeRemote then
		shakeRemote.OnClientEvent:Connect(function(power)
			Effects.shake(power)
		end)
	end

	-- Deaths arrive on the wave event channel the server already owns, so no
	-- remote was added.
	local waveOk, waveRemote = pcall(function()
		return Net.event(Config.Remotes.WaveEvent)
	end)
	if waveOk and waveRemote then
		waveRemote.OnClientEvent:Connect(function(payload)
			if type(payload) ~= "table" or payload.kind ~= "death" then
				return
			end
			local position = payload.pos
			if typeof(position) ~= "Vector3" then
				return
			end
			local color = typeof(payload.color) == "Color3" and payload.color or nil
			deathBurst(position + Vector3.new(0, 1, 0), color, payload.boss == true)
			-- A kill that pays sends coins to the counter.
			Effects.coinPop(position + Vector3.new(0, 1.4, 0), payload.coins)
		end)
	end
end

-- Exposed for other client modules that want the same look.
Effects.damageNumber = damageNumber
Effects.burst = burst
Effects.hitFlash = hitFlash
Effects.deathBurst = deathBurst
Effects.ripple = ripple

return Effects
