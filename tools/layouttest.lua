--[[
	tools/layouttest.lua — headless proof of the HUD geometry.

	It loads the real UI/HudLayout module (pure maths, no Roblox objects) and
	checks every screen the game targets:

	  360x640, 392x739, 430x932, 800x1280

	For each size it asserts:
	  * the top strip is at most 56 px tall and inside the screen
	  * the bottom bar is inside the screen
	  * five equal cards fit with 8 px gaps and never overlap
	  * every sibling inside a container is disjoint
	  * no HUD rectangle touches the board band
	  * the board band has positive width and height

	It prints the board rectangle and the free space around it per size.

	Runner: Lune (same as tools/maptest.lua)
		/tmp/lune/lune run tools/layouttest.lua
	Exit code 0 = pass, 1 = a rectangle is wrong.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")

local PATH = "src/StarterPlayerScripts/PixelRollersTD/UI/HudLayout.lua"
local source = fs.readFile(PATH)
local chunk = luau.load(source, { debugName = PATH })
local HudLayout = chunk()

local SIZES = {
	{ 360, 640 },
	{ 392, 739 },
	{ 430, 932 },
	{ 800, 1280 },
}

local failures = 0

local function check(label, ok, detail)
	if ok then
		print(string.format("  PASS %s%s", label, detail and (" (" .. detail .. ")") or ""))
	else
		print(string.format("  FAIL %s%s", label, detail and (" (" .. detail .. ")") or ""))
		failures = failures + 1
	end
end

local function inside(r, w, h)
	return r.x >= -0.01 and r.y >= -0.01 and r.x + r.w <= w + 0.01 and r.y + r.h <= h + 0.01
end

for _, size in ipairs(SIZES) do
	local width, height = size[1], size[2]
	print(string.format("screen %dx%d", width, height))
	local L, groups = HudLayout.groups(width, height)
	local problems = {}

	-- Strip and bar.
	if L.strip.h > HudLayout.TOP_H + 0.01 then
		table.insert(problems, "top strip taller than 56 px")
	end
	if not inside(L.strip, width, height) then
		table.insert(problems, "top strip outside the screen")
	end
	if not inside(L.bar, width, height) then
		table.insert(problems, "bottom bar outside the screen")
	end
	if L.board.w <= 0 or L.board.h < 240 then
		table.insert(problems, "board band too small")
	end

	-- Five equal cards with 8 px gaps.
	local cards = L.cards
	local firstWidth = cards[1].w
	for index = 2, #cards do
		if math.abs(cards[index].w - firstWidth) > 0.01 then
			table.insert(problems, "cards are not equal width")
			break
		end
	end
	for index = 1, #cards - 1 do
		local gap = cards[index + 1].x - (cards[index].x + cards[index].w)
		if math.abs(gap - HudLayout.GAP) > 0.01 then
			table.insert(problems, string.format("card gap %.1f is not %d", gap, HudLayout.GAP))
		end
	end
	if cards[#cards].x + cards[#cards].w > L.bar.x + L.bar.w - 7.99 then
		table.insert(problems, "last card runs out of the bar")
	end

	-- Every rectangle inside the screen.
	local all = { L.strip, L.bar, L.menu, L.status, L.speed, L.start }
	for _, chip in ipairs(L.chips) do
		table.insert(all, chip)
	end
	for _, card in ipairs(cards) do
		table.insert(all, card)
	end
	for index, rect in ipairs(all) do
		if not inside(rect, width, height) then
			table.insert(problems, string.format("element %d is outside the screen", index))
		end
		if HudLayout.overlap(rect, L.board, 0.5) then
			table.insert(problems, string.format("element %d covers the board", index))
		end
	end

	-- Siblings never overlap.
	for _, group in ipairs(groups) do
		for i = 1, #group.items do
			for j = i + 1, #group.items do
				if HudLayout.overlap(group.items[i], group.items[j], 0.5) then
					table.insert(problems, string.format("%s: two elements overlap", group.name))
				end
			end
		end
	end

	-- Card contents stay inside the card.
	for _, card in ipairs(cards) do
		local icon, name, cost = HudLayout.cardInner(card)
		for _, part in ipairs({ icon, name, cost }) do
			if part.x < card.x - 0.01 or part.y < card.y - 0.01
				or part.x + part.w > card.x + card.w + 0.01
				or part.y + part.h > card.y + card.h + 0.01 then
				table.insert(problems, "card content leaves its card")
			end
		end
	end

	local free = L.free
	print(string.format(
		"[PRTD Layout] %dx%d board=%.0f,%.0f,%.0f,%.0f free=top:%.0f bottom:%.0f left:%.0f right:%.0f cards=%d gaps=%d %s",
		width, height,
		L.board.x, L.board.y, L.board.w, L.board.h,
		free.top, free.bottom, free.left, free.right,
		#cards, HudLayout.GAP,
		#problems == 0 and "PASS" or "FAIL"
	))
	for _, line in ipairs(problems) do
		print("  FAIL " .. line)
	end
	failures = failures + #problems
end

print("")
if failures == 0 then
	print("RESULT: PASS — HUD rectangles are clear of the board at all four sizes")
	process.exit(0)
else
	print(string.format("RESULT: FAIL — %d layout problem(s)", failures))
	process.exit(1)
end
