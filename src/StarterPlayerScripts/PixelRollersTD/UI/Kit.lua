--[[
	Kit (ModuleScript, client)
	--------------------------------------------------------------------------
	Phone-first UI primitives. One source for sizes, colours and pressed states,
	so every rebuilt screen looks the same.

	Rules baked in here:
	  * pixel font (Enum.Font.Arcade) everywhere
	  * text is at least 18 px
	  * buttons are at least 56 px tall, gold for the main action
	  * every button has a visible pressed state (darker colour + small shrink)
	  * panels use the gold-on-ink palette from Config

	Nothing here talks to the server or reads State.
]]

local TweenService = game:GetService("TweenService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.Kit: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config") or Package:WaitForChild("Config", 10))

local Kit = {}

Kit.FONT = Enum.Font.Arcade
Kit.TEXT = 18          -- smallest text size allowed on a phone
Kit.TEXT_BIG = 24
Kit.TEXT_HUGE = 34
Kit.TALL = 56          -- smallest button height on a phone
Kit.TALL_BIG = 68
Kit.TAP = 64           -- round icon buttons

Kit.colors = {
	ink = Config.Palette.ink,
	panel = Config.Palette.panel,
	panelLight = Color3.fromRGB(32, 38, 58),
	gold = Config.Palette.gold,
	goldDark = Config.Palette.goldDark,
	white = Config.Palette.white,
	text = Color3.fromRGB(240, 244, 255),
	muted = Color3.fromRGB(178, 188, 210),
	green = Config.Palette.green,
	red = Config.Palette.red,
	blue = Config.Palette.blue,
	purple = Config.Palette.purple,
	stroke = Color3.fromRGB(74, 86, 118),
	backdrop = Color3.fromRGB(4, 5, 9),
}

local colors = Kit.colors

-- Create an instance, set properties that exist, then parent it. A bad property
-- is ignored instead of killing the screen.
function Kit.make(className, props, children)
	local instance = Instance.new(className)
	if props then
		for key, value in pairs(props) do
			if key ~= "Parent" and key ~= "parent" then
				pcall(function()
					instance[key] = value
				end)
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
	if props and props.parent then
		instance.Parent = props.parent
	end
	return instance
end

function Kit.corner(object, radius)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius or 12)
	corner.Parent = object
	return object
end

function Kit.stroke(object, color, thickness)
	local stroke = Instance.new("UIStroke")
	stroke.Color = color or colors.stroke
	stroke.Thickness = thickness or 2
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = object
	return stroke
end

-- Text with a guaranteed readable size. `props.textSize` below 18 is raised.
function Kit.text(parent, props)
	props = props or {}
	local size = props.textSize or Kit.TEXT
	if size < Kit.TEXT then
		size = Kit.TEXT
	end
	local label = Kit.make("TextLabel", {
		Name = props.name or "Text",
		Size = props.size or UDim2.new(1, 0, 0, size + 8),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		BackgroundTransparency = 1,
		Text = props.text or "",
		TextColor3 = props.color or colors.text,
		TextSize = size,
		Font = Kit.FONT,
		-- TextScaled lets the engine fit a short label inside a small box on
		-- a 360 px phone without ever clipping it.
		TextScaled = props.scaled == true,
		TextXAlignment = props.align or Enum.TextXAlignment.Left,
		TextYAlignment = props.verticalAlign or Enum.TextYAlignment.Center,
		TextWrapped = props.wrap == true,
		TextTruncate = Enum.TextTruncate.AtEnd,
		ZIndex = props.z or 3,
		LayoutOrder = props.order or 0,
	})
	label.Parent = parent
	return label
end

