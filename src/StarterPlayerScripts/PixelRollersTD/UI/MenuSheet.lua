--[[
	MenuSheet (ModuleScript, client)
	--------------------------------------------------------------------------
	The round menu button on the HUD opens this sheet. It is the only way to
	reach the other screens, so nothing floats over the match.

	Every button is full width and at least 56 px tall. A button for a module
	that does not exist in this build is hidden, not broken.
]]

local UI = script.Parent
local Kit = require(UI:WaitForChild("Kit"))
local Sheet = require(UI:WaitForChild("Sheet"))

local MenuSheet = {}

-- label -> module name in this folder (nil means "just close")
local ITEMS = {
	{ "ROLL", "RollScreen" },
	{ "TOWERS", "Collection" },
	{ "LOADOUT", "Loadout" },
	{ "SHOP", "Shop" },
	{ "QUESTS", "Quests" },
	{ "RANK", "Leaderboard" },
	{ "DAILY", "Daily" },
	{ "MAP", "MapSheet" },
	{ "SETTINGS", "Settings" },
}

local function openModule(name)
	local module = UI:FindFirstChild(name)
	if not module then
		return
	end
	task.defer(function()
		local ok, err = pcall(function()
			local required = require(module)
			if type(required) == "table" and type(required.open) == "function" then
				required.open()
			end
		end)
		if not ok then
			warn("[PixelRollersTD] could not open " .. tostring(name) .. ": " .. tostring(err))
		end
	end)
end

function MenuSheet.open()
	return Sheet.open({
		name = "menu",
		title = "MENU",
		subtitle = "Everything is one tap away.",
		build = function(content)
			local scroll = Kit.scroll(content, {
				size = UDim2.fromScale(1, 1),
				gap = 10,
				padding = 2,
			})

			for _, item in ipairs(ITEMS) do
				local label, moduleName = item[1], item[2]
				local module = UI:FindFirstChild(moduleName)
				if module then
					Kit.secondary(scroll, {
						name = "Go_" .. label,
						text = label,
						textSize = Kit.TEXT_BIG,
						size = UDim2.new(1, 0, 0, Kit.TALL_BIG),
						onClick = function()
							Sheet.close()
							openModule(moduleName)
						end,
					})
				end
			end

			Kit.action(scroll, {
				name = "Close",
				text = "CLOSE",
				textSize = Kit.TEXT_BIG,
				size = UDim2.new(1, 0, 0, Kit.TALL_BIG),
				onClick = function()
					Sheet.close()
				end,
			})
		end,
	})
end

return MenuSheet
