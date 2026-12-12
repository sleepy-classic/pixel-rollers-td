--[[
	Collection (ModuleScript, client)
	--------------------------------------------------------------------------
	Phone-first tower index, shown as a full-height sheet.

	- Every tower in the game, owned or not.
	- Owned towers show in colour with stars and a GOLDEN tag when shiny.
	- Unowned towers are dimmed and show "???" instead of stats.
	- Tap a card for its detail: stats, ability text and the three upgrades.

	Drawn only from the shared Towers table and the State snapshot.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.Collection: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config") or Package:WaitForChild("Config", 10))
local Towers = require(Package:FindFirstChild("Towers") or Package:WaitForChild("Towers", 10))
local Rarities = require(Package:FindFirstChild("Rarities") or Package:WaitForChild("Rarities", 10))

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local Theme = require(UI:WaitForChild("Theme"))
local State = require(UI.Parent:WaitForChild("State"))

local Collection = {}

local function stateNow()
	return State.get() or {}
end

local function ownedEntry(towerId)
	local inventory = stateNow().inventory or {}
	return inventory[towerId]
end

local function towerArt(parent, tower, pixels, dim)
	local holder = Kit.make("Frame", {
		Name = "Art",
		Size = UDim2.fromOffset(pixels, pixels),
		BackgroundTransparency = 1,
		ZIndex = 5,
	})
	local ok, icon = pcall(function()
		return Theme.towerIcon(tower, pixels)
	end)
	if ok and icon then
		icon.Parent = holder
	else
		Kit.make("Frame", {
			Size = UDim2.fromScale(0.62, 0.62),
			Position = UDim2.fromScale(0.5, 0.62),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = tower.colors and tower.colors.base or Kit.colors.blue,
			BorderSizePixel = 0,
			ZIndex = 5,
		}).Parent = holder
		Kit.make("Frame", {
			Size = UDim2.fromScale(0.24, 0.24),
			Position = UDim2.fromScale(0.5, 0.24),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = tower.colors and tower.colors.accent or Kit.colors.gold,
			BorderSizePixel = 0,
			ZIndex = 5,
		}).Parent = holder
	end
	if dim then
		for _, child in ipairs(holder:GetChildren()) do
			if child:IsA("Frame") then
				child.BackgroundTransparency = 0.65
			end
		end
	end
	holder.Parent = parent
	return holder
end

local function starRow(parent, count, total)
	local holder = Kit.make("Frame", {
		Name = "Stars",
		Size = UDim2.fromOffset(total * 9, 8),
		BackgroundTransparency = 1,
		ZIndex = 6,
	})
	for index = 1, total do
		Kit.make("Frame", {
			Size = UDim2.fromOffset(6, 6),
			Position = UDim2.fromOffset((index - 1) * 9, 0),
			BackgroundColor3 = index <= count and Kit.colors.gold or Kit.colors.stroke,
			BorderSizePixel = 0,
			ZIndex = 6,
		}).Parent = holder
	end
	holder.Parent = parent
	return holder
end

local function sortedTowers()
	local list = {}
	for _, tower in ipairs(Towers.list) do
		table.insert(list, tower)
	end
	table.sort(list, function(a, b)
		local orderA = Rarities.orderOf(a.rarity)
		local orderB = Rarities.orderOf(b.rarity)
		if orderA == orderB then
			return a.name < b.name
		end
		return orderA > orderB
	end)
	return list
end

local function ownedCount()
	local count = 0
	for _, tower in ipairs(Towers.list) do
		if ownedEntry(tower.id) then
			count += 1
		end
	end
	return count
end

local function statLine(tower)
	if (tower.damage or 0) <= 0 then
		return string.format("SUPPORT   RANGE %d", tower.range or 0)
	end
	return string.format("DMG %d   RANGE %d   SPD %.1f", tower.damage, tower.range or 0, tower.fireRate or 0)
end

function Collection.open()
	local total = #Towers.list
	local owned = ownedCount()

	Sheet.open({
		name = "collection",
		title = "TOWERS",
		subtitle = string.format("%d of %d collected", owned, total),
		build = function(content, close)
			local grid = Kit.scroll(content, {
				name = "Grid",
				size = UDim2.fromScale(1, 1),
				cellSize = UDim2.new(1 / 3, -8, 0, 136),
				columns = 3,
				gap = UDim2.fromOffset(8, 8),
				padding = 4,
			})

			local detail = Kit.make("Frame", {
				Name = "Detail",
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				Visible = false,
				ZIndex = 10,
			})
			detail.Parent = content

			local detailScroll -- built per tower, inside showDetail
			local backButton

			local function showGrid()
				detail.Visible = false
				grid.Visible = true
			end

			local function showDetail(tower)
				grid.Visible = false
				detail.Visible = true
				detail:ClearAllChildren()

				local entry = ownedEntry(tower.id)
				local rarity = Rarities.get(tower.rarity)

				detailScroll = Kit.scroll(detail, {
					name = "DetailScroll",
					size = UDim2.new(1, 0, 1, -72),
					position = UDim2.fromOffset(0, 0),
					padding = 8,
					gap = 10,
				})

				local header = Kit.panel(detailScroll, {
					name = "Header",
					size = UDim2.new(1, 0, 0, 118),
					color = Kit.colors.panel,
					strokeColor = rarity.color,
				})
				local art = towerArt(header, tower, 72, not entry)
				art.AnchorPoint = Vector2.new(0, 0.5)
				art.Position = UDim2.new(0, 12, 0.5, 0)

				Kit.text(header, {
					name = "Name",
					text = tower.name,
					textSize = Kit.TEXT_BIG,
					color = Kit.colors.white,
					size = UDim2.new(1, -110, 0, 30),
					position = UDim2.fromOffset(94, 14),
				})
				Kit.text(header, {
					name = "Rarity",
					text = string.upper(tower.rarity) .. "  ·  " .. tostring(tower.cost) .. " COINS",
					textSize = Kit.TEXT,
					color = rarity.color,
					size = UDim2.new(1, -110, 0, 24),
					position = UDim2.fromOffset(94, 46),
				})
				Kit.text(header, {
					name = "Stats",
					text = entry and statLine(tower) or "???   RANGE ???   SPD ???",
					textSize = Kit.TEXT,
					color = entry and Kit.colors.text or Kit.colors.muted,
					size = UDim2.new(1, -110, 0, 24),
					position = UDim2.fromOffset(94, 72),
				})
				if entry then
					local tags = {}
					if (entry.stars or 0) > 0 then
						table.insert(tags, string.rep("*", math.min(5, entry.stars)))
					end
					if entry.shiny then
						table.insert(tags, "GOLDEN")
					end
					local stars = starRow(header, entry.stars or 0, Config.Economy.MaxStars)
					stars.Position = UDim2.fromOffset(94, 96)
					if entry.shiny then
						Kit.text(header, {
							name = "Shiny",
							text = "GOLDEN +25%",
							textSize = Kit.TEXT,
							color = Kit.colors.gold,
							size = UDim2.fromOffset(130, 22),
							position = UDim2.fromOffset(186, 88),
						})
					end
				end

				local about = Kit.panel(detailScroll, {
					name = "About",
					size = UDim2.new(1, 0, 0, 92),
					color = Kit.colors.panel,
				})
				Kit.text(about, {
					name = "Ability",
					text = "ABILITY: " .. string.upper(tostring(tower.ability or "NONE")),
					textSize = Kit.TEXT,
					color = Kit.colors.gold,
					size = UDim2.new(1, -24, 0, 24),
					position = UDim2.fromOffset(12, 8),
				})
				Kit.text(about, {
					name = "Desc",
					text = entry and tostring(tower.desc or "") or "Roll this tower to learn what it does.",
					textSize = Kit.TEXT,
					color = Kit.colors.text,
					size = UDim2.new(1, -24, 0, 52),
					position = UDim2.fromOffset(12, 32),
					wrap = true,
				})

				local upgrades = Kit.panel(detailScroll, {
					name = "Upgrades",
					size = UDim2.new(1, 0, 0, 168),
					color = Kit.colors.panel,
				})
				Kit.text(upgrades, {
					name = "Title",
					text = "UPGRADES",
					textSize = Kit.TEXT,
					color = Kit.colors.gold,
					size = UDim2.new(1, -24, 0, 24),
					position = UDim2.fromOffset(12, 8),
				})
				for level = 1, 3 do
					local step = tower.upgrades and tower.upgrades[level]
					local row = Kit.make("Frame", {
						Name = "Upgrade" .. level,
						Size = UDim2.new(1, -24, 0, 38),
						Position = UDim2.fromOffset(12, 32 + (level - 1) * 42),
						BackgroundColor3 = Kit.colors.ink,
						BorderSizePixel = 0,
						ZIndex = 5,
					})
					Kit.corner(row, 8)
					row.Parent = upgrades
					Kit.text(row, {
						name = "Cost",
						text = step and string.format("LV %d   %d COINS", level + 1, step.cost or 0) or "LV ?",
						textSize = Kit.TEXT,
						color = Kit.colors.gold,
						size = UDim2.new(0.5, -8, 1, 0),
						position = UDim2.fromOffset(8, 0),
					})
					Kit.text(row, {
						name = "Gain",
						text = step and string.format("DMG %d  RNG %d", step.damage or 0, step.range or 0) or "",
						textSize = Kit.TEXT,
						color = Kit.colors.text,
						size = UDim2.new(0.5, -8, 1, 0),
						position = UDim2.new(0.5, 0, 0, 0),
						align = Enum.TextXAlignment.Right,
					})
				end

				backButton = Kit.secondary(detail, {
					name = "Back",
					text = "BACK TO ALL TOWERS",
					size = UDim2.new(1, 0, 0, 56),
					position = UDim2.new(0, 0, 1, -56),
					textSize = Kit.TEXT,
				})
				backButton.Activated:Connect(function()
					showGrid()
				end)
			end

			for _, tower in ipairs(sortedTowers()) do
				local entry = ownedEntry(tower.id)
				local rarity = Rarities.get(tower.rarity)
				local card = Kit.button(grid, {
					name = tower.id,
					text = "",
					color = entry and Kit.colors.panel or Kit.colors.ink,
					strokeColor = entry and rarity.color or Kit.colors.stroke,
				})
				local art = towerArt(card, tower, 52, not entry)
				art.AnchorPoint = Vector2.new(0.5, 0)
				art.Position = UDim2.new(0.5, 0, 0, 10)
				Kit.text(card, {
					name = "Name",
					text = entry and tower.name or "???",
					textSize = Kit.TEXT,
					color = entry and Kit.colors.white or Kit.colors.muted,
					size = UDim2.new(1, -8, 0, 24),
					position = UDim2.new(0, 4, 0, 68),
					align = Enum.TextXAlignment.Center,
				})
				Kit.text(card, {
					name = "Rarity",
					text = string.upper(tower.rarity),
					textSize = Kit.TEXT,
					color = entry and rarity.color or Kit.colors.stroke,
					size = UDim2.new(1, -8, 0, 22),
					position = UDim2.new(0, 4, 0, 92),
					align = Enum.TextXAlignment.Center,
				})
				local stars = starRow(card, entry and entry.stars or 0, Config.Economy.MaxStars)
				stars.Position = UDim2.new(0.5, -(Config.Economy.MaxStars * 9) / 2, 0, 118)

				card.Activated:Connect(function()
					showDetail(tower)
				end)
			end
		end,
	})
end

function Collection.close()
	if Sheet.currentName() == "collection" then
		Sheet.close()
	end
end

function Collection.isOpen()
	return Sheet.currentName() == "collection"
end

function Collection.start()
	-- The sheet is built when it opens.
end

return Collection
