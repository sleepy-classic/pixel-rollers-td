--[[
	MapService (ModuleScript, server only)
	--------------------------------------------------------------------------
	Builds map geometry from the pure data in `Maps` and gives every player their
	own board. Two players never share a board: each player gets a slot in a
	5 x 6 slot grid, 360 studs apart, starting at (-720, 0, -720), so maps never
	overlap on the baseplate.

	Everything is anchored, non-colliding and non-touching (except the ground
	slab) because enemies move by CFrame and towers are decorative models. The
	buildable pads carry the CollectionService tag "TDBuildCell" plus a CellKey
	attribute, so the client can raycast the real pad instead of guessing where
	a cell is.

	Public API
	----------
		MapService.buildFor(player, mapId) -> mapInstance, errorString
		MapService.release(player)
		MapService.current(player) -> mapInstance
		MapService.isBuildable(mapInstance, cellKey) -> boolean, Vector3
		MapService.cellWorld(mapInstance, x, z) -> Vector3
		MapService.gridSize(mapInstance) -> number
		MapService.ownerOf(model) -> Player
		MapService.buildAllLobby() -> nil  (kept for the boot path)
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Package = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Maps = require(Package:WaitForChild("Maps"))
local Util = require(Package:WaitForChild("Util"))

local MapService = {}

local GROUND_Y = 1                 -- top of the map slab, in studs above the baseplate
local PAD_Y = GROUND_Y + 0.22      -- top surface of a build pad
local SLOT_COLUMNS = 5
local SLOT_ROWS = 6
local SLOT_SPACING_X = 360
local SLOT_SPACING_Z = 300
local SLOT_ORIGIN = Vector3.new(-720, 0, -720)
local CELL_TAG = "TDBuildCell"
local MAP_FOLDER_NAME = "PixelRollersTD_Maps"

-- One material set per map style. Every map part gets a real material: no map
-- part falls back to a flat SmoothPlastic colour.
local STYLE_MATERIALS = {
	neon = {
		ground = Enum.Material.Slate,
		groundAlt = Enum.Material.Slate,
		path = Enum.Material.Cobblestone,
		pad = Enum.Material.Concrete,
		base = Enum.Material.Metal,
		tree = Enum.Material.Metal,
		canopy = Enum.Material.Metal,
		rock = Enum.Material.Slate,
		pillar = Enum.Material.Concrete,
		border = Enum.Material.Metal,
		lampPole = Enum.Material.Metal,
	},
	candy = {
		ground = Enum.Material.Slate,
		groundAlt = Enum.Material.Slate,
		path = Enum.Material.Cobblestone,
		pad = Enum.Material.Concrete,
		base = Enum.Material.Metal,
		tree = Enum.Material.Wood,
		canopy = Enum.Material.Grass,
		rock = Enum.Material.Ground,
		pillar = Enum.Material.Concrete,
		border = Enum.Material.Metal,
		lampPole = Enum.Material.Metal,
	},
	volcano = {
		ground = Enum.Material.Slate,
		groundAlt = Enum.Material.Basalt,
		path = Enum.Material.Cobblestone,
		pad = Enum.Material.Concrete,
		base = Enum.Material.Metal,
		tree = Enum.Material.Wood,
		canopy = Enum.Material.Grass,
		rock = Enum.Material.Basalt,
		pillar = Enum.Material.Concrete,
		border = Enum.Material.Metal,
		lampPole = Enum.Material.Metal,
	},
}

local function materialsFor(style)
	return STYLE_MATERIALS[style] or STYLE_MATERIALS.neon
end

local activeMaps = {}     -- [Player] = mapInstance
local slotOwner = {}      -- [slotIndex] = Player
local playerSlot = {}     -- [Player] = slotIndex

-- --------------------------------------------------------------- helpers --
local function mapsRoot()
	local existing = Workspace:FindFirstChild(MAP_FOLDER_NAME)
	if existing then
		return existing
	end
	local created = Instance.new("Folder")
	created.Name = MAP_FOLDER_NAME
	created.Parent = Workspace
	return created
end

-- One standard part factory so every map part shares the same physics settings.
local function makePart(parent, properties)
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = true
	part.CanTouch = false
	part.CastShadow = false
	part.Material = Enum.Material.Slate
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	for key, value in pairs(properties) do
		part[key] = value
	end
	part.Parent = parent
	return part
end

-- Blend a colour toward white so pads read as "you can build here".
local function lift(color, amount)
	return Color3.new(
		color.R + (1 - color.R) * amount,
		color.G + (1 - color.G) * amount,
		color.B + (1 - color.B) * amount
	)
end

local function slotOffset(index)
	local column = (index - 1) % SLOT_COLUMNS
	local row = math.floor((index - 1) / SLOT_COLUMNS)
	return Vector3.new(
		SLOT_ORIGIN.X + column * SLOT_SPACING_X,
		SLOT_ORIGIN.Y,
		SLOT_ORIGIN.Z + row * SLOT_SPACING_Z
	)
end

local function acquireSlot(player)
	if playerSlot[player] then
		return playerSlot[player]
	end
	for index = 1, SLOT_COLUMNS * SLOT_ROWS do
		if slotOwner[index] == nil then
			slotOwner[index] = player
			playerSlot[player] = index
			return index
		end
	end
	return nil
end

local function freeSlot(player)
	local index = playerSlot[player]
	if not index then
		return
	end
	slotOwner[index] = nil
	playerSlot[player] = nil
end

-- ----------------------------------------------------------- map geometry --
-- Ground: one slab plus a coarse checker pattern (8 x 8 tiles, merged from
-- blocks of cells) so the map has a pixel texture without hundreds of parts.
local function buildGround(folder, map, origin, mats)
	local size = map.width * map.cellSize
	local centre = Vector3.new(origin.X + size / 2, GROUND_Y - 0.5, origin.Z + size / 2)

	makePart(folder, {
		Name = "Ground",
		Size = Vector3.new(size, 1, size),
		CFrame = CFrame.new(centre),
		Color = map.theme.ground,
		Material = mats.ground,
		CanCollide = true,
		CastShadow = true,
	})

	local blocks = 4
	local blockCells = map.width / blocks
	local blockSize = blockCells * map.cellSize
	for bx = 0, blocks - 1 do
		for bz = 0, blocks - 1 do
			if (bx + bz) % 2 == 1 then
				local position = Vector3.new(
					origin.X + blockSize * (bx + 0.5),
					GROUND_Y + 0.02,
					origin.Z + blockSize * (bz + 0.5)
				)
				makePart(folder, {
					Name = "GroundTile",
					Size = Vector3.new(blockSize - 0.4, 0.1, blockSize - 0.4),
					CFrame = CFrame.new(position),
					Color = map.theme.groundAlt,
					Material = mats.groundAlt,
				})
			end
		end
	end
end

-- Path tiles follow the authored path cells. Every fourth tile glows so the
-- route reads at a glance from the top-down camera.
local function buildPath(folder, map, origin, mats)
	local index = 0
	for _, cell in ipairs(map.pathCells) do
		index = index + 1
		local x, z = cell[1], cell[2]
		local position = Vector3.new(
			origin.X + (x - 0.5) * map.cellSize,
			GROUND_Y + 0.08,
			origin.Z + (z - 0.5) * map.cellSize
		)
		local glow = index % 4 == 0
		makePart(folder, {
			Name = glow and "PathGlow" or "PathTile",
			Size = Vector3.new(map.cellSize - 0.5, 0.16, map.cellSize - 0.5),
			CFrame = CFrame.new(position),
			Color = glow and map.theme.pathGlow or map.theme.path,
			Material = glow and Enum.Material.Neon or mats.path,
			Transparency = glow and 0.25 or 0,
		})
	end
end

-- Build pads: a raised plate per buildable cell, tagged for client raycasts.
local function buildPads(folder, map, origin, mats)
	local cells = {}
	for z = 1, map.height do
		local row = map.grid[z]
		for x = 1, map.width do
			if string.sub(row, x, x) == "." then
				local position = Vector3.new(
					origin.X + (x - 0.5) * map.cellSize,
					GROUND_Y + 0.1,
					origin.Z + (z - 0.5) * map.cellSize
				)
				local pad = makePart(folder, {
					Name = "BuildPad",
					Size = Vector3.new(map.cellSize - 1.6, 0.4, map.cellSize - 1.6),
					CFrame = CFrame.new(position),
					Color = lift(map.theme.pad, 0.08),
					Material = mats.pad,
					Reflectance = 0.02,
				})
				-- A thin neon rim around the plate reads as a buildable cell from
				-- the top-down camera without a second UI layer.
				makePart(folder, {
					Name = "PadRim",
					Size = Vector3.new(map.cellSize - 0.7, 0.12, map.cellSize - 0.7),
					CFrame = CFrame.new(position + Vector3.new(0, -0.06, 0)),
					Color = map.theme.accent,
					Material = Enum.Material.Neon,
					Transparency = 0.45,
				})
				pad:SetAttribute("CellKey", x .. ":" .. z)
				CollectionService:AddTag(pad, CELL_TAG)
				cells[x .. ":" .. z] = true
			end
		end
	end
	return cells
end

local function buildDecor(folder, map, origin, mats)
	for _, entry in ipairs(map.decor) do
		local height = entry.size.Y
		local position = Vector3.new(
			origin.X + (entry.cellX - 0.5) * map.cellSize,
			GROUND_Y + height / 2,
			origin.Z + (entry.cellZ - 0.5) * map.cellSize
		)
		local material = mats.rock
		local reflectance = 0
		if entry.kind == "tree" then
			material = mats.tree
		elseif entry.kind == "crystal" then
			material = Enum.Material.Glass
			reflectance = 0.08
		elseif entry.kind == "pillar" then
			material = mats.pillar
		end
		local part = makePart(folder, {
			Name = "Decor_" .. entry.kind,
			Size = entry.size,
			CFrame = CFrame.new(position),
			Color = entry.color,
			Material = material,
			Reflectance = reflectance,
			Transparency = entry.kind == "crystal" and 0.15 or 0,
			CastShadow = entry.kind ~= "crystal",
		})
		if entry.kind == "tree" then
			-- A chunky pixel canopy on top of a trunk reads better than a cone.
			makePart(folder, {
				Name = "Decor_tree_canopy",
				Size = Vector3.new(entry.size.X + 2, 3, entry.size.Z + 2),
				CFrame = CFrame.new(position + Vector3.new(0, height / 2 + 1, 0)),
				Color = entry.color,
				Material = mats.canopy,
				CastShadow = true,
			})
		elseif entry.kind == "crystal" then
			part.CFrame = part.CFrame * CFrame.Angles(0, math.rad(45), 0)
		elseif entry.kind == "pillar" then
			makePart(folder, {
				Name = "Decor_pillar_cap",
				Size = Vector3.new(entry.size.X + 1, 0.6, entry.size.Z + 1),
				CFrame = CFrame.new(position + Vector3.new(0, height / 2 + 0.3, 0)),
				Color = map.theme.accent,
				Material = mats.border,
			})
		end
	end
end

-- Spawn gate at the approach point and the base crystal at the end.
local function buildLandmarks(folder, map, waypoints, mats)
	local start = waypoints[1]
	local accent = map.theme.accent

	for _, side in ipairs({ -1, 1 }) do
		makePart(folder, {
			Name = "SpawnPillar",
			Size = Vector3.new(2, 10, 2),
			CFrame = CFrame.new(start + Vector3.new(side * 5, 5.5, 0)),
			Color = accent,
			Material = Enum.Material.Neon,
		})
	end
	makePart(folder, {
		Name = "SpawnLintel",
		Size = Vector3.new(12, 1.6, 2),
		CFrame = CFrame.new(start + Vector3.new(0, 10.6, 0)),
		Color = accent,
		Material = Enum.Material.Neon,
	})

	local gateLabel = Instance.new("BillboardGui")
	gateLabel.Name = "SpawnLabel"
	gateLabel.Size = UDim2.fromOffset(140, 34)
	gateLabel.StudsOffset = Vector3.new(0, 4, 0)
	gateLabel.AlwaysOnTop = true
	gateLabel.MaxDistance = 400
	gateLabel.Parent = folder:FindFirstChild("SpawnLintel")

	local gateText = Instance.new("TextLabel")
	gateText.Size = UDim2.fromScale(1, 1)
	gateText.BackgroundTransparency = 1
	gateText.Font = Enum.Font.Arcade
	gateText.Text = "SPAWN"
	gateText.TextScaled = true
	gateText.TextColor3 = Color3.fromRGB(10, 12, 20)
	gateText.Parent = gateLabel

	-- Base crystal: a floating neon diamond with a point light and a label.
	local base = waypoints[#waypoints]
	-- Metal base plate under the crystal: the visible "home" of the map.
	makePart(folder, {
		Name = "BasePlate",
		Size = Vector3.new(12, 0.6, 12),
		CFrame = CFrame.new(base + Vector3.new(0, 0.3, 0)),
		Color = map.theme.pillar,
		Material = mats.base,
		Reflectance = 0.15,
		CastShadow = true,
	})
	local crystal = makePart(folder, {
		Name = "BaseCrystal",
		Size = Vector3.new(6, 8, 6),
		CFrame = CFrame.new(base + Vector3.new(0, 5, 0)) * CFrame.Angles(0, math.rad(45), 0),
		Color = map.theme.base,
		Material = Enum.Material.Neon,
	})
	crystal:SetAttribute("BaseCrystal", true)

	local light = Instance.new("PointLight")
	light.Brightness = 3
	light.Range = 30
	light.Color = map.theme.base
	light.Parent = crystal

	local baseLabel = Instance.new("BillboardGui")
	baseLabel.Name = "BaseLabel"
	baseLabel.Size = UDim2.fromOffset(140, 34)
	baseLabel.StudsOffset = Vector3.new(0, 7, 0)
	baseLabel.AlwaysOnTop = true
	baseLabel.MaxDistance = 400
	baseLabel.Parent = crystal

	local baseText = Instance.new("TextLabel")
	baseText.Size = UDim2.fromScale(1, 1)
	baseText.BackgroundTransparency = 1
	baseText.Font = Enum.Font.Arcade
	baseText.Text = "BASE"
	baseText.TextScaled = true
	baseText.TextColor3 = map.theme.base
	baseText.Parent = baseLabel

	return crystal
end

-- The map rule is part of the board: a small sign beside the base crystal
-- shows the modifier the server applies on this map. One part and two labels,
-- no light, so the phone budget does not move.
local function buildModifierSign(folder, map, waypoints, mats)
	local base = waypoints[#waypoints]
	local modifier = map.modifier or Maps.NO_MODIFIER
	local sign = makePart(folder, {
		Name = "MapModifier",
		Size = Vector3.new(12, 0.4, 12),
		CFrame = CFrame.new(base + Vector3.new(13, 0.5, 13)),
		Color = map.theme.pillar,
		Material = mats.pad,
		Reflectance = 0.05,
	})
	-- Decoration only: never absorb a placement tap meant for a build pad.
	sign.CanQuery = false
	sign:SetAttribute("ModifierId", modifier.id)

	local surface = Instance.new("SurfaceGui")
	surface.Name = "ModifierLabel"
	surface.Face = Enum.NormalId.Top
	surface.PixelsPerStud = 40
	surface.LightInfluence = 0
	surface.MaxDistance = 420
	surface.Parent = sign

	local plate = Instance.new("Frame")
	plate.Name = "Plate"
	plate.Size = UDim2.fromScale(1, 1)
	plate.BackgroundColor3 = Color3.fromRGB(10, 12, 20)
	plate.BackgroundTransparency = 0.15
	plate.BorderSizePixel = 0
	plate.Parent = surface

	local name = Instance.new("TextLabel")
	name.Name = "Name"
	name.Size = UDim2.new(1, -12, 0.55, 0)
	name.Position = UDim2.fromOffset(6, 4)
	name.BackgroundTransparency = 1
	name.Font = Enum.Font.Arcade
	name.TextScaled = true
	name.TextWrapped = true
	name.TextColor3 = map.theme.accent
	name.Text = string.upper(modifier.name or "MODIFIER")
	name.Parent = plate

	local short = Instance.new("TextLabel")
	short.Name = "Rule"
	short.Size = UDim2.new(1, -12, 0.4, 0)
	short.Position = UDim2.new(0, 6, 0.55, 0)
	short.BackgroundTransparency = 1
	short.Font = Enum.Font.Arcade
	short.TextScaled = true
	short.TextWrapped = true
	short.TextColor3 = Color3.fromRGB(210, 220, 240)
	short.Text = tostring(modifier.short or "")
	short.Parent = plate

	return sign
end

-- Lamps along the path: one every eighth cell, set to the side of the
-- walking line so nothing stands in the enemy lane. Hard cap of 12 lamps and
-- 12 PointLights per map keeps the phone scene cheap.
local LAMP_STEP = 8
local LAMP_LIMIT = 12

local function buildLamps(folder, map, origin, mats)
	local placed = 0
	for index = 1, #map.pathCells, LAMP_STEP do
		if placed >= LAMP_LIMIT then
			break
		end
		local cell = map.pathCells[index]
		if cell then
			local previous = map.pathCells[index - 1]
			local following = map.pathCells[index + 1]
			local dx, dz = 0, 0
			if previous then
				dx, dz = cell[1] - previous[1], cell[2] - previous[2]
			end
			if dx == 0 and dz == 0 and following then
				dx, dz = following[1] - cell[1], following[2] - cell[2]
			end
			if dx ~= 0 or dz ~= 0 then
				local side = (placed % 2 == 0) and 1 or -1
				local base = Vector3.new(
					origin.X + (cell[1] - 0.5) * map.cellSize - dz * side * 3.4,
					GROUND_Y,
					origin.Z + (cell[2] - 0.5) * map.cellSize + dx * side * 3.4
				)
				placed = placed + 1
				makePart(folder, {
					Name = "LampBase",
					Size = Vector3.new(1.6, 0.6, 1.6),
					CFrame = CFrame.new(base + Vector3.new(0, 0.3, 0)),
					Color = map.theme.pillar,
					Material = mats.pad,
				})
				makePart(folder, {
					Name = "LampPole",
					Size = Vector3.new(0.4, 6.2, 0.4),
					CFrame = CFrame.new(base + Vector3.new(0, 3.4, 0)),
					Color = map.theme.pillar,
					Material = mats.lampPole,
					CastShadow = true,
				})
				local head = makePart(folder, {
					Name = "LampHead",
					Size = Vector3.new(1.2, 1.2, 1.2),
					CFrame = CFrame.new(base + Vector3.new(0, 6.8, 0)),
					Color = map.theme.accent,
					Material = Enum.Material.Neon,
				})
				local light = Instance.new("PointLight")
				light.Brightness = 2
				light.Range = 24
				light.Color = map.theme.accent
				light.Parent = head
			end
		end
	end
	return placed
end

-- A visible rim around the 26 x 26 grid: four slabs plus neon corner posts.
-- It sits outside the playable cells and is never tagged as a build cell.
local function buildBorder(folder, map, origin, mats)
	local span = map.width * map.cellSize
	local centreX = origin.X + span / 2
	local centreZ = origin.Z + span / 2
	local height = 2.4
	local thickness = 3

	makePart(folder, {
		Name = "BorderNorth",
		Size = Vector3.new(span + thickness * 2, height, thickness),
		CFrame = CFrame.new(centreX, GROUND_Y + height / 2, origin.Z - thickness / 2),
		Color = map.theme.pillar,
		Material = mats.border,
		CastShadow = true,
	})
	makePart(folder, {
		Name = "BorderSouth",
		Size = Vector3.new(span + thickness * 2, height, thickness),
		CFrame = CFrame.new(centreX, GROUND_Y + height / 2, origin.Z + span + thickness / 2),
		Color = map.theme.pillar,
		Material = mats.border,
		CastShadow = true,
	})
	makePart(folder, {
		Name = "BorderWest",
		Size = Vector3.new(thickness, height, span),
		CFrame = CFrame.new(origin.X - thickness / 2, GROUND_Y + height / 2, centreZ),
		Color = map.theme.pillar,
		Material = mats.border,
		CastShadow = true,
	})
	makePart(folder, {
		Name = "BorderEast",
		Size = Vector3.new(thickness, height, span),
		CFrame = CFrame.new(origin.X + span + thickness / 2, GROUND_Y + height / 2, centreZ),
		Color = map.theme.pillar,
		Material = mats.border,
		CastShadow = true,
	})

	local corners = {
		{ -1, -1 },
		{ 1, -1 },
		{ -1, 1 },
		{ 1, 1 },
	}
	for _, corner in ipairs(corners) do
		makePart(folder, {
			Name = "BorderPost",
			Size = Vector3.new(3, 8, 3),
			CFrame = CFrame.new(
				centreX + corner[1] * (span / 2 + thickness / 2),
				GROUND_Y + 4,
				centreZ + corner[2] * (span / 2 + thickness / 2)
			),
			Color = map.theme.accent,
			Material = Enum.Material.Neon,
			Transparency = 0.1,
		})
	end
end

-- -------------------------------------------------------------- animation --
-- One Heartbeat for every active map (never one loop per map) spins the base
-- crystals and bobs them a little. Cheap: two vector ops per map per frame.
local spinConnection
local spinClock = 0

local function ensureAnimation()
	if spinConnection then
		return
	end
	spinConnection = RunService.Heartbeat:Connect(function(delta)
		spinClock = spinClock + delta
		for _, instance in pairs(activeMaps) do
			local crystal = instance.crystal
			if crystal and crystal.Parent then
				local bob = math.sin(spinClock * 1.6) * 0.4
				crystal.CFrame = CFrame.new(instance.basePos + Vector3.new(0, 5 + bob, 0))
					* CFrame.Angles(0, spinClock * 0.8, 0)
			end
		end
	end)
end

-- ----------------------------------------------------------------- public --
function MapService.cellWorld(mapInstance, x, z)
	if not mapInstance then
		return nil
	end
	return Vector3.new(
		mapInstance.origin.X + (x - 0.5) * mapInstance.cellSize,
		PAD_Y,
		mapInstance.origin.Z + (z - 0.5) * mapInstance.cellSize
	)
end

function MapService.isBuildable(mapInstance, cellKey)
	if not mapInstance or type(cellKey) ~= "string" then
		return false
	end
	if not mapInstance.cells[cellKey] then
		return false
	end
	local x, z = Util.parseCellKey(cellKey)
	if not x then
		return false
	end
	return true, MapService.cellWorld(mapInstance, x, z)
end

function MapService.gridSize(mapInstance)
	if not mapInstance then
		return 0
	end
	return mapInstance.map.width
end

function MapService.current(player)
	return activeMaps[player]
end

function MapService.buildAllLobby()
	-- The lobby is the untouched baseplate plus client UI; nothing to build.
	return nil
end

-- Destroy a player's board and free the slot. Safe to call when no map exists.
function MapService.release(player)
	local instance = activeMaps[player]
	if instance then
		for _, part in ipairs(instance.folder:GetDescendants()) do
			if part:IsA("BasePart") then
				CollectionService:RemoveTag(part, CELL_TAG)
			end
		end
		instance.folder:Destroy()
		activeMaps[player] = nil
	end
	freeSlot(player)
end

-- Build (or rebuild) the board for a player. Returns the map instance and an
-- error string when the server has no free slot.
function MapService.buildFor(player, mapId)
	local map = Maps.get(mapId)
	if not map then
		return nil, "Unknown map"
	end

	MapService.release(player)
	local slot = acquireSlot(player)
	if not slot then
		return nil, "All boards are in use, try again shortly"
	end

	local offset = slotOffset(slot)
	local origin = map.origin + offset

	local folder = Instance.new("Folder")
	folder.Name = string.format("Map_%s_%d", map.id, player.UserId)
	-- The client uses this to find its own board (camera focus, cell filtering).
	folder:SetAttribute("OwnerUserId", player.UserId)
	folder.Parent = mapsRoot()

	local mats = materialsFor(map.style)
	buildGround(folder, map, origin, mats)
	buildPath(folder, map, origin, mats)
	local cells = buildPads(folder, map, origin, mats)
	buildDecor(folder, map, origin, mats)
	buildLamps(folder, map, origin, mats)
	buildBorder(folder, map, origin, mats)

	-- Translate the authored waypoints to this player's slot.
	local waypoints = {}
	for _, point in ipairs(map.waypoints) do
		table.insert(waypoints, point + Vector3.new(offset.X, 0, offset.Z))
	end

	local crystal = buildLandmarks(folder, map, waypoints, mats)
	buildModifierSign(folder, map, waypoints, mats)
	if crystal then
		-- A BasePart marker the client camera can look at.
		crystal:SetAttribute("MapOwner", player.UserId)
	end

	local instance = {
		mapId = map.id,
		map = map,
		slot = slot,
		offset = offset,
		origin = origin,
		cellSize = map.cellSize,
		groundY = GROUND_Y,
		padY = PAD_Y,
		cells = cells,
		waypoints = waypoints,
		startPos = waypoints[1],
		basePos = waypoints[#waypoints],
		folder = folder,
		crystal = crystal,
		owner = player,
	}

	instance.destroy = function()
		MapService.release(player)
	end

	activeMaps[player] = instance
	ensureAnimation()
	return instance
end

-- Find which player owns a map part (used by any server raycast that should be
-- scoped to one board).
function MapService.ownerOf(model)
	if not model then
		return nil
	end
	for player, instance in pairs(activeMaps) do
		if model:IsDescendantOf(instance.folder) then
			return player
		end
	end
	return nil
end

-- Release a board when a player leaves, even if the match logic forgot to.
game:GetService("Players").PlayerRemoving:Connect(function(player)
	MapService.release(player)
end)

return MapService
