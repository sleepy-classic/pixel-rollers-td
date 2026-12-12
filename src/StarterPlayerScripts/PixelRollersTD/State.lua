--[[
	State (ModuleScript, client)
	--------------------------------------------------------------------------
	Holds the last server snapshot and pushes it to every listener. This is a
	tiny observable store, not a network layer: only Main.client.lua writes to
	it, from the `State` RemoteEvent.  UI modules only read.

	Snapshots are replaced, never merged. A listener that needs an old value can
	keep its own copy; that keeps updates predictable.
]]

local Players = game:GetService("Players")

local State = {}

-- Safe empty snapshot. Used until the server sends the first real one, so no UI
-- module ever has to nil-check the whole table.
local empty = {
	coins = 0,
	gems = 0,
	level = 1,
	xp = 0,
	xpNeeded = 1,
	pity = 0,
	bestWave = 0,
	totalRolls = 0,
	totalKills = 0,
	luckMult = 1,
	luckSecondsLeft = 0,
	loadoutSlots = 5,
	inventory = {},
	loadout = { "", "", "", "", "" },
	quests = { day = "", list = {} },
	achievements = {},
	settings = { music = true, sfx = true, effects = true },
	ownedPasses = {},
	daily = { streak = 0, canClaim = false, nextStreak = 1 },
	match = nil,
	rollCost = 100,
	roll10Cost = 900,
}

local current = empty
local listeners = {}

-- Returns the latest snapshot. Never nil.
function State.get()
	return current
end

-- Registers a listener and calls it once with the current snapshot.
-- Returns a disconnect function.
function State.on(callback)
	if type(callback) ~= "function" then
		return function() end
	end
	table.insert(listeners, callback)
	local ok, err = pcall(callback, current)
	if not ok then
		warn("[PixelRollersTD] State listener failed: " .. tostring(err))
	end
	return function()
		for index, entry in ipairs(listeners) do
			if entry == callback then
				table.remove(listeners, index)
				break
			end
		end
	end
end

-- Replaces the snapshot and notifies every listener. Called by Main only.
function State.set(snapshot)
	if type(snapshot) ~= "table" then
		return
	end
	current = snapshot
	-- Copy the list first: a listener may unsubscribe another listener.
	local snapshotListeners = {}
	for _, entry in ipairs(listeners) do
		table.insert(snapshotListeners, entry)
	end
	for _, entry in ipairs(snapshotListeners) do
		local ok, err = pcall(entry, current)
		if not ok then
			warn("[PixelRollersTD] State listener failed: " .. tostring(err))
		end
	end
end

function State.player()
	return Players.LocalPlayer
end

return State
