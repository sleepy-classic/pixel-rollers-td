--[[
	tools/juicetest.lua — headless check for the motion and effects pass.

	Three rules, checked without Roblox:

	  1. CARD ART   every tower has an 8x8 icon, all 31 are different, and only
	                the four mosaic symbols (b, a, d, w) are used.
	  2. POOL CAP   the summed cap of the pooled shot effects is 300 parts or
	                less (CombatService EFFECT_CAPS + the client part pools).
	  3. NO ALLOCS  no `Instance.new` sits inside a RunService.Heartbeat,
	                RenderStepped or BindToRenderStep body.

	Runner: Lune (same as tools/maptest.lua)
		/tmp/lune/lune run tools/juicetest.lua

	Exit 0 = RESULT: PASS, 1 = at least one failure.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")

local ROOT = "src/"
local SHARED = ROOT .. "ReplicatedStorage/PixelRollersTD/"

local failures = 0

local function check(label, ok, detail)
	if ok then
		print(string.format("  PASS %s%s", label, detail and (" (" .. detail .. ")") or ""))
	else
		print(string.format("  FAIL %s%s", label, detail and (" (" .. detail .. ")") or ""))
		failures = failures + 1
	end
end

--------------------------------------------------------------------------------
-- 1. Card icons: load the real Towers module with tiny stubs.
--------------------------------------------------------------------------------
local Color3 = {}
function Color3.fromRGB(r, g, b)
	return { R = r, G = g, B = b }
end
Color3.new = function(r, g, b)
	return { R = r, G = g, B = b }
end

local moduleCache = {}
local package = { Name = "PixelRollersTD", _children = {} }

local function node(name)
	local instance = { Name = name, _children = {}, __modulePath = SHARED .. name .. ".lua" }
	instance.Parent = package
	package._children[#package._children + 1] = instance
	return instance
end

local function findChild(self, wanted)
	for _, child in ipairs(self._children or {}) do
		if child.Name == wanted then
			return child
		end
	end
	return nil
end

for _, name in ipairs({ "Config", "Rarities", "Towers" }) do
	local instance = node(name)
	instance.FindFirstChild = function(self, wanted)
		return findChild(self, wanted)
	end
	instance.WaitForChild = function(self, wanted)
		return findChild(self, wanted)
	end
end
setmetatable(package, {
	__index = function(self, key)
		return findChild(self, key)
	end,
})
package.Parent = {}

local function loadModule(name)
	if moduleCache[name] ~= nil then
		return moduleCache[name]
	end
	local scriptNode = findChild(package, name)
	local source = fs.readFile(scriptNode.__modulePath)
	local env = {
		print = print,
		pairs = pairs,
		ipairs = ipairs,
		type = type,
		tostring = tostring,
		tonumber = tonumber,
		error = error,
		assert = assert,
		pcall = pcall,
		setmetatable = setmetatable,
		string = string,
		table = table,
		math = math,
		Color3 = Color3,
		script = scriptNode,
	}
	env.require = function(target)
		if type(target) == "table" and target.Name and target.__modulePath then
			return loadModule(target.Name)
		end
		error("unexpected require")
	end
	local chunk = luau.load(source, { environment = env, debugName = scriptNode.__modulePath })
	local value = chunk()
	moduleCache[name] = value
	return value
end

local okTowers, Towers = pcall(loadModule, "Towers")
check("Towers module loads", okTowers, okTowers and nil or tostring(Towers))

if okTowers and type(Towers) == "table" then
	local count = #Towers.list
	check("tower roster is 31", count == 31, tostring(count))

	local seen = {}
	local unique = 0
	local iconsOk = true
	local symbolsOk = true
	local missing = 0
	for _, tower in ipairs(Towers.list) do
		local icon = tower.icon
		if type(icon) ~= "table" or #icon ~= 8 then
			iconsOk = false
			missing = missing + 1
		else
			local rows = {}
			for row = 1, 8 do
				local line = tostring(icon[row])
				if #line ~= 8 then
					iconsOk = false
				end
				for column = 1, 8 do
					local symbol = string.sub(line, column, column)
					if not string.match(symbol, "^[badw%.]$") then
						symbolsOk = false
					end
				end
				rows[#rows + 1] = line
			end
			local key = table.concat(rows, "/")
			if seen[key] then
				iconsOk = false
			else
				unique = unique + 1
			end
			seen[key] = tower.id
		end
	end
	check("every tower has an 8x8 icon", iconsOk and missing == 0, "missing=" .. tostring(missing))
	check("icon symbols are only b a d w and .", symbolsOk)
	check("all icons are different", unique == count, string.format("%d unique of %d", unique, count))
end

--------------------------------------------------------------------------------
-- 2. Effect pool budget.
--------------------------------------------------------------------------------
local function read(path)
	local ok, data = pcall(fs.readFile, path)
	return ok and data or ""
end

local combat = read(ROOT .. "ServerScriptService/PixelRollersTD/CombatService.lua")
local effects = read(ROOT .. "StarterPlayerScripts/PixelRollersTD/Effects.lua")

local function sumCaps(source, marker)
	local startAt = string.find(source, marker, 1, true)
	if not startAt then
		return 0, {}
	end
	local finish = string.find(source, "}", startAt, true)
	if not finish then
		return 0, {}
	end
	local block = string.sub(source, startAt, finish)
	local total, names = 0, {}
	for name, value in string.gmatch(block, "(%w+)%s*=%s*(%d+)") do
		total = total + tonumber(value)
		names[#names + 1] = name .. "=" .. value
	end
	return total, names
end

local serverCap, serverNames = sumCaps(combat, "local EFFECT_CAPS = {")
local function sumConstants(source, names)
	local total = 0
	for _, name in ipairs(names) do
		local value = tonumber(string.match(source, "local " .. name .. "%s*=%s*(%d+)"))
		total = total + (value or 0)
	end
	return total
end
local clientParts = sumConstants(effects, { "DAMAGE_POOL", "PARTICLE_POOL", "FLASH_POOL", "RIPPLE_POOL" })
local coinLabels = sumConstants(effects, { "COIN_POOL" })

check("server effect caps found", serverCap > 0, table.concat(serverNames, " "))
check("client part pools found", clientParts > 0, tostring(clientParts))
local worstCase = serverCap + clientParts
check(
	"worst-case effect parts stay under 300",
	worstCase <= 300,
	string.format("server %d + client %d = %d parts, plus %d coin labels (Gui)", serverCap, clientParts, worstCase, coinLabels)
)

--------------------------------------------------------------------------------
-- 3. No Instance.new inside a per-frame body.
--------------------------------------------------------------------------------
-- Remove comments and strings first, so a word inside them cannot skew the
-- block counter.
local function stripCode(source)
	local text = source
	text = string.gsub(text, "%-%-%[%[.-%]%]", " ")
	text = string.gsub(text, "%-%-[^\n]*", " ")
	text = string.gsub(text, '"(\\.|[^"\\\n])*"', '""')
	text = string.gsub(text, "'(\\.|[^'\\\n])*'", "''")
	return text
end

local function findWord(text, word, from)
	local at = from
	while true do
		local a, b = string.find(text, word, at, true)
		if not a then
			return nil
		end
		local before = string.sub(text, a - 1, a - 1)
		local after = string.sub(text, b + 1, b + 1)
		if not string.match(before, "[%w_]") and not string.match(after, "[%w_]") then
			return a, b
		end
		at = b + 1
	end
end

-- Walks from `from` with an open depth of 1 and returns the end position of
-- the closure. Blocks that end with `end` are function, if, for and while.
local function bodyEnd(text, from)
	local depth = 1
	local at = from
	while true do
		local nextAt, nextB, kind
		for _, word in ipairs({ "function", "if", "for", "while", "end" }) do
			local a, b = findWord(text, word, at)
			if a and (not nextAt or a < nextAt) then
				nextAt, nextB, kind = a, b, word
			end
		end
		if not nextAt then
			return nil
		end
		if kind == "end" then
			depth = depth - 1
		else
			depth = depth + 1
		end
		if depth <= 0 then
			return nextB
		end
		at = nextB + 1
	end
end

local function listLuaFiles(dir)
	local files = {}
	local ok, entries = pcall(fs.readDir, dir)
	if not ok then
		return files
	end
	for _, name in ipairs(entries) do
		local path = dir .. "/" .. name
		local isDir, children = pcall(fs.readDir, path)
		if isDir then
			for _, inner in ipairs(listLuaFiles(path)) do
				files[#files + 1] = inner
			end
		elseif string.sub(name, -4) == ".lua" then
			files[#files + 1] = path
		end
	end
	return files
end


local files = listLuaFiles("src")
local scanned, hits = 0, 0
for _, path in ipairs(files) do
	local text = stripCode(read(path))
	local function scanBody(start, label)
		local finish = bodyEnd(text, start)
		if not finish then
			return
		end
		scanned = scanned + 1
		local body = string.sub(text, start, finish)
		if string.find(body, "Instance.new", 1, true) then
			hits = hits + 1
			print("    ALLOC in " .. label .. " loop: " .. path)
		end
	end

	for _, marker in ipairs({
		"RunService.Heartbeat:Connect(function",
		"RunService.RenderStepped:Connect(function",
	}) do
		local searchAt = 1
		while true do
			local a, b = string.find(text, marker, searchAt, true)
			if not a then
				break
			end
			searchAt = b + 1
			scanBody(b + 1, "frame")
		end
	end

	-- BindToRenderStep takes a named callback in this game, so the body is the
	-- `local function <name>` that the call refers to.
	local bindAt = 1
	while true do
		local a, b = string.find(text, "BindToRenderStep(", bindAt, true)
		if not a then
			break
		end
		bindAt = b + 1
		local lineEnd = string.find(text, "\n", b) or #text
		local line = string.sub(text, b, lineEnd)
		local inline = string.find(line, "function", 1, true)
		if inline then
			scanBody(b + inline + 8, "render step")
		else
			local callback = string.match(line, "([%w_]+)%s*%)")
			if callback then
				local named = string.find(text, "local function " .. callback, 1, true)
				if named then
					scanBody(named + #("local function " .. callback), "render step")
				end
			end
		end
	end
end

check("frame loops scanned", scanned > 0, tostring(scanned) .. " bodies")
check("no Instance.new inside a frame loop", hits == 0, tostring(hits) .. " hits")

--------------------------------------------------------------------------------
print("")
if failures == 0 then
	print("RESULT: PASS")
	process.exit(0)
else
	print(string.format("RESULT: FAIL (%d)", failures))
	process.exit(1)
end
