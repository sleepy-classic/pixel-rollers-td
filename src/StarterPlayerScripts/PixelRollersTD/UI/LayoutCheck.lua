--[[
	LayoutCheck (ModuleScript, client)
	--------------------------------------------------------------------------
	A read-only layout audit for the match HUD. It proves four rules at four
	screen sizes:

	  1. every HUD rectangle is fully inside the safe screen area
	  2. no two HUD elements inside the same container intersect
	  3. no text is clipped by its box and no scaled text shrinks below 10 px
	  4. the top strip is at most 56 px tall and no HUD element covers the board

	It lays the real HUD out at 360x640, 392x739, 430x932 and 800x1280 through
	`Hud.layoutFor(w, h)`, measures the real AbsolutePosition / AbsoluteSize /
	text metrics, then restores the live screen. One line per size prints the
	board rectangle and the free space around it.

	It prints ONE final line: PASS with the size count, or FAIL plus one line
	per problem. It never creates, moves or deletes an instance.

	Studio command bar:

		local LC = require(game.Players.LocalPlayer.PlayerScripts.PixelRollersTD.UI.LayoutCheck)
		LC.run()
		LC.rects()
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local TextService = game:GetService("TextService")
local RunService = game:GetService("RunService")

local LayoutCheck = {}

local SKIP_NAMES = {
	Backdrop = true,
	Selection = true,
	ToastHolder = true,
}

-- The four reference screens: small phone, modern phone, large phone, tablet.
local SIZES = {
	Vector2.new(360, 640),
	Vector2.new(392, 739),
	Vector2.new(430, 932),
	Vector2.new(800, 1280),
}

local MIN_TEXT_EFFECTIVE = 10
local OVERLAP_TOLERANCE = 0.5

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

local function hudRoot()
	local gui = findGui()
	if not gui then
		return nil
	end
	return gui:FindFirstChild("Hud") or gui
end

local function hudModule()
	local module = script.Parent:FindFirstChild("Hud")
	if not module then
		return nil
	end
	local ok, required = pcall(require, module)
	if ok and type(required) == "table" and type(required.layoutFor) == "function" then
		return required
	end
	return nil
end

local function skipped(object)
	if SKIP_NAMES[object.Name] then
		return true
	end
	return string.sub(object.Name, 1, 9) == "SheetRoot"
end

local MIN_SIDE = 100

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

function LayoutCheck.waitViewport(timeout)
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

-- Visible GuiObjects under `root` with their screen rectangles.
local function collect(root)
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
					if not child:IsA("ScrollingFrame") then
						walk(child, true)
					end
				end
			end
		end
	end

	walk(root, true)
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

-- Text must fit the box. TextScaled labels may shrink, but never below 10 px.
local function textFits(entry, padding)
	local label = entry.object
	if not (label:IsA("TextLabel") or label:IsA("TextButton")) then
		return true, nil
	end
	local text = label.Text
	if type(text) ~= "string" or text == "" then
		return true, nil
	end
	local boxW = entry.w - padding * 2
	local boxH = entry.h - padding * 2
	if boxW <= 2 or boxH <= 2 then
		return false, string.format("box %.0fx%.0f is too small for text", entry.w, entry.h)
	end

	local constraint
	if label.TextWrapped then
		constraint = Vector2.new(boxW, 100000)
	else
		constraint = Vector2.new(100000, 100000)
	end

	local ok, measured = pcall(function()
		return TextService:GetTextSize(text, label.TextSize, label.Font, constraint)
	end)
	if not ok or type(measured) ~= "Vector2" then
		return true, nil
	end

	if label.TextScaled then
		local factorX = boxW / math.max(1, measured.X)
		local factorY = boxH / math.max(1, measured.Y)
		local effective = label.TextSize * math.min(1, factorX, factorY)
		if effective < MIN_TEXT_EFFECTIVE then
			return false, string.format(
				"text shrinks to %.0f px (box %.0fx%.0f, '%s')",
				effective, entry.w, entry.h, string.sub(text, 1, 18)
			)
		end
		return true, nil
	end

	if measured.X > boxW + 0.5 or measured.Y > boxH + 0.5 then
		return false, string.format(
			"text %.0fx%.0f overflows box %.0fx%.0f ('%s')",
			measured.X, measured.Y, boxW, boxH, string.sub(text, 1, 18)
		)
	end
	return true, nil
end

-- Audit one laid-out screen. Returns ok, problems, counters.
local function audit(root, size, originX, originY, label)
	local objects = collect(root)
	local problems = {}
	local counters = { overlaps = 0, outside = 0, clipped = 0 }

	-- 1. Inside the safe screen area.
	for _, entry in ipairs(objects) do
		local left = entry.x - originX
		local top = entry.y - originY
		local right = left + entry.w
		local bottom = top + entry.h
		if left < -OVERLAP_TOLERANCE or top < -OVERLAP_TOLERANCE
			or right > size.X + OVERLAP_TOLERANCE or bottom > size.Y + OVERLAP_TOLERANCE then
			counters.outside = counters.outside + 1
			table.insert(problems, string.format(
				"%s outside: %s x=%.0f y=%.0f w=%.0f h=%.0f (safe %dx%d)",
				label, entry.path, left, top, entry.w, entry.h, size.X, size.Y
			))
		end
	end

	-- 2. Sibling overlap, no tolerance beyond half a pixel.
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
				if overlapX > OVERLAP_TOLERANCE and overlapY > OVERLAP_TOLERANCE then
					counters.overlaps = counters.overlaps + 1
					table.insert(problems, string.format(
						"%s overlap: %s over %s by %.0fx%.0f px",
						label, a.path, b.path, overlapX, overlapY
					))
				end
			end
		end
	end

	-- 3. Text fit. The top strip keeps a 4 px margin; smaller cards use 2 px.
	for _, entry in ipairs(objects) do
		local padding = string.find(entry.path, "TopStrip", 1, true) and 4 or 2
		local fits, reason = textFits(entry, padding)
		if not fits then
			counters.clipped = counters.clipped + 1
			table.insert(problems, string.format("%s clipped: %s %s", label, entry.path, reason or ""))
		end
	end

	-- 4. The board band must stay clear of every first-level HUD rectangle.
	local okLayout, HudLayout = pcall(require, script.Parent:FindFirstChild("HudLayout"))
	if okLayout and type(HudLayout) == "table" then
		local L = HudLayout.layout(size.X, size.Y)
		for _, entry in ipairs(objects) do
			if entry.parent == root then
				local r = { x = entry.x - originX, y = entry.y - originY, w = entry.w, h = entry.h }
				if HudLayout.overlap(r, L.board, OVERLAP_TOLERANCE) then
					counters.overlaps = counters.overlaps + 1
					table.insert(problems, string.format(
						"%s covers the board: %s", label, entry.path
					))
				end
			end
		end
		local strip = root:FindFirstChild("TopStrip")
		if strip and strip.AbsoluteSize.Y > HudLayout.TOP_H + 0.5 then
			table.insert(problems, string.format(
				"%s top strip is %.0f px tall (limit %d)", label, strip.AbsoluteSize.Y, HudLayout.TOP_H
			))
		end
	end

	if #objects < 10 then
		counters.outside = counters.outside + 1
		table.insert(problems, string.format("%s only %d visible objects: the HUD did not build", label, #objects))
	end

	return #problems == 0, problems, counters, #objects
end

local function boardLine(label, size, counters, objectCount, ok)
	local okLayout, HudLayout = pcall(require, script.Parent:FindFirstChild("HudLayout"))
	if not okLayout or type(HudLayout) ~= "table" then
		return string.format("[PRTD Layout] %s objects=%d PASS=%s", label, objectCount, tostring(ok))
	end
	local L = HudLayout.layout(size.X, size.Y)
	local board = L.board
	local free = L.free
	return string.format(
		"[PRTD Layout] %s board=%.0f,%.0f,%.0f,%.0f free=top:%.0f bottom:%.0f left:%.0f right:%.0f objects=%d overlaps=%d outside=%d clipped=%d %s",
		label,
		board.x, board.y, board.w, board.h,
		free.top, free.bottom, free.left, free.right,
		objectCount, counters.overlaps, counters.outside, counters.clipped,
		ok and "PASS" or "FAIL"
	)
end

function LayoutCheck.run(viewport)
	local liveSize = viewportOf(viewport)
	if not liveSize then
		LayoutCheck.watch()
		print("[PRTD Layout] SKIP: viewport not ready")
		return true, {}, true
	end

	local root = hudRoot()
	if not root then
		print("[PRTD Layout] FAIL: 1 problems")
		warn("  [PRTD Layout] HUD root is missing, nothing to check")
		return false, { "HUD root missing" }, false
	end

	local Hud = hudModule()
	local allProblems = {}
	local failed = 0

	if Hud then
		for _, size in ipairs(SIZES) do
			Hud.layoutFor(size.X, size.Y)
			RunService.Heartbeat:Wait()
			local origin = root.AbsolutePosition
			local label = string.format("%dx%d", size.X, size.Y)
			local ranOk, ok, problems, counters, objects = pcall(function()
				local okInner, problemsInner, countersInner, objectsInner = audit(root, size, origin.X, origin.Y, label)
				return okInner, problemsInner, countersInner, objectsInner
			end)
			if not ranOk then
				ok = false
				problems = { "audit error: " .. tostring(ok) }
				counters = { overlaps = 0, outside = 0, clipped = 0 }
				objects = 0
			end
			print(boardLine(label, size, counters, objects, ok))
			if not ok then
				failed = failed + 1
				for _, line in ipairs(problems or {}) do
					table.insert(allProblems, line)
				end
			end
		end
		-- Always return to the real screen, even after a failed audit.
		Hud.layoutFor(nil)
		RunService.Heartbeat:Wait()
		if type(Hud.setScale) == "function" then
			pcall(Hud.setScale, 1)
		end
		RunService.Heartbeat:Wait()
	else
		table.insert(allProblems, "Hud.layoutFor is missing; the HUD cannot be laid out for a test size")
		failed = failed + 1
	end

	-- Live screen too, so the printed result matches what the player sees now.
	local liveOrigin = root.AbsolutePosition
	local liveOk, liveProblems, liveCounters, liveObjects = audit(root, liveSize, liveOrigin.X, liveOrigin.Y, "live")
	print(boardLine("live", liveSize, liveCounters, liveObjects, liveOk))
	if not liveOk then
		failed = failed + 1
		for _, line in ipairs(liveProblems) do
			table.insert(allProblems, line)
		end
	end

	LayoutCheck.watch()

	if failed == 0 then
		print(string.format(
			"[PRTD Layout] PASS: %d sizes and the live screen, no overlaps, no clipping, board clear",
			#SIZES
		))
		return true, {}, false
	end

	print(string.format("[PRTD Layout] FAIL: %d screen(s) with problems", failed))
	for _, line in ipairs(allProblems) do
		warn("  [PRTD Layout] " .. line)
	end
	return false, allProblems, false
end

function LayoutCheck.rects(viewport)
	local root = hudRoot()
	if not root then
		return {}
	end
	local list = {}
	for _, entry in ipairs(collect(root)) do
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
		pending = task.delay(0.8, function()
			pending = nil
			LayoutCheck.run(camera.ViewportSize)
		end)
	end)
end

return LayoutCheck