-- Gold/dark button, 56 px tall minimum, with a pressed state.
-- props: text, size, position, anchor, color, textColor, onClick, name, z,
--        kind ("gold" | "dark" | "danger"), textSize
function Kit.button(parent, props)
	props = props or {}
	local kind = props.kind or "dark"
	local baseColor = props.color
	if not baseColor then
		if kind == "gold" then
			baseColor = colors.gold
		elseif kind == "danger" then
			baseColor = colors.red
		else
			baseColor = colors.panelLight
		end
	end
	local textColor = props.textColor or (kind == "gold" and colors.ink or colors.text)

	local size = props.size or UDim2.new(1, 0, 0, Kit.TALL)
	local minHeight = props.min or Kit.TALL
	if size.Y.Scale == 0 and size.Y.Offset < minHeight then
		size = UDim2.new(size.X.Scale, size.X.Offset, 0, minHeight)
	end

	local button = Kit.make("TextButton", {
		Name = props.name or "Button",
		Size = size,
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		BackgroundColor3 = baseColor,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = props.text or "",
		TextColor3 = textColor,
		TextSize = props.textSize or Kit.TEXT,
		Font = Kit.FONT,
		TextScaled = props.textScaled == true,
		TextWrapped = props.wrap == true,
		Selectable = true,
		ZIndex = props.z or 4,
		LayoutOrder = props.order or 0,
	})
	Kit.corner(button, props.radius or 12)
	Kit.stroke(button, props.strokeColor or (kind == "gold" and colors.goldDark or colors.stroke), 2)

	local scale = Kit.make("UIScale", { Scale = 1 })
	scale.Parent = button

	local isHovered = false
	local isPressed = false

	-- Hover colour for the kind, and the resting colour when neither hovered
	-- nor pressed. Pressed gold goes darker so the tap reads on a phone.
	local function hoverColor(on)
		if kind == "gold" then
			return on and colors.gold:Lerp(Color3.new(1, 1, 1), 0.18) or baseColor
		end
		return on and colors.panelLight:Lerp(colors.gold, 0.16) or baseColor
	end

	local function pressColor()
		if kind == "gold" then
			return baseColor:Lerp(colors.goldDark, 0.7)
		end
		return baseColor:Lerp(colors.ink, 0.3)
	end

	local function hovered(on)
		isHovered = on
		if isPressed then
			return
		end
		TweenService:Create(button, TweenInfo.new(0.12), {
			BackgroundColor3 = hoverColor(on),
		}):Play()
	end

	-- Pressed: darker gold plus a 0.95 shrink. Release blends back in 0.1 s to
	-- the hover colour (or the resting colour) - colour and UIScale only.
	local function pressed(on)
		isPressed = on
		TweenService:Create(scale, TweenInfo.new(on and 0.08 or 0.1), { Scale = on and 0.95 or 1 }):Play()
		TweenService:Create(button, TweenInfo.new(on and 0.06 or 0.1), {
			BackgroundColor3 = on and pressColor() or hoverColor(isHovered),
		}):Play()
	end

	-- Hover and press are colour and size only. No sound properties are set on
	-- the button: members such as TouchTapIn / TouchTapOut and the old
	-- MouseEnter sound were removed from Roblox, and connecting one of them
	-- throws and kills the whole caller.
	local function safeConnect(signalName, callback)
		local signal = button[signalName]
		if typeof(signal) == "RBXScriptSignal" then
			signal:Connect(callback)
		end
	end

	safeConnect("MouseEnter", function()
		hovered(true)
	end)
	safeConnect("MouseLeave", function()
		hovered(false)
	end)
	safeConnect("SelectionGained", function()
		hovered(true)
	end)
	safeConnect("SelectionLost", function()
		hovered(false)
	end)
	safeConnect("MouseButton1Down", function()
		pressed(true)
	end)
	safeConnect("MouseButton1Up", function()
		pressed(false)
	end)

	local lastFire = 0
	button.Activated:Connect(function()
		pressed(false)
		local now = os.clock()
		if now - lastFire < 0.18 then
			return
		end
		lastFire = now
		if type(props.onClick) == "function" then
			local ok, err = pcall(props.onClick, button)
			if not ok then
				warn("[PixelRollersTD] button failed: " .. tostring(err))
			end
		end
	end)

	button.Parent = parent
	return button
end

-- Gold action button.
function Kit.action(parent, props)
	props = props or {}
	props.kind = "gold"
	return Kit.button(parent, props)
end

-- Dark secondary button.
function Kit.secondary(parent, props)
	props = props or {}
	props.kind = "dark"
	return Kit.button(parent, props)
end

-- Panel with corner and border.
function Kit.panel(parent, props)
	props = props or {}
	local panel = Kit.make("Frame", {
		Name = props.name or "Panel",
		Size = props.size or UDim2.fromScale(1, 1),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		BackgroundColor3 = props.color or colors.panel,
		BackgroundTransparency = props.transparency or 0,
		BorderSizePixel = 0,
		Visible = props.visible ~= false,
		ZIndex = props.z or 3,
		LayoutOrder = props.order or 0,
	})
	Kit.corner(panel, props.radius or 14)
	Kit.stroke(panel, props.strokeColor or colors.stroke, props.strokeThickness or 2)
	panel.Parent = parent
	return panel
end

