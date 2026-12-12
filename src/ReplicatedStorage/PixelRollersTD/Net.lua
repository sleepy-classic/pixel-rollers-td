--[[
	Net (ModuleScript, shared)
	--------------------------------------------------------------------------
	One accessor for every remote so both sides agree on names and types.

	Server: `Net.setup()` creates the Remotes folder and its children.
	Client: `Net.event(name)` waits for the server-created remote.

	RemoteEvents carry client intent and server facts. The single RemoteFunction
	(GetLeaderboard) is a bounded query with a reply.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Config = require(script.Parent.Config)

local Net = {}

local cacheEvents = {}
local cacheFunctions = {}

local function folder()
	local existing = ReplicatedStorage:FindFirstChild(Config.Remotes.Folder)
	if existing then
		return existing
	end
	if RunService:IsServer() then
		local created = Instance.new("Folder")
		created.Name = Config.Remotes.Folder
		created.Parent = ReplicatedStorage
		return created
	end
	-- The server creates this at boot; a long timeout keeps slow joiners safe.
	return ReplicatedStorage:WaitForChild(Config.Remotes.Folder, 60)
end

-- Server-side: create every remote declared in Config.Remotes before players join.
-- Keys starting with Get* are RemoteFunctions, all others are RemoteEvents.
local function isFunctionName(name)
	return string.sub(name, 1, 3) == "Get"
end

function Net.setup()
	assert(RunService:IsServer(), "Net.setup is server only")
	local remoteFolder = folder()
	for _, name in pairs(Config.Remotes) do
		if type(name) == "string" and name ~= Config.Remotes.Folder then
			local class = isFunctionName(name) and "RemoteFunction" or "RemoteEvent"
			local existing = remoteFolder:FindFirstChild(name)
			if not existing or not existing:IsA(class) then
				if existing then
					existing:Destroy()
				end
				local remote = Instance.new(class)
				remote.Name = name
				remote.Parent = remoteFolder
			end
		end
	end
	return remoteFolder
end

-- Client-side: get (and cache) a remote, waiting for replication.
function Net.event(name)
	local cached = cacheEvents[name]
	if cached then
		return cached
	end
	local remoteFolder = folder()
	local remote = remoteFolder:WaitForChild(name, 60)
	if not remote then
		error("[PixelRollersTD] missing remote: " .. tostring(name))
	end
	cacheEvents[name] = remote
	return remote
end

function Net.func(name)
	local cached = cacheFunctions[name]
	if cached then
		return cached
	end
	local remote = folder():WaitForChild(name, 60)
	if not remote then
		error("[PixelRollersTD] missing remote function: " .. tostring(name))
	end
	cacheFunctions[name] = remote
	return remote
end

-- Fires a client -> server event by remote name. Safe to call with no server.
function Net.fire(name, ...)
	if RunService:IsServer() then
		return
	end
	Net.event(name):FireServer(...)
end

return Net
