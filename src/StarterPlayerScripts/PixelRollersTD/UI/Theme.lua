--[[
	Theme (ModuleScript, client)
	--------------------------------------------------------------------------
	Every pixel in the UI comes from this file: the gold-on-ink palette, the
	Arcade font, rounded panels, big touch/gamepad buttons and the 2D pixel
	tower icons.

	Feature modules build their screens with these helpers and never set raw
	properties themselves, so all panels look and behave the same.

	Theme.make(className, props, children)
	Theme.panel / label / button / scroll / bar / towerIcon / rarityColor
	Theme.tween(obj, props, seconds)
]]

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))

-- Rarities is optional at load time so a missing sibling module cannot break
-- the whole UI; the fallback colours below are used until it appears.
local raritiesOk, Rarities = pcall(require, Shared:WaitForChild("Rarities", 15))

local Theme = {}

Theme.FONT = Enum.Font.Arcade
Theme.GUI_NAME = "PixelRollersTD"

-- Set to true while debugging: reports every property a caller set that the
-- class does not have. Off by default so a feature module cannot spam output.
local DEBUG_PROPS = false

-- ------------------------------------------------------------------ colours --
Theme.colors = {
	ink = Config.Palette.ink,
	panel = Config.Palette.panel,
	panelLight = Color3.fromRGB(32, 38, 58),
	gold = Config.Palette.gold,
	goldDark = Config.Palette.goldDark,
	white = Config.Palette.white,
	green = Config.Palette.green,
	red = Config.Palette.red,
	blue = Config.Palette.blue,
	purple = Config.Palette.purple,
	text = Color3.fromRGB(240, 244, 255),
	muted = Color3.fromRGB(150, 162, 190),
	stroke = Color3.fromRGB(74, 86, 118),
	danger = Config.Palette.red,
	backdrop = Color3.fromRGB(6, 8, 14),
	shadow = Color3.fromRGB(4, 5, 9),
	coin = Color3.fromRGB(255, 206, 92),
	gem = Color3.fromRGB(96, 214, 255),
	black = Color3.fromRGB(0, 0, 0),
}

-- ------------------------------------------------------------------- basics --
-- The one ScreenGui for the whole game. Main.client.lua creates it first, so
-- this normally just finds it.
function Theme.gui()
	local player = Players.LocalPlayer
	if not player then
		error("[PixelRollersTD] no LocalPlayer")
	end
	local playerGui = player:WaitForChild("PlayerGui")
	local existing = playerGui:FindFirstChild(Theme.GUI_NAME)
	if existing then
		return existing
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = Theme.GUI_NAME
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = 5
	gui.Parent = playerGui
	return gui
end

-- Create an instance, apply properties, then parent. `children` may be one
-- instance or a list. Bad values are ignored so a typo cannot kill a screen.
function Theme.make(className, props, children)
	local instance = Instance.new(className)
	if props then
		for key, value in pairs(props) do
			if key ~= "Parent" and key ~= "parent" and key ~= "children" and key ~= "Children" then
				local ok = pcall(function()
					instance[key] = value
				end)
				if not ok and DEBUG_PROPS then
					warn("[PixelRollersTD] Theme.make could not set " .. tostring(key) .. " on " .. className)
				end
			end
		end
	end
	if children then
		if typeof(children) == "Instance" then
			children.Parent = instance
		else
			for _, child in ipairs(children) do
				if typeof(child) == "Instance" then
					child.Parent = instance
				end
			end
		end
	end
	local targetParent = props and (props.Parent or props.parent) or nil
	if targetParent then
		instance.Parent = targetParent
	end
	return instance
end

function Theme.corner(object, radius)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius or 8)
	corner.Parent = object
	return object
end

function Theme.stroke(object, color, thickness)
	local stroke = Instance.new("UIStroke")
	stroke.Color = color or Theme.colors.stroke
	stroke.Thickness = thickness or 2
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = object
	return object
end

-- A gold selection outline that follows gamepad focus. Every button gets one.
local function selectionImage()
	local image = Instance.new("Frame")
	image.Name = "Selection"
	image.BackgroundTransparency = 1
	image.Size = UDim2.fromScale(1, 1)
	local stroke = Instance.new("UIStroke")
	stroke.Color = Theme.colors.gold
	stroke.Thickness = 3
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = image
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = image
	return image
