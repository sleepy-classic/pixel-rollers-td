--[[
	Server (Script, the only one)
	--------------------------------------------------------------------------
	Boots the server in a fixed order. Everything else is a ModuleScript so the
	require graph stays readable and a module is loaded exactly once.

	Order matters:
	  1. Net.setup          creates the Remotes folder before any player joins
	  2. DataService        connects PlayerAdded first, so no profile is missed
	  3. RemoteService      wires every handler and the state pushes
	  4. MonetizationService  installs ProcessReceipt
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local Net = require(Shared:WaitForChild("Net"))

local folder = script.Parent

-- Create the remote folder and every remote before players can join.
Net.setup()

local DataService = require(folder:WaitForChild("DataService"))
local RemoteService = require(folder:WaitForChild("RemoteService"))
local MonetizationService = require(folder:WaitForChild("MonetizationService"))
local MapService = require(folder:WaitForChild("MapService"))
local SelfCheck = require(folder:WaitForChild("SelfCheck"))

-- Server-side folder for map boards and other world content.
local mapsRoot = workspace:FindFirstChild("PixelRollersTD_Maps")
if not mapsRoot then
	mapsRoot = Instance.new("Folder")
	mapsRoot.Name = "PixelRollersTD_Maps"
	mapsRoot.Parent = workspace
end

MapService.buildAllLobby()
RemoteService.init()
MonetizationService.init()

-- A little start-up detail in the Studio output so the owner can confirm the
-- right build is running before pressing Play.
print(string.format(
	"[%s] v%s server ready: %d remotes, %d maps, %d towers",
	Config.GameName,
	Config.Version,
	#ReplicatedStorage[Config.Remotes.Folder]:GetChildren(),
	#require(Shared:WaitForChild("Maps")).list,
	#require(Shared:WaitForChild("Towers")).list
))

-- Startup path check. One PASS line, or a list of the paths that are missing.
-- SelfCheck.run prints the content counts line before it.
-- Run it again from the command bar with
--   require(game.ServerScriptService.PixelRollersTD.SelfCheck).run()
SelfCheck.start()

-- DataService keeps its own PlayerAdded / PlayerRemoving / BindToClose wiring.
-- Keeping this script short makes the load order above the only thing to read.
return nil
