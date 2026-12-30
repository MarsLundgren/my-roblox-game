--!strict
-- Owns the interface: builds the flight HUD while this player pilots a
-- walker, tears it down when they leave, drives the shared per-frame data
-- cache (Flight/FrameData) and viewport fit, and applies the UI scale /
-- opacity settings. Button sounds route through AudioController.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Client = script.Parent.Parent
local WalkerWatcher = require(Client:WaitForChild("WalkerWatcher"))
local Widgets = require(script.Parent:WaitForChild("Widgets"))
local Hud = require(script.Parent:WaitForChild("Hud"))
local FrameData = require(script.Parent:WaitForChild("Flight"):WaitForChild("FrameData"))
local Fit = require(script.Parent.Flight:WaitForChild("Fit"))
local CockpitControls = require(script.Parent:WaitForChild("CockpitControls"))

local UiController = {}

type Module = { Update: (dt: number) -> (), Destroy: () -> () }

local controllers: { [string]: any } = {}
local modules: { [string]: Module } = {}
-- Extra interface modules registered by other UI code: name -> constructor.
local factories: { [string]: (controllers: any) -> Module } = {
	CockpitControls = CockpitControls.new,
}

local function build()
	if modules.Hud then
		return
	end
	local ok, hud = pcall(Hud.new, controllers)
	if ok then
		modules.Hud = hud
	else
		warn("[WalkerUi] HUD failed to build: " .. tostring(hud))
	end
	for name, factory in factories do
		local built, module = pcall(factory, controllers)
		if built then
			modules[name] = module
		else
			warn("[WalkerUi] " .. name .. " failed to build: " .. tostring(module))
		end
	end
end

local function teardown()
	for name, module in modules do
		pcall(module.Destroy)
		modules[name] = nil
	end
end

local function step(dt: number)
	local walker = WalkerWatcher.Piloted()
	FrameData.Begin(walker)
	if not walker then
		if next(modules) then
			teardown()
		end
		return
	end
	if not modules.Hud then
		build()
	end
	Fit.Refresh()
	for name, module in modules do
		local ok, err = pcall(module.Update, dt)
		if not ok then
			warn(string.format("[WalkerUi] %s update failed: %s", name, tostring(err)))
		end
	end
end

-- Registers an interface module built alongside the HUD while piloting.
function UiController.Register(name: string, factory: (controllers: any) -> Module)
	factories[name] = factory
	if modules.Hud and not modules[name] then
		local ok, module = pcall(factory, controllers)
		if ok then
			modules[name] = module
		end
	end
end

function UiController.Init(registry: { [string]: any })
	controllers = registry
end

function UiController.Start()
	local audio = controllers.AudioController
	if audio then
		Widgets.SetSoundHandler(function(name: string)
			audio.Ui(name)
		end)
	end
	local settings = controllers.SettingsController
	if settings then
		Widgets.SetScale(tonumber(settings.Get("UIScale")) or 1)
		Widgets.SetOpacity(tonumber(settings.Get("UIOpacity")) or 0.85)
		settings.Changed:Connect(function(key: string, value: any)
			if key == "UIScale" then
				Widgets.SetScale(tonumber(value) or 1)
			elseif key == "UIOpacity" then
				Widgets.SetOpacity(tonumber(value) or 0.85)
			end
		end)
	end
	Players.LocalPlayer:WaitForChild("PlayerGui")
	RunService.RenderStepped:Connect(step)
end

return UiController
