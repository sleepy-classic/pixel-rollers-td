--[[
	LayoutCheck (ModuleScript, client)
	--------------------------------------------------------------------------
	A read-only layout audit for the whole UI.

	It walks every visible GuiObject in the game ScreenGui and reports:
	  * OFF-SCREEN  an element more than 2 px outside the screen rect
	  * OVERLAP     two visible siblings whose rects intersect by more than
	                8 x 8 px (containers inside a scrolling frame are skipped,
	                and a sheet backdrop is never reported)

	It prints ONE line: PASS with the object count, or FAIL plus one line per
	problem. It never creates, moves or deletes an instance.

	Studio command bar:

		local LC = require(game.Players.LocalPlayer.PlayerScripts.PixelRollersTD.UI.LayoutCheck)
		LC.run()                 -- checks the live viewport
		LC.rects()               -- prints every element's position and size
		LC.run(Vector2.new(844, 390))   -- checks against a given screen size
]]

local Players = game:GetService("Players")
local GuiService = game:GetService("GuiService")
local Workspace = game:GetService("Workspace")

local LayoutCheck = {}

local SKIP_NAMES = {
	Backdrop = true,
	Selection = true,
	ToastHolder = true,
}

local function guiName()
	local ok, Theme = pcall(require, script.Parent:FindFirstChild("Theme"))
	if ok and type(Theme) == "table" and type(Theme.GUI_NAME) == "string" then
		return Theme.GUI_NAME
	end
	return "PixelRollersTD"
end

local function findGui()
	local player = Players.LocalPlayer
	if not player then
		return nil
	end
	local playerGui = player:FindFirstChild("PlayerGui")
	if not playerGui then
		return nil
	end
	return playerGui:FindFirstChild(guiName())
end

local function skipped(object)
	if SKIP_NAMES[object.Name] then
		return true
	end
	-- Sheet roots are full-screen transparent click-catchers.
	return string.sub(object.Name, 1, 9) == "SheetRoot"
end

local MIN_SIDE = 100

-- A real screen is wider and taller than 100 px. At join the camera can still
-- report 1x1. Measuring that makes every element look off screen, so the check
-- must wait, not guess.
local function usable(size)
	return typeof(size) == "Vector2" and size.X > MIN_SIDE and size.Y > MIN_SIDE
end

local function cameraViewport()
	local camera = Workspace.CurrentCamera
	if camera then
		return camera.ViewportSize
	end
	return Vector2.new(0, 0)
end

-- Poll the camera until it reports a real screen, then give up.
function LayoutCheck.waitViewport(timeout)
	-- os.time, not os.clock: os.clock counts CPU time and barely moves while
	-- the thread waits.
	local deadline = os.time() + (timeout or 15)
	while os.time() < deadline do
		local size = cameraViewport()
		if usable(size) then
			return size
		end
		task.wait(0.2)
	end
	local size = cameraViewport()
	if usable(size) then
		return size
	end
	return nil
end

-- Returns a real size, or nil. It never returns a made-up size.
local function viewportOf(viewport)
	if usable(viewport) then
		return viewport
	end
	return LayoutCheck.waitViewport()
end

function LayoutCheck.joinPath(instance)
	local parts = {}
	local node = instance
	while node do
		if node:IsA("ScreenGui") or node == game then
			break
		end
		table.insert(parts, 1, node.Name)
		node = node.Parent
	end
	return table.concat(parts, "/")
end

-- Visible, non-scrolled GuiObjects with their screen rectangles.
local function collect(gui)
	local out = {}

	local function walk(parent, inheritedVisible)
		for _, child in ipairs(parent:GetChildren()) do
			if child:IsA("GuiObject") then
				local visible = inheritedVisible and child.Visible
				if visible and not skipped(child) then
					local position = child.AbsolutePosition
					local size = child.AbsoluteSize
					if size.X > 0 and size.Y > 0 then
						table.insert(out, {
							object = child,
							parent = child.Parent,
							path = LayoutCheck.joinPath(child),
							x = position.X,
							y = position.Y,
							w = size.X,
							h = size.Y,
						})
					end
					-- Content inside a ScrollingFrame may sit off the canvas on
					-- purpose, so it is drawn but not audited.
					if not child:IsA("ScrollingFrame") then
						walk(child, true)
					end
				end
			end
		end
	end

	walk(gui, true)
	return out
