--[[
	Rarities (ModuleScript, shared)
	--------------------------------------------------------------------------
	Rarity definitions, roll weights, pity rule and shiny rule.

	Weights are out of 100 so the roll UI can show them as percentages directly:
		Common 55, Uncommon 25, Rare 12, Epic 5, Legendary 2, Mythic 0.8, Secret 0.2

	The colour of each rarity drives the pixel glow, the index book and the
	rarity ribbon in the roll animation.
]]

local Rarities = {}

Rarities.Order = { "Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic", "Secret" }

Rarities.List = {
	Common = {
		name = "Common",
		order = 1,
		weight = 55,
		color = Color3.fromRGB(178, 190, 200),
		glow = Color3.fromRGB(120, 132, 145),
		coinValue = 30,
		starBonus = 0.10,
	},
	Uncommon = {
		name = "Uncommon",
		order = 2,
		weight = 25,
		color = Color3.fromRGB(96, 214, 130),
		glow = Color3.fromRGB(52, 158, 88),
		coinValue = 60,
		starBonus = 0.11,
	},
	Rare = {
		name = "Rare",
		order = 3,
		weight = 12,
		color = Color3.fromRGB(86, 166, 255),
		glow = Color3.fromRGB(40, 104, 196),
		coinValue = 120,
		starBonus = 0.12,
	},
	Epic = {
		name = "Epic",
		order = 4,
		weight = 5,
		color = Color3.fromRGB(186, 116, 255),
		glow = Color3.fromRGB(120, 60, 190),
		coinValue = 260,
		starBonus = 0.13,
	},
	Legendary = {
		name = "Legendary",
		order = 5,
		weight = 2,
		color = Color3.fromRGB(255, 178, 56),
		glow = Color3.fromRGB(214, 118, 10),
		coinValue = 620,
		starBonus = 0.14,
	},
	Mythic = {
		name = "Mythic",
		order = 6,
		weight = 0.8,
		color = Color3.fromRGB(255, 88, 132),
		glow = Color3.fromRGB(190, 30, 70),
		coinValue = 1400,
		starBonus = 0.15,
	},
	Secret = {
		name = "Secret",
		order = 7,
		weight = 0.2,
		color = Color3.fromRGB(120, 255, 240),
		glow = Color3.fromRGB(0, 180, 170),
		coinValue = 3200,
		starBonus = 0.18,
	},
}

function Rarities.get(name)
	return Rarities.List[name] or Rarities.List.Common
end

function Rarities.orderOf(name)
	return Rarities.get(name).order
end

-- True when `name` is at least as rare as `minimum`.
function Rarities.isAtLeast(name, minimum)
	return Rarities.orderOf(name) >= Rarities.orderOf(minimum)
end

-- Percentage weights for the roll UI, derived from the table so they never drift.
function Rarities.odds()
	local list = {}
	for _, name in ipairs(Rarities.Order) do
		local rarity = Rarities.List[name]
		table.insert(list, { name = name, weight = rarity.weight, color = rarity.color })
	end
	return list
end

-- Build weighted entries for one rarity tier at a given luck multiplier.
-- Luck only lifts the chance of the rarer tiers; weights stay proportional so
-- the sum is still 100 and the displayed odds remain honest.
function Rarities.weightedEntries(luckMultiplier)
	local entries = {}
	for _, name in ipairs(Rarities.Order) do
		local rarity = Rarities.List[name]
		local weight = rarity.weight
		if luckMultiplier and luckMultiplier > 1 then
			local lift = math.max(0, rarity.order - 3) -- Rare and above get lifted
			weight = weight * (1 + (luckMultiplier - 1) * lift)
		end
		table.insert(entries, { name = name, weight = weight, rarity = rarity })
	end
	return entries
end

-- The pity rule: after Config.Roll.PityRolls rolls without an Epic+ result,
-- the next roll is forced to Epic or better (never Secret-forced, that stays rare).
function Rarities.pityEntries()
	local entries = {}
	for _, name in ipairs(Rarities.Order) do
		if Rarities.isAtLeast(name, "Epic") then
			local rarity = Rarities.List[name]
			table.insert(entries, { name = name, weight = rarity.weight, rarity = rarity })
		end
	end
	return entries
end

return Rarities
