--!strict
-- Server entry point: creates the remotes, requires every service, then calls
-- Init (no yielding) on each in dependency order, then Start on each.
-- See docs/ARCHITECTURE.md section 4.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Walker")
local Remotes = require(Shared.Net.Remotes)

Remotes.InitServer()

local Services = script.Services
local ORDER = {
	"Persistence",
	"Stats",
	"Admin",
	"Customization",
	"SettingsService",
	"WalkerFactory",
	"VehicleController",
	"Combat",
	"Deployment",
	"Mission",
	"Environment",
	"TestRange",
	"CommandRouter",
}

local services: { [string]: any } = {
	WalkerRegistry = require(script.WalkerRegistry),
}
for _, name in ORDER do
	local ok, module = pcall(require, Services:FindFirstChild(name) :: ModuleScript)
	if ok then
		services[name] = module
	else
		warn("[Walker] Failed to load service " .. name .. ": " .. tostring(module))
	end
end

for _, name in ORDER do
	local service = services[name]
	if service and type(service.Init) == "function" then
		local ok, err = pcall(service.Init, services)
		if not ok then
			warn("[Walker] " .. name .. ".Init failed: " .. tostring(err))
		end
	end
end

for _, name in ORDER do
	local service = services[name]
	if service and type(service.Start) == "function" then
		local ok, err = pcall(service.Start)
		if not ok then
			warn("[Walker] " .. name .. ".Start failed: " .. tostring(err))
		end
	end
end

print(string.format("[Walker] Server ready (%d services)", #ORDER))
