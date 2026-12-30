--!strict
-- Ground probe for the gait planner (GaitPlanner.Probe): a downward raycast
-- that ignores every walker, every player character and the local effects
-- folder, respects CanCollide (decorative non-colliding parts are not ground),
-- and reports terrain water above the ground so a foot wading through a
-- shallow stream is planted on the bed and flagged Water = true.
--
-- The exclusion list is rebuilt only when characters spawn or despawn, never
-- per query, so probing allocates nothing but the result table.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage.Walker.Config)

local GroundProbe = {}

-- Name of the client-only effects folder (created by EffectsController).
GroundProbe.LocalFxFolderName = "WalkerLocalFX"

export type Hit = { Position: Vector3, Normal: Vector3, Material: Enum.Material, Water: boolean? }

local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Exclude
groundParams.IgnoreWater = true
groundParams.RespectCanCollide = true

local waterParams = RaycastParams.new()
waterParams.FilterType = Enum.RaycastFilterType.Include
waterParams.IgnoreWater = false

local started = false
local dirty = true
local connections: { RBXScriptConnection } = {}

local function rebuild()
	dirty = false
	local list: { Instance } = {}
	local walkers = Workspace:FindFirstChild(Config.Deployment.WalkerFolderName)
	if walkers then
		table.insert(list, walkers)
	end
	local fx = Workspace:FindFirstChild(GroundProbe.LocalFxFolderName)
	if fx then
		table.insert(list, fx)
	end
	for _, player in Players:GetPlayers() do
		local character = player.Character
		if character then
			table.insert(list, character)
		end
	end
	groundParams.FilterDescendantsInstances = list
	waterParams.FilterDescendantsInstances = { Workspace.Terrain }
end

local function markDirty()
	dirty = true
end

local function watchPlayer(player: Player)
	table.insert(connections, player.CharacterAdded:Connect(markDirty))
	table.insert(connections, player.CharacterRemoving:Connect(markDirty))
end

function GroundProbe.Start()
	if started then
		return
	end
	started = true
	for _, player in Players:GetPlayers() do
		watchPlayer(player)
	end
	table.insert(connections, Players.PlayerAdded:Connect(function(player)
		watchPlayer(player)
		markDirty()
	end))
	table.insert(connections, Players.PlayerRemoving:Connect(markDirty))
	table.insert(connections, Workspace.ChildAdded:Connect(function(child)
		if child.Name == Config.Deployment.WalkerFolderName or child.Name == GroundProbe.LocalFxFolderName then
			markDirty()
		end
	end))
	rebuild()
end

function GroundProbe.Stop()
	for _, connection in connections do
		connection:Disconnect()
	end
	table.clear(connections)
	started = false
end

-- GaitPlanner.Probe implementation.
function GroundProbe.Cast(origin: Vector3, direction: Vector3): Hit?
	if dirty then
		rebuild()
	end
	local result = Workspace:Raycast(origin, direction, groundParams)
	if not result then
		return nil
	end
	local water = false
	local surface = Workspace:Raycast(origin, direction, waterParams)
	if surface and surface.Material == Enum.Material.Water and surface.Position.Y > result.Position.Y + 0.05 then
		water = true
	end
	return { Position = result.Position, Normal = result.Normal, Material = result.Material, Water = water }
end

-- Single downward query for effects (material under a point). Same filters.
function GroundProbe.Below(point: Vector3, depth: number): Hit?
	return GroundProbe.Cast(point + Vector3.new(0, 1, 0), Vector3.new(0, -(depth + 1), 0))
end

return GroundProbe
