--[[
	Util (ModuleScript, shared)
	--------------------------------------------------------------------------
	Pure helper functions with no dependency on game state. Kept small so the
	client can require it without pulling in server code.
]]

local Util = {}

local RS = game:GetService("ReplicatedStorage")

-- --------------------------------------------------------------- numbers --
function Util.clamp(value, minimum, maximum)
	if value < minimum then
		return minimum
	elseif value > maximum then
		return maximum
	end
	return value
end

function Util.lerp(a, b, alpha)
	return a + (b - a) * alpha
end

function Util.round(value, step)
	step = step or 1
	return math.floor(value / step + 0.5) * step
end

-- 1234 -> "1.2K", 4567890 -> "4.6M". Used by every coin / damage label.
function Util.formatNumber(value)
	local number = tonumber(value) or 0
	local sign = number < 0 and "-" or ""
	number = math.abs(number)
	if number >= 1e12 then
		return sign .. string.format("%.1fT", number / 1e12)
	elseif number >= 1e9 then
		return sign .. string.format("%.1fB", number / 1e9)
	elseif number >= 1e6 then
		return sign .. string.format("%.1fM", number / 1e6)
	elseif number >= 1e3 then
		return sign .. string.format("%.1fK", number / 1e3)
	end
	return sign .. tostring(math.floor(number))
end

-- 95 -> "1:35"
function Util.formatClock(seconds)
	local total = math.max(0, math.floor(seconds))
	return string.format("%d:%02d", math.floor(total / 60), total % 60)
end

function Util.formatTime(seconds)
	local total = math.max(0, math.floor(seconds))
	if total >= 3600 then
		return string.format("%dh %dm", math.floor(total / 3600), math.floor((total % 3600) / 60))
	elseif total >= 60 then
		return string.format("%dm %ds", math.floor(total / 60), total % 60)
	end
	return tostring(total) .. "s"
end

-- ------------------------------------------------------------------ tables --
function Util.copy(source)
	if type(source) ~= "table" then
		return source
	end
	local target = {}
	for key, value in pairs(source) do
		target[key] = Util.copy(value)
	end
	return target
end

-- Weighted random pick. `entries` is a list of { weight = number, ... }.
-- `roll` is an optional 0..1 sample so tests can be deterministic.
function Util.weightedPick(entries, rand, roll)
	local total = 0
	for _, entry in ipairs(entries) do
		total = total + math.max(0, entry.weight or 0)
	end
	if total <= 0 then
		return nil
	end
	local sample = roll
	if sample == nil then
		sample = (rand and rand:NextNumber()) or math.random()
	end
	local point = sample * total
	local accumulated = 0
	for _, entry in ipairs(entries) do
		accumulated = accumulated + math.max(0, entry.weight or 0)
		if point <= accumulated then
			return entry
		end
	end
	return entries[#entries]
end

function Util.shuffle(list, rand)
	for index = #list, 2, -1 do
		local other = (rand and rand:NextInteger(1, index)) or math.random(1, index)
		list[index], list[other] = list[other], list[index]
	end
	return list
end

function Util.count(dictionary)
	local total = 0
	for _ in pairs(dictionary) do
		total = total + 1
	end
	return total
end

function Util.keys(dictionary)
	local list = {}
	for key in pairs(dictionary) do
		table.insert(list, key)
	end
	return list
end

-- --------------------------------------------------------------- geometry --
function Util.distance2D(a, b)
	local dx = a.X - b.X
	local dz = a.Z - b.Z
	return math.sqrt(dx * dx + dz * dz)
end

function Util.flatLookAt(from, to)
	local look = Vector3.new(to.X, from.Y, to.Z)
	if (look - from).Magnitude < 0.05 then
		return CFrame.new(from)
	end
	return CFrame.lookAt(from, look)
end

-- Grid helpers. Cell keys are "x:z" with 1-based indices.
function Util.cellKey(x, z)
	return tostring(x) .. ":" .. tostring(z)
end

function Util.parseCellKey(key)
	if type(key) ~= "string" then
		return nil
	end
	local x, z = string.match(key, "^(%d+):(%d+)$")
	if not x then
		return nil
	end
	return tonumber(x), tonumber(z)
end

-- -------------------------------------------------------------------- misc --
function Util.safeCall(callback, ...)
	local ok, result = pcall(callback, ...)
	if not ok then
		warn("[PixelRollersTD] callback error: " .. tostring(result))
		return nil
	end
	return result
end

-- Deep read of a nested table by path list. Used by the settings UI.
function Util.getPath(root, path)
	local node = root
	for _, key in ipairs(path) do
		if type(node) ~= "table" then
			return nil
		end
		node = node[key]
	end
	return node
end

function Util.service(name)
	return game:GetService(name)
end

-- Shared folder reference, safe on both sides.
function Util.package()
	return RS:WaitForChild("PixelRollersTD", 30)
end

return Util
