--[[
	PlacementService (ModuleScript, server only)
	--------------------------------------------------------------------------
	Validates and performs everything the player can do with a placed tower:

	  * placement (loadout ownership, coins, buildable cell, occupied cell,
	    tower cap, running match)
	  * visual tower build (chunky voxel parts, no uploaded images)
	  * upgrade / sell / targeting, delegated to CombatService so there is a
	    single owner of combat state
	  * per-player occupancy table so two towers can never share a cell

	The client sends only `towerId` and `cellKey`. Every number that matters
	(cost, cell validity, ownership) is resolved here.
]]

local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Util = require(Shared:WaitForChild("Util"))
local Towers = require(Shared:WaitForChild("Towers"))
local DataService = require(script.Parent.DataService)
local EconomyService = require(script.Parent.EconomyService)
local CombatService = require(script.Parent.CombatService)
local WaveService = require(script.Parent.WaveService)
local MapService = require(script.Parent.MapService)

local PlacementService = {}

local occupied = {}      -- [Player] = { [cellKey] = towerUid }
local uidCounter = 0

local CELL_TAG = "TDBuildCell"
local TOWER_TAG = "TDTower"

local function nextUid()
	uidCounter += 1
	return uidCounter
end

-- MapService stores `true` in `cells`, so the part is found once per board and
-- cached. Placement then costs a table lookup, not a scan of every tagged part.
local cellPartCache = setmetatable({}, { __mode = "k" }) -- [board folder] = { [cellKey] = part }

local function boardCellIndex(mapInstance)
	local cached = cellPartCache[mapInstance.folder]
	if cached then
		return cached
	end
	local index = {}
	for _, part in ipairs(CollectionService:GetTagged(CELL_TAG)) do
		if part:IsDescendantOf(mapInstance.folder) then
			local key = part:GetAttribute("CellKey")
			if key then
				index[key] = part
			end
		end
	end
	cellPartCache[mapInstance.folder] = index
	return index
end

-- Find the visual build pad for a cell so we can flag it as occupied for the
-- client preview.
local function cellPart(mapInstance, cellKey)
	local entry = mapInstance.cells[cellKey]
	if typeof(entry) == "Instance" then
		return entry
	end
	return boardCellIndex(mapInstance)[cellKey]
end

