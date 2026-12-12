--[[
	MapSheet (ModuleScript, client)
	--------------------------------------------------------------------------
	The first screen of the game: a full-height sheet with one big card per map.
	Choosing a map fires SetMap, so the server builds the ground, path, spawn and
	base before any wave can start, then closes the sheet.

	Each card is a hand-drawn pixel picture (no uploaded images), the map name in
	gold, one line about the map, the map modifier (the rule that applies on the
	server for that map) and a full-width gold PLAY button. The modifier is shown
	before the pick, so the player chooses with the rule in view.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))
local State = require(UI.Parent:WaitForChild("State"))

local Package = ReplicatedStorage:FindFirstChild("PixelRollersTD")
	or ReplicatedStorage:WaitForChild("PixelRollersTD", 10)
if not Package then
	error("[PixelRollersTD] Ui.MapSheet: ReplicatedStorage.PixelRollersTD is missing")
end
local Config = require(Package:FindFirstChild("Config") or Package:WaitForChild("Config", 10))
local Maps = require(Package:FindFirstChild("Maps") or Package:WaitForChild("Maps", 10))
local Net = require(Package:FindFirstChild("Net") or Package:WaitForChild("Net", 10))

local MapSheet = {}

-- Set by Main or the HUD to react to a pick (camera move, next screen...).
MapSheet.onPicked = nil

local THEME_LINE = {
	neon = "Straight lanes, fast cleaners.",
	candy = "Four sharp turns. Chokepoints.",
	volcano = "A long spiral. Hot and hard.",
}

local function mapColor(map)
	local theme = map.theme or {}
	return theme.accent or theme.path or Kit.colors.gold
end

local function openLoadoutIfEmpty()
	local state = State.get() or {}
	local loadout = state.loadout or {}
	local filled = 0
	for _, id in ipairs(loadout) do
		if type(id) == "string" and id ~= "" then
			filled = filled + 1
		end
	end
	if filled == 0 then
		local ok, err = pcall(function()
			local module = UI:FindFirstChild("Loadout")
			if module then
				require(module).open()
			end
		end)
		if not ok then
			warn("[PixelRollersTD] could not open the loadout: " .. tostring(err))
		end
	end
end

local function pick(map)
	local ok, err = pcall(function()
		Net.fire(Config.Remotes.SetMap, map.id)
	end)
	if not ok then
		warn("[PixelRollersTD] SetMap failed: " .. tostring(err))
		return
	end

	Sheet.close()

	if type(MapSheet.onPicked) == "function" then
		task.defer(function()
			local fine, message = pcall(MapSheet.onPicked, map.id)
			if not fine then
				warn("[PixelRollersTD] MapSheet.onPicked failed: " .. tostring(message))
			end
		end)
	else
		task.defer(openLoadoutIfEmpty)
	end
end

local function modifierOf(map)
	return map.modifier or Maps.NO_MODIFIER
end

local function buildCard(parent, map, index, currentMapId)
	local color = mapColor(map)
	local modifier = modifierOf(map)
	-- Card grew by 52 px for the modifier tag. Art (12..100) and the tag
	-- (104..148) never overlap, and the PLAY button keeps its 12 px margin.
	local card = Kit.panel(parent, {
		name = "Map_" .. tostring(map.id),
		size = UDim2.new(1, 0, 0, 224),
		color = Kit.colors.panel,
		order = index,
		strokeColor = map.id == currentMapId and Kit.colors.gold or Kit.colors.stroke,
		strokeThickness = map.id == currentMapId and 3 or 2,
	})

	-- Pixel picture frame, tinted by the map theme.
	local frame = Kit.make("Frame", {
		Name = "Art",
		Size = UDim2.fromOffset(88, 88),
		Position = UDim2.fromOffset(12, 12),
		BackgroundColor3 = (map.theme and map.theme.ground) or Kit.colors.panelLight,
		BorderSizePixel = 0,
		ZIndex = 4,
	})
	Kit.corner(frame, 10)
	local border = Kit.stroke(frame, color, 2)
	border.Transparency = 0.2
	frame.Parent = card
	Kit.mapArt(frame, index, color, 9)

	Kit.text(card, {
		name = "Name",
		text = string.upper(map.name or map.id or "MAP"),
		textSize = 24,
		color = Kit.colors.gold,
		size = UDim2.new(1, -120, 0, 30),
		position = UDim2.fromOffset(110, 8),
	})
	Kit.text(card, {
		name = "Info",
		text = string.format("%s  -  %s", tostring(map.difficulty or "Normal"), THEME_LINE[map.id] or (map.desc or "")),
		textSize = Kit.TEXT,
		color = Kit.colors.muted,
		size = UDim2.new(1, -120, 0, 52),
		position = UDim2.fromOffset(110, 38),
		wrap = true,
	})

	-- Map modifier tag: the name plus the short rule, in the map accent. Server
	-- applies the numbers; this is only the label, so the card and the rules
	-- can never disagree about which map does what.
	local tag = Kit.make("Frame", {
		Name = "Modifier",
		Size = UDim2.new(1, -24, 0, 44),
		Position = UDim2.fromOffset(12, 104),
		BackgroundColor3 = Kit.colors.panelLight,
		BorderSizePixel = 0,
		ZIndex = 3,
	})
	Kit.corner(tag, 8)
	local tagStroke = Kit.stroke(tag, color, 1.5)
	tagStroke.Transparency = 0.25
	tag.Parent = card

	Kit.text(tag, {
		name = "ModifierText",
		text = string.format("%s  \u{00B7}  %s", string.upper(modifier.name or "MODIFIER"), modifier.short or ""),
		textSize = Kit.TEXT,
		color = color,
		size = UDim2.new(1, -16, 1, 0),
		position = UDim2.fromOffset(8, 0),
		wrap = true,
		verticalAlign = Enum.TextYAlignment.Center,
	})

	Kit.action(card, {
		name = "Play",
		text = map.id == currentMapId and "PLAY THIS MAP" or "PLAY",
		size = UDim2.new(1, -24, 0, Kit.TALL),
		position = UDim2.new(0, 12, 1, -Kit.TALL - 12),
		onClick = function()
			pick(map)
		end,
	})
	return card
end

-- spec.onPicked overrides MapSheet.onPicked for one open.
function MapSheet.open(spec)
	spec = spec or {}
	if type(spec.onPicked) == "function" then
		MapSheet.onPicked = spec.onPicked
	end
	local state = State.get() or {}
	local currentMapId = state.match and state.match.mapId or state.mapId

	return Sheet.open({
		name = "maps",
		title = "MAPS",
		subtitle = "Pick one. It builds before the first wave.",
		build = function(content)
			local scroll = Kit.scroll(content, {
				size = UDim2.fromScale(1, 1),
				gap = 12,
				padding = 2,
			})
			for index, map in ipairs(Maps.list or {}) do
				buildCard(scroll, map, index, currentMapId)
			end
		end,
	})
end

return MapSheet
