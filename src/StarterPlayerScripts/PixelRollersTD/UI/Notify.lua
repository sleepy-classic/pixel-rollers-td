--[[
	Notify (ModuleScript, client)
	--------------------------------------------------------------------------
	Small stacked toast messages, top centre. Used for "not enough coins",
	"wave cleared", purchase results and every other short server message.

	Toasts are reused from a small pool, so spamming a message never leaks
	Instances.
]]

local TweenService = game:GetService("TweenService")

local Theme = require(script.Parent.Theme)

local Notify = {}

local MAX_TOASTS = 4
local TOAST_LIFETIME = 3.2

local container = nil
local active = {}
local order = 0

local KIND_COLORS = {
	info = Theme.colors.blue,
	good = Theme.colors.green,
	bad = Theme.colors.red,
	gold = Theme.colors.gold,
}

local function ensureContainer()
	if container and container.Parent then
		return container
	end
	local gui = Theme.gui()
	container = gui:FindFirstChild("ToastHolder")
	if container then
		return container
	end
	container = Theme.make("Frame", {
		Name = "ToastHolder",
		Size = UDim2.new(0, 420, 0, 200),
		Position = UDim2.new(0.5, 0, 0, 74),
		AnchorPoint = Vector2.new(0.5, 0),
		BackgroundTransparency = 1,
		ZIndex = 40,
	})
	local layout = Theme.make("UIListLayout", {
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
	})
	layout.Parent = container
	container.Parent = gui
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
			TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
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

	-- Cap the stack: drop the oldest toast first.
	while #active >= MAX_TOASTS do
		local oldest = table.remove(active, 1)
		if oldest and oldest.Parent then
			oldest:Destroy()
		end
	end

	order = order + 1
	local toast = Theme.make("TextLabel", {
		Name = "Toast",
		Size = UDim2.new(1, 0, 0, 34),
		BackgroundColor3 = Theme.colors.ink,
		BackgroundTransparency = 0.12,
		Text = text,
		TextColor3 = color,
		TextSize = 16,
		Font = Theme.FONT,
		TextWrapped = true,
		ZIndex = 41,
		LayoutOrder = order,
	})
	toast.BorderSizePixel = 0
	Theme.corner(toast, 8)
	Theme.stroke(toast, color, 1)
	toast.Parent = holder

	table.insert(active, toast)

	task.delay(TOAST_LIFETIME, function()
		removeToast(toast, true)
	end)
end

return Notify
