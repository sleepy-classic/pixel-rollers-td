--[[
	Sheet (ModuleScript, client)
	--------------------------------------------------------------------------
	One full-height sheet at a time. A sheet slides up from the bottom, dims the
	game behind it, and has a big gold X to close. Nothing floats in a corner.

	Usage from a panel module:

		local Sheet = require(script.Parent.Sheet)

		function Panel.open()
			Sheet.open({
				name = "loadout",
				title = "LOADOUT",
				onClose = function() ... end,
				build = function(content, close, sheet)
					-- content is a full-size frame inside the sheet body.
					-- Add a ScrollingFrame or a fixed layout here.
				end,
			})
		end

	Sheets also register with Screens, so Placement cancels build mode while a
	sheet is open (Screens.current() is the sheet name).
]]

local TweenService = game:GetService("TweenService")
local GuiService = game:GetService("GuiService")

local UI = script.Parent
local Theme = require(UI:WaitForChild("Theme"))
local Screens = require(UI:WaitForChild("Screens"))
local Kit = require(UI:WaitForChild("Kit"))

local Sheet = {}

local current = nil   -- { name, root, sheet, destroy }

local function destroyCurrent(animate)
	if not current then
		return
	end
	local entry = current
	current = nil
	if not animate then
		entry.destroy()
		return
	end
	local out = TweenService:Create(
		entry.sheet,
		TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ Position = UDim2.new(0, 0, 1, 0) }
	)
	TweenService:Create(entry.root, TweenInfo.new(0.18), { BackgroundTransparency = 1 }):Play()
	out.Completed:Connect(entry.destroy)
	out:Play()
end

function Sheet.isOpen()
	return current ~= nil
end

function Sheet.currentName()
	return current and current.name or nil
end

-- spec: name, title, subtitle, build(content, close, sheet), onClose
function Sheet.open(spec)
	spec = spec or {}
	if type(spec.build) ~= "function" then
		return false
	end

	destroyCurrent(false)

	local gui = Theme.gui()
	gui.IgnoreGuiInset = false

	local root = Kit.make("Frame", {
		Name = "SheetRoot_" .. tostring(spec.name or "sheet"),
		Size = UDim2.fromScale(1, 1),
		Position = UDim2.fromOffset(0, 0),
		BackgroundColor3 = Kit.colors.backdrop,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ZIndex = 60,
	})
	root.Parent = gui

	local sheet = Kit.make("Frame", {
		Name = "Sheet",
		Size = UDim2.new(1, 0, 1, -56),
		Position = UDim2.new(0, 0, 1, 0),
		BackgroundColor3 = Kit.colors.ink,
		BorderSizePixel = 0,
		ZIndex = 61,
	})
	Kit.corner(sheet, 18)
	sheet.Parent = root

	-- Header: title on the left, X on the right.
	local header = Kit.make("Frame", {
		Name = "Header",
		Size = UDim2.new(1, -24, 0, 64),
		Position = UDim2.fromOffset(12, 10),
		BackgroundTransparency = 1,
		ZIndex = 62,
	})
	header.Parent = sheet

	Kit.text(header, {
		name = "Title",
		text = spec.title or "",
		textSize = Kit.TEXT_BIG,
		color = Kit.colors.gold,
		size = UDim2.new(1, -80, 0, 32),
		position = UDim2.fromOffset(8, 0),
	})
	if spec.subtitle then
		Kit.text(header, {
			name = "Subtitle",
			text = spec.subtitle,
			textSize = Kit.TEXT,
			color = Kit.colors.muted,
			size = UDim2.new(1, -80, 0, 24),
			position = UDim2.fromOffset(8, 32),
		})
	end

	local closeButton = Kit.action(header, {
		name = "Close",
		text = "X",
		textSize = Kit.TEXT_BIG,
		size = UDim2.fromOffset(60, 60),
		position = UDim2.new(1, -60, 0, 0),
		radius = 30,
	})

	local body = Kit.make("Frame", {
		Name = "Body",
		Size = UDim2.new(1, -24, 1, -96),
		Position = UDim2.fromOffset(12, 80),
		BackgroundTransparency = 1,
		ZIndex = 62,
	})
	body.Parent = sheet

	local entry
	local function destroy()
		if spec.onClose then
			pcall(spec.onClose)
		end
		root:Destroy()
	end

	local function close()
		if current and current.name == tostring(spec.name) then
			current = nil
			if Screens.current() == tostring(spec.name) then
				Screens.close()
			else
				destroyCurrent(true)
			end
		else
			destroyCurrent(true)
		end
	end

	entry = { name = tostring(spec.name or "sheet"), root = root, sheet = sheet, destroy = destroy }
	current = entry

	-- The X and the backdrop both close the sheet.
	closeButton.Activated:Connect(function()
		close()
	end)
	local backdropButton = Kit.make("TextButton", {
		Name = "Backdrop",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "",
		ZIndex = 60,
	})
	backdropButton.Parent = root
	backdropButton.Activated:Connect(function()
		close()
	end)

	-- Register with Screens so Placement stops build mode and legacy panels
	-- close when a sheet opens.
	Screens.register(entry.name, { open = function() end, close = destroy })
	local ok = Screens.open(entry.name)
	if not ok then
		root:Destroy()
		current = nil
		return false
	end

	-- The sheet itself also runs delay()ed updates from its builder.
	local okBuild, err = pcall(spec.build, body, close, {
		name = entry.name,
		root = root,
		sheet = sheet,
		close = close,
		onClose = function(callback)
			local previous = spec.onClose
			spec.onClose = function()
				if previous then
					pcall(previous)
				end
				pcall(callback)
			end
		end,
	})
	if not okBuild then
		warn("[PixelRollersTD] sheet build failed: " .. tostring(err))
		close()
		return false
	end

	-- Slide up and dim.
	TweenService:Create(sheet, TweenInfo.new(0.24, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Position = UDim2.new(0, 0, 0, 56),
	}):Play()
	TweenService:Create(root, TweenInfo.new(0.24), { BackgroundTransparency = 0.45 }):Play()

	-- Keep gamepad users out of the hidden HUD while the sheet is open.
	if GuiService then
		GuiService.SelectedObject = closeButton
	end

	return true
end

function Sheet.close()
	if not current then
		return
	end
	if Screens.current() == current.name then
		Screens.close()
	else
		destroyCurrent(true)
	end
end

return Sheet
