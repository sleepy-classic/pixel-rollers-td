--[[
	SelfCheck (ModuleScript, client)
	--------------------------------------------------------------------------
	The client twin of the server SelfCheck. It walks the paths this client
	needs at load time and prints ONE line: PASS, or a list of missing paths.

	It runs about 3 seconds after join, so the server remotes have replicated.
	Run it again from the Studio command bar:

		require(game.Players.LocalPlayer.PlayerScripts.PixelRollersTD.SelfCheck).run()

	Read only: it never creates, moves or deletes an instance.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SelfCheck = {}
local ranOnce = false

local player = Players.LocalPlayer
local playerGui = player and player:WaitForChild("PlayerGui", 10)
local playerScripts = player and player:FindFirstChild("PlayerScripts")

local ROOTS = {
	ReplicatedStorage = ReplicatedStorage,
	PlayerGui = playerGui,
	PlayerScripts = playerScripts,
}

local SHARED_MODULES = {
	"Config", "Rarities", "Towers", "Enemies", "Waves",
	"Maps", "Profile", "Schema", "Util", "Net",
}

-- The client copy of the scripts, as the player actually runs them.
local CLIENT_ROOT = "PlayerScripts.PixelRollersTD"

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

-- Every ModuleScript under PixelRollersTD (3 at the root + 24 in UI). A module
-- that is not in the lists above still cannot hide from this total.
local EXPECTED_MODULES = 27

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

	if not player then
		warn("[PRTD SelfCheck] FAIL: no LocalPlayer")
		return false, { "no LocalPlayer" }
	end

	local package = expect("ReplicatedStorage.PixelRollersTD", "Folder")
	for _, name in ipairs(SHARED_MODULES) do
		expect("ReplicatedStorage.PixelRollersTD." .. name, "ModuleScript")
	end

	expect(CLIENT_ROOT, "Folder")
	for _, entry in ipairs(CLIENT_SCRIPTS) do
		expect(CLIENT_ROOT .. "." .. entry.name, entry.class)
	end
	expect(CLIENT_ROOT .. ".UI", "Folder")
	for _, name in ipairs(CLIENT_UI) do
		expect(CLIENT_ROOT .. ".UI." .. name, "ModuleScript")
	end

	-- Remotes: the server makes these at boot, so wait a little and not forever.
	local configOk, Config = pcall(function()
		return require(package:FindFirstChild("Config"))
	end)
	if configOk and type(Config) == "table" and type(Config.Remotes) == "table" then
		local folderName = Config.Remotes.Folder
		checked += 1
		local folder = ReplicatedStorage:FindFirstChild(folderName)
			or ReplicatedStorage:WaitForChild(folderName, 5)
		if not folder then
			table.insert(missing, "ReplicatedStorage." .. folderName .. "  (missing)")
		else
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

	-- Hard count: a missing module must fail the check even if the name list is
	-- stale, which is how Tutorial went unnoticed once.
	checked += 1
	local clientFolder = resolve(CLIENT_ROOT)
	local moduleCount = 0
	if clientFolder then
		for _, item in ipairs(clientFolder:GetDescendants()) do
			if item:IsA("ModuleScript") then
				moduleCount += 1
			end
		end
	end
	if moduleCount ~= EXPECTED_MODULES then
		table.insert(missing, string.format(
			"client ModuleScript count is %d, expected %d (a module is missing from the build)",
			moduleCount, EXPECTED_MODULES
		))
	end

	-- The shared ScreenGui the UI modules draw into.
	local guiName = nil
	local themeOk, Theme = pcall(function()
		return require(script.Parent.UI.Theme)
	end)
	if themeOk and type(Theme) == "table" then
		guiName = Theme.GUI_NAME
	end
	if guiName and playerGui then
		expect("PlayerGui." .. guiName, "ScreenGui")
	elseif not playerGui then
		table.insert(missing, "PlayerGui  (missing)")
	end

	-- Layout audit: every visible element must sit on screen, and no two
	-- siblings may cover each other. LayoutCheck prints its own PASS/FAIL line.
	-- Layout problems are kept apart from missing paths: one is an empty slot in
	-- the tree, the other is a bad rectangle. Mixing them made 28 layout hits
	-- read as 28 missing instances.
	local layoutProblems = {}
	local layoutLoaded, LayoutCheck = pcall(function()
		return require(script.Parent.UI.LayoutCheck)
	end)
	if layoutLoaded and type(LayoutCheck) == "table" and type(LayoutCheck.run) == "function" then
		local ranOk, layoutOk, problems, skipped = pcall(LayoutCheck.run)
		if not ranOk then
			table.insert(missing, "layout check crashed: " .. tostring(layoutOk))
		elseif skipped then
			print("[PRTD SelfCheck] layout check skipped: viewport not ready, retrying in 5 s")
			task.delay(5, function()
				pcall(LayoutCheck.run)
			end)
		elseif not layoutOk then
			layoutProblems = problems or {}
		end
	else
		table.insert(missing, "PlayerScripts.PixelRollersTD.UI.LayoutCheck  (missing)")
	end

	if #missing == 0 and #layoutProblems == 0 then
		print(string.format("[PRTD SelfCheck] PASS: %d paths checked on the client", checked))
		return true, missing
	end

	warn(string.format(
		"[PRTD SelfCheck] FAIL: %d of %d client paths are missing, %d layout problems",
		#missing, checked, #layoutProblems
	))
	-- One line per item, so the next join names every absent element.
	for _, line in ipairs(missing) do
		warn("  [PRTD SelfCheck] missing: " .. line)
	end
	for _, line in ipairs(layoutProblems) do
		warn("  [PRTD SelfCheck] layout: " .. tostring(line))
	end
	return false, missing
end

-- Called by Main.client.lua after the UI modules start.
function SelfCheck.start()
	if ranOnce then
		return
	end
	ranOnce = true
	task.delay(3, function()
		local ok, err = pcall(SelfCheck.run)
		if not ok then
			warn("[PRTD SelfCheck] crashed: " .. tostring(err))
		end
	end)
end

return SelfCheck