end

local function isInvisibleFrame(entry)
	local object = entry.object
	if object:IsA("TextLabel") or object:IsA("TextButton") then
		return false
	end
	if object:IsA("Frame") and object.BackgroundTransparency >= 0.99 then
		return true
	end
	return false
end

local function insideButton(entry)
	local parent = entry.parent
	return parent ~= nil and (parent:IsA("TextButton") or parent:IsA("ImageButton"))
end

function LayoutCheck.rects(viewport)
	local gui = findGui()
	if not gui then
		return {}
	end
	local list = {}
	for _, entry in ipairs(collect(gui)) do
		table.insert(list, { path = entry.path, x = entry.x, y = entry.y, w = entry.w, h = entry.h })
	end
	local size = viewportOf(viewport)
	if not size then
		print("[PRTD Layout] SKIP: viewport not ready")
		return list
	end
	print(string.format("[PRTD Layout] %d visible objects at %dx%d", #list, size.X, size.Y))
	for _, row in ipairs(list) do
		print(string.format("  %-52s x=%6.1f y=%6.1f w=%6.1f h=%6.1f", row.path, row.x, row.y, row.w, row.h))
	end
	return list
end

-- Returns ok, problems, skipped. Skipped means the screen size was not known
-- yet; that is not a pass and not a failure.
function LayoutCheck.run(viewport)
	local size = viewportOf(viewport)
	if not size then
		LayoutCheck.watch()
		print("[PRTD Layout] SKIP: viewport not ready")
		return true, {}, true
	end

	local gui = findGui()
	if not gui then
		print("[PRTD Layout] FAIL: 1 problems at " .. size.X .. "x" .. size.Y)
		warn("  [PRTD Layout] ScreenGui is missing, nothing to check")
		return false, { "ScreenGui missing" }, false
	end

	local objects = collect(gui)
	local problems = {}
	local tolerance = 2

	-- 1. Off screen.
	for _, entry in ipairs(objects) do
		local right = entry.x + entry.w
		local bottom = entry.y + entry.h
		if entry.x < -tolerance or entry.y < -tolerance or right > size.X + tolerance or bottom > size.Y + tolerance then
			table.insert(problems, string.format(
				"off screen: %s  x=%.0f y=%.0f w=%.0f h=%.0f (screen %dx%d)",
				entry.path, entry.x, entry.y, entry.w, entry.h, size.X, size.Y
			))
		end
	end

	-- 2. Sibling overlap.
	local byParent = {}
	for _, entry in ipairs(objects) do
		if not isInvisibleFrame(entry) and not insideButton(entry) then
			local key = entry.parent
			byParent[key] = byParent[key] or {}
			table.insert(byParent[key], entry)
		end
	end

	for _, group in pairs(byParent) do
		for i = 1, #group do
			for j = i + 1, #group do
				local a, b = group[i], group[j]
				local overlapX = math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x)
				local overlapY = math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y)
				if overlapX > 8 and overlapY > 8 then
					table.insert(problems, string.format(
						"overlap: %s over %s by %.0fx%.0f px",
						a.path, b.path, overlapX, overlapY
					))
				end
			end
		end
	end

	-- A HUD that failed to build leaves almost nothing to measure. That is a
	-- failure, not a pass: the earlier run reported PASS with 1 object.
	if #objects < 10 then
		table.insert(problems, string.format(
			"only %d visible objects: the HUD (or a sheet) did not build", #objects
		))
	end

	LayoutCheck.watch()

	if #problems == 0 then
		print(string.format("[PRTD Layout] PASS: %d objects inside %dx%d", #objects, size.X, size.Y))
		return true, problems, false
	end

	print(string.format("[PRTD Layout] FAIL: %d problems at %dx%d", #problems, size.X, size.Y))
	for _, line in ipairs(problems) do
		warn("  [PRTD Layout] " .. line)
	end
	return false, problems, false
end

-- Turn the phone or resize the window: measure again with the new screen.
local watching = false
function LayoutCheck.watch()
	if watching then
		return
	end
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	watching = true
	local pending = nil
	camera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
		if not usable(camera.ViewportSize) then
			return
		end
		if pending then
			task.cancel(pending)
		end
		pending = task.delay(0.6, function()
			pending = nil
			LayoutCheck.run(camera.ViewportSize)
		end)
	end)
end

return LayoutCheck
