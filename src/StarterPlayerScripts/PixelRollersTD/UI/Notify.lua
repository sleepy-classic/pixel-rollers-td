--[[
	Notify (ModuleScript, client)
	--------------------------------------------------------------------------
	Short toasts for server messages ("not enough coins", "wave cleared").
	They stack at the top centre, under the HUD top strip, and never wider than
	the screen. Text is at least 18 px on purpose.

	Public API is unchanged: Notify.show(text, kind) with kind
	"info" | "good" | "bad" | "gold".
]]

local TweenService = game:GetService("TweenService")

local UI = script.Parent
local Theme = require(UI:WaitForChild("Theme"))
local Kit = require(UI:WaitForChild("Kit"))

local Notify = {}

local MAX_TOASTS = 4
local TOAST_LIFETIME = 3.2
local TOAST_HEIGHT = 46

local container = nil
local active = {}
local order = 0

local KIND_COLORS = {
	info = Kit.colors.blue,
	good = Kit.colors.green,
	bad = Kit.colors.red,
	gold = Kit.colors.gold,
}

local function ensureContainer()
	if container and container.Parent then
		return container
	end
	local gui = Theme.gui()

	container = Kit.make("Frame", {
		Name = "ToastHolder",
		Size = UDim2.new(1, -24, 0, 260),
		Position = UDim2.new(0.5, 0, 0, 72),
		AnchorPoint = Vector2.new(0.5, 0),
		BackgroundTransparency = 1,
		ZIndex = 30,
	})
	container.Parent = gui

	-- Never wider than a phone screen, never silly wide on a desktop.
	local constraint = Instance.new("UISizeConstraint")
	constraint.MinSize = Vector2.new(160, 0)
	constraint.MaxSize = Vector2.new(420, 1000)
	constraint.Parent = container

	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 6)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.Parent = container

	return container
end

local function removeToast(toast, animate)
	if toast.Parent == nil then
		return
	end
	for index, entry in ipairs(active) do
		if entry == toast then
			table.remove(active, index)
			break
		end
	end
	if animate then
		local tween = TweenService:Create(
			toast,
			TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
			{ BackgroundTransparency = 1, TextTransparency = 1, Position = toast.Position - UDim2.fromOffset(0, 8) }
		)
		tween.Completed:Connect(function()
			toast:Destroy()
		end)
		tween:Play()
	else
		toast:Destroy()
	end
end

-- kind: "info" | "good" | "bad" | "gold"
function Notify.show(text, kind)
	if type(text) ~= "string" or text == "" then
		return
	end
	local holder = ensureContainer()
	if not holder then
		return
	end
	local color = KIND_COLORS[kind or "info"] or KIND_COLORS.info

	while #active >= MAX_TOASTS do
		local oldest = table.remove(active, 1)
		if oldest and oldest.Parent then
			oldest:Destroy()
		end
	end

	order = order + 1
	local toast = Kit.make("TextLabel", {
		Name = "Toast",
		Size = UDim2.new(1, 0, 0, TOAST_HEIGHT),
		BackgroundColor3 = Kit.colors.ink,
		BackgroundTransparency = 0.08,
		BorderSizePixel = 0,
		Text = text,
		TextColor3 = color,
		TextSize = Kit.TEXT,
		Font = Kit.FONT,
		TextWrapped = true,
		TextTruncate = Enum.TextTruncate.AtEnd,
		TextXAlignment = Enum.TextXAlignment.Center,
		TextYAlignment = Enum.TextYAlignment.Center,
		ZIndex = 31,
		LayoutOrder = order,
	})
	Kit.corner(toast, 10)
	local stroke = Kit.stroke(toast, color, 2)
	stroke.Transparency = 0.25

	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, 10)
	padding.PaddingRight = UDim.new(0, 10)
	padding.Parent = toast

	toast.Parent = holder
	table.insert(active, toast)

	task.delay(TOAST_LIFETIME, function()
		removeToast(toast, true)
	end)
end

return Notify
