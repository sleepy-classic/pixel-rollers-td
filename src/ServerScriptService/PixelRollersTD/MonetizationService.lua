--[[
	MonetizationService (ModuleScript, server only)
	--------------------------------------------------------------------------
	Game passes and developer products.

	Every id lives in Config.Monetization. An id of 0 means "the owner has not
	created this yet": the code path is disabled cleanly and the player gets a
	friendly message, never an error.

	ProcessReceipt is idempotent: each PurchaseId is recorded on the profile, so
	a Roblox retry (which happens on any network hiccup) cannot grant gems twice.
	The grant and the purchase record are written together before the decision
	is returned, and the profile is saved immediately.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("PixelRollersTD")
local Config = require(Shared:WaitForChild("Config"))
local DataService = require(script.Parent.DataService)
local EconomyService = require(script.Parent.EconomyService)

local MonetizationService = {}

local productById = {}
local passByKey = {}

local function notify(player, text, kind)
	local folder = game:GetService("ReplicatedStorage"):FindFirstChild(Config.Remotes.Folder)
	local remote = folder and folder:FindFirstChild(Config.Remotes.Notify)
	if remote then
		remote:FireClient(player, { text = text, kind = kind or "info" })
	end
end

local function buildIndexes()
	table.clear(productById)
	table.clear(passByKey)
	for _, product in ipairs(Config.Monetization.Products) do
		productById[product.key] = product
		if tonumber(product.id) and tonumber(product.id) > 0 then
			productById[product.id] = product
		end
	end
	for _, pass in ipairs(Config.Monetization.GamePasses) do
		passByKey[pass.key] = pass
	end
end

-- ------------------------------------------------------------------- grants --
local function saveNow(player)
	DataService.markDirty(player)
	task.spawn(function()
		DataService.save(player)
	end)
end

-- Apply one product to one player. Returns true when the player now has it.
-- `receiptId` is only passed by ProcessReceipt for idempotency.
local function grantProduct(player, product, receiptId)
	local profile = DataService.get(player)
	if not profile or not product then
		return false
	end
	profile.purchases = profile.purchases or {}
	if receiptId and profile.purchases[receiptId] then
		-- Already granted on an earlier attempt.
		return true
	end

	local granted = false
	if product.key == "luck_potion" then
		profile.luckMult = math.max(1, tonumber(product.luckMult) or 2)
		profile.luckUntil = os.time() + (tonumber(product.luckSeconds) or 600)
		granted = true
	elseif (tonumber(product.gems) or 0) > 0 then
		granted = EconomyService.addGems(player, product.gems)
	else
		-- Unknown reward shape: do not grant, so nothing is given by accident.
		granted = false
	end

	if granted and receiptId then
		profile.purchases[receiptId] = true
	end
	if granted then
		saveNow(player)
	end
	return granted
end

MonetizationService.grantProduct = grantProduct

-- ------------------------------------------------------------------- passes --
local function ownsPass(player, passId)
	local ok, owns = pcall(function()
		return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
	end)
	return ok and owns == true
end

-- Read every configured pass and store it on the profile. Passes with id 0 stay
-- false forever and are shown as "available soon" in the shop.
function MonetizationService.refreshPasses(player)
	local profile = DataService.get(player)
	if not profile then
		return
	end
	for _, pass in ipairs(Config.Monetization.GamePasses) do
		local id = tonumber(pass.id) or 0
		if id > 0 then
			local owns = ownsPass(player, id)
			if profile.ownedPasses[pass.key] ~= owns then
				profile.ownedPasses[pass.key] = owns
				DataService.markDirty(player)
			end
		end
	end
end

function MonetizationService.passOwned(player, key)
	local profile = DataService.get(player)
	return profile ~= nil and profile.ownedPasses[key] == true
end

-- -------------------------------------------------------------- prompt paths --
-- Ask Roblox to open the purchase window for a developer product. Called from
-- the BuyProduct remote; only the server side id is used.
function MonetizationService.promptProduct(player, key)
	local product = type(key) == "string" and productById[key] or nil
	if not product then
		return false, "Unknown product."
	end
	local id = tonumber(product.id) or 0
	if id <= 0 then
		return false, product.name .. " is not for sale yet. The owner must create it in the dashboard."
	end
	local ok = pcall(function()
		MarketplaceService:PromptProductPurchase(player, id)
	end)
	if not ok then
		return false, "Could not open the purchase window."
	end
	return true, "Opening the shop..."
end

function MonetizationService.promptPass(player, key)
	local pass = type(key) == "string" and passByKey[key] or nil
	if not pass then
		return false, "Unknown game pass."
	end
	local id = tonumber(pass.id) or 0
	if id <= 0 then
		return false, pass.name .. " is not for sale yet."
	end
	local ok = pcall(function()
		MarketplaceService:PromptGamePassPurchase(player, id)
	end)
	return ok, ok and "Opening the pass window..." or "Could not open the pass window."
end

-- -------------------------------------------------------------- ProcessReceipt --
-- Roblox calls this for every developer product purchase. The return value tells
-- Roblox whether to retry or to stop. We only return PurchaseGranted after the
-- reward is on the (saved) profile.
local function processReceipt(receiptInfo)
	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not player then
		-- Player left before the receipt was processed; Roblox will retry later.
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local profile = DataService.get(player)
	if not profile then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local product = nil
	for _, entry in ipairs(Config.Monetization.Products) do
		local id = tonumber(entry.id) or 0
		if id > 0 and id == receiptInfo.ProductId then
			product = entry
			break
		end
	end
	if not product then
		warn("[PixelRollersTD] unknown product id: " .. tostring(receiptInfo.ProductId))
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end

	local receiptId = tostring(receiptInfo.PurchaseId)
	if profile.purchases and profile.purchases[receiptId] then
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end

	local ok = grantProduct(player, product, receiptId)
	if not ok then
		-- Let Roblox retry: granting later is better than losing the purchase.
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local saved = DataService.save(player, false)
	if not saved then
		-- The reward is in memory and autosave will retry; grant is idempotent.
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	notify(player, string.format("Thanks! %s added.", product.name), "gold")
	return Enum.ProductPurchaseDecision.PurchaseGranted
end

-- ------------------------------------------------------------------- lifecycle --
function MonetizationService.init()
	buildIndexes()
	MarketplaceService.ProcessReceipt = processReceipt

	-- Pass ownership is checked on join (after the profile loads) and refreshed
	-- when Roblox tells us a pass was bought in this session.
	local function checkFor(player)
		task.spawn(function()
			MonetizationService.refreshPasses(player)
		end)
	end

	DataService.onLoaded.Event:Connect(function(player)
		checkFor(player)
	end)

	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, passId, wasPurchased)
		if not wasPurchased then
			return
		end
		for _, pass in ipairs(Config.Monetization.GamePasses) do
			if tonumber(pass.id) == tonumber(passId) then
				local profile = DataService.get(player)
				if profile then
					profile.ownedPasses[pass.key] = true
					DataService.markDirty(player)
					notify(player, pass.name .. " unlocked!", "gold")
				end
				break
			end
		end
		task.wait(1)
		MonetizationService.refreshPasses(player)
	end)
end

return MonetizationService
