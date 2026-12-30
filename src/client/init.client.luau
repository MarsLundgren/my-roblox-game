--!strict
-- Client entry point. Starts the network layer and the walker / profile
-- trackers, then initialises every controller (Init with the shared registry,
-- then Start) in dependency order. A controller that fails is reported and
-- skipped; the others keep working.

local Players = game:GetService("Players")

if not game:IsLoaded() then
	game.Loaded:Wait()
end
Players.LocalPlayer:WaitForChild("PlayerGui")

local Net = require(script:WaitForChild("Net"))
local WalkerWatcher = require(script:WaitForChild("WalkerWatcher"))
local ProfileStore = require(script:WaitForChild("ProfileStore"))
local Controllers = script:WaitForChild("Controllers")
local Ui = script:WaitForChild("Ui")

Net.Start()
WalkerWatcher.Start()
ProfileStore.Start()

local ORDER: { { Name: string, Module: ModuleScript } } = {
	{ Name = "SettingsController", Module = Controllers:WaitForChild("SettingsController") :: ModuleScript },
	{ Name = "AudioController", Module = Controllers:WaitForChild("AudioController") :: ModuleScript },
	{ Name = "InputController", Module = Controllers:WaitForChild("InputController") :: ModuleScript },
	{ Name = "CameraController", Module = Controllers:WaitForChild("CameraController") :: ModuleScript },
	{ Name = "PilotController", Module = Controllers:WaitForChild("PilotController") :: ModuleScript },
	{ Name = "WalkerAnimator", Module = Controllers:WaitForChild("WalkerAnimator") :: ModuleScript },
	{ Name = "EffectsController", Module = Controllers:WaitForChild("EffectsController") :: ModuleScript },
	{ Name = "TargetingController", Module = Controllers:WaitForChild("TargetingController") :: ModuleScript },
	{ Name = "WeaponController", Module = Controllers:WaitForChild("WeaponController") :: ModuleScript },
	{ Name = "UiController", Module = Ui:WaitForChild("UiController") :: ModuleScript },
	{ Name = "MenuController", Module = Ui:WaitForChild("Menu") :: ModuleScript },
	{ Name = "Overlay", Module = Ui:WaitForChild("Overlay") :: ModuleScript },
	{ Name = "CockpitDisplays", Module = Ui:WaitForChild("CockpitDisplays") :: ModuleScript },
}

local registry: { [string]: any } = {}
local loaded: { { Name: string, Controller: any } } = {}

for _, entry in ORDER do
	local ok, controller = pcall(require, entry.Module)
	if ok and type(controller) == "table" then
		registry[entry.Name] = controller
		table.insert(loaded, { Name = entry.Name, Controller = controller })
	else
		warn(string.format("[Walker] %s failed to load: %s", entry.Name, tostring(controller)))
	end
end

for _, entry in loaded do
	if type(entry.Controller.Init) == "function" then
		local ok, err = pcall(entry.Controller.Init, registry)
		if not ok then
			warn(string.format("[Walker] %s.Init failed: %s", entry.Name, tostring(err)))
		end
	end
end

for _, entry in loaded do
	if type(entry.Controller.Start) == "function" then
		local ok, err = pcall(entry.Controller.Start)
		if not ok then
			warn(string.format("[Walker] %s.Start failed: %s", entry.Name, tostring(err)))
		end
	end
end