end

function Theme.tween(object, properties, seconds)
	local tween = TweenService:Create(
		object,
		TweenInfo.new(seconds or 0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		properties
	)
	tween:Play()
	return tween
end

-- ------------------------------------------------------------------ widgets --
function Theme.label(props)
	props = props or {}
	local label = Theme.make("TextLabel", {
		Name = props.Name or "Label",
		Size = props.size or UDim2.new(1, 0, 0, 26),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		BackgroundColor3 = props.color or Theme.colors.panel,
		BackgroundTransparency = props.transparent == false and 0 or 1,
		Text = props.text or "",
		TextColor3 = props.textColor or Theme.colors.text,
		TextSize = props.textSize or 18,
		Font = props.font or Theme.FONT,
		TextXAlignment = props.align or Enum.TextXAlignment.Center,
		TextYAlignment = props.verticalAlign or Enum.TextYAlignment.Center,
		TextWrapped = props.wrap == true,
		TextTruncate = props.truncate or Enum.TextTruncate.AtEnd,
		RichText = props.rich == true,
		ZIndex = props.zIndex or 2,
		LayoutOrder = props.layoutOrder or 0,
	})
	if props.padding then
		local padding = Instance.new("UIPadding")
		padding.PaddingLeft = UDim.new(0, props.padding)
		padding.PaddingRight = UDim.new(0, props.padding)
		padding.Parent = label
	end
	label.Parent = props.parent
	return label
end

function Theme.panel(props)
	props = props or {}
	local panel = Theme.make("Frame", {
		Name = props.Name or "Panel",
		Size = props.size or UDim2.new(0.6, 0, 0.8, 0),
		Position = props.position or UDim2.fromScale(0.5, 0.5),
		AnchorPoint = props.anchor or Vector2.new(0.5, 0.5),
		BackgroundColor3 = props.color or Theme.colors.panel,
		BackgroundTransparency = props.transparency or 0,
		BorderSizePixel = 0,
		ZIndex = props.zIndex or 3,
		Visible = props.visible ~= false,
	})
	Theme.corner(panel, props.radius or 10)
	Theme.stroke(panel, props.strokeColor or Theme.colors.stroke, props.strokeThickness or 2)
	if props.padding then
		local padding = Theme.make("UIPadding", {
			PaddingTop = UDim.new(0, props.padding),
			PaddingBottom = UDim.new(0, props.padding),
			PaddingLeft = UDim.new(0, props.padding),
			PaddingRight = UDim.new(0, props.padding),
		})
		padding.Parent = panel
	end
	panel.Parent = props.parent
	return panel
end

-- Large, accessible button. Works with mouse, touch and gamepad (Activated).
-- Every button has a gold selection outline and a 44 px minimum height.
function Theme.button(props)
	props = props or {}
	local size = props.size or UDim2.new(0, 160, 0, 44)
	if size.Y.Offset < 44 and size.Y.Scale == 0 then
		size = UDim2.new(size.X.Scale, size.X.Offset, 0, 44)
	end
	local button = Theme.make("TextButton", {
		Name = props.Name or "Button",
		Size = size,
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		BackgroundColor3 = props.color or Theme.colors.panelLight,
		BackgroundTransparency = props.transparency or 0,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = props.text or "",
		TextColor3 = props.textColor or Theme.colors.text,
		TextSize = props.textSize or 18,
		Font = Theme.FONT,
		TextWrapped = props.wrap == true,
		ZIndex = props.zIndex or 4,
		LayoutOrder = props.layoutOrder or 0,
		Selectable = true,
	})
	Theme.corner(button, props.radius or 8)
	Theme.stroke(button, props.strokeColor or Theme.colors.stroke, props.strokeThickness or 2)
	-- The selection image is parented and starts hidden; the engine shows it
	-- while the button holds gamepad focus. SelectionGained also tints the
	-- background, so focus is always visible even without the ring.
	local focusImage = selectionImage()
	focusImage.Visible = false
	focusImage.Parent = button
	button.SelectionImageObject = focusImage

	local baseColor = button.BackgroundColor3
	local baseStroke = button:FindFirstChildOfClass("UIStroke")

	local function hover(on)
		if props.color then
			return
		end
		Theme.tween(button, {
			BackgroundColor3 = on and Theme.colors.panelLight:Lerp(Theme.colors.gold, 0.22) or baseColor,
		}, 0.12)
		if baseStroke then
			baseStroke.Color = on and Theme.colors.gold or Theme.colors.stroke
		end
	end

	button.MouseEnter:Connect(function()
		hover(true)
	end)
	button.MouseLeave:Connect(function()
		hover(false)
	end)
	button.SelectionGained:Connect(function()
		hover(true)
	end)
	button.SelectionLost:Connect(function()
		hover(false)
	end)

	-- Debounce: gamepad Activated can fire quickly, and a double purchase or
	-- double roll is worse than a missed tap.
	local lastFire = 0
	button.Activated:Connect(function()
		local now = os.clock()
		if now - lastFire < 0.18 then
			return
		end
		lastFire = now
		if type(props.onClick) == "function" then
			local ok, err = pcall(props.onClick, button)
			if not ok then
				warn("[PixelRollersTD] button callback failed: " .. tostring(err))
			end
		end
	end)

	button.Parent = props.parent
	return button
end

-- ScrollingFrame with a vertical list or grid layout inside.
function Theme.scroll(props)
	props = props or {}
	local scroll = Theme.make("ScrollingFrame", {
		Name = props.Name or "Scroll",
		Size = props.size or UDim2.fromScale(1, 1),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		BackgroundColor3 = props.color or Theme.colors.ink,
		BackgroundTransparency = props.transparency or 0.35,
		BorderSizePixel = 0,
		CanvasSize = UDim2.fromOffset(0, 0),
		ScrollBarThickness = props.scrollBarThickness or 8,
		ScrollBarImageColor3 = Theme.colors.gold,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ZIndex = props.zIndex or 3,
	})
	Theme.corner(scroll, props.radius or 8)
	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, props.padding or 8)
	padding.PaddingBottom = UDim.new(0, props.padding or 8)
	padding.PaddingLeft = UDim.new(0, props.padding or 8)
	padding.PaddingRight = UDim.new(0, props.padding or 8)
	padding.Parent = scroll

	if props.grid then
		local grid = Instance.new("UIGridLayout")
		grid.CellSize = props.grid.cellSize or UDim2.fromOffset(96, 96)
		grid.CellPadding = props.grid.padding or UDim2.fromOffset(6, 6)
		grid.FillDirectionMaxCells = props.grid.columns or 6
		grid.SortOrder = Enum.SortOrder.LayoutOrder
		grid.Parent = scroll
	else
		local list = Instance.new("UIListLayout")
		list.Padding = UDim.new(0, props.gap or 6)
		list.SortOrder = Enum.SortOrder.LayoutOrder
		list.Parent = scroll
	end
	scroll.Parent = props.parent
	return scroll
