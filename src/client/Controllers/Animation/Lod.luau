--!strict
-- Level-of-detail decisions for walker animation (Config.Animation):
--   Full    : every frame (within FullRateDistance and on screen, or the
--             walker the local player pilots)
--   Reduced : Config.Animation.ReducedRateHz (beyond FullRateDistance, or
--             off screen)
--   Hold    : beyond ReducedRateDistance - no IK, no raycasts; the last pose
--             is kept and the walker is re-planted when it comes back in range.
-- Pure functions.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Walker.Config)

local Lod = {}

export type Level = "Full" | "Reduced" | "Hold"

function Lod.Decide(distance: number, inView: boolean, isLocal: boolean): Level
	if isLocal then
		return "Full"
	end
	if distance > Config.Animation.ReducedRateDistance then
		return "Hold"
	end
	if not inView then
		return "Reduced"
	end
	if distance <= Config.Animation.FullRateDistance then
		return "Full"
	end
	return "Reduced"
end

-- Seconds between updates for a level (0 = every frame, math.huge = never).
function Lod.Interval(level: Level): number
	if level == "Full" then
		return 0
	elseif level == "Reduced" then
		return 1 / math.max(Config.Animation.ReducedRateHz, 1)
	end
	return math.huge
end

-- Accumulates frame time and reports whether an update is due. Returns
-- (due, newAccumulator, stepDt). stepDt is the time the update must cover
-- (clamped so a long pause cannot produce a huge simulation step).
function Lod.Tick(accumulator: number, dt: number, interval: number, maxStep: number?): (boolean, number, number)
	local acc = accumulator + dt
	if interval == math.huge then
		return false, 0, 0
	end
	if acc + 1e-6 >= interval then
		return true, 0, math.min(acc, maxStep or 0.25)
	end
	return false, acc, 0
end

-- Conservative sphere-vs-view-frustum test. `fovY` is the camera's vertical
-- field of view in degrees, `aspect` = width / height.
function Lod.InView(cameraCFrame: CFrame, fovY: number, aspect: number, point: Vector3, radius: number): boolean
	local rel = cameraCFrame:PointToObjectSpace(point)
	local depth = -rel.Z
	if depth < -radius then
		return false -- entirely behind the camera
	end
	local halfY = math.rad(math.clamp(fovY, 1, 179)) / 2
	local tanY = math.tan(halfY)
	local tanX = tanY * math.max(aspect, 0.1)
	local halfX = math.atan(tanX)
	-- A sphere touches the frustum while its centre is within `radius` (measured
	-- perpendicular to the side plane) of the plane: offset by radius / cos(half).
	local withinX = math.abs(rel.X) <= math.max(depth, 0) * tanX + radius / math.cos(halfX)
	local withinY = math.abs(rel.Y) <= math.max(depth, 0) * tanY + radius / math.cos(halfY)
	return withinX and withinY
end

return Lod
