--[[
	Main (LocalScript, client)
	--------------------------------------------------------------------------
	The single entry point for the client:

	  1. builds the ScreenGui (with a phone-friendly UIScale)
	  2. wires the `State` RemoteEvent into the State store
	  3. starts every UI controller and feature panel, each inside a pcall so one
	     broken panel can never take the whole interface down
	  4. owns the tower-defense camera: a top-down orbit that looks at the
	     player's own map, with mouse / touch / gamepad controls
	  5. freezes the character (this is a tower defense, not a walk-around)

	The client never decides gameplay. It sends intent to the server and draws
	the snapshots that come back.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local Lighting = game:GetService("Lighting")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local Shared = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Net = require(Shared:WaitForChild("Net"))
local State = require(script.Parent:WaitForChild("State"))
local Theme = require(script.Parent:WaitForChild("UI"):WaitForChild("Theme"))
local Notify = require(script.Parent:WaitForChild("UI"):WaitForChild("Notify"))

local mapsOk, Maps = pcall(require, Shared:WaitForChild("Maps", 10))

-- Filled by the start-up loop below; declared here so applyScale can reach it.
local loaded = {}

-- Effects is cached once: the camera update runs every frame and must not pay
-- for a require / WaitForChild lookup at 60 fps. Declared before any listener
-- that uses it, so the first State snapshot already finds it.
local effectsModule = nil
local function getEffects()
	if effectsModule then
		return effectsModule
	end
	local ok, module = pcall(function()
		return require(script.Parent:WaitForChild("Effects", 5))
	end)
	if ok then
		effectsModule = module
	end
	return effectsModule
end

-- ------------------------------------------------------------------ screen gui --
local gui = playerGui:FindFirstChild(Theme.GUI_NAME)
if not gui then
	gui = Instance.new("ScreenGui")
	gui.Name = Theme.GUI_NAME
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = 5
	gui.Parent = playerGui
end
-- The phone-first UI lays out inside the safe area, so Roblox's own top bar
-- and the device notch must be excluded instead of overlapped.
gui.IgnoreGuiInset = false
pcall(function()
	gui.ClipToDeviceSafeArea = true
end)

-- One UIScale for the whole interface: phones get a slightly smaller scale so
-- the big buttons still fit, tablets and desktops stay at 1.
local uiScale = gui:FindFirstChildOfClass("UIScale")
if not uiScale then
	uiScale = Instance.new("UIScale")
	uiScale.Parent = gui
end
local function applyScale()
	-- The rebuilt UI is laid out for phones already. Shrinking it here would
	-- push text under 18 px, so the screen scale stays 1 and each screen
	-- handles a narrow viewport itself.
	uiScale.Scale = 1
	local hud = loaded and loaded.Hud
	if hud and type(hud.setScale) == "function" then
		pcall(hud.setScale, 1)
	end
end
applyScale()
if workspace.CurrentCamera then
	workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(applyScale)
end

-- --------------------------------------------------------------- network wiring --
local receivedState = false
Net.event(Config.Remotes.State).OnClientEvent:Connect(function(snapshot)
	if type(snapshot) == "table" then
		receivedState = true
		State.set(snapshot)
	end
end)

Net.event(Config.Remotes.Notify).OnClientEvent:Connect(function(payload)
	if type(payload) == "table" then
		Notify.show(tostring(payload.text or ""), payload.kind)
	elseif type(payload) == "string" then
		Notify.show(payload, "info")
	end
end)

-- Keep local effects in sync with the server-owned settings.
State.on(function(snapshot)
	local settings = snapshot.settings
	if type(settings) ~= "table" then
		return
	end
	local Effects = getEffects()
	if Effects then
		Effects.setEnabled(settings.effects ~= false)
		Effects.setSoundEnabled(settings.sfx ~= false)
	end
end)

-- ---------------------------------------------------------- start up modules --
-- Order follows CONTRACT.md. Every start is isolated: a failure is logged and
-- the rest of the interface still comes up.
local MODULES = {
	{ folder = "UI", name = "Hud" },
	{ folder = "UI", name = "Placement" },
	{ folder = "UI", name = "TowerPanel" },
	{ folder = "UI", name = "RollScreen" },
	{ folder = "UI", name = "Collection" },
	{ folder = "UI", name = "Loadout" },
	{ folder = "UI", name = "Shop" },
	{ folder = "UI", name = "Quests" },
	{ folder = "UI", name = "Achievements" },
	{ folder = "UI", name = "Leaderboard" },
	{ folder = "UI", name = "Daily" },
	{ folder = "UI", name = "Settings" },
	{ folder = "UI", name = "MenuSheet" },
	{ folder = "UI", name = "MapSheet" },
	{ folder = nil, name = "Effects" },
	-- Last two: the guided first join, then the path + layout self-check.
	{ folder = "UI", name = "Tutorial" },
	{ folder = nil, name = "SelfCheck" },
}

for _, entry in ipairs(MODULES) do
	local container = script.Parent
	if entry.folder then
		container = container:WaitForChild(entry.folder, 30)
	end
	if container then
		local module = container:FindFirstChild(entry.name)
		if not module then
			module = container:WaitForChild(entry.name, 15)
		end
		if module then
			local ok, err = pcall(function()
				local required = require(module)
				loaded[entry.name] = required
				if type(required) == "table" and type(required.start) == "function" then
					required.start()
				end
			end)
			if not ok then
				warn("[PixelRollersTD] failed to start " .. entry.name .. ": " .. tostring(err))
			end
		else
			warn("[PixelRollersTD] missing client module: " .. entry.name)
		end
	end
end

-- Ask for the first snapshot. Two attempts cover a slow data load without
-- hammering the server.
task.delay(0.5, function()
	pcall(function()
		Net.fire(Config.Remotes.RequestState)
	end)
end)
task.delay(4, function()
	if not receivedState then
		pcall(function()
			Net.fire(Config.Remotes.RequestState)
		end)
	end
end)

applyScale()

-- Gamepad: start focus on the first HUD button, and free it when a panel opens
-- (each panel sets its own selection object).
if loaded.Hud and loaded.Hud.defaultButton then
	GuiService.SelectedObject = loaded.Hud.defaultButton
end

-- ------------------------------------------------------------------ character --
-- The avatar stays on the lobby pad: no walking, no jumping, no camera head
-- lock fighting the TD camera.
local function freeze(character)
	local humanoid = character:WaitForChild("Humanoid", 15)
	if humanoid then
		humanoid.WalkSpeed = 0
		humanoid.JumpPower = 0
		humanoid.JumpHeight = 0
		humanoid.AutoRotate = false
	end
end
if player.Character then
	freeze(player.Character)
end
player.CharacterAdded:Connect(freeze)

-- --------------------------------------------------------------------- camera --
local camera = workspace.CurrentCamera
camera.CameraType = Enum.CameraType.Scriptable

local cam = {
	yaw = 35,
	pitch = 55,
	distance = 210,
	focus = Vector3.new(0, 0, 0),
	smoothedFocus = Vector3.new(0, 0, 0),
}

local MIN_PITCH, MAX_PITCH = 24, 82
local MIN_DISTANCE, MAX_DISTANCE = 90, 360
local rotateDrag = false
local lastMouse = Vector2.zero
local touches = {}
local pinchSpread = 0
local pinchCenter = nil
local cachedFocus = nil
local focusScanAt = 0

-- Finds where the player's own map is. The server marks it with a part that has
-- the MapOwner attribute (or a folder with OwnerUserId). If nothing is marked,
-- the local character is the best guess, then the world origin.
local function findFocus()
	local now = os.clock()
	if now - focusScanAt < 1 then
		if cachedFocus then
			return cachedFocus
		end
	else
		focusScanAt = now
		cachedFocus = nil
		for _, object in ipairs(workspace:GetChildren()) do
			if object:IsA("BasePart") and object:GetAttribute("MapOwner") == player.UserId then
				cachedFocus = object.Position
				break
			end
			if not cachedFocus and object:IsA("Folder") and object:GetAttribute("OwnerUserId") == player.UserId then
				local base = object:FindFirstChild("Base", true) or object:FindFirstChild("Core", true)
				if base and base:IsA("BasePart") then
					cachedFocus = base.Position
				end
			end
		end
		if cachedFocus then
			return cachedFocus
		end
	end

	local snapshot = State.get()
	local match = snapshot.match
	if match and typeof(match.mapCenter) == "Vector3" then
		return match.mapCenter
	end

	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root then
		return Vector3.new(root.Position.X, 0, root.Position.Z)
	end
	return Vector3.new(0, 0, 0)
end

local function updateCamera(delta)
	if camera.CameraType ~= Enum.CameraType.Scriptable then
		camera.CameraType = Enum.CameraType.Scriptable
	end

	-- Smoothly follow the focus point so a map change does not snap.
	local target = findFocus()
	local alpha = math.clamp(delta * 4, 0, 1)
	cam.focus = cam.focus:Lerp(target, alpha)

	-- Keyboard and gamepad continuous controls.
	if UserInputService:IsKeyDown(Enum.KeyCode.Q) then
		cam.yaw = cam.yaw - 75 * delta
	end
	if UserInputService:IsKeyDown(Enum.KeyCode.E) then
		cam.yaw = cam.yaw + 75 * delta
	end
	if UserInputService:IsKeyDown(Enum.KeyCode.R) or UserInputService:IsKeyDown(Enum.KeyCode.Equals) then
		cam.distance = math.clamp(cam.distance - 110 * delta, MIN_DISTANCE, MAX_DISTANCE)
	end
	if UserInputService:IsKeyDown(Enum.KeyCode.F) or UserInputService:IsKeyDown(Enum.KeyCode.Minus) then
		cam.distance = math.clamp(cam.distance + 110 * delta, MIN_DISTANCE, MAX_DISTANCE)
	end

	-- Gamepad sticks: left stick orbits, right stick zooms.
	local gamepad = UserInputService:GetGamepadState(Enum.UserInputType.Gamepad1)
	for _, state in ipairs(gamepad) do
		if state.KeyCode == Enum.KeyCode.Thumbstick1 then
			if math.abs(state.Position.X) > 0.15 then
				cam.yaw = cam.yaw - state.Position.X * 130 * delta
			end
			if math.abs(state.Position.Y) > 0.15 then
				cam.pitch = math.clamp(cam.pitch - state.Position.Y * 70 * delta, MIN_PITCH, MAX_PITCH)
			end
		elseif state.KeyCode == Enum.KeyCode.Thumbstick2 then
			if math.abs(state.Position.Y) > 0.15 then
				cam.distance = math.clamp(cam.distance - state.Position.Y * 200 * delta, MIN_DISTANCE, MAX_DISTANCE)
			end
		end
	end

	local pitchRad = math.rad(cam.pitch)
	local yawRad = math.rad(cam.yaw)
	local offset = Vector3.new(
		math.sin(yawRad) * math.cos(pitchRad),
		math.sin(pitchRad),
		math.cos(yawRad) * math.cos(pitchRad)
	) * cam.distance

	local Effects = getEffects()
	local shake = Vector3.zero
	if Effects and type(Effects.shakeOffset) == "function" then
		shake = Effects.shakeOffset()
	end

	camera.CFrame = CFrame.lookAt(cam.focus + offset + shake, cam.focus + shake * 0.4)
end

RunService:BindToRenderStep("PRTDCamera", Enum.RenderPriority.Camera.Value + 1, updateCamera)

-- Right-mouse drag orbits (left click stays free for tower placement).
UserInputService.InputBegan:Connect(function(input, processed)
	if input.UserInputType == Enum.UserInputType.MouseButton2 then
		rotateDrag = true
		lastMouse = Vector2.new(input.Position.X, input.Position.Y)
	elseif input.UserInputType == Enum.UserInputType.Touch then
		touches[input] = Vector2.new(input.Position.X, input.Position.Y)
		if #touches == 1 then
			lastMouse = Vector2.new(input.Position.X, input.Position.Y)
		end
	end
end)

UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton2 then
		rotateDrag = false
	elseif input.UserInputType == Enum.UserInputType.Touch then
		touches[input] = nil
	end
end)

UserInputService.InputChanged:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseWheel then
		cam.distance = math.clamp(cam.distance - input.Position.Z * 22, MIN_DISTANCE, MAX_DISTANCE)
		return
	end

	if input.UserInputType == Enum.UserInputType.MouseMovement and rotateDrag then
		local current = Vector2.new(input.Position.X, input.Position.Y)
		local delta = current - lastMouse
		lastMouse = current
		cam.yaw = cam.yaw - delta.X * 0.45
		cam.pitch = math.clamp(cam.pitch + delta.Y * 0.3, MIN_PITCH, MAX_PITCH)
		return
	end

	if input.UserInputType == Enum.UserInputType.Touch then
		if touches[input] then
			touches[input] = Vector2.new(input.Position.X, input.Position.Y)
		end
		local points = {}
		for _, position in pairs(touches) do
			table.insert(points, position)
		end
		if #points >= 2 then
			-- Two fingers: pinch zooms, dragging the pair orbits.
			local first, second = points[1], points[2]
			local spread = (first - second).Magnitude
			local center = Vector2.new((first.X + second.X) * 0.5, (first.Y + second.Y) * 0.5)
			if pinchSpread > 0 then
				cam.distance = math.clamp(cam.distance - (spread - pinchSpread) * 0.55, MIN_DISTANCE, MAX_DISTANCE)
				if pinchCenter then
					cam.yaw = cam.yaw - (center.X - pinchCenter.X) * 0.3
				end
			end
			pinchSpread = spread
			pinchCenter = center
		else
			pinchSpread = 0
			pinchCenter = nil
		end
		return
	end
end)