end

-- Horizontal progress bar. Returns (container, setFraction).
function Theme.bar(props)
	props = props or {}
	local holder = Theme.make("Frame", {
		Name = props.Name or "Bar",
		Size = props.size or UDim2.new(1, 0, 0, 10),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		BackgroundColor3 = Theme.colors.ink,
		BorderSizePixel = 0,
		ZIndex = props.zIndex or 3,
	})
	Theme.corner(holder, 5)
	local fill = Theme.make("Frame", {
		Name = "Fill",
		Size = UDim2.fromScale(0, 1),
		BackgroundColor3 = props.color or Theme.colors.gold,
		BorderSizePixel = 0,
		ZIndex = 4,
	})
	Theme.corner(fill, 5)
	fill.Parent = holder
	holder.Parent = props.parent
	local function setFraction(fraction)
		local value = math.clamp(tonumber(fraction) or 0, 0, 1)
		Theme.tween(fill, { Size = UDim2.fromScale(value, 1) }, 0.25)
	end
	return holder, setFraction
end

-- -------------------------------------------------------------- tower icons --
-- 8x8 pixel patterns. 'b' base colour, 'a' accent, 'd' shaded base, 'w' white.
local PATTERNS = {
	cube = {
		"........",
		"...aa...",
		"..aaaa..",
		"..bbbb..",
		".bbbbbb.",
		".baaaab.",
		"..bbbb..",
		"..dddd..",
	},
	tall = {
		"...aa...",
		"..bbbb..",
		"..bbbb..",
		"..baab..",
		"..bbbb..",
		".bbbbbb.",
		"..bbbb..",
		"..dddd..",
	},
	twin = {
		"..a..a..",
		"..b..b..",
		".abbaab.",
		"..b..b..",
		"..b..b..",
		"..b..b..",
		".abbaab.",
		"..d..d..",
	},
	ring = {
		"...aa...",
		"..abba..",
		".ab..ba.",
		".b....b.",
		".ab..ba.",
		"..abba..",
		"...aa...",
		"........",
	},
	spike = {
		"...a....",
		"..aaa...",
		"..bab...",
		".bbabb..",
		"..bab...",
		"..bbb...",
		".bbbbb..",
		"..ddd...",
	},
	orb = {
		"........",
		"..aaaa..",
		".abbbba.",
		"abbwwbba",
		"abbwwbba",
		".abbbba.",
		"..aaaa..",
		"........",
	},
	dome = {
		"...aa...",
		"..aaaa..",
		".abbbba.",
		".bbbbbb.",
		"abbbbbba",
		"abbbbbba",
		".bbddbb.",
		"..dddd..",
	},
	wide = {
		"........",
		"..aaaa..",
		".abbbba.",
		"abbbbbba",
		"abbbbbba",
		".bbbbbb.",
		".dddddd.",
		".d.dd.d.",
	},
}

