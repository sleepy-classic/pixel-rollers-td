--[[
	Maps (ModuleScript, shared)
	--------------------------------------------------------------------------
	Pure data for the three playable maps. No Instances are created here, so
	both the client (camera framing, minimap, placement preview) and the server
	(MapService) can require it.

	Grid
	----
	Each map is a 26 x 26 grid of 8 stud cells.
		'='  path (walked by enemies, never buildable)
		'.'  buildable pad
		'#'  blocked ground / decor
	The path is authored as a list of orthogonal corner cells so a typo cannot
	produce a broken path: `walkPath` fills every cell between the corners and
	`assertMap` checks the result at require time.

	Coordinates
	-----------
	`origin` is the world corner of cell (1,1) (minimum X and Z). A cell (x, z)
	centre is:
		origin + ((x - 0.5) * cellSize, 0, (z - 0.5) * cellSize)
	Waypoints are already in this template world space and the server adds its
	per-player slot offset (see MapService) so two players never share a board.
	The path starts one cell outside the grid (a spawn approach) and ends at the
	base crystal, so enemies walk in from off-screen.
]]

local Maps = {}

local WIDTH = 26
local HEIGHT = 26
local CELL = 8
local PATH_Y = 2.2                       -- waypoint height, above the ground slab
local ORIGIN = Vector3.new(-104, 1, -104)

local function cellCenter(origin, cellSize, x, z)
	return Vector3.new(
		origin.X + (x - 0.5) * cellSize,
		PATH_Y,
		origin.Z + (z - 0.5) * cellSize
	)
end

