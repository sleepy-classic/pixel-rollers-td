--[[
	UI/Effects (ModuleScript, client) — compatibility alias
	--------------------------------------------------------------------------
	Effects lives next to Main.client.lua. Feature modules that load it from the
	UI folder share this single instance through the require cache.
]]

return require(script.Parent.Parent:WaitForChild("Effects"))