local iconCache = {}

local function colorForSymbol(symbol, base, accent, shiny)
	if symbol == "a" then
		return shiny and Theme.colors.gold or accent
	elseif symbol == "d" then
		return base:Lerp(Theme.colors.black, 0.55)
	elseif symbol == "w" then
		return Theme.colors.white
	end
	return shiny and base:Lerp(Theme.colors.gold, 0.65) or base
end

-- Builds a chunky pixel-art preview of a tower from Frames. No images needed,
-- so it looks the same on every device.
function Theme.towerIcon(tower, pixels, shiny)
	pixels = pixels or 48
	if type(tower) ~= "table" then
		return Theme.make("Frame", {
			Size = UDim2.fromOffset(pixels, pixels),
			BackgroundColor3 = Theme.colors.panelLight,
			BorderSizePixel = 0,
		})
	end
	local cacheKey = tostring(tower.id) .. "|" .. tostring(pixels) .. "|" .. tostring(shiny == true)
	local cached = iconCache[cacheKey]
	if cached then
		return cached:Clone()
	end

	-- Every tower carries its own 8x8 `icon` (Towers.icons). The shape pattern
	-- is only the fallback for a record that has no icon yet.
	local pattern = tower.icon
	if type(pattern) ~= "table" or #pattern ~= 8 then
		pattern = PATTERNS[tower.shape or "cube"] or PATTERNS.cube
	end
	local colors = tower.colors or {}
	local base = colors.base or Theme.colors.blue
	local accent = colors.accent or Theme.colors.gold
	local unit = pixels / 8

	local icon = Theme.make("Frame", {
		Name = "Icon_" .. tostring(tower.id),
		Size = UDim2.fromOffset(pixels, pixels),
		BackgroundColor3 = Theme.colors.ink,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ZIndex = 3,
	})

	for row = 1, 8 do
		local line = pattern[row]
		for column = 1, 8 do
			local symbol = string.sub(line, column, column)
			if symbol ~= "." then
				local block = Theme.make("Frame", {
					Size = UDim2.fromOffset(unit, unit),
					Position = UDim2.fromOffset((column - 1) * unit, (row - 1) * unit),
					BackgroundColor3 = colorForSymbol(symbol, base, accent, shiny == true),
					BorderSizePixel = 0,
					ZIndex = 4,
				})
				block.Parent = icon
			end
		end
	end

	iconCache[cacheKey] = icon
	return icon:Clone()
end

function Theme.rarityColor(rarityName)
	if raritiesOk and Rarities then
		return Rarities.get(rarityName).color
	end
	return Theme.colors.muted
end

function Theme.rarityGlow(rarityName)
	if raritiesOk and Rarities then
		return Rarities.get(rarityName).glow
	end
	return Theme.colors.stroke
end

return Theme
