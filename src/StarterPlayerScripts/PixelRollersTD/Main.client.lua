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
	-- Set when the player zooms: a layout change must not fight their choice.
	userZoomed = false,
}

local MIN_PITCH, MAX_PITCH = 24, 82
local MIN_DISTANCE, MAX_DISTANCE = 90, 520
local lastFocus = nil
local lastBoardX, lastBoardY, lastBoardW = nil, nil, nil
local rotateDrag = false
local lastMouse = Vector2.zero
local touches = {}
local pinchSpread = 0
local pinchCenter = nil
local cachedFocus = nil
local cachedBoardSize = nil
local focusScanAt = 0

-- Finds the player's own board and its size. The board folder carries
-- OwnerUserId; its `Ground` part is the centre of the play area, which is the
-- only correct camera focus. (The old code focused the base crystal, so the
-- camera aimed past the board at the sky.) If no board exists yet, fall back
-- to the match centre, then the character, then the origin.
-- The board folder lives inside a maps folder under Workspace, not directly
-- under it, so look one level deep on both.
local function ownBoard()
	local roots = { workspace }
	for _, child in ipairs(workspace:GetChildren()) do
		if child:IsA("Folder") then
			table.insert(roots, child)
		end
	end
	for _, parent in ipairs(roots) do
		for _, object in ipairs(parent:GetChildren()) do
			if (object:IsA("Folder") or object:IsA("Model"))
				and object:GetAttribute("OwnerUserId") == player.UserId then
				return object
			end
		end
	end
	return nil
end

local function findFocus()
	local now = os.clock()
	if now - focusScanAt < 1 then
		if cachedFocus then
			return cachedFocus, cachedBoardSize
		end
	else
		focusScanAt = now
		cachedFocus = nil
		cachedBoardSize = nil
		-- Prefer the Ground slab: it is the centre of the path grid.
		local board = ownBoard()
		local ground = board and board:FindFirstChild("Ground")
		if ground and ground:IsA("BasePart") then
			cachedFocus = ground.Position
			cachedBoardSize = math.max(ground.Size.X, ground.Size.Z)
		end
		-- Fallback for an older board: the marked base part.
		if not cachedFocus then
			for _, object in ipairs(workspace:GetChildren()) do
				if object:IsA("BasePart") and object:GetAttribute("MapOwner") == player.UserId then
					cachedFocus = object.Position
					break
				end
			end
		end
		if cachedFocus then
			return cachedFocus, cachedBoardSize
		end
	end

	local snapshot = State.get()
	local match = snapshot.match
	if match and typeof(match.mapCenter) == "Vector3" then
		return match.mapCenter, 208
	end

	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root then
		return Vector3.new(root.Position.X, 0, root.Position.Z), nil
	end
	return Vector3.new(0, 0, 0), nil
end

-- Distance that keeps a square board of `boardSize` studs inside a screen
-- band of width x height pixels. Uses the smaller of the vertical and
-- horizontal half-angles, plus 6% margin.
local function fitDistance(width, height, boardSize)
	local vfov = math.rad(camera.FieldOfView)
	local aspect = (height > 0) and (width / height) or 1
	local hHalf = math.atan(math.tan(vfov / 2) * aspect)
	local half = math.min(vfov / 2, hHalf)
	local radius = boardSize * 0.5 * math.sqrt(2) * 1.06
	return math.clamp(radius / math.max(0.1, math.sin(half)), MIN_DISTANCE, MAX_DISTANCE)
end

local function updateCamera(delta)
	if camera.CameraType ~= Enum.CameraType.Scriptable then
		camera.CameraType = Enum.CameraType.Scriptable
	end

	-- Smoothly follow the focus point so a map change does not snap.
	local target, boardSize = findFocus()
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
		cam.userZoomed = true
	end
	if UserInputService:IsKeyDown(Enum.KeyCode.F) or UserInputService:IsKeyDown(Enum.KeyCode.Minus) then
		cam.distance = math.clamp(cam.distance + 110 * delta, MIN_DISTANCE, MAX_DISTANCE)
		cam.userZoomed = true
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
				cam.userZoomed = true
			end
		end
	end

	-- Frame the board inside the band the HUD leaves free: fit the distance on
	-- a map or screen change, then lift the whole view so the board sits in the
	-- middle of that band, not behind the bottom bar.
	local bx, by, bw, bh = nil, nil, nil, nil
	local hud = loaded.Hud
	if hud and type(hud.boardRect) == "function" then
		bx, by, bw, bh = hud.boardRect()
	end
	if bw and bh and bw > 50 and bh > 50 and boardSize then
		local changedRect = bx ~= lastBoardX or by ~= lastBoardY or bw ~= lastBoardW
		local changedBoard = lastFocus == nil or target ~= lastFocus
		if changedBoard then
			cam.userZoomed = false
		end
		if (changedRect or changedBoard) and not cam.userZoomed then
			cam.distance = fitDistance(bw, bh, boardSize)
		end
		lastBoardX, lastBoardY, lastBoardW = bx, by, bw
	end
	lastFocus = target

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

	local eye = cam.focus + offset
	local viewport = camera.ViewportSize
	local aim = cam.focus
	if bw and bh and bh > 50 and viewport.Y > 100 then
		local freeCentre = by + bh * 0.5
		local shiftPixels = viewport.Y * 0.5 - freeCentre
		if math.abs(shiftPixels) > 0.5 then
			local worldPerPixel = 2 * cam.distance * math.tan(math.rad(camera.FieldOfView) / 2) / viewport.Y
			local look = cam.focus - eye
			local right = look:Cross(Vector3.new(0, 1, 0))
			if right.Magnitude > 1e-4 then
				right = right.Unit
				local up = right:Cross(look).Unit
				aim = cam.focus - up * (shiftPixels * worldPerPixel)
			end
		end
	end

	camera.CFrame = CFrame.lookAt(eye + shake, aim + shake * 0.4)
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
		cam.userZoomed = true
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
				cam.userZoomed = true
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
