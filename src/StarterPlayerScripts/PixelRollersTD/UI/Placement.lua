--[[
	Placement (LocalScript module, client)
	--------------------------------------------------------------------------
	Grid tower placement for the local player's own map.

	- `Placement.select(towerId)` enters build mode for one loadout tower.
	- The preview follows the nearest free build cell under cursor / finger.
	- Tap or click a green cell to fire `Place(towerId, cellKey)`.
	- Gamepad: D-pad / left stick picks a cell, ButtonA places, ButtonB cancels.

	The client only asks. The server re-checks ownership, coins, the cell key
	and the current wave before any tower exists, and it owns the "Occupied"
	attribute on each cell, which is the only source of truth used here.

	Build cells are BaseParts tagged "TDBuildCell" with a `CellKey` attribute
	("x:z") and an optional `Owner` user id. Tower models are Models tagged
	"TDTower" with a `Uid` attribute; this module never touches them.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

-- Resolve the shared package folder without assuming the exact depth.
-- The shared modules live in ReplicatedStorage, never next to the UI folder.
-- Resolve them there and fail loudly: never wait forever on a child that the
-- UI folder cannot have. (This missing path used to hang the client.)
local package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not package then
	error("[PixelRollersTD] Ui.Placement: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(package:WaitForChild("Config"))
local Towers = require(package:WaitForChild("Towers"))
local Maps = require(package:WaitForChild("Maps"))
local Net = require(package:WaitForChild("Net"))
local Theme = require(script.Parent:WaitForChild("Theme"))
local State = require(script.Parent:WaitForChild("State"))
local Notify = require(script.Parent:WaitForChild("Notify"))
local Effects = require(script.Parent:WaitForChild("Effects"))
local Screens = require(script.Parent:WaitForChild("Screens"))

local player = Players.LocalPlayer

--------------------------------------------------------------------------------
-- Small UI helpers (kept local so this module cannot fight the shared theme).
--------------------------------------------------------------------------------

local PALETTE = Config.Palette

local function make(className, props, children)
	local instance = Theme.make(className, props, children)
	return instance
end

local function label(props)
	local text = Theme.label(props)
	text.Font = Enum.Font.Arcade
	return text
end

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local Placement = {}

local previewModel = nil       -- Model with the translucent tower parts
local highlightPart = nil      -- flat part drawn on the hovered cell
local activeTowerId = nil      -- tower id string while build mode is on
local activeCell = nil         -- BasePart of the hovered cell
local activeCellKey = nil      -- "x:z" of the hovered cell
local hintGui = nil
local hintLabel = nil
local cellCache = { at = 0, list = {} }
local connections = {}
local started = false
local lastPoppedCellKey = nil

local PREVIEW_COLOR = Color3.fromRGB(120, 255, 180)
local BLOCKED_COLOR = Color3.fromRGB(255, 90, 90)

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

-- A cell belongs to this player when it (or its server-built board folder)
-- says so. MapService names each board "Map_<mapId>_<userId>", so the folder
-- suffix is the reliable owner marker in a shared server.
local function isOwnCell(cell)
	if not cell or not cell:IsA("BasePart") then
		return false
	end
	if not CollectionService:HasTag(cell, "TDBuildCell") then
		return false
	end
	local owner = cell:GetAttribute("Owner")
	if owner ~= nil then
		return owner == player.UserId
	end
	local suffix = "_" .. tostring(player.UserId)
	local node = cell.Parent
	while node do
		if node:IsA("Folder") then
			if string.sub(node.Name, -#suffix) == suffix then
				return true
			end
			if string.match(node.Name, "^Map_") then
				return false
			end
		end
		node = node.Parent
	end
	return true
end

-- Cell keys already used by the local player's towers. The State snapshot only
-- contains this player's match, so the keys are unambiguous even when several
-- boards share the same map layout on one server.
local function occupiedKeys()
	local set = {}
	local state = State.get() or {}
	local match = state.match
	if match and type(match.towers) == "table" then
		for _, record in ipairs(match.towers) do
			if record.cellKey then
				set[record.cellKey] = true
			end
		end
	end
	return set
end

-- Cached list of the local player's cells. The cache is rebuilt at most twice
-- per second so streaming / late map builds are still picked up.
local function ownCells()
	local now = os.clock()
	if now - cellCache.at < 0.5 and #cellCache.list > 0 then
		return cellCache.list
	end
	local list = {}
	for _, cell in ipairs(CollectionService:GetTagged("TDBuildCell")) do
		if isOwnCell(cell) then
			table.insert(list, cell)
		end
	end
	cellCache.at = now
	cellCache.list = list
	return list
end

local function cellIsFree(cell, occupied)
	if not cell then
		return false
	end
	if cell:GetAttribute("Occupied") == true then
		return false
	end
	local key = cell:GetAttribute("CellKey")
	if key and occupied and occupied[key] then
		return false
	end
	return true
end

local function currentTower()
	if not activeTowerId then
		return nil
	end
	return Towers.byId[activeTowerId]
end

local function coinsNow()
	local state = State.get() or {}
	return tonumber(state.coins) or 0
end

local function canAfford(tower)
	return tower ~= nil and coinsNow() >= (tower.cost or 0)
end

local function towerInLoadout(towerId)
	local state = State.get() or {}
	local loadout = state.loadout or {}
	for _, id in ipairs(loadout) do
		if id == towerId then
			return true
		end
	end
	return false
end

--------------------------------------------------------------------------------
-- Preview geometry
--------------------------------------------------------------------------------

-- The ghost mirrors the real tower: ringed pad, footing, body, head or barrel
-- and a glowing accent. Translucent, and a few parts only.
local function buildPreviewParts(tower)
	local model = Instance.new("Model")
	model.Name = "TowerPreview"

	local baseColor = tower.colors and tower.colors.base or PALETTE.blue
	local accentColor = tower.colors and tower.colors.accent or PALETTE.gold

	local function part(size, offset, color, material, shape, rotation)
		local piece = Instance.new("Part")
		piece.Size = size
		piece.CFrame = CFrame.new(offset) * (rotation or CFrame.identity)
		piece.Anchored = true
		piece.CanCollide = false
		piece.CanQuery = false
		piece.CanTouch = false
		piece.CastShadow = false
		piece.Material = material or Enum.Material.Slate
		piece.Color = color
		piece.Transparency = 0.45
		piece.Shape = shape or Enum.PartType.Block
		piece.Parent = model
		return piece
	end

	-- Footprint ring and footing, so the ghost reads as the real tower.
	part(
		Vector3.new(0.12, 7.2, 7.2),
		Vector3.new(0, 0.12, 0),
		accentColor,
		Enum.Material.Neon,
		Enum.PartType.Cylinder,
		CFrame.Angles(0, 0, math.rad(90))
	)
	part(Vector3.new(6.4, 0.8, 6.4), Vector3.new(0, 0.4, 0), baseColor, Enum.Material.Concrete)

	local darkTrim = baseColor:Lerp(PALETTE.ink, 0.35)
	local panelColor = baseColor:Lerp(PALETTE.ink, 0.55)
	local shape = tower.shape or "cube"
	if shape == "tall" then
		part(Vector3.new(2.8, 7, 2.8), Vector3.new(0, 4.6, 0), baseColor)
		part(Vector3.new(0.14, 5.6, 1.5), Vector3.new(-1.47, 4.6, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(0.14, 5.6, 1.5), Vector3.new(1.47, 4.6, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(2.2, 1.2, 2.2), Vector3.new(0, 9.0, 0), baseColor, Enum.Material.Metal)
		part(Vector3.new(0.6, 0.6, 3.4), Vector3.new(0, 9.0, -2.0), darkTrim, Enum.Material.Metal)
		part(Vector3.new(1.2, 0.8, 1.2), Vector3.new(0, 9.8, 0), accentColor, Enum.Material.Neon)
	elseif shape == "twin" then
		part(Vector3.new(2, 4.6, 2), Vector3.new(-1.8, 3.3, 0), baseColor)
		part(Vector3.new(2, 4.6, 2), Vector3.new(1.8, 3.3, 0), baseColor)
		part(Vector3.new(0.12, 3.4, 1.2), Vector3.new(-2.83, 3.3, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(0.12, 3.4, 1.2), Vector3.new(2.83, 3.3, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(4.2, 0.8, 2.4), Vector3.new(0, 6.7, 0), darkTrim, Enum.Material.Metal)
		part(Vector3.new(4.6, 0.4, 2.6), Vector3.new(0, 7.2, 0), accentColor, Enum.Material.Neon)
	elseif shape == "ring" then
		part(Vector3.new(2.8, 3.4, 2.8), Vector3.new(0, 2.5, 0), baseColor)
		part(Vector3.new(3.1, 0.35, 3.1), Vector3.new(0, 1.4, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(3.1, 0.35, 3.1), Vector3.new(0, 3.7, 0), panelColor, Enum.Material.Metal)
		for index = 1, 6 do
			local angle = (index / 6) * math.pi * 2
			part(
				Vector3.new(1, 1, 1),
				Vector3.new(math.cos(angle) * 2.6, 3.3, math.sin(angle) * 2.6),
				accentColor,
				Enum.Material.Neon
			)
		end
		part(Vector3.new(1.4, 0.6, 1.4), Vector3.new(0, 5.3, 0), accentColor, Enum.Material.Neon)
	elseif shape == "spike" then
		part(Vector3.new(3.6, 2.2, 3.6), Vector3.new(0, 1.9, 0), baseColor)
		part(Vector3.new(2.2, 1.2, 0.12), Vector3.new(0, 1.9, -1.82), panelColor, Enum.Material.Metal)
		part(Vector3.new(2.6, 2, 2.6), Vector3.new(0, 4.0, 0), baseColor, Enum.Material.Metal)
		part(Vector3.new(1.2, 2.6, 1.2), Vector3.new(0, 7.4, 0), accentColor, Enum.Material.Neon)
	elseif shape == "orb" then
		part(Vector3.new(4, 2, 4), Vector3.new(0, 1.8, 0), baseColor)
		part(Vector3.new(4.6, 1.6, 4.6), Vector3.new(0, 3.2, 0), darkTrim, Enum.Material.Metal)
		part(Vector3.new(0.12, 1.0, 2.2), Vector3.new(-2.32, 3.2, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(0.12, 1.0, 2.2), Vector3.new(2.32, 3.2, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(1.6, 1.6, 1.6), Vector3.new(0, 5.9, 0), accentColor, Enum.Material.Neon, Enum.PartType.Ball)
	elseif shape == "dome" then
		part(Vector3.new(4.4, 2.2, 4.4), Vector3.new(0, 2.0, 0), baseColor)
		part(Vector3.new(0.12, 1.4, 2.4), Vector3.new(-2.22, 2.0, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(0.12, 1.4, 2.4), Vector3.new(2.22, 2.0, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(4.0, 1.0, 4.0), Vector3.new(0, 3.4, 0), baseColor, Enum.Material.Metal)
		part(Vector3.new(3.0, 1.0, 3.0), Vector3.new(0, 4.3, 0), baseColor:Lerp(accentColor, 0.25), Enum.Material.Metal)
		part(Vector3.new(1.2, 1.8, 1.2), Vector3.new(0, 6.2, 0), accentColor, Enum.Material.Neon)
	elseif shape == "wide" then
		part(Vector3.new(6.0, 1.6, 4.4), Vector3.new(0, 1.7, 0), baseColor)
		part(Vector3.new(0.12, 1.0, 2.6), Vector3.new(-3.02, 1.7, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(0.12, 1.0, 2.6), Vector3.new(3.02, 1.7, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(1.0, 1.2, 4.6), Vector3.new(-2.6, 0.8, 0), darkTrim, Enum.Material.Metal)
		part(Vector3.new(1.0, 1.2, 4.6), Vector3.new(2.6, 0.8, 0), darkTrim, Enum.Material.Metal)
		part(Vector3.new(2.4, 1.2, 2.4), Vector3.new(0, 3.0, 0), baseColor, Enum.Material.Metal)
		part(Vector3.new(0.9, 0.9, 4.0), Vector3.new(0, 3.4, -2.4), darkTrim, Enum.Material.Metal, Enum.PartType.Block, CFrame.Angles(math.rad(-20), 0, 0))
		part(Vector3.new(1.6, 0.6, 1.6), Vector3.new(0, 3.9, 0), accentColor, Enum.Material.Neon)
	else -- cube
		part(Vector3.new(4.4, 3.6, 4.4), Vector3.new(0, 2.6, 0), baseColor)
		part(Vector3.new(0.12, 2.6, 1.6), Vector3.new(-2.22, 2.6, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(0.12, 2.6, 1.6), Vector3.new(2.22, 2.6, 0), panelColor, Enum.Material.Metal)
		part(Vector3.new(2.6, 1.4, 2.6), Vector3.new(0, 5.0, 0), baseColor, Enum.Material.Metal)
		part(Vector3.new(0.8, 0.8, 3.2), Vector3.new(0, 5.0, -1.9), darkTrim, Enum.Material.Metal)
		part(Vector3.new(2.2, 1.2, 2.2), Vector3.new(0, 6.0, 0), accentColor, Enum.Material.Neon)
	end

	model.Parent = Workspace
	return model
end

-- A thin ring at the tower's reach. It exists only while a tower is selected
-- for placement, and it is destroyed with the ghost, so it never stays behind.
local reachRing = nil

local function destroyReachRing()
	if reachRing then
		reachRing:Destroy()
		reachRing = nil
	end
end

local function showReachRing(tower, top)
	if not tower or not top then
		destroyReachRing()
		return nil
	end
	local range = tonumber(tower.range) or 14
	local diameter = math.max(6, range * 2)
	local ring = reachRing
	if not ring or not ring.Parent then
		ring = Instance.new("Part")
		ring.Name = "PRTD_ReachRing"
		ring.Anchored = true
		ring.CanCollide = false
		ring.CanQuery = false
		ring.CanTouch = false
		ring.CastShadow = false
		ring.Material = Enum.Material.Neon
		ring.Shape = Enum.PartType.Cylinder
		ring.Transparency = 0.65
		ring.Parent = Workspace
		reachRing = ring
	end
	ring.Size = Vector3.new(0.18, diameter, diameter)
	ring.Color = (tower.colors and tower.colors.accent) or PALETTE.gold
	ring.CFrame = CFrame.new(top + Vector3.new(0, 0.2, 0)) * CFrame.Angles(0, 0, math.rad(90))
	return ring
end

local function destroyPreview()
	if previewModel then
		previewModel:Destroy()
		previewModel = nil
	end
	if highlightPart then
		highlightPart:Destroy()
		highlightPart = nil
	end
	destroyReachRing()
end

local function ensureHighlight()
	if highlightPart and highlightPart.Parent then
		return highlightPart
	end
	local part = Instance.new("Part")
	part.Name = "PRTD_CellHighlight"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = Enum.Material.Neon
	part.Color = PREVIEW_COLOR
	part.Transparency = 0.55
	part.Size = Vector3.new(7.4, 0.3, 7.4)
	part.Parent = Workspace
	highlightPart = part
	return part
end

-- Move the preview onto a cell and tint it by validity.
-- The ghost lands on a new cell with a small scale pop (1 -> 0.86 -> 1 in
-- 0.14 s). Only on a cell change, never per frame.
local function snapGhost()
	if not previewModel then
		return
	end
	if lastPoppedCellKey == activeCellKey then
		return
	end
	lastPoppedCellKey = activeCellKey
	pcall(function()
		previewModel:ScaleTo(0.86)
		task.delay(0.07, function()
			if previewModel and previewModel.Parent then
				pcall(function()
					previewModel:ScaleTo(0.94)
				end)
			end
		end)
		task.delay(0.14, function()
			if previewModel and previewModel.Parent then
				pcall(function()
					previewModel:ScaleTo(1)
				end)
			end
		end)
	end)
end

local function showOnCell(cell)
	activeCell = cell
	activeCellKey = cell and cell:GetAttribute("CellKey") or nil

	if not hintLabel then
		return
	end

	local tower = currentTower()
	if not cell or not tower then
		destroyPreview()
		hintLabel.Visible = false
		return
	end

	local top = cell.Position + Vector3.new(0, cell.Size.Y * 0.5, 0)
	if not previewModel or previewModel.Parent == nil then
		previewModel = buildPreviewParts(tower)
	end
	previewModel:PivotTo(CFrame.new(top))
	snapGhost()
	showReachRing(tower, top)

	local free = cellIsFree(cell, occupiedKeys())
	local affordable = canAfford(tower)
	local color = (free and affordable) and PREVIEW_COLOR or BLOCKED_COLOR

	local highlight = ensureHighlight()
	highlight.Size = Vector3.new(cell.Size.X - 0.6, 0.3, cell.Size.Z - 0.6)
	highlight.CFrame = CFrame.new(top + Vector3.new(0, 0.15, 0))
	highlight.Color = color

	for _, piece in ipairs(previewModel:GetDescendants()) do
		if piece:IsA("BasePart") then
			-- Keep accents readable, only shift base parts toward the validity tint.
			-- The untinted colour is stored once, so repeated moves do not fade it.
			if piece.Material ~= Enum.Material.Neon then
				local original = piece:GetAttribute("PreviewColor")
				if typeof(original) ~= "Color3" then
					original = piece.Color
					piece:SetAttribute("PreviewColor", original)
				end
				piece.Color = color:Lerp(original, 0.35)
			end
		end
	end

	hintLabel.Text = string.format("%s  ·  %d coins%s", tower.name, tower.cost,
		free and (affordable and "" or "  (not enough coins)") or "  (cell busy)")
	hintLabel.TextColor3 = color
	hintLabel.Visible = true
end

--------------------------------------------------------------------------------
-- Picking a cell
--------------------------------------------------------------------------------

local function cellFromInstance(instance)
	while instance and instance ~= Workspace do
		if isOwnCell(instance) then
			return instance
		end
		instance = instance.Parent
	end
	return nil
end

local function cellAtScreenPoint(position)
	local camera = Workspace.CurrentCamera
	if not camera then
		return nil
	end
	local ray = camera:ViewportPointToRay(position.X, position.Y)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true
	local exclude = {}
	local character = player.Character
	if character then
		table.insert(exclude, character)
	end
	if previewModel then
		table.insert(exclude, previewModel)
	end
	if highlightPart then
		table.insert(exclude, highlightPart)
	end
	if reachRing then
		table.insert(exclude, reachRing)
	end
	params.FilterDescendantsInstances = exclude

	local result = Workspace:Raycast(ray.Origin, ray.Direction * 3000, params)
	if not result then
		return nil
	end
	local cell = cellFromInstance(result.Instance)
	if cell then
		return cell
	end
	-- The ray may land on a tower standing on its pad; fall back to the
	-- nearest pad under that point so tapping a tower still reads the cell.
	local best, bestDistance = nil, math.huge
	for _, candidate in ipairs(ownCells()) do
		local distance = (candidate.Position - result.Position).Magnitude
		if distance < bestDistance then
			best, bestDistance = candidate, distance
		end
	end
	if best and bestDistance <= 6 then
		return best
	end
	return nil
end

-- Gamepad / keyboard stepping: find the tagged cell next to the current one.
local function neighbourCell(cell, direction)
	if not cell then
		return nil
	end
	local state = State.get() or {}
	local mapId = state.match and state.match.mapId
	local map = mapId and Maps.byId[mapId]
	local step = (map and map.cellSize) or 8
	local target = cell.Position + direction * step
	local best, bestDistance = nil, math.huge
	for _, other in ipairs(ownCells()) do
		local delta = (other.Position - target).Magnitude
		if delta < bestDistance then
			best, bestDistance = other, delta
		end
	end
	if best and bestDistance <= step * 0.6 then
		return best
	end
	return nil
end

--------------------------------------------------------------------------------
-- Mode control
--------------------------------------------------------------------------------

local function closeHint()
	if hintLabel then
		hintLabel.Visible = false
	end
end

function Placement.cancel()
	activeTowerId = nil
	destroyPreview()
	closeHint()
end

function Placement.isActive()
	return activeTowerId ~= nil
end

function Placement.currentTowerId()
	return activeTowerId
end

function Placement.select(towerId)
	if type(towerId) ~= "string" or towerId == "" then
		Placement.cancel()
		return
	end
	local tower = Towers.byId[towerId]
	if not tower then
		return
	end

	local state = State.get() or {}
	if not state.match then
		Notify.show("Pick a map to start a match first.", "bad")
		return
	end
	if not towerInLoadout(towerId) then
		Notify.show("Equip this tower in your loadout first.", "bad")
		return
	end

	if activeTowerId == towerId then
		Placement.cancel()
		return
	end

	activeTowerId = towerId
	if not canAfford(tower) then
		Notify.show(string.format("%s needs %d coins.", tower.name, tower.cost), "bad")
	end

	-- Aim at the cell nearest the camera focus so the first frame is useful.
	local cell = activeCell
	if not cell or not cell.Parent then
		local camera = Workspace.CurrentCamera
		if camera then
			cell = cellAtScreenPoint(Vector2.new(camera.ViewportSize.X * 0.5, camera.ViewportSize.Y * 0.5))
		end
	end
	if not cell then
		cell = ownCells()[1]
	end
	if cell then
		showOnCell(cell)
	end
end

function Placement.toggle(towerId)
	if activeTowerId == towerId then
		Placement.cancel()
	else
		Placement.select(towerId)
	end
end

-- Alias used by the HUD loadout cards.
Placement.startPlacement = Placement.select
Placement.stop = Placement.cancel

--------------------------------------------------------------------------------
-- Input
--------------------------------------------------------------------------------

local function placeHere()
	if not activeTowerId or not activeCell or not activeCellKey then
		return
	end
	if not cellIsFree(activeCell, occupiedKeys()) then
		Notify.show("That cell is already used.", "bad")
		return
	end
	local tower = currentTower()
	if not tower then
		Placement.cancel()
		return
	end
	if not canAfford(tower) then
		Notify.show(string.format("Need %d coins.", tower.cost), "bad")
		return
	end

	Net.fire(Config.Remotes.Place, activeTowerId, activeCellKey)

	local color = tower.colors and tower.colors.accent or PALETTE.gold
	if Effects and Effects.burst then
		local top = activeCell.Position + Vector3.new(0, 1.5, 0)
		Effects.burst(top, color, 14)
	end
	-- The landing ring: one pooled ripple under the new tower.
	if Effects and type(Effects.placeRipple) == "function" then
		pcall(Effects.placeRipple, activeCell.Position, color)
	end

	-- Stay in build mode for fast rebuilds while the wallet allows it.
	if coinsNow() - (tower.cost or 0) >= 0 and towerInLoadout(activeTowerId) then
		showOnCell(activeCell)
	else
		Placement.cancel()
	end
end

local DIRECTION_BY_KEY = {
	[Enum.KeyCode.Left] = Vector3.new(-1, 0, 0),
	[Enum.KeyCode.Right] = Vector3.new(1, 0, 0),
	[Enum.KeyCode.Up] = Vector3.new(0, 0, -1),
	[Enum.KeyCode.Down] = Vector3.new(0, 0, 1),
	[Enum.KeyCode.DPadLeft] = Vector3.new(-1, 0, 0),
	[Enum.KeyCode.DPadRight] = Vector3.new(1, 0, 0),
	[Enum.KeyCode.DPadUp] = Vector3.new(0, 0, -1),
	[Enum.KeyCode.DPadDown] = Vector3.new(0, 0, 1),
}

local function stepSelection(direction)
	local nextCell = neighbourCell(activeCell, direction)
	if not nextCell then
		local cells = ownCells()
		nextCell = cells[1]
	end
	if nextCell then
		showOnCell(nextCell)
	end
end

-- Own ScreenGui so the placement hint never depends on the HUD layout.
local function makeHintGui()
	local gui = Instance.new("ScreenGui")
	gui.Name = "PRTD_Placement"
	gui.ResetOnSpawn = false
	-- false: the Roblox top bar pushes this down, so the hint is never covered.
	gui.IgnoreGuiInset = false
	gui.DisplayOrder = 6
	gui.Parent = player:WaitForChild("PlayerGui")
	return gui
end

local function createHintLabel(gui)
	-- Sits above the bottom HUD strip (loadout cards and START WAVE), never on
	-- top of the START button and never under the Roblox top bar.
	local frame = make("Frame", {
		Name = "Hint",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -180),
		Size = UDim2.new(1, -24, 0, 66),
		BackgroundColor3 = PALETTE.ink,
		BackgroundTransparency = 0.1,
		BorderSizePixel = 0,
	}, {
		make("UICorner", { CornerRadius = UDim.new(0, 12) }),
		make("UIStroke", { Color = PALETTE.gold, Thickness = 2, Transparency = 0.1 }),
		make("UISizeConstraint", { MaxSize = Vector2.new(520, 66) }),
		make("UIPadding", {
			PaddingLeft = UDim.new(0, 14),
			PaddingRight = UDim.new(0, 14),
		}),
	})
	frame.Visible = false
	frame.Parent = gui

	local text = label({
		Name = "Text",
		Text = "",
		Size = UDim2.new(1, -20, 1, 0),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundTransparency = 1,
		TextColor3 = PALETTE.green,
		TextSize = 18,
		TextWrapped = true,
	})
	text.Parent = frame
	return text
end

function Placement.start()
	if started then
		return
	end
	started = true

	hintGui = makeHintGui()
	hintLabel = createHintLabel(hintGui)

	-- Keep the preview in sync with server state (coins, match, occupancy).
	table.insert(connections, State.on(function(snapshot)
		if not activeTowerId then
			return
		end
		if not snapshot or not snapshot.match then
			Placement.cancel()
			return
		end
		if activeCell and activeCell.Parent then
			showOnCell(activeCell)
		end
	end))

	-- A panel opening cancels build mode so the world stays inert underneath it.
	table.insert(connections, Screens.onChanged(function(currentPanel)
		if currentPanel ~= nil and activeTowerId then
			Placement.cancel()
		end
	end))

	-- Desktop and touch: tap / click a cell to place.
	table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or Screens.current() ~= nil then
			return
		end
		local inputType = input.UserInputType
		if inputType == Enum.UserInputType.MouseButton1 or inputType == Enum.UserInputType.Touch then
			if not activeTowerId then
				return
			end
			local cell = cellAtScreenPoint(Vector2.new(input.Position.X, input.Position.Y))
			if cell then
				showOnCell(cell)
				placeHere()
			end
		elseif inputType == Enum.UserInputType.MouseButton2 then
			Placement.cancel()
		elseif input.KeyCode == Enum.KeyCode.ButtonB or input.KeyCode == Enum.KeyCode.Escape then
			if activeTowerId then
				Placement.cancel()
			end
		elseif inputType == Enum.UserInputType.Gamepad1 then
			local direction = DIRECTION_BY_KEY[input.KeyCode]
			if direction and activeTowerId then
				stepSelection(direction)
			elseif input.KeyCode == Enum.KeyCode.ButtonA and activeTowerId then
				placeHere()
			end
		elseif DIRECTION_BY_KEY[input.KeyCode] and activeTowerId and inputType == Enum.UserInputType.Keyboard then
			stepSelection(DIRECTION_BY_KEY[input.KeyCode])
		end
	end))

	-- Mouse movement / gamepad thumbstick: keep the preview under the pointer.
	table.insert(connections, UserInputService.InputChanged:Connect(function(input, gameProcessed)
		if gameProcessed or not activeTowerId or Screens.current() ~= nil then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement
			or input.UserInputType == Enum.UserInputType.Touch then
			local cell = cellAtScreenPoint(Vector2.new(input.Position.X, input.Position.Y))
			if cell then
				showOnCell(cell)
			end
		elseif input.KeyCode == Enum.KeyCode.Thumbstick1 then
			local position = input.Position
			if math.abs(position.X) > 0.6 or math.abs(position.Z) > 0.6 then
				local direction
				if math.abs(position.X) > math.abs(position.Z) then
					direction = Vector3.new(position.X > 0 and 1 or -1, 0, 0)
				else
					direction = Vector3.new(0, 0, position.Z > 0 and 1 or -1)
				end
				-- Throttle thumbstick steps by wall clock time.
				local now = os.clock()
				if direction and (now - (Placement._lastStick or 0)) > 0.18 then
					Placement._lastStick = now
					stepSelection(direction)
				end
			end
		end
	end))
end

return Placement
