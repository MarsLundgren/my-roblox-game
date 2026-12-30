--!strict
-- Environmental interaction on the server: loose props (tagged "WalkerProp")
-- near a moving walker's legs are nudged aside so the walker visibly pushes
-- small objects instead of passing through them. Nothing is destroyed and
-- anchored map geometry is never touched (spec 17: no unnecessary destruction).

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Manifest = require(Shared.Rig.RigManifest)

local Environment = {}

local services: { [string]: any } = {}
local PROP_TAG = Config.Effects.ReactivePropTag
local INTERVAL = 0.1
local LEG_RADIUS = 3.2
local PUSH_SPEED = 14
local MAX_MASS = 400
local accumulator = 0

local overlap = OverlapParams.new()
overlap.FilterType = Enum.RaycastFilterType.Include

local function step()
	local props = CollectionService:GetTagged(PROP_TAG)
	if #props == 0 then
		return
	end
	overlap.FilterDescendantsInstances = props
	for _, record in services.WalkerRegistry.All() do
		if record.Power == "OPERATIONAL" and not record.Root.Anchored then
			local root = record.Root
			local velocity = root.AssemblyLinearVelocity
			local flat = Vector3.new(velocity.X, 0, velocity.Z)
			if flat.Magnitude > 0.5 then
				-- Model origin (ground under the hips) from the root, then the rest sole spots.
				local scale = record.Rig.Scale
				local base = root.CFrame * CFrame.new(-Config.Rig.RootOffset * scale)
				for _, sole in { Manifest.Anchors.LeftSole, Manifest.Anchors.RightSole } do
					local point = base * (Vector3.new(sole.X, 1.5, sole.Z - 1.5) * scale)
					for _, part in workspace:GetPartBoundsInRadius(point, LEG_RADIUS * record.Rig.Scale, overlap) do
						if not part.Anchored and part.AssemblyMass <= MAX_MASS then
							local away = part.Position - point
							away = Vector3.new(away.X, 0, away.Z)
							local dir = if away.Magnitude > 0.05 then away.Unit else flat.Unit
							part.AssemblyLinearVelocity = part.AssemblyLinearVelocity:Lerp(dir * PUSH_SPEED + flat * 0.6 + Vector3.new(0, 4, 0), 0.6)
						end
					end
				end
			end
		end
	end
end

function Environment.Init(registry: { [string]: any })
	services = registry
end

function Environment.Start()
	RunService.Heartbeat:Connect(function(dt)
		accumulator += dt
		if accumulator < INTERVAL then
			return
		end
		accumulator = 0
		local ok, err = pcall(step)
		if not ok then
			warn("[Walker] Environment step failed: " .. tostring(err))
		end
	end)
end

return Environment
