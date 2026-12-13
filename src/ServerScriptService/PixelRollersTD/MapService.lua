--[[
	MapService (ModuleScript, server only)
	--------------------------------------------------------------------------
	Builds map geometry from the pure data in `Maps` and gives every player their
	own board. Two players never share a board: each player gets a slot in a
	5 x 6 slot grid, 360 studs apart, starting at (-720, 0, -720), so maps never
	overlap on the baseplate.

	Look pass (this file)
	---------------------
	The board is built like a small level, not a flat plate:
	  * a textured floor: grass tiles with clover and dirt patches (map 1),
	    sandstone slabs with cracks (map 2), volcanic rock with glowing seams
	    (map 3), every piece a real Material
	  * a real road: stone bed, four cobbles per cell, low edge stones on both
	    sides and a glowing centre dash so the lane reads from the phone camera
	  * a built base: stone platform, gate arch, walls with a cap course,
	    banners, lamps and a glowing core behind the gate (the hero light)
	  * stone build pads with a trim ring and a centre marker
	  * 20+ clutter props per map from 5 kinds, all on blocked cells, never on
	    the walking path
	  * a border wall with a cap course and corner posts

	Bounds: every part is anchored, non-colliding and non-touching. The build
	pad plate is the only part carrying the CollectionService tag "TDBuildCell"
	plus a CellKey attribute, so the client can raycast the real pad. The map
	keeps under 6,000 parts and under 20 lights (checked by tools/maptest.lua and
	by `SelfCheck.art()`).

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

-- Look id per map style. Every map gets a real material per surface: no map
-- part falls back to a flat SmoothPlastic colour.
local LOOK_FOR_STYLE = {
	neon = "grass",
	candy = "sandstone",
	volcano = "volcanic",
}

local STYLES = {
	grass = {
		ground = Enum.Material.Grass,
		groundAlt = Enum.Material.Ground,
		pathBed = Enum.Material.Ground,
		pathStone = Enum.Material.Cobblestone,
		pathEdge = Enum.Material.Slate,
		pad = Enum.Material.Slate,
		padTrim = Enum.Material.Concrete,
		base = Enum.Material.Brick,
		wall = Enum.Material.Brick,
		stone = Enum.Material.Slate,
		wood = Enum.Material.WoodPlanks,
		metal = Enum.Material.Metal,
		leaf = Enum.Material.Grass,
		rock = Enum.Material.Slate,
		cloth = Enum.Material.Fabric,
		props = { "crates", "barrels", "fence", "bush", "rocks" },
	},
	sandstone = {
		ground = Enum.Material.Sandstone,
		groundAlt = Enum.Material.Sand,
		pathBed = Enum.Material.Ground,
		pathStone = Enum.Material.Cobblestone,
		pathEdge = Enum.Material.Slate,
		pad = Enum.Material.Sandstone,
		padTrim = Enum.Material.Concrete,
		base = Enum.Material.Sandstone,
		wall = Enum.Material.Brick,
		stone = Enum.Material.Sandstone,
		wood = Enum.Material.WoodPlanks,
		metal = Enum.Material.Metal,
		leaf = Enum.Material.Grass,
		rock = Enum.Material.Slate,
		cloth = Enum.Material.Fabric,
		props = { "crates", "barrels", "fence", "bush", "sign" },
	},
	volcanic = {
		ground = Enum.Material.Basalt,
		groundAlt = Enum.Material.Rock,
		pathBed = Enum.Material.Basalt,
		pathStone = Enum.Material.Slate,
		pathEdge = Enum.Material.Slate,
		pad = Enum.Material.Slate,
		padTrim = Enum.Material.Concrete,
		base = Enum.Material.Slate,
		wall = Enum.Material.Brick,
		stone = Enum.Material.Slate,
		wood = Enum.Material.WoodPlanks,
		metal = Enum.Material.Metal,
		leaf = Enum.Material.Grass,
		rock = Enum.Material.Basalt,
		cloth = Enum.Material.Fabric,
		props = { "ruins", "rocks", "barrels", "fence", "crates" },
	},
}

local function lookFor(map)
	return STYLES[LOOK_FOR_STYLE[map.style] or "grass"] or STYLES.grass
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

-- One PointLight factory. Lights are budgeted per map, so every call here is
-- deliberate: 10 path lamps + 2 gate lamps + 2 rim lights + 1 core = 15.
local function addLight(parent, color, brightness, range, name)
	local light = Instance.new("PointLight")
	light.Name = name or "MapLight"
	light.Color = color
	light.Brightness = brightness
	light.Range = range
	light.Shadows = false
	light.Parent = parent
	return light
end

-- Blend a colour toward white (positive) or black (negative).
local function shade(color, amount)
	if amount >= 0 then
		return Color3.new(
			color.R + (1 - color.R) * amount,
			color.G + (1 - color.G) * amount,
			color.B + (1 - color.B) * amount
		)
	end
	local factor = 1 + amount
	return Color3.new(color.R * factor, color.G * factor, color.B * factor)
end

local function lift(color, amount)
	return shade(color, amount)
end

-- Deterministic 0..1 value per cell. The maps are data, so the pattern must be
-- identical on every server and every build.
local function hash01(x, z, salt)
	local n = math.abs(x * 73856093 + z * 19349663 + (salt or 0) * 83492791)
	return (n % 1000) / 1000
end

-- Low-frequency hash: cells snap to a `band`-sized block, so the result reads
-- as a patch (dirt, clover, cracks) instead of noise.
local function patch01(x, z, band, salt)
	local bx = math.floor((x - 1) / band) + 1
	local bz = math.floor((z - 1) / band) + 1
	return hash01(bx, bz, salt)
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

local function cellCharacter(map, x, z)
	local row = map.grid[z]
	if not row then
		return nil
	end
	return string.sub(row, x, x)
end

-- ----------------------------------------------------------- map geometry --
-- Ground: one slab under everything, then a textured tile per open cell. Tiles
-- are skipped under the road and under the pads (those surfaces cover them),
-- which keeps the part count low while the whole floor still reads as a surface.
local function buildGround(folder, map, origin, mats)
	local theme = map.theme
	local size = map.width * map.cellSize
	local centre = Vector3.new(origin.X + size / 2, GROUND_Y - 0.5, origin.Z + size / 2)

	makePart(folder, {
		Name = "Ground",
		Size = Vector3.new(size, 1, size),
		CFrame = CFrame.new(centre),
		Color = shade(theme.ground, -0.22),
		Material = mats.ground,
		CanCollide = true,
		CastShadow = true,
	})

	for z = 1, map.height do
		for x = 1, map.width do
			local character = cellCharacter(map, x, z)
			if character == "#" then
				local tileX = origin.X + (x - 0.5) * map.cellSize
				local tileZ = origin.Z + (z - 0.5) * map.cellSize
				local variation = hash01(x, z, 1)
				local color = shade(theme.ground, (variation - 0.5) * 0.16)
				local material = mats.ground
				local height = 0.12

				if map.style == "neon" then
					-- Grass with dirt patches and clover patches, both keyed to a
					-- low-frequency block so they form shapes.
					if patch01(x, z, 3, 3) < 0.2 then
						color = shade(theme.groundAlt, (variation - 0.5) * 0.12)
						material = mats.groundAlt
						height = 0.16
					end
					makePart(folder, {
						Name = "GroundTile",
						Size = Vector3.new(map.cellSize - 0.3, height, map.cellSize - 0.3),
						CFrame = CFrame.new(tileX, GROUND_Y + height / 2, tileZ),
						Color = color,
						Material = material,
					})
					if material == mats.ground and patch01(x, z, 4, 7) < 0.28 then
						for index = 1, 2 do
							local ox = (index == 1) and -1.2 or 1.1
							local oz = (index == 1) and 1.0 or -1.3
							makePart(folder, {
								Name = "Clover",
								Size = Vector3.new(1.2, 0.14, 1.2),
								CFrame = CFrame.new(tileX + ox, GROUND_Y + 0.16, tileZ + oz)
									* CFrame.Angles(0, hash01(x, z, index) * math.pi, 0),
								Color = shade(theme.tree, 0.12),
								Material = mats.leaf,
							})
						end
					end
				elseif map.style == "candy" then
					-- Sandstone slabs: a joint gap between every tile, and a
					-- thin dark crack on some of them.
					makePart(folder, {
						Name = "GroundTile",
						Size = Vector3.new(map.cellSize - 0.34, 0.16, map.cellSize - 0.34),
						CFrame = CFrame.new(tileX, GROUND_Y + 0.08, tileZ),
						Color = shade(theme.ground, (variation - 0.5) * 0.14),
						Material = mats.ground,
					})
					if hash01(x, z, 13) < 0.14 then
						makePart(folder, {
							Name = "Crack",
							Size = Vector3.new(0.36, 0.08, 2.8 + variation * 2),
							CFrame = CFrame.new(tileX, GROUND_Y + 0.18, tileZ)
								* CFrame.Angles(0, hash01(x, z, 17) * math.pi, 0),
							Color = shade(theme.groundAlt, -0.35),
							Material = mats.groundAlt,
						})
						makePart(folder, {
							Name = "Crack",
							Size = Vector3.new(0.3, 0.08, 1.8),
							CFrame = CFrame.new(tileX + 1.4, GROUND_Y + 0.18, tileZ - 1.1)
								* CFrame.Angles(0, hash01(x, z, 19) * math.pi, 0),
							Color = shade(theme.groundAlt, -0.3),
							Material = mats.groundAlt,
						})
					end
				else
					-- Volcanic rock: basalt and rock tiles, plus a glowing seam
					-- on the blocks where the caldera breaks through.
					makePart(folder, {
						Name = "GroundTile",
						Size = Vector3.new(map.cellSize - 0.26, 0.16, map.cellSize - 0.26),
						CFrame = CFrame.new(tileX, GROUND_Y + 0.08, tileZ)
							* CFrame.Angles(0, (hash01(x, z, 23) - 0.5) * 0.1, 0),
						Color = shade(theme.ground, (variation - 0.5) * 0.2),
						Material = (variation > 0.55) and mats.groundAlt or mats.ground,
					})
					if patch01(x, z, 2, 29) < 0.3 then
						local alongX = hash01(x, z, 31) > 0.5
						makePart(folder, {
							Name = "Seam",
							Size = alongX and Vector3.new(map.cellSize - 0.6, 0.07, 0.3)
								or Vector3.new(0.3, 0.07, map.cellSize - 0.6),
							CFrame = CFrame.new(tileX, GROUND_Y + 0.18, tileZ),
							Color = theme.pathGlow,
							Material = Enum.Material.Neon,
							Transparency = 0.1,
						})
					end
				end
			end
		end
	end
end

-- Path: a stone bed per cell, four cobbles on top with a visible joint, a low
-- edge stone on both sides and a glowing centre dash every fifth cell. The
-- raised edges plus the dashes make the lane readable from the top camera.
local function pathDirection(map, index)
	local cell = map.pathCells[index]
	local previous = map.pathCells[index - 1]
	local following = map.pathCells[index + 1]
	if following then
		return following[1] - cell[1], following[2] - cell[2]
	elseif previous then
		return cell[1] - previous[1], cell[2] - previous[2]
	end
	return 1, 0
end

local function buildPath(folder, map, origin, mats)
	local theme = map.theme
	for index, cell in ipairs(map.pathCells) do
		local x, z = cell[1], cell[2]
		local centre = Vector3.new(
			origin.X + (x - 0.5) * map.cellSize,
			GROUND_Y,
			origin.Z + (z - 0.5) * map.cellSize
		)
		local dx, dz = pathDirection(map, index)
		local alongX = dx ~= 0

		makePart(folder, {
			Name = "PathBed",
			Size = Vector3.new(map.cellSize, 0.26, map.cellSize),
			CFrame = CFrame.new(centre.X, GROUND_Y + 0.13, centre.Z),
			Color = shade(theme.path, -0.18),
			Material = mats.pathBed or mats.pathStone,
		})

		for sx = 0, 1 do
			for sz = 0, 1 do
				local variation = hash01(x * 2 + sx, z * 2 + sz, 37)
				makePart(folder, {
					Name = "PathStone",
					Size = Vector3.new(3.5, 0.16, 3.5),
					CFrame = CFrame.new(
						centre.X + (sx == 0 and -1.85 or 1.85),
						GROUND_Y + 0.3,
						centre.Z + (sz == 0 and -1.85 or 1.85)
					),
					Color = shade(theme.path, (variation - 0.45) * 0.24),
					Material = mats.pathStone,
				})
			end
		end

		-- Raised edge stones on both sides of the lane.
		local sideX, sideZ = (alongX and 0 or 1), (alongX and 1 or 0)
		for side = -1, 1, 2 do
			makePart(folder, {
				Name = "PathEdge",
				Size = alongX and Vector3.new(map.cellSize + 0.2, 0.9, 0.8)
					or Vector3.new(0.8, 0.9, map.cellSize + 0.2),
				CFrame = CFrame.new(
					centre.X + sideX * side * (map.cellSize / 2 - 0.35),
					GROUND_Y + 0.45,
					centre.Z + sideZ * side * (map.cellSize / 2 - 0.35)
				),
				Color = theme.pillar,
				Material = mats.pathEdge,
				CastShadow = true,
			})
		end

		if index % 5 == 0 then
			makePart(folder, {
				Name = "PathGlow",
				Size = alongX and Vector3.new(3.2, 0.1, 0.7) or Vector3.new(0.7, 0.1, 3.2),
				CFrame = CFrame.new(centre.X, GROUND_Y + 0.4, centre.Z),
				Color = theme.pathGlow,
				Material = Enum.Material.Neon,
				Transparency = 0.15,
			})
		end
	end
end

-- Build pads: a stone platform, a raised trim ring and a small centre marker,
-- so an empty pad still looks built. Only the plate carries the tag and key.
local function buildPads(folder, map, origin, mats)
	local theme = map.theme
	local cells = {}
	for z = 1, map.height do
		for x = 1, map.width do
			if cellCharacter(map, x, z) == "." then
				local position = Vector3.new(
					origin.X + (x - 0.5) * map.cellSize,
					GROUND_Y + 0.1,
					origin.Z + (z - 0.5) * map.cellSize
				)
				local pad = makePart(folder, {
					Name = "BuildPad",
					Size = Vector3.new(map.cellSize - 1.4, 0.44, map.cellSize - 1.4),
					CFrame = CFrame.new(position),
					Color = lift(theme.pad, 0.06),
					Material = mats.pad,
					Reflectance = 0.02,
					CastShadow = true,
				})
				-- A slab under the plate gives the platform a second step.
				makePart(folder, {
					Name = "PadBase",
					Size = Vector3.new(map.cellSize - 0.9, 0.2, map.cellSize - 0.9),
					CFrame = CFrame.new(position + Vector3.new(0, -0.24, 0)),
					Color = shade(theme.pad, -0.2),
					Material = mats.padTrim,
				})
				-- Trim ring: the buildable rim the player reads at a glance.
				makePart(folder, {
					Name = "PadRim",
					Size = Vector3.new(0.1, map.cellSize - 1.2, map.cellSize - 1.2),
					CFrame = CFrame.new(position + Vector3.new(0, 0.23, 0))
						* CFrame.Angles(0, 0, math.rad(90)),
					Color = theme.accent,
					Material = Enum.Material.Neon,
					Transparency = 0.35,
					Shape = Enum.PartType.Cylinder,
				})
				-- Centre marker: a small diamond on the plate.
				makePart(folder, {
					Name = "PadMarker",
					Size = Vector3.new(1.1, 0.12, 1.1),
					CFrame = CFrame.new(position + Vector3.new(0, 0.26, 0))
						* CFrame.Angles(0, math.rad(45), 0),
					Color = lift(theme.pad, 0.3),
					Material = Enum.Material.Concrete,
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
	local theme = map.theme
	for _, entry in ipairs(map.decor) do
		local height = entry.size.Y
		local position = Vector3.new(
			origin.X + (entry.cellX - 0.5) * map.cellSize,
			GROUND_Y,
			origin.Z + (entry.cellZ - 0.5) * map.cellSize
		)
		if entry.kind == "tree" then
			makePart(folder, {
				Name = "Decor_tree_trunk",
				Size = Vector3.new(entry.size.X * 0.45, height, entry.size.Z * 0.45),
				CFrame = CFrame.new(position + Vector3.new(0, height / 2, 0)),
				Color = shade(theme.groundAlt, -0.15),
				Material = mats.wood,
				CastShadow = true,
			})
			for level = 1, 3 do
				local span = entry.size.X + 2.6 - level * 0.7
				makePart(folder, {
					Name = "Decor_tree_canopy",
					Size = Vector3.new(span, 1.8, span),
					CFrame = CFrame.new(position + Vector3.new(0, height + level * 1.3, 0))
						* CFrame.Angles(0, level * 0.6, 0),
					Color = shade(entry.color, (level - 2) * 0.08),
					Material = mats.leaf,
					CastShadow = true,
				})
			end
		elseif entry.kind == "crystal" then
			makePart(folder, {
				Name = "Decor_crystal_base",
				Size = Vector3.new(entry.size.X + 1.6, 0.5, entry.size.Z + 1.6),
				CFrame = CFrame.new(position + Vector3.new(0, 0.25, 0)),
				Color = theme.pillar,
				Material = mats.stone,
			})
			for shard = 1, 3 do
				local s = (shard == 1) and 1 or 0.55
				makePart(folder, {
					Name = "Decor_crystal",
					Size = Vector3.new(entry.size.X * s, entry.size.Y * s, entry.size.Z * s),
					CFrame = CFrame.new(position + Vector3.new(
						(shard == 2 and -1.4) or (shard == 3 and 1.4) or 0,
						0.5 + entry.size.Y * s / 2,
						(shard == 2 and 1.2) or (shard == 3 and -1.2) or 0
					)) * CFrame.Angles(0, math.rad(45), 0),
					Color = entry.color,
					Material = Enum.Material.Glass,
					Reflectance = 0.08,
					Transparency = 0.15,
					CastShadow = true,
				})
			end
		elseif entry.kind == "pillar" then
			makePart(folder, {
				Name = "Decor_pillar_base",
				Size = Vector3.new(entry.size.X + 1.2, 0.8, entry.size.Z + 1.2),
				CFrame = CFrame.new(position + Vector3.new(0, 0.4, 0)),
				Color = theme.pillar,
				Material = mats.stone,
			})
			makePart(folder, {
				Name = "Decor_pillar",
				Size = entry.size,
				CFrame = CFrame.new(position + Vector3.new(0, height / 2 + 0.8, 0)),
				Color = entry.color,
				Material = mats.stone,
				CastShadow = true,
			})
			makePart(folder, {
				Name = "Decor_pillar_cap",
				Size = Vector3.new(entry.size.X + 1, 0.7, entry.size.Z + 1),
				CFrame = CFrame.new(position + Vector3.new(0, height + 1.1, 0)),
				Color = theme.accent,
				Material = mats.metal,
			})
		else
			-- Rocks: a two-part cluster instead of one box.
			for shard = 1, 2 do
				makePart(folder, {
					Name = "Decor_rock",
					Size = Vector3.new(
						entry.size.X * (shard == 1 and 1 or 0.7),
						entry.size.Y * (shard == 1 and 1 or 0.65),
						entry.size.Z * (shard == 1 and 1 or 0.7)
					),
					CFrame = CFrame.new(position + Vector3.new(
						shard == 1 and 0 or 1.6,
						(shard == 1 and entry.size.Y / 2 or entry.size.Y * 0.32),
						shard == 1 and 0 or 1.2
					)) * CFrame.Angles(0, hash01(entry.cellX, entry.cellZ, shard) * math.pi, 0),
					Color = shade(entry.color, (shard - 1) * 0.06),
					Material = mats.rock,
					CastShadow = true,
				})
			end
		end
	end
end

-- Lamps along the road: one every eighth cell, set beside the lane (never on
-- it) and only where the side cell is blocked, so a pad is never covered.
-- Hard cap of 10 lamps = 10 PointLights per map.
local LAMP_STEP = 5
local LAMP_LIMIT = 10

local function buildLamps(folder, map, origin, mats)
	local theme = map.theme
	local placed = 0
	for index = 1, #map.pathCells, LAMP_STEP do
		if placed >= LAMP_LIMIT then
			break
		end
		local cell = map.pathCells[index]
		if cell then
			local dx, dz = pathDirection(map, index)
			local alongX = dx ~= 0
			local sideX, sideZ = (alongX and 0 or 1), (alongX and 1 or 0)
			local side = (placed % 2 == 0) and 1 or -1
			local sideCellX = cell[1] + sideX * side
			local sideCellZ = cell[2] + sideZ * side
			if cellCharacter(map, sideCellX, sideCellZ) == "#" then
				local base = Vector3.new(
					origin.X + (cell[1] - 0.5) * map.cellSize + sideX * side * 5.4,
					GROUND_Y,
					origin.Z + (cell[2] - 0.5) * map.cellSize + sideZ * side * 5.4
				)
				placed = placed + 1
				makePart(folder, {
					Name = "LampBase",
					Size = Vector3.new(2, 0.6, 2),
					CFrame = CFrame.new(base + Vector3.new(0, 0.3, 0)),
					Color = theme.pillar,
					Material = mats.stone,
					CastShadow = true,
				})
				makePart(folder, {
					Name = "LampPole",
					Size = Vector3.new(0.4, 6, 0.4),
					CFrame = CFrame.new(base + Vector3.new(0, 3.4, 0)),
					Color = shade(theme.pillar, -0.15),
					Material = mats.metal,
					CastShadow = true,
				})
				makePart(folder, {
					Name = "LampFrame",
					Size = Vector3.new(1.4, 0.3, 1.4),
					CFrame = CFrame.new(base + Vector3.new(0, 6.2, 0)),
					Color = shade(theme.pillar, -0.25),
					Material = mats.metal,
				})
				local head = makePart(folder, {
					Name = "LampHead",
					Size = Vector3.new(1, 1.1, 1),
					CFrame = CFrame.new(base + Vector3.new(0, 6.85, 0)),
					Color = theme.accent,
					Material = Enum.Material.Neon,
				})
				addLight(head, theme.accent, 2, 24, "LampLight")
			end
		end
	end
	return placed
end

-- Border: a brick wall with a cap course, buttresses on the outside and stone
-- corner posts with a neon lantern. It sits outside the playable cells and is
-- never tagged as a build cell.
local function buildBorder(folder, map, origin, mats)
	local theme = map.theme
	local span = map.width * map.cellSize
	local centreX = origin.X + span / 2
	local centreZ = origin.Z + span / 2
	local height = 3.2
	local thickness = 3

	local edges = {
		{ name = "BorderNorth", size = Vector3.new(span + thickness * 2, height, thickness), x = centreX, z = origin.Z - thickness / 2 },
		{ name = "BorderSouth", size = Vector3.new(span + thickness * 2, height, thickness), x = centreX, z = origin.Z + span + thickness / 2 },
		{ name = "BorderWest", size = Vector3.new(thickness, height, span), x = origin.X - thickness / 2, z = centreZ },
		{ name = "BorderEast", size = Vector3.new(thickness, height, span), x = origin.X + span + thickness / 2, z = centreZ },
	}
	for _, edge in ipairs(edges) do
		makePart(folder, {
			Name = edge.name,
			Size = edge.size,
			CFrame = CFrame.new(edge.x, GROUND_Y + height / 2, edge.z),
			Color = theme.pillar,
			Material = mats.wall,
			CastShadow = true,
		})
		makePart(folder, {
			Name = edge.name .. "_Cap",
			Size = Vector3.new(edge.size.X + 0.5, 0.6, edge.size.Z + 0.5),
			CFrame = CFrame.new(edge.x, GROUND_Y + height + 0.3, edge.z),
			Color = lift(theme.pillar, 0.12),
			Material = mats.stone,
			CastShadow = true,
		})
	end

	local corners = {
		{ -1, -1 },
		{ 1, -1 },
		{ -1, 1 },
		{ 1, 1 },
	}
	for _, corner in ipairs(corners) do
		local px = centreX + corner[1] * (span / 2 + thickness / 2)
		local pz = centreZ + corner[2] * (span / 2 + thickness / 2)
		makePart(folder, {
			Name = "BorderPost",
			Size = Vector3.new(3.2, 7, 3.2),
			CFrame = CFrame.new(px, GROUND_Y + 3.5, pz),
			Color = theme.pillar,
			Material = mats.stone,
			CastShadow = true,
		})
		makePart(folder, {
			Name = "BorderPostCap",
			Size = Vector3.new(4, 0.8, 4),
			CFrame = CFrame.new(px, GROUND_Y + 7.4, pz),
			Color = lift(theme.pillar, 0.16),
			Material = mats.stone,
		})
		makePart(folder, {
			Name = "BorderLantern",
			Size = Vector3.new(1.1, 1.1, 1.1),
			CFrame = CFrame.new(px, GROUND_Y + 8.4, pz),
			Color = theme.accent,
			Material = Enum.Material.Neon,
		})
	end
end

-- ------------------------------------------------------- landmarks / base --
-- Spawn gate at the approach point and the built base at the end. The base is
-- a real structure: platform, gate pillars, arch, walls with a cap course,
-- banners, lamps and the glowing core behind the gate (the hero light).
local function buildLandmarks(folder, map, waypoints, mats)
	local theme = map.theme
	local mood = theme.mood or {}
	local start = waypoints[1]
	local second = waypoints[2] or (start + Vector3.new(1, 0, 0))
	local spawnDir = (second - start).Unit

	-- Spawn gate: stone pillars, caps and a lintel over the lane.
	local spawnFrame = CFrame.lookAt(
		Vector3.new(start.X, GROUND_Y, start.Z),
		Vector3.new(start.X, GROUND_Y, start.Z) + spawnDir
	)
	local function spawnPart(name, size, offset, color, material)
		return makePart(folder, {
			Name = name,
			Size = size,
			CFrame = spawnFrame * CFrame.new(offset.X, offset.Y, offset.Z),
			Color = color,
			Material = material,
			CastShadow = true,
		})
	end
	for side = -1, 1, 2 do
		spawnPart("SpawnBase", Vector3.new(3.4, 0.8, 3.4), Vector3.new(side * 5.6, 0.4, 0), theme.pillar, mats.stone)
		spawnPart("SpawnPillar", Vector3.new(2.4, 10, 2.4), Vector3.new(side * 5.6, 5.6, 0), theme.pillar, mats.stone)
		spawnPart("SpawnPillarCap", Vector3.new(3.2, 0.8, 3.2), Vector3.new(side * 5.6, 10.9, 0), lift(theme.pillar, 0.14), mats.stone)
		spawnPart("SpawnGlow", Vector3.new(0.3, 7, 0.3), Vector3.new(side * 4.2, 5.6, 0), theme.accent, Enum.Material.Neon)
	end
	spawnPart("SpawnLintel", Vector3.new(12.8, 1.8, 2.6), Vector3.new(0, 10.9, 0), theme.pillar, mats.stone)
	spawnPart("SpawnLintelCap", Vector3.new(13.6, 0.5, 3.2), Vector3.new(0, 11.95, 0), lift(theme.pillar, 0.14), mats.stone)

	local gateLabel = Instance.new("BillboardGui")
	gateLabel.Name = "SpawnLabel"
	gateLabel.Size = UDim2.fromOffset(140, 34)
	gateLabel.StudsOffset = Vector3.new(0, 2.2, 0)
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

	local base = waypoints[#waypoints]
	local previous = waypoints[#waypoints - 1] or (base - Vector3.new(1, 0, 0))
	local inDir = (base - previous).Unit
	-- The gate faces the incoming lane, so the camera at spawn looks at its face.
	local baseFrame = CFrame.lookAt(
		Vector3.new(base.X, GROUND_Y, base.Z),
		Vector3.new(base.X, GROUND_Y, base.Z) + inDir * -1
	)
	local function basePart(name, size, offset, color, material)
		return makePart(folder, {
			Name = name,
			Size = size,
			CFrame = baseFrame * CFrame.new(offset.X, offset.Y, offset.Z),
			Color = color,
			Material = material,
			CastShadow = true,
		})
	end

	-- Contact shadow: a soft dark plate under the whole structure.
	local baseShadow = basePart("BaseShadow", Vector3.new(15, 0.08, 15), Vector3.new(0, 0.06, 0), Color3.fromRGB(6, 8, 10), Enum.Material.Slate)
	baseShadow.Transparency = 0.55
	baseShadow.CanQuery = false
	basePart("BaseStep", Vector3.new(14, 0.7, 14), Vector3.new(0, 0.35, 0), theme.pillar, mats.stone)
	basePart("BasePlatform", Vector3.new(12, 0.6, 12), Vector3.new(0, 0.95, 0), lift(theme.pillar, 0.08), mats.base)

	-- Gate pillars with a stone surround.
	for side = -1, 1, 2 do
		basePart("BaseGateBase", Vector3.new(3.2, 1, 3.2), Vector3.new(side * 4.4, 1.7, 3.6), theme.pillar, mats.stone)
		basePart("BaseGatePillar", Vector3.new(2.4, 7, 2.4), Vector3.new(side * 4.4, 5.7, 3.6), lift(theme.pillar, 0.05), mats.base)
		basePart("BaseGateCap", Vector3.new(3.0, 0.7, 3.0), Vector3.new(side * 4.4, 9.5, 3.6), theme.accent, mats.metal)
		-- Side walls with a brick face and a cap course.
		basePart("BaseWall", Vector3.new(4.8, 4.4, 1.3), Vector3.new(side * 7.0, 3.5, 3.6), theme.pillar, mats.wall)
		basePart("BaseWallCap", Vector3.new(5.2, 0.6, 1.7), Vector3.new(side * 7.0, 5.9, 3.6), lift(theme.pillar, 0.18), mats.stone)
		-- Banner: metal pole, cloth panel and a neon finial.
		basePart("BaseBannerPole", Vector3.new(0.3, 6.6, 0.3), Vector3.new(side * 5.6, 5.4, 4.4), shade(theme.pillar, -0.25), mats.metal)
		basePart("BaseBanner", Vector3.new(1.8, 2.8, 0.16), Vector3.new(side * 6.5, 6.2, 4.4), theme.accent, mats.cloth)
		basePart("BaseBannerTip", Vector3.new(0.5, 0.5, 0.5), Vector3.new(side * 5.6, 8.8, 4.4), theme.base, Enum.Material.Neon)
		-- Gate lamps: warm light at the door.
		local lampPost = basePart("BaseLamp", Vector3.new(0.3, 4.8, 0.3), Vector3.new(side * 6.8, 3.2, 6.2), shade(theme.pillar, -0.3), mats.metal)
		local lampHead = basePart("BaseLampHead", Vector3.new(1, 1.1, 1), Vector3.new(side * 6.8, 5.8, 6.2), Color3.fromRGB(255, 214, 150), Enum.Material.Neon)
		addLight(lampHead, Color3.fromRGB(255, 214, 150), 2.2, 26, "GateLight")
		lampPost.CanQuery = false
		-- Rim light: the one coloured edge light of this map.
		if mood.rim then
			local rim = basePart("BaseRim", Vector3.new(0.7, 0.7, 0.7), Vector3.new(side * 3.4, 8.2, 3.6), mood.rim, Enum.Material.Neon)
			addLight(rim, mood.rim, 1.6, 28, "RimLight")
		end
	end

	-- Arch over the gate: two angled stones and a keystone.
	local archLeft = basePart("BaseArchL", Vector3.new(3.0, 1.1, 1.4), Vector3.new(-2.2, 9.2, 3.6), theme.pillar, mats.stone)
	archLeft.CFrame = baseFrame * CFrame.new(-2.2, 9.2, 3.6) * CFrame.Angles(0, 0, math.rad(28))
	basePart("BaseArchTop", Vector3.new(4.2, 1.2, 1.5), Vector3.new(0, 10.1, 3.6), lift(theme.pillar, 0.1), mats.stone)
	local archRight = basePart("BaseArchR", Vector3.new(3.0, 1.1, 1.4), Vector3.new(2.2, 9.2, 3.6), theme.pillar, mats.stone)
	archRight.CFrame = baseFrame * CFrame.new(2.2, 9.2, 3.6) * CFrame.Angles(0, 0, math.rad(-28))
	basePart("BaseKeystone", Vector3.new(1.2, 1.3, 1.6), Vector3.new(0, 10.1, 4.2), theme.accent, mats.metal)

	-- Hero core behind the gate: a big neon diamond with the strongest light
	-- on the map. The animated BaseCrystal stays at base + Y5 (the game camera
	-- and the server animation both use that part).
	basePart("BaseCoreHousing", Vector3.new(5, 2, 5), Vector3.new(0, 1.4, -2.2), theme.pillar, mats.stone)
	basePart("BaseCoreRing", Vector3.new(5.2, 0.3, 5.2), Vector3.new(0, 2.4, -2.2), theme.base, Enum.Material.Neon)
	local core = basePart("BaseCore", Vector3.new(3.4, 4.4, 3.4), Vector3.new(0, 4.4, -2.2), theme.base, Enum.Material.Neon)
	core.CFrame = baseFrame * CFrame.new(0, 4.4, -2.2) * CFrame.Angles(0, math.rad(45), 0)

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

	addLight(crystal, map.theme.base, 4, 42, "CoreLight")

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
-- shows the modifier the server applies on this map. One post, one plate and
-- two labels, no light.
local function buildModifierSign(folder, map, waypoints, mats)
	local base = waypoints[#waypoints]
	local modifier = map.modifier or Maps.NO_MODIFIER
	local signPos = base + Vector3.new(13, 0, 13)

	makePart(folder, {
		Name = "ModifierPost",
		Size = Vector3.new(0.4, 4.4, 0.4),
		CFrame = CFrame.new(signPos + Vector3.new(0, 2.2, 0)),
		Color = shade(map.theme.pillar, -0.2),
		Material = mats.metal,
		CastShadow = true,
	})
	local sign = makePart(folder, {
		Name = "MapModifier",
		Size = Vector3.new(6.4, 4.2, 0.4),
		CFrame = CFrame.new(signPos + Vector3.new(0, 5.6, 0)) * CFrame.Angles(0, math.rad(-45), 0),
		Color = map.theme.pillar,
		Material = mats.wood,
		Reflectance = 0.05,
		CastShadow = true,
	})
	-- Decoration only: never absorb a placement tap meant for a build pad.
	sign.CanQuery = false
	sign:SetAttribute("ModifierId", modifier.id)

	local frame = makePart(folder, {
		Name = "ModifierFrame",
		Size = Vector3.new(7.0, 4.8, 0.25),
		CFrame = sign.CFrame * CFrame.new(0, 0, 0.22),
		Color = shade(map.theme.pillar, -0.35),
		Material = mats.metal,
	})
	frame.CanQuery = false

	local surface = Instance.new("SurfaceGui")
	surface.Name = "ModifierLabel"
	surface.Face = Enum.NormalId.Front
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

-- ---------------------------------------------------------------- clutter --
-- Prop builders. Every prop is built from the shape kit (boxes, cylinders,
-- balls) and carries `Clutter` on each part, so the art check can count kinds
-- and pieces. Props go on blocked cells only, never on the road.
local function propPart(folder, name, size, cframe, color, material, kind, shape)
	local part = makePart(folder, {
		Name = name,
		Size = size,
		CFrame = cframe,
		Color = color,
		Material = material,
		Shape = shape,
		CastShadow = true,
	})
	part:SetAttribute("Clutter", kind)
	return part
end

local PROPS = {}

function PROPS.crates(folder, at, mats, theme, yaw)
	local frame = CFrame.new(at) * CFrame.Angles(0, yaw, 0)
	local kind = "crates"
	propPart(folder, "Prop_crates", Vector3.new(2.4, 2.4, 2.4), frame * CFrame.new(0, 1.2, 0), theme.groundAlt, mats.wood, kind)
	propPart(folder, "Prop_crates_band", Vector3.new(2.55, 0.22, 2.55), frame * CFrame.new(0, 1.85, 0), shade(theme.pillar, -0.3), mats.metal, kind)
	propPart(folder, "Prop_crates_band", Vector3.new(2.55, 0.22, 2.55), frame * CFrame.new(0, 2.35, 0), shade(theme.pillar, -0.3), mats.metal, kind)
	propPart(folder, "Prop_crates_top", Vector3.new(1.7, 1.7, 1.7), frame * CFrame.new(0.2, 3.15, -0.2) * CFrame.Angles(0, math.rad(24), 0), shade(theme.groundAlt, 0.08), mats.wood, kind)
end

function PROPS.barrels(folder, at, mats, theme, yaw)
	local frame = CFrame.new(at) * CFrame.Angles(0, yaw, 0)
	local kind = "barrels"
	propPart(folder, "Prop_barrels", Vector3.new(2.2, 1.5, 1.5), frame * CFrame.new(0, 1.1, 0) * CFrame.Angles(0, 0, math.rad(90)), theme.groundAlt, mats.wood, kind, Enum.PartType.Cylinder)
	for band = 1, 2 do
		propPart(folder, "Prop_barrels_hoop", Vector3.new(0.18, 1.62, 1.62), frame * CFrame.new(0, 0.55 + band * 0.55, 0) * CFrame.Angles(0, 0, math.rad(90)), shade(theme.pillar, -0.3), mats.metal, kind, Enum.PartType.Cylinder)
	end
	propPart(folder, "Prop_barrels", Vector3.new(2.0, 1.3, 1.3), frame * CFrame.new(1.7, 1.0, 1.1) * CFrame.Angles(0, 0, math.rad(90)), shade(theme.groundAlt, 0.06), mats.wood, kind, Enum.PartType.Cylinder)
end

function PROPS.fence(folder, at, mats, theme, yaw)
	local frame = CFrame.new(at) * CFrame.Angles(0, yaw, 0)
	local kind = "fence"
	for side = -1, 1, 2 do
		propPart(folder, "Prop_fence_post", Vector3.new(0.4, 2.6, 0.4), frame * CFrame.new(side * 2.1, 1.3, 0), theme.groundAlt, mats.wood, kind)
	end
	for rail = 1, 2 do
		propPart(folder, "Prop_fence_rail", Vector3.new(4.4, 0.3, 0.2), frame * CFrame.new(0, 0.8 + rail * 0.7, 0), shade(theme.groundAlt, 0.08), mats.wood, kind)
	end
end

function PROPS.bush(folder, at, mats, theme, yaw)
	local frame = CFrame.new(at) * CFrame.Angles(0, yaw, 0)
	local kind = "bush"
	propPart(folder, "Prop_bush", Vector3.new(2.4, 2.0, 2.4), frame * CFrame.new(0, 1.0, 0), theme.tree, mats.leaf, kind, Enum.PartType.Ball)
	propPart(folder, "Prop_bush", Vector3.new(1.5, 1.4, 1.5), frame * CFrame.new(1.3, 0.7, 0.8), shade(theme.tree, 0.1), mats.leaf, kind, Enum.PartType.Ball)
	propPart(folder, "Prop_bush", Vector3.new(1.2, 1.1, 1.2), frame * CFrame.new(-1.1, 0.6, -0.7), shade(theme.tree, -0.08), mats.leaf, kind, Enum.PartType.Ball)
end

function PROPS.rocks(folder, at, mats, theme, yaw)
	local frame = CFrame.new(at) * CFrame.Angles(0, yaw, 0)
	local kind = "rocks"
	propPart(folder, "Prop_rocks", Vector3.new(2.4, 1.6, 2.0), frame * CFrame.new(0, 0.8, 0), theme.rock, mats.rock, kind)
	propPart(folder, "Prop_rocks", Vector3.new(1.4, 1.0, 1.2), frame * CFrame.new(1.5, 0.5, -0.9) * CFrame.Angles(0, math.rad(35), 0), shade(theme.rock, 0.08), mats.rock, kind)
	propPart(folder, "Prop_rocks", Vector3.new(0.8, 0.6, 0.8), frame * CFrame.new(-1.2, 0.3, 1.1) * CFrame.Angles(0, math.rad(-20), 0), shade(theme.rock, -0.1), mats.rock, kind)
end

function PROPS.ruins(folder, at, mats, theme, yaw)
	local frame = CFrame.new(at) * CFrame.Angles(0, yaw, 0)
	local kind = "ruins"
	propPart(folder, "Prop_ruins_column", Vector3.new(1.6, 4.4, 1.6), frame * CFrame.new(0, 2.2, 0), theme.pillar, mats.stone, kind)
	propPart(folder, "Prop_ruins_cap", Vector3.new(2.6, 0.6, 2.6), frame * CFrame.new(1.4, 0.5, 1.0) * CFrame.Angles(0, math.rad(28), 0), lift(theme.pillar, 0.1), mats.stone, kind)
	propPart(folder, "Prop_ruins_rubble", Vector3.new(1.6, 0.8, 1.4), frame * CFrame.new(-1.4, 0.4, -1.1) * CFrame.Angles(0, math.rad(-32), 0), shade(theme.pillar, -0.12), mats.rock, kind)
	propPart(folder, "Prop_ruins_rubble", Vector3.new(0.9, 0.6, 0.8), frame * CFrame.new(0.8, 0.3, -1.6) * CFrame.Angles(0, math.rad(14), 0), shade(theme.pillar, 0.05), mats.rock, kind)
end

function PROPS.sign(folder, at, mats, theme, yaw)
	local frame = CFrame.new(at) * CFrame.Angles(0, yaw, 0)
	local kind = "sign"
	propPart(folder, "Prop_sign_post", Vector3.new(0.3, 3.4, 0.3), frame * CFrame.new(0, 1.7, 0), shade(theme.pillar, -0.25), mats.metal, kind)
	propPart(folder, "Prop_sign_board", Vector3.new(2.8, 1.5, 0.24), frame * CFrame.new(0, 3.1, 0) * CFrame.Angles(0, math.rad(18), 0), theme.groundAlt, mats.wood, kind)
	propPart(folder, "Prop_sign_glow", Vector3.new(0.7, 0.3, 0.28), frame * CFrame.new(0, 3.1, 0.16) * CFrame.Angles(0, math.rad(18), 0), theme.accent, Enum.Material.Neon, kind)
end

local function buildClutter(folder, map, origin, mats)
	local theme = map.theme
	local kinds = mats.props
	local reserved = {}
	for _, entry in ipairs(map.decor) do
		reserved[entry.cellX .. ":" .. entry.cellZ] = true
	end
	local base = map.baseCell
	local spawn = map.startCell

	local candidates = {}
	for z = 2, map.height - 1 do
		for x = 2, map.width - 1 do
			if cellCharacter(map, x, z) == "#" and not reserved[x .. ":" .. z] then
				local fromBase = math.abs(x - base[1]) + math.abs(z - base[2])
				local fromSpawn = math.abs(x - spawn[1]) + math.abs(z - spawn[2])
				if fromBase > 5 and fromSpawn > 3 then
					local score = hash01(x, z, 53)
					if score < 0.32 then
						table.insert(candidates, { x = x, z = z, score = score })
					end
				end
			end
		end
	end
	table.sort(candidates, function(a, b)
		return a.score < b.score
	end)

	local placed = 0
	local used = {}
	local target = math.min(22, #candidates)
	for _, candidate in ipairs(candidates) do
		if placed >= target then
			break
		end
		local free = true
		for dz = -2, 2 do
			for dx = -2, 2 do
				if used[(candidate.x + dx) .. ":" .. (candidate.z + dz)] then
					free = false
				end
			end
		end
		if free then
			local at = Vector3.new(
				origin.X + (candidate.x - 0.5) * map.cellSize,
				GROUND_Y + 0.1,
				origin.Z + (candidate.z - 0.5) * map.cellSize
			)
			local kind = kinds[(placed % #kinds) + 1]
			local builder = PROPS[kind] or PROPS.rocks
			builder(folder, at, mats, theme, hash01(candidate.x, candidate.z, 59) * math.pi * 2)
			-- Contact shadow under the prop.
			local shadow = makePart(folder, {
				Name = "PropShadow",
				Size = Vector3.new(5.2, 0.06, 5.2),
				CFrame = CFrame.new(at.X, GROUND_Y + 0.14, at.Z),
				Color = Color3.fromRGB(8, 10, 12),
				Material = Enum.Material.Slate,
				Transparency = 0.6,
			})
			shadow.CanQuery = false
			used[candidate.x .. ":" .. candidate.z] = true
			placed = placed + 1
		end
	end
	return placed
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
	local mats = lookFor(map)

	local folder = Instance.new("Folder")
	folder.Name = string.format("Map_%s_%d", map.id, player.UserId)
	-- The client uses this to find its own board (camera focus, cell filtering).
	folder:SetAttribute("OwnerUserId", player.UserId)
	folder.Parent = mapsRoot()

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
	buildClutter(folder, map, origin, mats)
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