-- Scrolling list or grid.
function Kit.scroll(parent, props)
	props = props or {}
	local scroll = Kit.make("ScrollingFrame", {
		Name = props.name or "Scroll",
		Size = props.size or UDim2.fromScale(1, 1),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		BackgroundTransparency = props.transparency or 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.fromOffset(0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 6,
		ScrollBarImageColor3 = colors.gold,
		ZIndex = props.z or 3,
	})
	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, props.padding or 10)
	padding.PaddingBottom = UDim.new(0, props.padding or 16)
	padding.PaddingLeft = UDim.new(0, props.padding or 10)
	padding.PaddingRight = UDim.new(0, props.padding or 10)
	padding.Parent = scroll

	if props.cellSize then
		local grid = Instance.new("UIGridLayout")
		grid.CellSize = props.cellSize
		grid.CellPadding = props.gap or UDim2.fromOffset(10, 10)
		grid.FillDirectionMaxCells = props.columns or 3
		grid.SortOrder = Enum.SortOrder.LayoutOrder
		grid.HorizontalAlignment = Enum.HorizontalAlignment.Left
		grid.Parent = scroll
	else
		local list = Instance.new("UIListLayout")
		list.Padding = UDim.new(0, props.gap or 12)
		list.SortOrder = Enum.SortOrder.LayoutOrder
		list.HorizontalAlignment = Enum.HorizontalAlignment.Center
		list.Parent = scroll
	end
	scroll.Parent = parent
	return scroll
end

-- Progress bar. Returns (holder, setFraction).
function Kit.bar(parent, props)
	props = props or {}
	local holder = Kit.make("Frame", {
		Name = props.name or "Bar",
		Size = props.size or UDim2.new(1, 0, 0, 12),
		Position = props.position or UDim2.fromOffset(0, 0),
		AnchorPoint = props.anchor or Vector2.new(0, 0),
		BackgroundColor3 = colors.ink,
		BorderSizePixel = 0,
		ZIndex = props.z or 3,
	})
	Kit.corner(holder, 6)
	local fill = Kit.make("Frame", {
		Name = "Fill",
		Size = UDim2.fromScale(0, 1),
		BackgroundColor3 = props.color or colors.gold,
		BorderSizePixel = 0,
		ZIndex = 4,
	})
	Kit.corner(fill, 6)
	fill.Parent = holder
	holder.Parent = parent

	local function setFraction(fraction)
		local value = math.clamp(tonumber(fraction) or 0, 0, 1)
		TweenService:Create(fill, TweenInfo.new(0.25), { Size = UDim2.fromScale(value, 1) }):Play()
	end
	return holder, setFraction
end

-- Pixel picture. `rows` is a list of equal-length strings, `palette` maps a
-- character to a colour. No images, no uploads: every "art" is a grid of
-- coloured frames, which keeps the pixel look on any screen.
function Kit.mosaic(parent, rows, palette, cellSize, props)
	props = props or {}
	local width = 0
	for _, row in ipairs(rows) do
		width = math.max(width, #row)
	end
	local cell = cellSize or 6
	local holder = Kit.make("Frame", {
		Name = props.name or "Art",
		Size = UDim2.fromOffset(width * cell, #rows * cell),
		Position = props.position or UDim2.fromScale(0.5, 0.5),
		AnchorPoint = props.anchor or Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		ZIndex = props.z or 3,
	})
	for y, row in ipairs(rows) do
		for x = 1, #row do
			local color = palette[string.sub(row, x, x)]
			if color then
				Kit.make("Frame", {
					Size = UDim2.fromOffset(cell, cell),
					Position = UDim2.fromOffset((x - 1) * cell, (y - 1) * cell),
					BackgroundColor3 = color,
					BorderSizePixel = 0,
					ZIndex = props.z or 3,
				}).Parent = holder
			end
		end
	end
	holder.Parent = parent
	return holder
end

-- Shared 8x8 map art. Palette keys: g = ground, p = path, b = base, s = spawn.
local MAP_ART = {
	{
		"gggggggg",
		"gppppppg",
		"gpgggpgg",
		"gpgggpgg",
		"gpgggpgg",
		"gpgggppg",
		"gppppppg",
		"gggggggg",
	},
	{
		"gggggggg",
		"gggggppg",
		"gppppppg",
		"gpgggggg",
		"gpppppgg",
		"gggggpgg",
		"gppppppg",
		"gggggggg",
	},
	{
		"gggggggg",
		"gpppppgg",
		"gggggpgg",
		"gppppppg",
		"gpgggggg",
		"gpgggppg",
		"gppppppg",
		"gggggggg",
	},
}

-- Map card art for index 1..3, tinted by the map theme colour.
function Kit.mapArt(parent, index, themeColor, cellSize)
	local row = MAP_ART[((index - 1) % #MAP_ART) + 1]
	local tint = themeColor or colors.green
	local palette = {
		g = colors.panel,
		p = tint,
		b = colors.gold,
		s = colors.red,
	}
	return Kit.mosaic(parent, row, palette, cellSize or 10)
end

return Kit
