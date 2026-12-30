--!strict
-- Where an exiting pilot is placed (pure geometry). The character goes
-- Config.Deployment.ExitClearance studs to the side of the walker, never closer
-- than the legs' footprint (from the rig manifest) plus a margin. Candidates are
-- tried in order: right, left, behind, front; the VehicleController picks the
-- first one with ground below and a clear path from the cockpit.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local RigManifest = require(Shared.Rig.RigManifest)

local ExitPlacement = {}

ExitPlacement.Margin = 2.5 -- studs beyond the leg footprint

local function isLegSegment(name: string): boolean
	return string.sub(name, 1, 4) == "Left" or string.sub(name, 1, 5) == "Right"
end

-- Footprint of the legs in model space: (half width in X, furthest extent behind
-- the hips in +Z, furthest extent in front in -Z). Includes the gun for the front.
function ExitPlacement.Footprint(): (number, number, number)
	local scale = Config.Rig.Scale
	local halfWidth, back, front = 0, 0, 0
	for name, segment in RigManifest.Segments do
		local center, size = segment.BoundsCenter, segment.BoundsSize
		if isLegSegment(name) then
			halfWidth = math.max(halfWidth, math.abs(center.X) + size.X / 2)
		end
		back = math.max(back, center.Z + size.Z / 2)
		front = math.max(front, -(center.Z - size.Z / 2))
	end
	return halfWidth * scale, back * scale, front * scale
end

-- Lateral distance from the centreline at which a pilot is placed.
function ExitPlacement.LateralOffset(): number
	local halfWidth = ExitPlacement.Footprint()
	return math.max(Config.Deployment.ExitClearance, halfWidth + ExitPlacement.Margin)
end

-- Candidate exit positions in world space at the root's height, best first.
function ExitPlacement.Candidates(rootCFrame: CFrame): { Vector3 }
	local look = rootCFrame.LookVector
	local flat = Vector3.new(look.X, 0, look.Z)
	flat = if flat.Magnitude < 1e-3 then Vector3.new(0, 0, -1) else flat.Unit
	local right = flat:Cross(Vector3.yAxis)
	local origin = rootCFrame.Position
	local _, back, front = ExitPlacement.Footprint()
	local lateral = ExitPlacement.LateralOffset()
	local behind = math.max(Config.Deployment.ExitClearance, back + ExitPlacement.Margin)
	local ahead = math.max(Config.Deployment.ExitClearance, front + ExitPlacement.Margin)
	return {
		origin + right * lateral,
		origin - right * lateral,
		origin - flat * behind,
		origin + flat * ahead,
	}
end

return ExitPlacement