-- ------------------------------------------------------------------ building --
-- Build one tower model: a ringed pad, a footing, a body, a head or barrel,
-- and one glowing accent. Chunky blocks keep the pixel look; real Materials
-- (Concrete, Metal, Slate, Neon) stop it reading as flat plastic. Shapes stay
-- under 16 parts, so ten towers on screen stay cheap.
local function buildTowerModel(record)
	local tower = record.base
	local colors = tower.colors or {}
	local baseColor = colors.base or Color3.fromRGB(120, 124, 146)
	local accent = colors.accent or Config.Palette.gold
	local bodyMaterial = Enum.Material.Slate
	local baseMaterial = Enum.Material.Concrete
	local metalMaterial = Enum.Material.Metal
	if record.shiny then
		-- Golden variant: everything turns metal and gold.
		baseColor = Color3.fromRGB(226, 178, 62)
		accent = Color3.fromRGB(255, 246, 200)
		bodyMaterial = Enum.Material.Metal
		baseMaterial = Enum.Material.Metal
	end

	local model = Instance.new("Model")
	model.Name = "Tower_" .. tostring(tower.id)

	local origin = record.position
	local function part(name, size, offset, color, material, shape, rotation)
		local piece = Instance.new("Part")
		piece.Name = name
		piece.Anchored = true
		piece.CanCollide = false
		piece.CanQuery = false
		piece.CanTouch = false
		-- Towers cast a contact shadow onto their pad: this is what stops a
		-- built machine reading as a sticker on the map.
		piece.CastShadow = true
		piece.Material = material or bodyMaterial
		piece.Color = color
		piece.Size = size
		piece.Shape = shape or Enum.PartType.Block
		piece.TopSurface = Enum.SurfaceType.Smooth
		piece.BottomSurface = Enum.SurfaceType.Smooth
		piece.CFrame = CFrame.new(origin + offset) * (rotation or CFrame.identity)
		piece.Parent = model
		return piece
	end

	-- A flat ring on the pad, so the tower visibly stands on its own plate.
	part(
		"PadRing",
		Vector3.new(0.12, 7.2, 7.2),
		Vector3.new(0, 0.1, 0),
		accent,
		Enum.Material.Neon,
		Enum.PartType.Cylinder,
		CFrame.Angles(0, 0, math.rad(90))
	)

	-- Shared footing: concrete base plus a metal step.
	local plinth = part(
		"Plinth",
		Vector3.new(6.4, 0.8, 6.4),
		Vector3.new(0, 0.4, 0),
		baseColor:Lerp(Config.Palette.ink, 0.45),
		baseMaterial
	)
	part(
		"BaseStep",
		Vector3.new(5.2, 0.5, 5.2),
		Vector3.new(0, 0.85, 0),
		baseColor:Lerp(Config.Palette.ink, 0.2),
		metalMaterial
	)

	local darkTrim = baseColor:Lerp(Config.Palette.ink, 0.35)
	local panel = baseColor:Lerp(Config.Palette.ink, 0.55)
	local shape = tower.shape or "cube"
	if shape == "tall" then
		part("Body", Vector3.new(2.8, 7, 2.8), Vector3.new(0, 4.6, 0), baseColor)
		part("PanelL", Vector3.new(0.14, 5.6, 1.5), Vector3.new(-1.47, 4.6, 0), panel, metalMaterial)
		part("PanelR", Vector3.new(0.14, 5.6, 1.5), Vector3.new(1.47, 4.6, 0), panel, metalMaterial)
		part("Band", Vector3.new(3.1, 0.4, 3.1), Vector3.new(0, 2.9, 0), darkTrim, metalMaterial)
		part("Shoulder", Vector3.new(3.4, 0.8, 3.4), Vector3.new(0, 8.0, 0), darkTrim, metalMaterial)
		part("Head", Vector3.new(2.2, 1.2, 2.2), Vector3.new(0, 9.0, 0), baseColor, metalMaterial)
		part("Barrel", Vector3.new(0.6, 0.6, 3.4), Vector3.new(0, 9.0, -2.0), darkTrim, metalMaterial)
		part("Crown", Vector3.new(1.2, 0.8, 1.2), Vector3.new(0, 9.8, 0), accent, Enum.Material.Neon)
		part("Eye", Vector3.new(1.2, 0.4, 0.3), Vector3.new(0, 9.0, -2.3), accent, Enum.Material.Neon)
	elseif shape == "twin" then
		part("BodyL", Vector3.new(2, 4.6, 2), Vector3.new(-1.8, 3.3, 0), baseColor)
		part("BodyR", Vector3.new(2, 4.6, 2), Vector3.new(1.8, 3.3, 0), baseColor)
		part("PanelL", Vector3.new(0.12, 3.4, 1.2), Vector3.new(-2.83, 3.3, 0), panel, metalMaterial)
		part("PanelR", Vector3.new(0.12, 3.4, 1.2), Vector3.new(2.83, 3.3, 0), panel, metalMaterial)
		part("HeadL", Vector3.new(2.2, 1, 2.2), Vector3.new(-1.8, 6.1, 0), baseColor, metalMaterial)
		part("HeadR", Vector3.new(2.2, 1, 2.2), Vector3.new(1.8, 6.1, 0), baseColor, metalMaterial)
		part("Bridge", Vector3.new(4.2, 0.8, 2.4), Vector3.new(0, 6.7, 0), darkTrim, metalMaterial)
		part("Crown", Vector3.new(4.6, 0.4, 2.6), Vector3.new(0, 7.2, 0), accent, Enum.Material.Neon)
		part("Eye", Vector3.new(1.4, 0.4, 0.3), Vector3.new(0, 6.1, -1.2), accent, Enum.Material.Neon)
	elseif shape == "ring" then
		part("Core", Vector3.new(2.8, 3.4, 2.8), Vector3.new(0, 2.5, 0), baseColor)
		part("CollarLow", Vector3.new(3.1, 0.35, 3.1), Vector3.new(0, 1.4, 0), panel, metalMaterial)
		part("CollarHigh", Vector3.new(3.1, 0.35, 3.1), Vector3.new(0, 3.7, 0), panel, metalMaterial)
		for index = 1, 6 do
			local angle = (index / 6) * math.pi * 2
			part(
				"Ring" .. index,
				Vector3.new(1, 1, 1),
				Vector3.new(math.cos(angle) * 2.6, 3.3, math.sin(angle) * 2.6),
				accent,
				Enum.Material.Neon
			)
		end
		part("Head", Vector3.new(2.2, 1, 2.2), Vector3.new(0, 4.7, 0), baseColor, metalMaterial)
		part("Crown", Vector3.new(1.4, 0.6, 1.4), Vector3.new(0, 5.3, 0), accent, Enum.Material.Neon)
	elseif shape == "spike" then
		part("Body", Vector3.new(3.6, 2.2, 3.6), Vector3.new(0, 1.9, 0), baseColor)
		part("Panel", Vector3.new(2.2, 1.2, 0.12), Vector3.new(0, 1.9, -1.82), panel, metalMaterial)
		part("Body2", Vector3.new(2.6, 2, 2.6), Vector3.new(0, 4.0, 0), baseColor, metalMaterial)
		part("Head", Vector3.new(1.8, 1.4, 1.8), Vector3.new(0, 5.7, 0), baseColor, metalMaterial)
		part("Crown", Vector3.new(1.2, 2.6, 1.2), Vector3.new(0, 7.4, 0), accent, Enum.Material.Neon)
		part("Eye", Vector3.new(1.2, 0.4, 0.3), Vector3.new(0, 5.2, -1.2), accent, Enum.Material.Neon)
		part("FinL", Vector3.new(0.5, 1.2, 1.6), Vector3.new(-2.0, 4.0, 0), accent, Enum.Material.Neon)
		part("FinR", Vector3.new(0.5, 1.2, 1.6), Vector3.new(2.0, 4.0, 0), accent, Enum.Material.Neon)
	elseif shape == "orb" then
		part("Body", Vector3.new(4, 2, 4), Vector3.new(0, 1.8, 0), baseColor)
		part("Body2", Vector3.new(4.6, 1.6, 4.6), Vector3.new(0, 3.2, 0), darkTrim, metalMaterial)
		part("PanelL", Vector3.new(0.12, 1.0, 2.2), Vector3.new(-2.32, 3.2, 0), panel, metalMaterial)
		part("PanelR", Vector3.new(0.12, 1.0, 2.2), Vector3.new(2.32, 3.2, 0), panel, metalMaterial)
		part("Head", Vector3.new(3.4, 1.4, 3.4), Vector3.new(0, 4.5, 0), baseColor, metalMaterial)
		part("Crown", Vector3.new(1.6, 1.6, 1.6), Vector3.new(0, 5.9, 0), accent, Enum.Material.Neon, Enum.PartType.Ball)
		part("FinL", Vector3.new(0.6, 1, 2), Vector3.new(-2.2, 3.2, 0), accent, Enum.Material.Neon)
		part("FinR", Vector3.new(0.6, 1, 2), Vector3.new(2.2, 3.2, 0), accent, Enum.Material.Neon)
	elseif shape == "dome" then
		-- Glacier Field: a stepped ice dome with a crystal core.
		part("Body", Vector3.new(4.4, 2.2, 4.4), Vector3.new(0, 2.0, 0), baseColor)
		part("PanelL", Vector3.new(0.12, 1.4, 2.4), Vector3.new(-2.22, 2.0, 0), panel, metalMaterial)
		part("PanelR", Vector3.new(0.12, 1.4, 2.4), Vector3.new(2.22, 2.0, 0), panel, metalMaterial)
		part("Dome1", Vector3.new(4.0, 1.0, 4.0), Vector3.new(0, 3.4, 0), baseColor, metalMaterial)
		part("Dome2", Vector3.new(3.0, 1.0, 3.0), Vector3.new(0, 4.3, 0), baseColor:Lerp(accent, 0.25), metalMaterial)
		part("Dome3", Vector3.new(2.0, 1.0, 2.0), Vector3.new(0, 5.2, 0), baseColor:Lerp(accent, 0.45), metalMaterial)
		part("Crystal", Vector3.new(1.2, 1.8, 1.2), Vector3.new(0, 6.2, 0), accent, Enum.Material.Neon)
		part("ProngL", Vector3.new(0.5, 1.6, 0.5), Vector3.new(-2.2, 3.1, 0), accent, Enum.Material.Neon)
		part("ProngR", Vector3.new(0.5, 1.6, 0.5), Vector3.new(2.2, 3.1, 0), accent, Enum.Material.Neon)
	elseif shape == "wide" then
		-- Mortar Pit: a low tracked chassis with one raised barrel.
		part("Body", Vector3.new(6.0, 1.6, 4.4), Vector3.new(0, 1.7, 0), baseColor)
		part("PanelL", Vector3.new(0.12, 1.0, 2.6), Vector3.new(-3.02, 1.7, 0), panel, metalMaterial)
		part("PanelR", Vector3.new(0.12, 1.0, 2.6), Vector3.new(3.02, 1.7, 0), panel, metalMaterial)
		part("TrackL", Vector3.new(1.0, 1.2, 4.6), Vector3.new(-2.6, 0.8, 0), darkTrim, metalMaterial)
		part("TrackR", Vector3.new(1.0, 1.2, 4.6), Vector3.new(2.6, 0.8, 0), darkTrim, metalMaterial)
		part("Head", Vector3.new(2.4, 1.2, 2.4), Vector3.new(0, 3.0, 0), baseColor, metalMaterial)
		part("Barrel", Vector3.new(0.9, 0.9, 4.0), Vector3.new(0, 3.4, -2.4), darkTrim, metalMaterial, Enum.PartType.Block, CFrame.Angles(math.rad(-20), 0, 0))
		part("Crown", Vector3.new(1.6, 0.6, 1.6), Vector3.new(0, 3.9, 0), accent, Enum.Material.Neon)
		part("Eye", Vector3.new(1.4, 0.4, 0.3), Vector3.new(0, 3.0, -1.35), accent, Enum.Material.Neon)
	else -- cube
		part("Body", Vector3.new(4.4, 3.6, 4.4), Vector3.new(0, 2.6, 0), baseColor)
		part("PanelL", Vector3.new(0.12, 2.6, 1.6), Vector3.new(-2.22, 2.6, 0), panel, metalMaterial)
		part("PanelR", Vector3.new(0.12, 2.6, 1.6), Vector3.new(2.22, 2.6, 0), panel, metalMaterial)
		part("Bolt", Vector3.new(1.6, 0.2, 0.2), Vector3.new(0, 1.4, -2.28), darkTrim, metalMaterial)
		part("Head", Vector3.new(2.6, 1.4, 2.6), Vector3.new(0, 5.0, 0), baseColor, metalMaterial)
		part("Barrel", Vector3.new(0.8, 0.8, 3.2), Vector3.new(0, 5.0, -1.9), darkTrim, metalMaterial)
		part("Crown", Vector3.new(2.2, 1.2, 2.2), Vector3.new(0, 6.0, 0), accent, Enum.Material.Neon)
		part("Eye", Vector3.new(1.8, 0.7, 0.4), Vector3.new(0, 4.8, -2.25), accent, Enum.Material.Neon)
	end

	model.PrimaryPart = plinth
	model:SetAttribute("Uid", record.uid)
	model:SetAttribute("TowerId", tower.id)
	model:SetAttribute("OwnerUserId", record.owner and record.owner.UserId or 0)
	CollectionService:AddTag(model, TOWER_TAG)
	return model
