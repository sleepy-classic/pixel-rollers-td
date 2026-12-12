--[[
	Loadout (ModuleScript, client)
	--------------------------------------------------------------------------
	Phone-first loadout sheet. Equip the 5 (or 6) towers that can be placed in a
	match.

	- Big slot cards along the top; tap a slot to select it.
	- Tap a filled slot again to clear it, or tap an owned tower below.
	- SAVE sends the same 6-entry array the server always received.
	- No towers yet: "Roll a tower to start" and a gold ROLL button.

	The draft is local until SAVE, so closing the sheet changes nothing.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.Loadout: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config") or Package:WaitForChild("Config", 10))
local Towers = require(Package:FindFirstChild("Towers") or Package:WaitForChild("Towers", 10))
local Rarities = require(Package:FindFirstChild("Rarities") or Package:WaitForChild("Rarities", 10))
local Net = require(Package:FindFirstChild("Net") or Package:WaitForChild("Net", 10))

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local Theme = require(UI:WaitForChild("Theme"))
local State = require(UI.Parent:WaitForChild("State"))

local Loadout = {}

local MAX_SLOTS = Config.Monetization.MaxLoadoutSlots
local slotCount = 5
local selectedIndex = 1
local draft = {}

local function stateNow()
	return State.get() or {}
end

local function owned(towerId)
	local inventory = stateNow().inventory or {}
	return type(towerId) == "string" and towerId ~= "" and inventory[towerId] ~= nil
end

local function entryOf(towerId)
	local inventory = stateNow().inventory or {}
	return inventory[towerId]
end

-- Pixel tower art from the shared theme, with a two-block fallback.
local function towerArt(parent, tower, pixels)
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

local function ownedTowerList()
	local list = {}
	for _, tower in ipairs(Towers.list) do
		if owned(tower.id) then
			table.insert(list, tower)
		end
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

local function filledCount()
	local count = 0
	for index = 1, slotCount do
		if draft[index] and draft[index] ~= "" then
			count += 1
		end
	end
	return count
end

local function openRollSheet(close)
	close()
	local ok, Roll = pcall(function()
		return require(UI.RollScreen)
	end)
	if ok and type(Roll) == "table" and type(Roll.open) == "function" then
		Roll.open()
	end
end

function Loadout.open()
	local state = stateNow()
	slotCount = math.max(5, math.min(tonumber(state.loadoutSlots) or 5, MAX_SLOTS))
	draft = {}
	for index = 1, slotCount do
		local towerId = (state.loadout or {})[index]
		draft[index] = owned(towerId) and towerId or ""
	end
	selectedIndex = 1

	Sheet.open({
		name = "loadout",
		title = "LOADOUT",
		subtitle = "Tap a slot, then tap a tower.",
		build = function(content, close)
			-- Landscape phone leaves about 240 px of sheet body, so the slots row
			-- shares its band with the SAVE button and the list fills the rest.
			local slotsHolder = Kit.make("Frame", {
				Name = "Slots",
				Size = UDim2.new(1, -144, 0, 82),
				Position = UDim2.fromOffset(0, 0),
				BackgroundTransparency = 1,
				ZIndex = 4,
			})
			slotsHolder.Parent = content

			local hint = Kit.text(content, {
				name = "Hint",
				text = "Slot 1 selected",
				textSize = Kit.TEXT,
				color = Kit.colors.muted,
				size = UDim2.new(1, -144, 0, 22),
				position = UDim2.fromOffset(2, 84),
			})

			local saveButton = Kit.action(content, {
				name = "Save",
				text = "SAVE",
				size = UDim2.fromOffset(136, 82),
				position = UDim2.new(1, -136, 0, 0),
				textSize = Kit.TEXT,
			})

			local listLabel = Kit.text(content, {
				name = "ListLabel",
				text = "YOUR TOWERS",
				textSize = Kit.TEXT,
				color = Kit.colors.gold,
				size = UDim2.new(1, 0, 0, 20),
				position = UDim2.fromOffset(2, 108),
			})

			local listScroll = Kit.scroll(content, {
				name = "TowerList",
				size = UDim2.new(1, 0, 1, -130),
				position = UDim2.fromOffset(0, 130),
				cellSize = UDim2.new(0.5, -6, 0, 74),
				columns = 2,
				gap = UDim2.fromOffset(8, 8),
				padding = 4,
			})

			local renderSlots

			local function save()
				if filledCount() == 0 then
					hint.Text = "Equip at least one tower first."
					hint.TextColor3 = Kit.colors.red
					return
				end
				local slots = {}
				for index = 1, 6 do
					local towerId = draft[index]
					slots[index] = (towerId and towerId ~= "" and owned(towerId)) and towerId or ""
				end
				Net.fire(Config.Remotes.SetLoadout, slots)
				close()
			end

			saveButton.Activated:Connect(save)

			local function equip(towerId)
				for index = 1, slotCount do
					if draft[index] == towerId then
						draft[index] = ""
					end
				end
				draft[selectedIndex] = towerId
				renderSlots()
				-- Move the cursor to the next free slot, like a phone form.
				for step = 1, slotCount do
					local nextIndex = ((selectedIndex + step - 1) % slotCount) + 1
					if draft[nextIndex] == "" then
						selectedIndex = nextIndex
						break
					end
				end
				renderSlots()
			end

			renderSlots = function()
				slotsHolder:ClearAllChildren()
				local slotWidth = 1 / slotCount
				for index = 1, slotCount do
					local towerId = draft[index] or ""
					local tower = towerId ~= "" and Towers.byId[towerId] or nil
					local rarity = tower and Rarities.get(tower.rarity) or nil
					local selected = index == selectedIndex

					local card = Kit.button(slotsHolder, {
						name = "Slot" .. index,
						text = "",
						size = UDim2.new(slotWidth, -6, 0, 78),
						position = UDim2.new((index - 1) * slotWidth, 3, 0, 0),
						color = selected and Color3.fromRGB(40, 34, 20) or Kit.colors.panel,
						strokeColor = selected and Kit.colors.gold or (rarity and rarity.color or Kit.colors.stroke),
						strokeThickness = selected and 3 or 1,
					})
					card.LayoutOrder = index

					Kit.text(card, {
						name = "Index",
						text = tostring(index),
						textSize = Kit.TEXT,
						color = selected and Kit.colors.gold or Kit.colors.muted,
						size = UDim2.fromOffset(28, 22),
						position = UDim2.fromOffset(6, 0),
					})

					card.Activated:Connect(function()
						if selectedIndex == index and towerId ~= "" then
							draft[index] = ""
						else
							selectedIndex = index
						end
						renderSlots()
					end)

					if tower then
						local art = towerArt(card, tower, 32)
						art.AnchorPoint = Vector2.new(0.5, 0)
						art.Position = UDim2.new(0.5, 0, 0, 18)
						Kit.text(card, {
							name = "Name",
							text = tower.name,
							textSize = Kit.TEXT,
							color = Kit.colors.white,
							size = UDim2.new(1, -8, 0, 22),
							position = UDim2.new(0, 4, 1, -38),
							align = Enum.TextXAlignment.Center,
						})
						local entry = entryOf(tower.id)
						local stars = starRow(card, entry and entry.stars or 0, Config.Economy.MaxStars)
						stars.Position = UDim2.new(0.5, -(Config.Economy.MaxStars * 9) / 2, 1, -12)
					else
						Kit.text(card, {
							name = "Plus",
							text = "+",
							textSize = 40,
							color = Kit.colors.gold,
							size = UDim2.fromScale(1, 1),
							align = Enum.TextXAlignment.Center,
						})
					end
				end

				local current = draft[selectedIndex] or ""
				if current ~= "" then
					hint.Text = "Slot " .. selectedIndex .. " · tap it again to clear"
				else
					hint.Text = "Slot " .. selectedIndex .. " selected · tap a tower below"
				end
				hint.TextColor3 = Kit.colors.muted

				local count = filledCount()
				saveButton.Text = count > 0
					and string.format("SAVE\n%d/%d", count, slotCount)
					or "SAVE"
				saveButton.BackgroundColor3 = count > 0 and Kit.colors.gold or Kit.colors.panelLight
				saveButton.TextColor3 = count > 0 and Kit.colors.ink or Kit.colors.muted
			end

			renderSlots()

			local list = ownedTowerList()
			if #list == 0 then
				listScroll.Visible = false
				listLabel.Text = "NO TOWERS YET"
				saveButton.Visible = false
				local box = Kit.panel(content, {
					name = "Empty",
					size = UDim2.new(1, 0, 1, -120),
					position = UDim2.fromOffset(0, 112),
					color = Kit.colors.panel,
				})
				Kit.text(box, {
					name = "EmptyTitle",
					text = "ROLL A TOWER TO START",
					textSize = Kit.TEXT_BIG,
					color = Kit.colors.gold,
					size = UDim2.new(1, -24, 0, 32),
					position = UDim2.fromOffset(12, 10),
					align = Enum.TextXAlignment.Center,
				})
				Kit.text(box, {
					name = "EmptyBody",
					text = "You have no towers. Roll one, then come back here and equip it.",
					textSize = Kit.TEXT,
					color = Kit.colors.text,
					size = UDim2.new(1, -24, 0, 44),
					position = UDim2.fromOffset(12, 44),
					align = Enum.TextXAlignment.Center,
					wrap = true,
				})
				Kit.action(box, {
					name = "GoRoll",
					text = "OPEN ROLL",
					size = UDim2.new(1, -24, 0, 60),
					position = UDim2.new(0, 12, 1, -72),
					textSize = Kit.TEXT,
					onClick = function()
						openRollSheet(close)
					end,
				})
				return
			end

			listLabel.Text = string.format("YOUR TOWERS (%d)", #list)
			for _, tower in ipairs(list) do
				local rarity = Rarities.get(tower.rarity)
				local card = Kit.button(listScroll, {
					name = tower.id,
					text = "",
					color = Kit.colors.panel,
					strokeColor = rarity.color,
				})
				local art = towerArt(card, tower, 32)
				art.AnchorPoint = Vector2.new(0, 0.5)
				art.Position = UDim2.new(0, 6, 0.5, 0)
				Kit.text(card, {
					name = "Name",
					text = tower.name,
					textSize = Kit.TEXT,
					color = Kit.colors.white,
					size = UDim2.new(1, -56, 0, 20),
					position = UDim2.fromOffset(44, 6),
				})
				Kit.text(card, {
					name = "Rarity",
					text = string.upper(tower.rarity),
					textSize = Kit.TEXT,
					color = rarity.color,
					size = UDim2.new(1, -56, 0, 20),
					position = UDim2.fromOffset(44, 26),
				})
				local entry = entryOf(tower.id)
				local stars = starRow(card, entry and entry.stars or 0, Config.Economy.MaxStars)
				stars.Position = UDim2.fromOffset(44, 52)

				card.Activated:Connect(function()
					equip(tower.id)
				end)
			end

			listScroll.CanvasSize = UDim2.fromOffset(0, #list * 86)
		end,
	})
end

function Loadout.close()
	if Sheet.currentName() == "loadout" then
		Sheet.close()
	end
end

function Loadout.toggle()
	if Sheet.currentName() == "loadout" then
		Loadout.close()
	else
		Loadout.open()
	end
end

function Loadout.isOpen()
	return Sheet.currentName() == "loadout"
end

function Loadout.start()
	-- The sheet is built when it opens; nothing to prepare at boot.
end

return Loadout
