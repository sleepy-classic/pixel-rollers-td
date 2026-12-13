--[[
	SelfCheck (ModuleScript, server)
	--------------------------------------------------------------------------
	Startup path check. It walks every instance the server code needs at load
	time and prints ONE line: PASS, or a list of the paths that are missing.

	It runs once on boot, after the remotes exist. Run it again from the Studio
	command bar at any time:

		require(game.ServerScriptService.PixelRollersTD.SelfCheck).run()

	Read only: it never creates, moves or deletes an instance, so it cannot
	change the game.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")
local StarterGui = game:GetService("StarterGui")
local StarterPlayer = game:GetService("StarterPlayer")
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")

local SelfCheck = {}
local ranOnce = false

local ROOTS = {
	ReplicatedStorage = ReplicatedStorage,
	ServerScriptService = ServerScriptService,
	ServerStorage = ServerStorage,
	StarterGui = StarterGui,
	StarterPlayer = StarterPlayer,
	Lighting = Lighting,
	Workspace = Workspace,
}

local SHARED_MODULES = {
	"Config", "Rarities", "Towers", "Enemies", "Waves",
	"Maps", "Profile", "Schema", "Util", "Net",
}

local SERVER_MODULES = {
	"DataService", "EconomyService", "RollService", "PlacementService",
	"CombatService", "WaveService", "PoolService", "MapService",
	"ProgressService", "LeaderboardService", "MonetizationService",
	"RemoteService", "SelfCheck",
}

local CLIENT_SCRIPTS = {
	{ name = "Main", class = "LocalScript" },
	{ name = "State", class = "ModuleScript" },
	{ name = "Effects", class = "ModuleScript" },
	{ name = "SelfCheck", class = "ModuleScript" },
}

local CLIENT_UI = {
	"Theme", "Kit", "Sheet", "Screens", "Notify", "Hud", "HudLayout", "Settings",
	"Placement", "TowerPanel", "RollScreen", "Collection", "Loadout",
	"Shop", "Quests", "Achievements", "Leaderboard", "Daily", "State",
	"Effects", "MenuSheet", "MapSheet", "Tutorial", "LayoutCheck",
}

local CLIENT_ROOT = "StarterPlayer.StarterPlayerScripts.PixelRollersTD"

-- "ReplicatedStorage.PixelRollersTD.Config" -> the Instance, or nil.
local function resolve(path)
	local head, rest = string.match(path, "^([^%.]+)%.?(.*)$")
	local node = ROOTS[head]
	if not node then
		return nil
	end
	for part in string.gmatch(rest, "[^%.]+") do
		node = node:FindFirstChild(part)
		if not node then
			return nil
		end
	end
	return node
end

-- One line the owner can read in the log to confirm what the server loaded.
-- Counts come from the data tables, never from a hard-coded number.
function SelfCheck.content()
	local package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	local function count(name)
		if not package then
			return 0
		end
		local module = package:FindFirstChild(name)
		if not module then
			return 0
		end
		local ok, data = pcall(require, module)
		if not ok or type(data) ~= "table" or type(data.list) ~= "table" then
			return 0
		end
		return #data.list
	end
	local towers = count("Towers")
	local enemies = count("Enemies")
	local maps = count("Maps")
	print(string.format("[PRTD Content] towers=%d enemyTypes=%d maps=%d", towers, enemies, maps))
	return towers, enemies, maps
end

-- Effect budget. Two rules from the juice pass:
--   * no pool may hold more active parts than its cap
--   * the worst-case shot parts must stay under 300, the phone budget
-- Prints one line and returns true / false plus any problem strings.
function SelfCheck.effects()
	local problems = {}
	local poolModule = script.Parent:FindFirstChild("PoolService")
	if poolModule then
		local okPools, PoolService = pcall(require, poolModule)
		if okPools and type(PoolService.audit) == "function" then
			local active, cap, over = PoolService.audit()
			for _, line in ipairs(over) do
				table.insert(problems, "effect pool over cap: " .. line)
			end
			print(string.format("[PRTD Effects] pools active=%d cap=%d over=%d", active, cap, #over))
		end
	end
	local combatModule = script.Parent:FindFirstChild("CombatService")
	if combatModule then
		local okCombat, CombatService = pcall(require, combatModule)
		if okCombat and type(CombatService.effectBudget) == "function" then
			local active, cap = CombatService.effectBudget()
			local under = cap <= 300
			if not under then
				table.insert(problems, string.format("effect budget %d parts is over the 300 limit", cap))
			end
			print(string.format("[PRTD Effects] shot parts active=%d cap=%d limit=300 %s", active, cap, under and "PASS" or "FAIL"))
		end
	end
	return #problems == 0, problems
end

-- Look (art) budget. One line per board: parts, lights and clutter pieces
-- against the phone limits. It reads the built boards, so it runs after a
-- player joins (SelfCheck.checkBoards and any later SelfCheck.run).
local ART_PART_LIMIT = 6000
local ART_LIGHT_LIMIT = 20
local ART_CLUTTER_MIN = 12
local ART_KINDS_MIN = 3

function SelfCheck.art()
	local problems = {}
	local folder = Workspace:FindFirstChild("PixelRollersTD_Maps")
	if not folder then
		return true, problems
	end
	local boards = 0
	for _, board in ipairs(folder:GetChildren()) do
		if board:IsA("Folder") then
			boards += 1
			local parts, lights, textures, clutter = 0, 0, 0, 0
			local kinds = {}
			for _, item in ipairs(board:GetDescendants()) do
				if item:IsA("BasePart") then
					parts += 1
					if item.Material ~= Enum.Material.SmoothPlastic then
						textures += 1
					end
					local kind = item:GetAttribute("Clutter")
					if kind then
						clutter += 1
						kinds[tostring(kind)] = true
					end
				elseif item.ClassName == "PointLight" or item.ClassName == "SpotLight" or item.ClassName == "SurfaceLight" then
					lights += 1
				end
			end
			local kindCount = 0
			for _ in pairs(kinds) do
				kindCount += 1
			end
			local ok = true
			if parts >= ART_PART_LIMIT then
				ok = false
				table.insert(problems, string.format("%s has %d parts (limit %d)", board.Name, parts, ART_PART_LIMIT))
			end
			if lights >= ART_LIGHT_LIMIT then
				ok = false
				table.insert(problems, string.format("%s has %d lights (limit %d)", board.Name, lights, ART_LIGHT_LIMIT))
			end
			if clutter < ART_CLUTTER_MIN then
				ok = false
				table.insert(problems, string.format("%s has %d clutter parts (minimum %d)", board.Name, clutter, ART_CLUTTER_MIN))
			end
			if kindCount < ART_KINDS_MIN then
				ok = false
				table.insert(problems, string.format("%s has %d clutter kinds (minimum %d)", board.Name, kindCount, ART_KINDS_MIN))
			end
			if textures < parts then
				ok = false
				table.insert(problems, string.format("%s has %d flat-colour parts", board.Name, parts - textures))
			end
			print(string.format(
				"[PRTD Art] %s parts=%d/%d lights=%d/%d clutter=%d kinds=%d texture=%d%% %s",
				board.Name, parts, ART_PART_LIMIT, lights, ART_LIGHT_LIMIT, clutter, kindCount,
				parts > 0 and math.floor(textures / parts * 100) or 0, ok and "PASS" or "FAIL"
			))
		end
	end
	return #problems == 0, problems
end

function SelfCheck.run()
	local missing = {}
	SelfCheck.content()
	local budgetOk, budgetProblems = SelfCheck.effects()
	if not budgetOk then
		for _, line in ipairs(budgetProblems or {}) do
			table.insert(missing, line)
		end
	end
	local artOk, artProblems = SelfCheck.art()
	if not artOk then
		for _, line in ipairs(artProblems or {}) do
			table.insert(missing, line)
		end
	end
	local checked = 0

	local function expect(path, className)
		checked += 1
		local node = resolve(path)
		if not node then
			table.insert(missing, path .. "  (missing)")
		elseif className and not node:IsA(className) then
			table.insert(missing, path .. "  (is " .. node.ClassName .. ", expected " .. className .. ")")
		end
		return node
	end

	-- Services the place must have.
	for _, name in ipairs({ "ReplicatedStorage", "ServerScriptService", "ServerStorage", "StarterGui", "StarterPlayer", "Lighting", "Workspace" }) do
		expect(name, nil)
	end

	-- Shared package and its modules.
	local package = expect("ReplicatedStorage.PixelRollersTD", "Folder")
	for _, name in ipairs(SHARED_MODULES) do
		expect("ReplicatedStorage.PixelRollersTD." .. name, "ModuleScript")
	end

	-- Server module tree.
	expect("ServerScriptService.PixelRollersTD", "Folder")
	expect("ServerScriptService.PixelRollersTD.Server", "Script")
	for _, name in ipairs(SERVER_MODULES) do
		expect("ServerScriptService.PixelRollersTD." .. name, "ModuleScript")
	end

	-- Client tree as it is stored in the place, so a missing module is caught
	-- on the server before any player joins.
	expect(CLIENT_ROOT, "Folder")
	for _, entry in ipairs(CLIENT_SCRIPTS) do
		expect(CLIENT_ROOT .. "." .. entry.name, entry.class)
	end
	expect(CLIENT_ROOT .. ".UI", "Folder")
	for _, name in ipairs(CLIENT_UI) do
		expect(CLIENT_ROOT .. ".UI." .. name, "ModuleScript")
	end

	-- Remotes: names come from Config, so this never drifts from the code.
	local configOk, Config = pcall(function()
		return require(package:FindFirstChild("Config"))
	end)
	if configOk and type(Config) == "table" and type(Config.Remotes) == "table" then
		local folderName = Config.Remotes.Folder
		local folder = expect("ReplicatedStorage." .. folderName, "Folder")
		if folder then
			for key, name in pairs(Config.Remotes) do
				if key ~= "Folder" and type(name) == "string" then
					checked += 1
					local expected = string.sub(name, 1, 3) == "Get" and "RemoteFunction" or "RemoteEvent"
					local remote = folder:FindFirstChild(name)
					if not remote then
						table.insert(missing, "ReplicatedStorage." .. folderName .. "." .. name .. "  (missing)")
					elseif not remote:IsA(expected) then
						table.insert(missing, "ReplicatedStorage." .. folderName .. "." .. name .. "  (is " .. remote.ClassName .. ", expected " .. expected .. ")")
					end
				end
			end
		end
	else
		table.insert(missing, "ReplicatedStorage.PixelRollersTD.Config  (could not be required)")
	end

	-- World content the game draws on.
	expect("Workspace.Baseplate", "BasePart")
	expect("Workspace.SpawnLocation", "SpawnLocation")

	-- Any board that already exists must have its ground, path, spawn and base.
	local mapsFolder = Workspace:FindFirstChild("PixelRollersTD_Maps")
	if mapsFolder then
		for _, board in ipairs(mapsFolder:GetChildren()) do
			if board:IsA("Folder") then
				local prefix = "Workspace.PixelRollersTD_Maps." .. board.Name .. "."
				expect(prefix .. "Ground", "BasePart")
				expect(prefix .. "BaseCrystal", "BasePart")
				expect(prefix .. "SpawnLintel", "BasePart")
			end
		end
	end

	if #missing == 0 then
		print(string.format("[PRTD SelfCheck] PASS: %d paths checked on the server", checked))
		return true, missing
	end

	warn(string.format("[PRTD SelfCheck] FAIL: %d of %d server paths are missing", #missing, checked))
	for _, line in ipairs(missing) do
		warn("  [PRTD SelfCheck] " .. line)
	end
	return false, missing
end

-- Called from Server.server.lua after the remotes and maps exist.
-- Board check that can run after a player joins (the boot check runs before
-- any board exists). Prints the same PASS / missing style.
function SelfCheck.checkBoards()
	local mapsFolder = Workspace:FindFirstChild("PixelRollersTD_Maps")
	if not mapsFolder then
		warn("[PRTD SelfCheck] FAIL: Workspace.PixelRollersTD_Maps is missing (no board built yet)")
		return false, { "no board" }
	end
	local boards = 0
	local missing = {}
	local artOk, artProblems = SelfCheck.art()
	if not artOk then
		for _, line in ipairs(artProblems or {}) do
			table.insert(missing, line)
		end
	end
	for _, board in ipairs(mapsFolder:GetChildren()) do
		if board:IsA("Folder") then
			boards += 1
			local parts = 0
			for _, item in ipairs(board:GetDescendants()) do
				if item:IsA("BasePart") then
					parts += 1
				end
			end
			for _, name in ipairs({ "Ground", "BaseCrystal", "SpawnLintel" }) do
				if not board:FindFirstChild(name, true) then
					table.insert(missing, board.Name .. "." .. name .. "  (missing)")
				end
			end
			if parts < 20 then
				table.insert(missing, board.Name .. " has only " .. parts .. " parts")
			end
			print(string.format("[PRTD SelfCheck] board %s: %d parts", board.Name, parts))
		end
	end
	if #missing == 0 then
		print(string.format("[PRTD SelfCheck] PASS: %d board(s) built with ground, spawn and base", boards))
		return true, missing
	end
	warn(string.format("[PRTD SelfCheck] FAIL: %d board problem(s)", #missing))
	for _, line in ipairs(missing) do
		warn("  [PRTD SelfCheck] " .. line)
	end
	return false, missing
end

function SelfCheck.start()
	if ranOnce then
		return
	end
	ranOnce = true
	local ok, err = pcall(SelfCheck.run)
	if not ok then
		warn("[PRTD SelfCheck] crashed: " .. tostring(err))
	end
end

return SelfCheck