end

-- ------------------------------------------------------------------ placement --
-- place(player, towerId, cellKey) -> boolean, message
function PlacementService.place(player, towerId, cellKey)
	local profile = DataService.get(player)
	if not profile then
		return false, "Your save is still loading."
	end
	if type(towerId) ~= "string" or type(cellKey) ~= "string" then
		return false, "Bad request."
	end

	local tower = Towers.byId[towerId]
	if not tower then
		return false, "Unknown tower."
	end
	if not profile.inventory[towerId] then
		return false, "You do not own that tower."
	end

	-- The tower must be equipped in the current loadout.
	local equipped = false
	for _, id in ipairs(profile.loadout) do
		if id == towerId then
			equipped = true
			break
		end
	end
	if not equipped then
		return false, "Equip that tower in your loadout first."
	end

	local match = WaveService.matchOf(player)
	if not match or match.phase == "ended" then
		return false, "Start a match first."
	end

	local board = MapService.current(player)
	if not board then
		return false, "No map for this match."
	end

	local owned = CombatService.towersOf(player)
	if #owned >= Config.Gameplay.MaxTowers then
		return false, "Tower limit reached (" .. tostring(Config.Gameplay.MaxTowers) .. ")."
	end

	local buildable, position = MapService.isBuildable(board, cellKey)
	if not buildable or not position then
		return false, "You cannot build there."
	end
	occupied[player] = occupied[player] or {}
	if occupied[player][cellKey] then
		return false, "That tile is taken."
	end

	local cost = math.max(0, math.floor(tonumber(tower.cost) or 0))
	if not EconomyService.spendCoins(player, cost) then
		return false, "Not enough coins."
	end

	local entry = profile.inventory[towerId] or {}
	local record = {
		uid = nextUid(),
		owner = player,
		towerId = towerId,
		base = tower,
		stars = entry.stars or 0,
		shiny = entry.shiny == true,
		level = 1,
		cellKey = cellKey,
		position = position,
		costPaid = cost,
		targeting = tower.targeting or "First",
		kills = 0,
	}

	local ok, model = pcall(buildTowerModel, record)
	if not ok or not model then
		-- Refund if the build failed: the player must never lose coins to an error.
		EconomyService.addCoins(player, cost)
		warn("[PixelRollersTD] tower build failed: " .. tostring(model))
		return false, "Could not build that tower."
	end
	record.model = model

	occupied[player][cellKey] = record.uid
	local pad = cellPart(board, cellKey)
	if pad then
		pad:SetAttribute("Occupied", true)
	end

	CombatService.register(record)
	EconomyService.notePlace(player)
	DataService.markDirty(player)
	return true, tower.name .. " placed."