-- Walk an orthogonal corner list and return every cell on the path, in order.
-- Corners are {x, z} pairs in grid space. Throws on diagonal segments so a bad
-- map definition fails loudly while developing instead of creating a broken path.
local function walkPath(corners)
	local cells = {}
	for index = 1, #corners - 1 do
		local from = corners[index]
		local to = corners[index + 1]
		local stepX = (to[1] > from[1]) and 1 or ((to[1] < from[1]) and -1 or 0)
		local stepZ = (to[2] > from[2]) and 1 or ((to[2] < from[2]) and -1 or 0)
		assert(not (stepX ~= 0 and stepZ ~= 0), "map path segments must be orthogonal")
		assert(stepX ~= 0 or stepZ ~= 0, "map path segment has zero length")

		local x, z = from[1], from[2]
		while true do
			local previous = cells[#cells]
			if not previous or previous[1] ~= x or previous[2] ~= z then
				table.insert(cells, { x, z })
			end
			if x == to[1] and z == to[2] then
				break
			end
			x = x + stepX
			z = z + stepZ
			assert(#cells < WIDTH * HEIGHT, "map path loops forever")
		end
	end
	return cells
end

-- Manhattan BFS distance from the path. 0 = on the path, 1 = touching it.
local function distanceField(pathCells)
	local distance = {}
	local queue = {}
	for _, cell in ipairs(pathCells) do
		local key = cell[1] .. ":" .. cell[2]
		if distance[key] == nil then
			distance[key] = 0
			table.insert(queue, cell)
		end
	end

	local head = 1
	while head <= #queue do
		local cell = queue[head]
		head = head + 1
		local current = distance[cell[1] .. ":" .. cell[2]]
		if current < 2 then
			local neighbours = {
				{ cell[1] + 1, cell[2] },
				{ cell[1] - 1, cell[2] },
				{ cell[1], cell[2] + 1 },
				{ cell[1], cell[2] - 1 },
			}
			for _, neighbour in ipairs(neighbours) do
				local nx, nz = neighbour[1], neighbour[2]
				if nx >= 1 and nx <= WIDTH and nz >= 1 and nz <= HEIGHT then
					local key = nx .. ":" .. nz
					if distance[key] == nil then
						distance[key] = current + 1
						table.insert(queue, { nx, nz })
					end
				end
			end
		end
	end
	return distance
end

-- Turn the distance field into the character grid. The first ring around the
-- path becomes buildable pads (this keeps the build area close to the action
-- and the buildable share inside the 15-25% target). Every third ring cell is
-- dropped so the pads look hand placed instead of a perfect tube.
local function buildGrid(distance, padKeep)
	local rows = {}
	for z = 1, HEIGHT do
		local characters = {}
		for x = 1, WIDTH do
			local d = distance[x .. ":" .. z]
			local character
			if d == 0 then
				character = "="
			elseif d == 1 and ((x * 73856093 + z * 19349663) % 100 < padKeep) then
				character = "."
			else
				character = "#"
			end
			characters[#characters + 1] = character
		end
		rows[z] = table.concat(characters)
	end
	return rows
end

local function gridCell(rows, x, z)
	local row = rows[z]
	if not row then
		return nil
	end
	return string.sub(row, x, x)
end

-- Deterministic decor on blocked cells. Decor never sits on the path or on a pad.
local function buildDecor(rows, theme, style)
	local decor = {}
	for z = 1, HEIGHT do
		for x = 1, WIDTH do
			if gridCell(rows, x, z) == "#" then
				local hash = (x * 7 + z * 11) % 17
				if hash == 0 then
					local kind
					if style == "neon" then
						kind = (x + z) % 3 == 0 and "pillar" or "rock"
					elseif style == "candy" then
						kind = (x * 3 + z) % 2 == 0 and "tree" or "rock"
					else
						kind = (x + z * 2) % 3 == 0 and "crystal" or "rock"
					end
					local size, color
					if kind == "pillar" then
						size = Vector3.new(3, 12 + (hash % 3) * 4, 3)
						color = (hash % 2 == 0) and theme.accent or theme.pillar
					elseif kind == "tree" then
						size = Vector3.new(4, 9, 4)
						color = theme.tree or theme.accent
					elseif kind == "crystal" then
						size = Vector3.new(3, 7, 3)
						color = theme.base
					else
						size = Vector3.new(4, 2 + (hash % 3), 4)
						color = theme.rock or theme.pillar
					end
					table.insert(decor, {
						kind = kind,
						cellX = x,
						cellZ = z,
						size = size,
						color = color,
					})
				end
			end
		end
	end
	return decor
end

-- Build the ordered waypoint list: one approach point outside the grid, then the
-- centre of every corner cell, then the base centre.
local function buildWaypoints(corners, origin, cellSize)
	local points = {}
	local first = corners[1]
	local second = corners[2]
	local dx = second[1] - first[1]
	local dz = second[2] - first[2]
	local length = math.max(math.abs(dx), math.abs(dz))
	local unitX = dx / length
	local unitZ = dz / length

	table.insert(points, cellCenter(origin, cellSize, first[1] - unitX * 2, first[2] - unitZ * 2))
	for _, corner in ipairs(corners) do
		table.insert(points, cellCenter(origin, cellSize, corner[1], corner[2]))
	end
	return points
end

-- Count buildable pads and their share of the grid (used for the map cards).
local function countBuildable(rows)
	local total = 0
	for z = 1, HEIGHT do
		for x = 1, WIDTH do
			if gridCell(rows, x, z) == "." then
				total = total + 1
			end
		end
	end
	return total, total / (WIDTH * HEIGHT)
end

-- Compile one map definition into the final data table and validate it.
local function makeMap(definition)
	local corners = definition.corners
	assert(#corners >= 3, "map " .. definition.id .. " needs at least 3 corners")
	for _, corner in ipairs(corners) do
		assert(corner[1] >= 1 and corner[1] <= WIDTH, "map " .. definition.id .. " corner X out of range")
		assert(corner[2] >= 1 and corner[2] <= HEIGHT, "map " .. definition.id .. " corner Z out of range")
	end

	local pathCells = walkPath(corners)
	local distance = distanceField(pathCells)
	-- padKeep is the percentage of the ring around the path that becomes a
	-- buildable pad. It keeps the pad share between roughly 15% and 25% on
	-- maps with very long paths, and scatters the pads instead of a tube.
	local grid = buildGrid(distance, definition.padKeep or 100)
	local buildable, share = countBuildable(grid)
	local waypoints = buildWaypoints(corners, ORIGIN, CELL)

	assert(#waypoints == #corners + 1, "map " .. definition.id .. " waypoint count mismatch")

	return {
		id = definition.id,
		name = definition.name,
		order = definition.order,
		difficulty = definition.difficulty,
		desc = definition.desc,
		modifier = definition.modifier,
		theme = definition.theme,
		style = definition.style,
		origin = ORIGIN,
		cellSize = CELL,
		width = WIDTH,
		height = HEIGHT,
		grid = grid,
		waypoints = waypoints,
		startCell = { corners[1][1], corners[1][2] },
		baseCell = { corners[#corners][1], corners[#corners][2] },
		pathCells = pathCells,
		buildableCount = buildable,
		buildableShare = share,
		decor = buildDecor(grid, definition.theme, definition.style),
	}
end

-- ---------------------------------------------------------------- map one --
-- Neon Circuit: one long S curve. Two wide lanes, good for splash towers.
Maps.list = {
	makeMap({
		id = "neon",
		name = "Neon Circuit",
		order = 1,
		difficulty = "Easy",
		desc = "A long glitching circuit board. Wide lanes reward splash towers.",
		style = "neon",
		padKeep = 88,
		-- Map modifier: shown on the map card and applied by the server.
		-- enemySpeed / waveCoins / towerDamage are multipliers; burn is a DoT
		-- applied to every enemy when it spawns.
		modifier = {
			id = "overclock",
			name = "OVERCLOCK",
			short = "Enemies move 12% faster.",
			desc = "The circuit overclocks every enemy: +12% move speed, no extra pay.",
			enemySpeed = 1.12,
			waveCoins = 1.0,
			towerDamage = 1.0,
			burn = nil,
		},
		corners = {
			{ 1, 4 }, { 22, 4 }, { 22, 9 }, { 4, 9 }, { 4, 15 }, { 21, 15 }, { 21, 21 }, { 12, 21 },
		},
		-- Map 1 look: grass meadow with clover and dirt patches, a cobbled road,
		-- and a gold rim light. Warm late-afternoon key, cool sky fill.
		theme = {
			ground = Color3.fromRGB(62, 110, 58),
			groundAlt = Color3.fromRGB(100, 80, 54),
			path = Color3.fromRGB(118, 106, 92),
			pathGlow = Color3.fromRGB(255, 206, 120),
			accent = Color3.fromRGB(255, 196, 96),
			pad = Color3.fromRGB(128, 124, 112),
			base = Color3.fromRGB(255, 214, 120),
			pillar = Color3.fromRGB(122, 116, 102),
			rock = Color3.fromRGB(108, 104, 96),
			sky = Color3.fromRGB(120, 160, 190),
			fog = Color3.fromRGB(168, 190, 200),
			tree = Color3.fromRGB(46, 96, 52),
			mood = {
				ambient = Color3.fromRGB(78, 86, 96),
				outdoorAmbient = Color3.fromRGB(168, 170, 160),
				clock = 16.2,
				fogStart = 300,
				fogEnd = 1400,
				atmosphereColor = Color3.fromRGB(210, 214, 200),
				atmosphereDensity = 0.3,
				atmosphereHaze = 1.6,
				key = Color3.fromRGB(255, 214, 170),
				fill = Color3.fromRGB(150, 180, 255),
				rim = Color3.fromRGB(255, 190, 90),
				bloomThreshold = 0.9,
				bloomIntensity = 0.5,
				saturation = 1.1,
				contrast = 1.06,
				exposure = 0.1,
			},
		},
	}),

	-- ------------------------------------------------------------- map two --
	-- Candy Rush: four tight zig-zag turns, short lanes, tight auras.
	makeMap({
		id = "candy",
		name = "Candy Rush",
		order = 2,
		difficulty = "Medium",
		desc = "Four sharp turns through a sugar factory. Chokepoints everywhere.",
		style = "candy",
		padKeep = 85,
		modifier = {
			id = "sugarrush",
			name = "SUGAR RUSH",
			short = "+25% wave coins, towers deal 10% less.",
			desc = "The factory pays well and builds cheap: +25% wave coins, -10% tower damage.",
			enemySpeed = 1.0,
			waveCoins = 1.25,
			towerDamage = 0.9,
			burn = nil,
		},
		corners = {
			{ 1, 3 }, { 20, 3 }, { 20, 8 }, { 6, 8 }, { 6, 13 }, { 20, 13 }, { 20, 18 }, { 5, 18 }, { 5, 23 }, { 13, 23 },
		},
		-- Map 2 look: cut sandstone slabs with cracks and a packed-dirt road with
		-- stone edges. A teal rim light is the one cool accent.
		theme = {
			ground = Color3.fromRGB(196, 166, 120),
			groundAlt = Color3.fromRGB(172, 142, 100),
			path = Color3.fromRGB(146, 116, 84),
			pathGlow = Color3.fromRGB(110, 240, 220),
			accent = Color3.fromRGB(72, 224, 206),
			pad = Color3.fromRGB(176, 160, 132),
			base = Color3.fromRGB(140, 255, 236),
			pillar = Color3.fromRGB(158, 136, 104),
			rock = Color3.fromRGB(146, 126, 102),
			sky = Color3.fromRGB(130, 180, 196),
			fog = Color3.fromRGB(196, 210, 206),
			tree = Color3.fromRGB(74, 128, 88),
			mood = {
				ambient = Color3.fromRGB(96, 92, 82),
				outdoorAmbient = Color3.fromRGB(200, 196, 176),
				clock = 14.0,
				fogStart = 380,
				fogEnd = 1600,
				atmosphereColor = Color3.fromRGB(226, 236, 226),
				atmosphereDensity = 0.28,
				atmosphereHaze = 1.6,
				key = Color3.fromRGB(255, 214, 170),
				fill = Color3.fromRGB(150, 180, 255),
				rim = Color3.fromRGB(80, 226, 210),
				bloomThreshold = 0.9,
				bloomIntensity = 0.5,
				saturation = 1.1,
				contrast = 1.06,
				exposure = 0.1,
			},
		},
	}),

	-- ----------------------------------------------------------- map three --
	-- Volcano Core: a spiral into the caldera. Long, hot, and unforgiving.
	makeMap({
		id = "volcano",
		name = "Volcano Core",
		order = 3,
		difficulty = "Hard",
		desc = "A spiral down into the caldera. Every pad watches the whole climb.",
		style = "volcano",
		padKeep = 62,
		modifier = {
			id = "caldera",
			name = "CALDERA",
			short = "Enemies burn for 8 HP/s for 3 s.",
			desc = "The caldera sets every enemy alight: 8 damage per second for 3 seconds.",
			enemySpeed = 1.0,
			waveCoins = 1.0,
			towerDamage = 1.0,
			burn = { dps = 8, duration = 3 },
		},
		corners = {
			{ 1, 1 }, { 24, 1 }, { 24, 24 }, { 4, 24 }, { 4, 6 }, { 20, 6 }, { 20, 19 }, { 9, 19 },
			{ 9, 11 }, { 15, 11 }, { 15, 15 }, { 12, 15 }, { 12, 13 },
		},
		-- Map 3 look: volcanic rock with glowing seams, a dark road with a hot
		-- edge, and a red-orange rim light. Heavy haze, deep shadow.
		theme = {
			ground = Color3.fromRGB(44, 36, 36),
			groundAlt = Color3.fromRGB(58, 44, 40),
			path = Color3.fromRGB(86, 58, 50),
			pathGlow = Color3.fromRGB(255, 110, 40),
			accent = Color3.fromRGB(255, 120, 52),
			pad = Color3.fromRGB(84, 66, 58),
			base = Color3.fromRGB(255, 190, 90),
			pillar = Color3.fromRGB(78, 60, 54),
			rock = Color3.fromRGB(60, 46, 42),
			sky = Color3.fromRGB(40, 18, 16),
			fog = Color3.fromRGB(90, 36, 24),
			tree = Color3.fromRGB(90, 60, 36),
			mood = {
				ambient = Color3.fromRGB(52, 32, 28),
				outdoorAmbient = Color3.fromRGB(104, 60, 48),
				clock = 17.6,
				fogStart = 180,
				fogEnd = 900,
				atmosphereColor = Color3.fromRGB(140, 64, 40),
				atmosphereDensity = 0.38,
				atmosphereHaze = 1.8,
				key = Color3.fromRGB(255, 214, 170),
				fill = Color3.fromRGB(150, 180, 255),
				rim = Color3.fromRGB(255, 110, 44),
				bloomThreshold = 0.9,
				bloomIntensity = 0.5,
				saturation = 1.1,
				contrast = 1.06,
				exposure = 0.1,
			},
		},
	}),
}

Maps.byId = {}
for _, map in ipairs(Maps.list) do
	Maps.byId[map.id] = map
end

Maps.default = "neon"

-- Never nil: a map without a modifier returns a harmless 1x entry, so the
-- server can multiply by these fields without a nil check at every site.
Maps.NO_MODIFIER = {
	id = "none",
	name = "NO MODIFIER",
	short = "Standard rules.",
	desc = "Standard rules.",
	enemySpeed = 1,
	waveCoins = 1,
	towerDamage = 1,
	burn = nil,
}

function Maps.modifierOf(id)
	local map = Maps.byId[id]
	return (map and map.modifier) or Maps.NO_MODIFIER
end

function Maps.get(id)
	return Maps.byId[id] or Maps.byId[Maps.default]
end

function Maps.cellCenter(map, x, z)
	return cellCenter(map.origin, map.cellSize, x, z)
end

function Maps.gridCell(map, x, z)
	return gridCell(map.grid, x, z)
end

return Maps
