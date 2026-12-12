--[[
	Shop (ModuleScript, client)
	--------------------------------------------------------------------------
	The shop sheet, rebuilt for phones.

	Two sections:
	  * PRODUCTS  gem packs and the luck potion
	  * PASSES    the four game passes

	Every id comes from Config.Monetization. An id of 0 shows "SOON" and never
	errors: products still tell the server, so the player gets one clean message,
	and passes do nothing. Rules, prices and gating are unchanged.
]]

local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.Shop: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config") or Package:WaitForChild("Config", 10))
local Util = require(Package:FindFirstChild("Util") or Package:WaitForChild("Util", 10))
local Net = require(Package:FindFirstChild("Net") or Package:WaitForChild("Net", 10))

local COLORS = Kit.colors
local Shop = {}

local open = false
local started = false
local scroll = nil
local connections = {}

--------------------------------------------------------------------------------
-- Actions
--------------------------------------------------------------------------------

local function buyProduct(product)
	if type(product.id) ~= "number" or product.id <= 0 then
		-- Tell the server anyway: it answers with one clean, rate-limited message.
		Net.fire(Config.Remotes.BuyProduct, product.key)
		return
	end
	local ok, err = pcall(function()
		MarketplaceService:PromptProductPurchase(Players.LocalPlayer, product.id)
	end)
	if not ok then
		warn("[PixelRollersTD] product prompt failed: " .. tostring(err))
	end
end

local function buyPass(passInfo)
	if type(passInfo.id) ~= "number" or passInfo.id <= 0 then
		return
	end
	local ok, err = pcall(function()
		MarketplaceService:PromptGamePassPurchase(Players.LocalPlayer, passInfo.id)
	end)
	if not ok then
		warn("[PixelRollersTD] pass prompt failed: " .. tostring(err))
	end
end

--------------------------------------------------------------------------------
-- Cards
--------------------------------------------------------------------------------

local function clearScroll()
	if not scroll then
		return
	end
	for _, child in ipairs(scroll:GetChildren()) do
		if child:IsA("Frame") or child:IsA("TextLabel") then
			child:Destroy()
		end
	end
end

local function sectionHeader(text, order)
	return Kit.text(scroll, {
		name = "Section" .. tostring(order),
		text = text,
		textSize = Kit.TEXT_BIG,
		color = COLORS.gold,
		size = UDim2.new(1, 0, 0, 30),
		order = order,
	})
end

-- One card: badge + title + description, then a full-width button.
-- options: title, badge, desc, note, noteColor, buttonText, disabled,
--          buttonColor, textColor, onClick
local function card(options, order)
	local holder = Kit.panel(scroll, {
		name = "Card" .. tostring(order),
		size = UDim2.new(1, 0, 0, 148),
		color = COLORS.panel,
		radius = 12,
		order = order,
	})

	local badge = Kit.make("Frame", {
		Name = "Badge",
		Size = UDim2.fromOffset(64, 64),
		Position = UDim2.fromOffset(12, 12),
		BackgroundColor3 = options.badgeColor or COLORS.panelLight,
		BorderSizePixel = 0,
		ZIndex = 4,
	})
	badge.Parent = holder
	Kit.corner(badge, 12)
	Kit.text(badge, {
		name = "BadgeText",
		text = options.badge or "",
		textSize = Kit.TEXT,
		color = options.badgeTextColor or COLORS.white,
		size = UDim2.fromScale(1, 1),
		align = Enum.TextXAlignment.Center,
	})

	Kit.text(holder, {
		name = "Title",
		text = options.title or "",
		textSize = Kit.TEXT,
		color = COLORS.text,
		size = UDim2.new(1, -92, 0, 24),
		position = UDim2.fromOffset(84, 12),
	})

	Kit.text(holder, {
		name = "Desc",
		text = options.desc or "",
		textSize = Kit.TEXT,
		color = COLORS.muted,
		size = UDim2.new(1, -96, 0, 42),
		position = UDim2.fromOffset(84, 36),
		wrap = true,
	})

	if options.note and options.note ~= "" then
		Kit.text(holder, {
			name = "Note",
			text = options.note,
			textSize = Kit.TEXT,
			color = options.noteColor or COLORS.gold,
			size = UDim2.new(1, -24, 0, 20),
			position = UDim2.fromOffset(12, 78),
		})
	end

	local button = Kit.button(holder, {
		name = "Buy",
		text = options.buttonText or "BUY",
		textSize = Kit.TEXT,
		kind = options.kind or "gold",
		disabled = options.disabled == true,
		size = UDim2.new(1, -24, 0, 56),
		position = UDim2.new(0, 12, 1, -64),
		color = options.buttonColor,
		textColor = options.textColor,
		onClick = options.onClick,
	})
	if options.disabled then
		button.BackgroundColor3 = options.buttonColor or COLORS.panelLight
		button.TextColor3 = options.textColor or COLORS.muted
	end
	return holder
end

--------------------------------------------------------------------------------
-- Render
--------------------------------------------------------------------------------