-- --------------------------------------------------------------- lighting rig --
-- Local lighting only: each map gets its own key light, fill, fog and air
-- without touching the server or the other players. The warm key comes from
-- the low sun (ClockTime) plus the gate and core lights on the board; the cool
-- fill is the sky ambient; the rim colour is a light on the base pillars.
local lastThemeMap = nil
local function applyMapTheme()
	local snapshot = State.get()
	local match = snapshot.match
	local mapId = match and match.mapId or nil
	if mapId == lastThemeMap then
		return
	end
	lastThemeMap = mapId
	if not (mapsOk and Maps) then
		return
	end
	local mapData = nil
	if Maps.byId then
		mapData = Maps.byId[mapId]
	elseif type(Maps.list) == "table" then
		for _, entry in ipairs(Maps.list) do
			if entry.id == mapId then
				mapData = entry
			end
		end
	end
	local ok, err = pcall(function()
		local theme = mapData and mapData.theme
		local mood = theme and theme.mood
		if theme and mood then
			Lighting.Brightness = 2
			Lighting.ClockTime = mood.clock or 14.5
			Lighting.FogColor = theme.fog or theme.sky or Lighting.FogColor
			Lighting.FogStart = mood.fogStart or 220
			Lighting.FogEnd = mood.fogEnd or 900
			-- Cool fill: sky ambience. Warm key: the low sun plus the board lights.
			Lighting.Ambient = mood.ambient or Lighting.Ambient
			Lighting.OutdoorAmbient = mood.outdoorAmbient or Lighting.OutdoorAmbient
			Lighting.EnvironmentDiffuseScale = 0.5
			Lighting.EnvironmentSpecularScale = 0.6
			Lighting.ExposureCompensation = mood.exposure or 0.1
			local atmosphere = Lighting:FindFirstChildOfClass("Atmosphere")
			if atmosphere then
				atmosphere.Color = mood.atmosphereColor or atmosphere.Color
				atmosphere.Density = mood.atmosphereDensity or 0.3
				atmosphere.Haze = mood.atmosphereHaze or 1.6
				atmosphere.Glare = 0.4
			end
			-- Bloom only on the light sources: a high threshold keeps it off stone.
			local bloom = Lighting:FindFirstChildOfClass("BloomEffect")
			if bloom then
				bloom.Enabled = true
				bloom.Threshold = mood.bloomThreshold or 0.9
				bloom.Intensity = mood.bloomIntensity or 0.5
				bloom.Size = 20
			end
			local correction = Lighting:FindFirstChildOfClass("ColorCorrectionEffect")
			if correction then
				correction.Enabled = true
				correction.Saturation = mood.saturation or 1.1
				correction.Contrast = mood.contrast or 1.06
				correction.TintColor = Color3.fromRGB(255, 248, 240)
			end
		else
			Lighting.FogEnd = 4000
			Lighting.FogStart = 600
			Lighting.OutdoorAmbient = Color3.fromRGB(120, 125, 140)
		end
	end)
	if not ok then
		warn("[PixelRollersTD] lighting rig failed: " .. tostring(err))
	end
end
State.on(applyMapTheme)
task.delay(2, applyMapTheme)

-- ------------------------------------------------------------------ utilities --
-- Camera presets reachable from the UI or the future tutorial.
local function setCameraPreset(distance, pitch)
	cam.distance = math.clamp(distance or cam.distance, MIN_DISTANCE, MAX_DISTANCE)
	cam.pitch = math.clamp(pitch or cam.pitch, MIN_PITCH, MAX_PITCH)
end

local Main = {
	camera = cam,
	setCameraPreset = setCameraPreset,
	loaded = loaded,
}

return Main
