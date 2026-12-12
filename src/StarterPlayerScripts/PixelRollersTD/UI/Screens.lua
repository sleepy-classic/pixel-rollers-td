--[[
	Screens (ModuleScript, client)
	--------------------------------------------------------------------------
	A tiny screen manager. Every panel module registers itself with a name and
	two functions (open / close), and the HUD talks only to this module.

	Only one panel is open at a time. Panels own their own frames and show or
	hide them inside their open()/close() callbacks; this module never touches
	panel layout, which keeps feature modules independent.
]]

local Screens = {}

local registry = {}
local currentName = nil
local changedCallbacks = {}

local function notifyChanged(name)
	for _, callback in ipairs(changedCallbacks) do
		local ok, err = pcall(callback, name)
		if not ok then
			warn("[PixelRollersTD] Screens listener failed: " .. tostring(err))
		end
	end
end

-- Register a panel under `name`. The panel table must have open(); close() is
-- optional. Re-registering the same name replaces the old panel.
function Screens.register(name, panel)
	if type(name) ~= "string" or type(panel) ~= "table" then
		return
	end
	registry[name] = panel
end

function Screens.exists(name)
	return registry[name] ~= nil
end

-- Close the open panel, if any.
function Screens.close()
	local panel = currentName and registry[currentName]
	currentName = nil
	if panel and type(panel.close) == "function" then
		local ok, err = pcall(panel.close)
		if not ok then
			warn("[PixelRollersTD] panel close failed: " .. tostring(err))
		end
	end
	notifyChanged(nil)
end

function Screens.closeAll()
	Screens.close()
end

-- Open a registered panel. Opening the already open panel is a no-op.
function Screens.open(name)
	local panel = registry[name]
	if not panel then
		return false
	end
	if currentName == name then
		return true
	end
	Screens.close()
	currentName = name
	if type(panel.open) == "function" then
		local ok, err = pcall(panel.open)
		if not ok then
			warn("[PixelRollersTD] panel open failed: " .. tostring(err))
			currentName = nil
			return false
		end
	end
	notifyChanged(name)
	return true
end

function Screens.toggle(name)
	if currentName == name then
		Screens.close()
		return false
	end
	return Screens.open(name)
end

function Screens.current()
	return currentName
end

-- Listen for open / close changes, e.g. to move gamepad focus. Callback gets
-- the new panel name, or nil when everything closed.
function Screens.onChanged(callback)
	if type(callback) ~= "function" then
		return function() end
	end
	table.insert(changedCallbacks, callback)
	return function()
		for index, entry in ipairs(changedCallbacks) do
			if entry == callback then
				table.remove(changedCallbacks, index)
				break
			end
		end
	end
end

return Screens