end

-- -------------------------------------------------------------- upgrade / sell --
function PlacementService.upgrade(player, uid)
	uid = tonumber(uid)
	if not uid then
		return false, "Bad request."
	end
	local ok, reason = CombatService.upgrade(player, uid)
	if not ok then
		local messages = {
			["not yours"] = "That is not your tower.",
			["maxed"] = "That tower is fully upgraded.",
			["coins"] = "Not enough coins.",
			["minion"] = "You cannot upgrade a minion.",
		}
		return false, messages[reason] or "Upgrade failed."
	end
	EconomyService.noteUpgrade(player)
	DataService.markDirty(player)
	return true, "Upgraded!"
end

function PlacementService.sell(player, uid)
	uid = tonumber(uid)
	if not uid then
		return false, "Bad request."
	end
	local tower = CombatService.getTower(uid)
	if not tower or tower.owner ~= player then
		return false, "That is not your tower."
	end
	local cellKey = tower.cellKey
	local ok, refund = CombatService.sell(player, uid)
	if not ok then
		return false, "Sell failed."
	end
	if occupied[player] and cellKey then
		occupied[player][cellKey] = nil
		local board = MapService.current(player)
		local pad = board and cellPart(board, cellKey)
		if pad then
			pad:SetAttribute("Occupied", false)
		end
	end
	DataService.markDirty(player)
	return true, string.format("Sold for %d coins.", refund or 0)
end

function PlacementService.setTargeting(player, uid, mode)
	uid = tonumber(uid)
	if not uid or type(mode) ~= "string" then
		return false, "Bad request."
	end
	local ok = CombatService.setTargeting(player, uid, mode)
	return ok, ok and "Targeting updated." or "Could not change targeting."
end

-- Clear the whole board for a player. Called when a match stops.
function PlacementService.clear(player)
	CombatService.clear(player)
	local board = MapService.current(player)
	if board then
		for cellKey in pairs(occupied[player] or {}) do
			local pad = cellPart(board, cellKey)
			if pad then
				pad:SetAttribute("Occupied", false)
			end
		end
	end
	occupied[player] = {}
end

function PlacementService.occupiedCells(player)
	return occupied[player] or {}
end

function PlacementService.playerRemoving(player)
	occupied[player] = nil
end

-- When a match stops for any reason (leak, leave, victory screen restart) the
-- board goes away with it. One listener, no per-tower cleanup code.
WaveService.onMatchStopped.Event:Connect(function(player)
	PlacementService.clear(player)
end)

Players.PlayerRemoving:Connect(PlacementService.playerRemoving)

return PlacementService
