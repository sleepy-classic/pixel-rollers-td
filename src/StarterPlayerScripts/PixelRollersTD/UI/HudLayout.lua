--[[
	HudLayout (ModuleScript, client)
	--------------------------------------------------------------------------
	Pure geometry for the match HUD. No Instances, no services, no state: given a
	screen width and height it returns every rectangle the HUD uses. Hud draws
	to these rects and LayoutCheck audits them, so the two can never disagree.

	Rules baked into the numbers:
	  * the board owns the screen between the top strip and the bottom bar
	  * the top strip is at most 56 px tall and holds the menu and four chips
	  * the bottom bar is one compact panel: status line, five equal cards and
	    one action row, all inside the safe width with 8 px gaps
	  * nothing sits closer than 4 px to another element

	Coordinate space is the safe screen: (0, 0) is the top-left of the safe
	area, width and height are the safe size.
]]

local HudLayout = {}

HudLayout.TOP_H = 56          -- hard limit for the top strip
HudLayout.TOP_GAP = 4         -- free space between strip and board
HudLayout.BAR_H = 166         -- one compact bottom bar
HudLayout.SIDE = 6            -- bar and strip margin from the screen edge
HudLayout.GAP = 8             -- gap between cards and between actions
HudLayout.CARD_H = 76
HudLayout.ACTION_H = 44
HudLayout.MENU = 44           -- menu button inside the strip

local function rect(x, y, w, h)
	return { x = x, y = y, w = w, h = h }
end

-- Every rectangle for a safe screen of width x height.
function HudLayout.layout(width, height)
	width = math.max(320, tonumber(width) or 360)
	height = math.max(480, tonumber(height) or 640)

	local side = HudLayout.SIDE
	local strip = rect(side, 0, width - side * 2, HudLayout.TOP_H)
	local menu = rect(strip.x + 6, 6, HudLayout.MENU, HudLayout.MENU)

	-- Four equal chips fill the rest of the strip.
	local chipsStart = menu.x + menu.w + 6
	local chipsEnd = strip.x + strip.w - 6
	local chipGap = 6
	local chipW = ((chipsEnd - chipsStart) - chipGap * 3) / 4
	local chips = {}
	for index = 1, 4 do
		chips[index] = rect(
			chipsStart + (index - 1) * (chipW + chipGap),
			0,
			chipW,
			HudLayout.TOP_H
		)
	end

	local bar = rect(side, height - side - HudLayout.BAR_H, width - side * 2, HudLayout.BAR_H)
	local status = rect(bar.x + 8, bar.y + 6, bar.w - 16, 22)

	-- Five equal cards in one row, 8 px gaps, 8 px side margins.
	local cardAreaX = bar.x + 8
	local cardAreaW = bar.w - 16
	local cardW = (cardAreaW - HudLayout.GAP * 4) / 5
	local cardY = bar.y + 34
	local cards = {}
	for index = 1, 5 do
		cards[index] = rect(
			cardAreaX + (index - 1) * (cardW + HudLayout.GAP),
			cardY,
			cardW,
			HudLayout.CARD_H
		)
	end

	local actionY = bar.y + 116
	local speed = rect(bar.x + 8, actionY, 96, HudLayout.ACTION_H)
	local start = rect(speed.x + speed.w + HudLayout.GAP, actionY, bar.x + bar.w - 8 - (speed.x + speed.w + HudLayout.GAP), HudLayout.ACTION_H)

	local boardY = strip.y + strip.h + HudLayout.TOP_GAP
	local boardBottom = bar.y - HudLayout.TOP_GAP
	local board = rect(0, boardY, width, math.max(0, boardBottom - boardY))

	return {
		width = width,
		height = height,
		strip = strip,
		menu = menu,
		chips = chips,
		bar = bar,
		status = status,
		cards = cards,
		speed = speed,
		start = start,
		board = board,
		-- Free space around the board, for the layout log.
		free = {
			top = board.y,
			bottom = height - (board.y + board.h),
			left = board.x,
			right = width - (board.x + board.w),
		},
	}
end

-- Insets inside one card: a 30 px icon, one line of text, then the cost.
function HudLayout.cardInner(card)
	local iconSize = math.min(30, card.w - 12, card.h - 32)
	local icon = rect(
		card.x + (card.w - iconSize) / 2,
		card.y + 3,
		iconSize,
		iconSize
	)
	local name = rect(card.x + 2, icon.y + iconSize + 2, card.w - 4, 20)
	local cost = rect(card.x + 2, name.y + name.h, card.w - 4, 20)
	return icon, name, cost
end

-- True when two rects share more than `tolerance` px on both axes.
function HudLayout.overlap(a, b, tolerance)
	local pad = tolerance or 0.5
	local overlapX = math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x)
	local overlapY = math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y)
	return overlapX > pad and overlapY > pad
end

-- Every rectangle a HUD element can occupy, grouped by its container. The
-- layout test checks the groups one at a time: children of a panel may sit
-- inside the panel, but siblings never overlap.
function HudLayout.groups(width, height)
	local L = HudLayout.layout(width, height)
	local root = { L.strip, L.bar }
	local strip = { L.menu }
	for _, chip in ipairs(L.chips) do
		table.insert(strip, chip)
	end
	local bar = { L.status, L.speed, L.start }
	for _, card in ipairs(L.cards) do
		table.insert(bar, card)
	end
	return L, {
		{ name = "root", items = root },
		{ name = "strip", items = strip },
		{ name = "bar", items = bar },
	}
end

return HudLayout
