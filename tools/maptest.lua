--[[
	tools/maptest.lua — headless proof that MapService builds real geometry.

	It loads the real Maps, Util and MapService files, stubs the Roblox objects
	they touch (Instance, Vector3, CFrame, Color3, Enum, CollectionService,
	RunService, game), then calls MapService.buildFor for every map and counts
	what came out: BaseParts, the ground slab, tagged build pads, the spawn gate,
	the base crystal and the waypoints.

	Runner: Lune (it can read files and give a loaded module an environment, so
	the stubs are visible inside the game modules).
		curl -L -o /tmp/lune.zip https://github.com/lune-org/lune/releases/download/v0.11.2/lune-0.11.2-linux-x86_64.zip
		unzip -o /tmp/lune.zip -d /tmp/lune && chmod +x /tmp/lune/lune
		/tmp/lune/lune run tools/maptest.lua        (from the repo root)

	Exit code 0 = every map built, 1 = something is missing.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")

local ROOT = "src/"

--------------------------------------------------------------------------------
-- Vector3 / CFrame / Color3 / UDim2 / Enum
--------------------------------------------------------------------------------
local Vector3 = {}
Vector3.__index = function(self, key)
	if key == "Magnitude" then
		return math.sqrt(self.X * self.X + self.Y * self.Y + self.Z * self.Z)
	elseif key == "Unit" then
		local m = math.sqrt(self.X * self.X + self.Y * self.Y + self.Z * self.Z)
		if m == 0 then
			return Vector3.new(0, 0, 0)
		end
		return Vector3.new(self.X / m, self.Y / m, self.Z / m)
	end
	return Vector3[key]
end
function Vector3.new(x, y, z)
	if type(x) == "table" then
		return setmetatable({ X = x.X, Y = x.Y, Z = x.Z }, Vector3)
	end
	return setmetatable({ X = x or 0, Y = y or 0, Z = z or 0 }, Vector3)
end
Vector3.zero = Vector3.new(0, 0, 0)
Vector3.__add = function(a, b)
	return Vector3.new(a.X + b.X, a.Y + b.Y, a.Z + b.Z)
end
Vector3.__sub = function(a, b)
	return Vector3.new(a.X - b.X, a.Y - b.Y, a.Z - b.Z)
end
Vector3.__mul = function(a, b)
	if type(b) == "number" then
		return Vector3.new(a.X * b, a.Y * b, a.Z * b)
	end
	return a
end

local CFrame = {}
CFrame.__index = CFrame
function CFrame.new(a, b, c)
	if type(a) == "table" then
		return setmetatable({ Position = Vector3.new(a) }, CFrame)
	elseif b == nil and c == nil then
		return setmetatable({ Position = Vector3.new(a or 0) }, CFrame)
	end
	return setmetatable({ Position = Vector3.new(a, b, c) }, CFrame)
end
function CFrame.Angles()
	return CFrame.new(Vector3.zero)
end
function CFrame.lookAt(position)
	return CFrame.new(position)
end
CFrame.__mul = function(a, b)
	if getmetatable(b) == CFrame then
		return CFrame.new(a.Position + b.Position)
	end
	return a.Position + b
end

local Color3 = {}
Color3.__index = Color3
function Color3.new(r, g, b)
	return setmetatable({ R = r or 0, G = g or 0, B = b or 0 }, Color3)
end
function Color3.fromRGB(r, g, b)
	return Color3.new((r or 0) / 255, (g or 0) / 255, (b or 0) / 255)
end
function Color3:Lerp(other, alpha)
	return Color3.new(
		self.R + (other.R - self.R) * alpha,
		self.G + (other.G - self.G) * alpha,
		self.B + (other.B - self.B) * alpha
	)
end

local UDim2 = {}
function UDim2.new(xs, xo, ys, yo)
	return { X = { Scale = xs or 0, Offset = xo or 0 }, Y = { Scale = ys or 0, Offset = yo or 0 } }
end
function UDim2.fromOffset(x, y)
	return UDim2.new(0, x or 0, 0, y or 0)
end
function UDim2.fromScale(x, y)
	return UDim2.new(x or 0, 0, y or 0, 0)
end

local UDim = {}
function UDim.new(scale, offset)
	return { Scale = scale or 0, Offset = offset or 0 }
end

-- Each Enum.Material.X read returns a stable string, which is all these files do.
local Enum = setmetatable({}, {
	__index = function(_, enumName)
		return setmetatable({}, {
			__index = function(_, item)
				return enumName .. "." .. item
			end,
		})
	end,
})

--------------------------------------------------------------------------------
-- Instance stub
--------------------------------------------------------------------------------
local Node = {}
Node.__index = Node

local function newNode(className)
	return setmetatable({
		ClassName = className,
		Name = className,
		_children = {},
		_attributes = {},
		_parent = nil,
	}, Node)
end

function Node.__newindex(self, key, value)
	if key == "Parent" then
		if self._parent then
			for index, child in ipairs(self._parent._children) do
				if child == self then
					table.remove(self._parent._children, index)
					break
				end
			end
		end
		self._parent = value
		if value then
			table.insert(value._children, self)
		end
		return
	end
	rawset(self, key, value)
end

function Node:IsA(className)
	if self.ClassName == className then
		return true
	end
	if className == "BasePart" then
		return self.ClassName == "Part" or self.ClassName == "MeshPart"
	elseif className == "GuiObject" then
		return self.ClassName == "TextLabel" or self.ClassName == "TextButton" or self.ClassName == "Frame"
	end
	return className == "Instance"
end
function Node:GetChildren()
	local out = {}
	for index, child in ipairs(self._children) do
		out[index] = child
	end
	return out
end
function Node:GetDescendants()
	local out = {}
	local function walk(node)
		for _, child in ipairs(node._children) do
			table.insert(out, child)
			walk(child)
		end
	end
	walk(self)
	return out
end
function Node:FindFirstChild(name, recursive)
	for _, child in ipairs(self._children) do
		if child.Name == name then
			return child
		end
	end
	if recursive then
		for _, child in ipairs(self._children) do
			local found = child:FindFirstChild(name, true)
			if found then
				return found
			end
		end
	end
	return nil
end
function Node:WaitForChild(name)
	return self:FindFirstChild(name, true)
end
function Node:SetAttribute(key, value)
	self._attributes[key] = value
end
function Node:GetAttribute(key)
	return self._attributes[key]
end
function Node:Destroy()
	self.Parent = nil
end
function Node:GetFullName()
	return self.Name
end

local Instance = {}
function Instance.new(className)
	return newNode(className)
end

--------------------------------------------------------------------------------
-- Services
--------------------------------------------------------------------------------
local tagged = setmetatable({}, { __mode = "k" })

local CollectionService = {
	AddTag = function(_, part, tag)
		tagged[part] = tagged[part] or {}
		tagged[part][tag] = true
	end,
	RemoveTag = function(_, part, tag)
		if tagged[part] then
			tagged[part][tag] = nil
		end
	end,
	HasTag = function(_, part, tag)
		return tagged[part] ~= nil and tagged[part][tag] == true
	end,
	GetTagged = function(_, tag)
		local out = {}
		for part, tags in pairs(tagged) do
			if tags[tag] then
				table.insert(out, part)
			end
		end
		return out
	end,
}

local function signal()
	return {
		Connect = function(self, callback)
			self.callback = callback
			return { Disconnect = function() end }
		end,
	}
end

local RunService = { Heartbeat = signal() }
local Players = { PlayerRemoving = signal() }
local workspaceNode = newNode("Workspace")
workspaceNode.Name = "Workspace"
local ReplicatedStorage = newNode("ReplicatedStorage")

local services = {
	ReplicatedStorage = ReplicatedStorage,
	CollectionService = CollectionService,
	RunService = RunService,
	Players = Players,
	Workspace = workspaceNode,
}

local gameStub = {
	GetService = function(_, name)
		return services[name] or newNode(name)
	end,
}

--------------------------------------------------------------------------------
-- Module loader: real file text, explicit environment, shared cache.
-- The plain Luau CLI gives every required module an empty sandbox, so the
-- stubs cannot reach MapService. Lune's luau.load lets us pass the environment.
--------------------------------------------------------------------------------
local moduleCache = {}

local function loadModule(path)
	if moduleCache[path] ~= nil then
		return moduleCache[path]
	end
	local source = fs.readFile(path)
	-- luau.load needs a plain table (a metatable fallback is ignored), so ENV
	-- holds every name the modules use, and each module runs in it directly.
	local chunk = luau.load(source, { environment = ENV, debugName = path })
	local value = chunk()
	moduleCache[path] = value
	return value
end

ENV = {
	print = print,
	pairs = pairs,
	ipairs = ipairs,
	next = next,
	select = select,
	type = type,
	tostring = tostring,
	tonumber = tonumber,
	error = error,
	assert = assert,
	pcall = pcall,
	xpcall = xpcall,
	setmetatable = setmetatable,
	getmetatable = getmetatable,
	rawget = rawget,
	rawset = rawset,
	warn = print,
	rawequal = rawequal,
	unpack = unpack,
	string = string,
	table = table,
	math = math,
	os = os,
	task = { spawn = function() end, wait = function() end, delay = function() end },
	Instance = Instance,
	Vector3 = Vector3,
	CFrame = CFrame,
	Color3 = Color3,
	UDim2 = UDim2,
	UDim = UDim,
	Enum = Enum,
	game = gameStub,
	workspace = workspaceNode,
}

local package = newNode("Folder")
package.Name = "PixelRollersTD"

local function moduleInstance(name, path)
	local node = newNode("ModuleScript")
	node.Name = name
	node.__modulePath = path
	node.Parent = package
	return node
end

moduleInstance("Maps", ROOT .. "ReplicatedStorage/PixelRollersTD/Maps.lua")
moduleInstance("Util", ROOT .. "ReplicatedStorage/PixelRollersTD/Util.lua")
package.Parent = ReplicatedStorage

ENV.require = function(target)
	if type(target) == "table" and target.__modulePath then
		return loadModule(target.__modulePath)
	end
	return require(target)
end

local MapService = loadModule(ROOT .. "ServerScriptService/PixelRollersTD/MapService.lua")
local Maps = loadModule(ROOT .. "ReplicatedStorage/PixelRollersTD/Maps.lua")

--------------------------------------------------------------------------------
-- Test
--------------------------------------------------------------------------------
local player = { UserId = 1, Name = "Tester" }
local failures = 0

local function check(label, ok, detail)
	if ok then
		print(string.format("  PASS %s%s", label, detail and (" (" .. detail .. ")") or ""))
	else
		print(string.format("  FAIL %s%s", label, detail and (" (" .. detail .. ")") or ""))
		failures = failures + 1
	end
end

for _, map in ipairs(Maps.list) do
	print(string.format("map %s (%s)", tostring(map.id), tostring(map.name)))
	local board, err = MapService.buildFor(player, map.id)
	if not board then
		print("  FAIL buildFor: " .. tostring(err))
		failures = failures + 1
	else
		local parts, pads, cellKeyPads = 0, 0, 0
		local lights, flatParts, clutter, markers = 0, 0, 0, 0
		local kinds, materials = {}, {}
		local named = {}
		for _, node in ipairs(board.folder:GetDescendants()) do
			if node:IsA("BasePart") then
				parts = parts + 1
				if node:GetAttribute("CellKey") then
					cellKeyPads = cellKeyPads + 1
				end
				if CollectionService:HasTag(node, "TDBuildCell") then
					pads = pads + 1
				end
				-- Every map part must use a real material, not flat plastic.
				local material = tostring(node.Material)
				materials[material] = true
				if string.find(material, "SmoothPlastic") then
					flatParts = flatParts + 1
				end
				local kind = node:GetAttribute("Clutter")
				if kind then
					clutter = clutter + 1
					kinds[tostring(kind)] = true
				end
				local name = node.Name or ""
				named[name] = (named[name] or 0) + 1
			elseif node.ClassName == "PointLight" or node.ClassName == "SpotLight" or node.ClassName == "SurfaceLight" then
				lights = lights + 1
			end
		end
		markers = named.PadMarker or 0

		local ground = board.folder:FindFirstChild("Ground", true)
		local lintel = board.folder:FindFirstChild("SpawnLintel", true)
		local crystal = board.folder:FindFirstChild("BaseCrystal", true)
		local waypoints = board.waypoints and #board.waypoints or 0

		local function countKeys(tbl)
			local total = 0
			for _ in pairs(tbl) do
				total = total + 1
			end
			return total
		end
		local kindCount = countKeys(kinds)
		local materialCount = countKeys(materials)

		print(string.format(
			"  parts=%d pads=%d lights=%d clutter=%d kinds=%d materials=%d flat=%d",
			parts, pads, lights, clutter, kindCount, materialCount, flatParts
		))
		check("ground slab", ground ~= nil and ground:IsA("BasePart"))
		check("spawn gate", lintel ~= nil and lintel:IsA("BasePart"))
		check("base crystal", crystal ~= nil and crystal:IsA("BasePart"))
		check("build pads tagged", pads >= 20 and pads == cellKeyPads, pads .. " tagged, " .. cellKeyPads .. " with CellKey")
		check("waypoints", waypoints >= 2, tostring(waypoints))
		check("part count", parts >= 20, tostring(parts))
		check("folder owner", board.folder:GetAttribute("OwnerUserId") == player.UserId)

		-- Look checks: texture, clutter, part budget, light budget, shape kit.
		check("part budget", parts < 6000, parts .. "/6000")
		check("light budget", lights < 20, lights .. "/20")
		check("textured floor", (named.GroundTile or 0) >= 100, (named.GroundTile or 0) .. " tiles")
		check("road cobbles", (named.PathStone or 0) >= 200, (named.PathStone or 0) .. " stones")
		check("road edges", (named.PathEdge or 0) >= 100, (named.PathEdge or 0) .. " edge stones")
		check("pad markers", markers == pads, markers .. " markers for " .. pads .. " pads")
		check("base structure", (named.BaseArchTop or 0) >= 1 and (named.BaseBanner or 0) >= 2 and (named.BaseCore or 0) >= 1,
			"arch+banners+core")
		check("clutter pieces", clutter >= 12, tostring(clutter))
		check("clutter kinds", kindCount >= 3, tostring(kindCount))
		check("material kinds", materialCount >= 6, tostring(materialCount))
		check("no flat plastic", flatParts == 0, flatParts .. " flat parts")
		if map.id == "neon" then
			check("clover detail", (named.Clover or 0) >= 20, (named.Clover or 0) .. " clover")
		elseif map.id == "candy" then
			check("slab cracks", (named.Crack or 0) >= 20, (named.Crack or 0) .. " cracks")
		else
			check("glowing seams", (named.Seam or 0) >= 40, (named.Seam or 0) .. " seams")
		end
	end
end

print("")
if failures == 0 then
	print("RESULT: PASS — every map built a textured floor, road, base, pads, clutter and light rig")
	process.exit(0)
else
	print(string.format("RESULT: FAIL — %d check(s) failed", failures))
	process.exit(1)
end
