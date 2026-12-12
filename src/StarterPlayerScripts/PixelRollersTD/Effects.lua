--[[
	Effects (ModuleScript, client)
	--------------------------------------------------------------------------
	Battle juice: pooled damage numbers, pooled pixel particles, hit flashes and
	camera shake. Everything is created once and reused, so a 100-enemy wave
	does not create Instances every frame.

	Main.client.lua adds Effects.shakeOffset() to its camera CFrame, so shake
	works without fighting the camera controller.
]]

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

local enabled = true
local soundEnabled = true
local started = false

local shakeAmount = 0

local damagePool = {}
local damageIndex = 0
local particlePool = {}
local particleIndex = 0
local effectFolder = nil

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

local function hitFlash(worldPosition, color)
	if not enabled then
		return
	end
	local folder = ensureFolder()
	local flash = Instance.new("Part")
	flash.Name = "Flash"
	flash.Anchored = true
	flash.CanCollide = false
	flash.CanQuery = false
	flash.CanTouch = false
	flash.Material = Enum.Material.Neon
	flash.Shape = Enum.PartType.Ball
	flash.Size = Vector3.new(1, 1, 1)
	flash.Color = color or Theme.colors.gold
	flash.Transparency = 0.25
	flash.Position = worldPosition
	flash.Parent = folder
	TweenService:Create(
		flash,
		TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = Vector3.new(4, 4, 4), Transparency = 1 }
	):Play()
	Debris:AddItem(flash, 0.35)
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

	-- Decay the shake every frame; cheap and frame-rate independent.
	RunService.Heartbeat:Connect(function(delta)
		if shakeAmount > 0 then
			shakeAmount = math.max(0, shakeAmount - delta * 9)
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
end

-- Exposed for other client modules that want the same look.
Effects.damageNumber = damageNumber
Effects.burst = burst
Effects.hitFlash = hitFlash

return Effects
