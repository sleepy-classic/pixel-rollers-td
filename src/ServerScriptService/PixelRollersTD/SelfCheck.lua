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
	"Theme", "Screens", "Notify", "Hud", "Settings", "Placement",
	"TowerPanel", "RollScreen", "Collection", "Loadout", "Shop",
	"Quests", "Achievements", "Leaderboard", "Daily", "State", "Effects",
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

function SelfCheck.run()
	local missing = {}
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