local function render()
	if not scroll then
		return
	end
	clearScroll()
	local snapshot = State.get() or {}
	local order = 0

	-- Limited-time event banner (only when the owner switched it on).
	local events = Config.Event
	if events and events.enabled then
		order = order + 1
		local banner = Kit.panel(scroll, {
			name = "EventBanner",
			size = UDim2.new(1, 0, 0, 84),
			color = COLORS.purple,
			radius = 12,
			order = order,
		})
		Kit.text(banner, {
			name = "EventTitle",
			text = events.title or "Event",
			textSize = Kit.TEXT,
			color = COLORS.ink,
			size = UDim2.new(1, -24, 0, 24),
			position = UDim2.fromOffset(12, 10),
		})
		Kit.text(banner, {
			name = "EventDesc",
			text = events.desc or "",
			textSize = Kit.TEXT,
			color = COLORS.ink,
			size = UDim2.new(1, -24, 0, 44),
			position = UDim2.fromOffset(12, 34),
			wrap = true,
		})
	end

	-- Products: gem packs and the luck potion.
	order = order + 1
	sectionHeader("PRODUCTS", order)

	local luckProduct = nil
	local packCount = 0
	for _, product in ipairs(Config.Monetization.Products) do
		if product.luckMult then
			luckProduct = product
		else
			packCount = packCount + 1
			order = order + 1
			local ready = type(product.id) == "number" and product.id > 0
			card({
				title = product.name,
				badge = "+" .. Util.formatNumber(product.gems or 0),
				badgeColor = ready and COLORS.purple or COLORS.panelLight,
				desc = product.desc or "",
				note = ready and "Tap BUY to open the Roblox purchase window." or "Not set up yet (id 0).",
				noteColor = ready and COLORS.gold or COLORS.muted,
				buttonText = ready and "BUY" or "SOON",
				disabled = not ready,
				kind = ready and "gold" or "dark",
				buttonColor = ready and COLORS.gold or COLORS.panelLight,
				textColor = ready and COLORS.ink or COLORS.muted,
				onClick = function()
					buyProduct(product)
				end,
			}, order)
		end
	end

	if packCount == 0 then
		order = order + 1
		Kit.text(scroll, {
			name = "NoPacks",
			text = "No gem packs are configured yet.",
			textSize = Kit.TEXT,
			color = COLORS.muted,
			size = UDim2.new(1, 0, 0, 28),
			order = order,
		})
	end

	if luckProduct then
		order = order + 1
		local ready = type(luckProduct.id) == "number" and luckProduct.id > 0
		local seconds = tonumber(snapshot.luckSecondsLeft) or 0
		local mult = tonumber(snapshot.luckMult) or 1
		local active = seconds > 0 and mult > 1
		local note = "Not active."
		if active then
			note = string.format("Active: %sx luck, %s left.", tostring(mult), Util.formatClock(seconds))
		elseif ready then
			note = string.format("%sx luck for %s.", tostring(luckProduct.luckMult or 2), Util.formatTime(luckProduct.luckSeconds or 600))
		end
		card({
			title = luckProduct.name,
			badge = "LUCK",
			badgeColor = COLORS.blue,
			badgeTextColor = COLORS.ink,
			desc = luckProduct.desc or "",
			note = note,
			noteColor = active and COLORS.green or COLORS.gold,
			buttonText = ready and (active and "BUY MORE" or "BUY") or "SOON",
			disabled = not ready,
			buttonColor = ready and COLORS.blue or COLORS.panelLight,
			textColor = ready and COLORS.ink or COLORS.muted,
			onClick = function()
				buyProduct(luckProduct)
			end,
		}, order)
	end

	-- Passes.
	order = order + 1
	sectionHeader("PASSES", order)
	for _, passInfo in ipairs(Config.Monetization.GamePasses) do
		order = order + 1
		local owned = snapshot.ownedPasses ~= nil and snapshot.ownedPasses[passInfo.key] == true
		local ready = type(passInfo.id) == "number" and passInfo.id > 0
		local buttonText = "BUY"
		local disabled = false
		local note = "One-time purchase. Always optional."
		local color = COLORS.gold
		if owned then
			buttonText = "OWNED"
			disabled = true
			note = "Active on this account."
			color = COLORS.green
		elseif not ready then
			buttonText = "SOON"
			disabled = true
			note = "Not set up yet (id 0)."
		end
		card({
			title = passInfo.name,
			badge = "PASS",
			badgeColor = owned and COLORS.green or COLORS.gold,
			badgeTextColor = COLORS.ink,
			desc = passInfo.desc or "",
			note = note,
			noteColor = owned and COLORS.green or COLORS.gold,
			buttonText = buttonText,
			disabled = disabled,
			kind = owned and "dark" or "gold",
			buttonColor = owned and COLORS.green or (ready and COLORS.gold or COLORS.panelLight),
			textColor = (owned or not ready) and COLORS.white or COLORS.ink,
			onClick = function()
				-- OWNED and SOON passes must never open a purchase window.
				if not disabled then
					buyPass(passInfo)
				end
			end,
		}, order)
	end
end

--------------------------------------------------------------------------------
-- Sheet
--------------------------------------------------------------------------------

function Shop.open()
	if open then
		return
	end
	open = true
	local opened = Sheet.open({
		name = "shop",
		title = "SHOP",
		subtitle = "Optional. Nothing here is needed to play.",
		build = function(content)
			scroll = Kit.scroll(content, {
				name = "Items",
				size = UDim2.fromScale(1, 1),
				gap = 10,
				padding = 4,
			})
			render()
		end,
		onClose = function()
			open = false
			scroll = nil
		end,
	})
	if not opened then
		open = false
	end
end

function Shop.close()
	Sheet.close()
	open = false
end

function Shop.toggle()
	if open then
		Shop.close()
	else
		Shop.open()
	end
end

function Shop.isOpen()
	return open
end

function Shop.start()
	if started then
		return
	end
	started = true
	table.insert(connections, State.on(function()
		if open then
			render()
		end
	end))
end

return Shop
