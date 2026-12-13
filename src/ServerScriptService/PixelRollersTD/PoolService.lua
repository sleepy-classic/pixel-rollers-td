--[[
	PoolService (ModuleScript, server)
	--------------------------------------------------------------------------
	A tiny, allocation-free object pool used for every short-lived Instance in
	the match: enemy models, projectile bolts, beam flashes, range rings and
	damage flashes.

	Why: the game must hold 120+ enemies on mobile. Creating and destroying
	Instances every shot causes GC spikes and network churn, so every visual
	object is built once, parked with Parent = nil, and re-parented on use.

	API
		PoolService.pool(name, buildFn, resetFn, size) -> pool object
			buildFn()  -> Instance (Parent must be nil or a folder)
			resetFn(obj) -> nil (hide / park the object)
			size        -> optional prewarm count
		PoolService.acquire(name) -> Instance | nil (nil only when the cap is hit)
		PoolService.release(name, obj)
		PoolService.prewarm(name, count)
		PoolService.stats(name) -> {free = n, active = n, cap = n}
		PoolService.releaseAll(name)
	PoolService is server-only: it never replicates templates on its own, the
	caller parents the acquired object into the world.
]]

local PoolService = {}

local pools = {}

-- A pool that passes no `cap` keeps the old, generous ceiling (enemy models
-- need it: 120 can be alive at once). A visual pool passes a small `cap`, and
-- that number is the hard limit for its parts.
local DEFAULT_CAP = 200

-- Register (or fetch) a pool. Safe to call on every spawn: the first call wins.
-- size = objects to build now, cap = hard ceiling for the pool.
function PoolService.pool(name, buildFn, resetFn, size, cap)
	local existing = pools[name]
	if existing then
		if size and existing.cap < size then
			PoolService.prewarm(name, size)
		end
		return existing
	end
	local pool = {
		name = name,
		build = buildFn,
		reset = resetFn,
		cap = math.max(size or 0, cap or DEFAULT_CAP),
		free = {},
		active = 0,
		total = 0,
	}
	pools[name] = pool
	if size and size > 0 then
		PoolService.prewarm(name, size)
	end
	return pool
end

local function buildOne(pool)
	pool.total = pool.total + 1
	return pool.build()
end

-- Create `count` objects ahead of time so a wave start never allocates.
function PoolService.prewarm(name, count)
	local pool = pools[name]
	if not pool then
		return 0
	end
	local made = 0
	for _ = 1, count do
		if #pool.free + pool.active >= pool.cap then
			break
		end
		local object = buildOne(pool)
		if object then
			if pool.reset then
				pool.reset(object)
			end
			table.insert(pool.free, object)
			made = made + 1
		end
	end
	return made
end

-- Take an object out of the free list, or build a new one under the cap.
function PoolService.acquire(name)
	local pool = pools[name]
	if not pool then
		return nil
	end
	local object = table.remove(pool.free)
	if not object then
		if pool.total >= pool.cap then
			return nil
		end
		object = buildOne(pool)
	end
	pool.active = pool.active + 1
	return object
end

-- Give an object back. It is parked with no parent so it stops rendering and
-- stops being replicated, but the Instance itself is reused next time.
function PoolService.release(name, object)
	local pool = pools[name]
	if not pool or not object then
		return
	end
	if pool.reset then
		pool.reset(object)
	end
	object.Parent = nil
	pool.active = math.max(0, pool.active - 1)
	table.insert(pool.free, object)
end

-- Release every active object of a pool. Used when a match ends.
function PoolService.releaseAll(name)
	local pool = pools[name]
	if not pool then
		return
	end
	pool.active = 0
end

function PoolService.stats(name)
	local pool = pools[name]
	if not pool then
		return nil
	end
	return { free = #pool.free, active = pool.active, total = pool.total, cap = pool.cap }
end

-- Read-only audit used by SelfCheck: every pool must stay at or under its cap.
-- Returns total active parts, total cap and the list of any pool over its cap.
function PoolService.audit()
	local active, cap = 0, 0
	local over = {}
	for name, pool in pairs(pools) do
		active = active + pool.active
		cap = cap + pool.cap
		if pool.active > pool.cap then
			table.insert(over, string.format("%s active=%d cap=%d", name, pool.active, pool.cap))
		end
	end
	return active, cap, over
end

return PoolService
