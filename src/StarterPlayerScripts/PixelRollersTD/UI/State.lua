--[[
	UI/State (ModuleScript, client) — compatibility alias
	--------------------------------------------------------------------------
	State lives next to Main.client.lua (StarterPlayerScripts.PixelRollersTD.State).
	A few feature modules load it from the UI folder, so this alias re-exports the
	same module. `require` is cached per context, so both paths share one store.
]]

return require(script.Parent.Parent:WaitForChild("State"))
