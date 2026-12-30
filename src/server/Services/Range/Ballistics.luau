--!strict
-- Pure weapon geometry used by the Combat service (and its unit tests):
--   * gun aim conventions (ARCHITECTURE "Conventions": yaw > 0 turns the gun to the
--     pilot's left about +Y, pitch > 0 raises it about +X, forward is -Z),
--   * the real muzzle position from the Gun segment pivot and the manifest anchor,
--   * clamping a requested fire direction to the gun's mechanical limits,
--   * lock geometry (range + reachable cone), lead prediction for lock assist,
--   * projectile stepping, shield-bubble intersection, fire-rate gating and splash.
-- No Instances, no services: everything here is deterministic maths.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Manifest = require(Shared.Rig.RigManifest)

local Ballistics = {}

local FORWARD = Vector3.new(0, 0, -1)
local EPSILON = 1e-9

-- Gun mechanical limits in radians (optionally widened by a tolerance in degrees).
export type Limits = { YawLimit: number, PitchUp: number, PitchDown: number }

function Ballistics.Limits(toleranceDegrees: number?): Limits
	local tolerance = math.max(0, toleranceDegrees or 0)
	return {
		YawLimit = math.rad(Config.Rig.GunYawLimit + tolerance),
		PitchUp = math.rad(Config.Rig.GunPitchUp + tolerance),
		PitchDown = math.rad(Config.Rig.GunPitchDown + tolerance),
	}
end

-- The Gun motor Transform for an aim (identical to the client animator's).
function Ballistics.GunTransform(yaw: number, pitch: number): CFrame
	return CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)
end

-- Unit barrel direction in the hull/gun-pivot frame for an aim.
function Ballistics.LocalDirection(yaw: number, pitch: number): Vector3
	local cosPitch = math.cos(pitch)
	return Vector3.new(-cosPitch * math.sin(yaw), math.sin(pitch), -cosPitch * math.cos(yaw))
end

-- Inverse of LocalDirection: yaw/pitch (radians) that point the barrel along `direction`
-- (expressed in the hull frame). A zero vector maps to straight ahead.
function Ballistics.AnglesFromLocal(direction: Vector3): (number, number)
	if direction.Magnitude < EPSILON then
		return 0, 0
	end
	local unit = direction.Unit
	local pitch = math.asin(math.clamp(unit.Y, -1, 1))
	local yaw = math.atan2(-unit.X, -unit.Z)
	return yaw, pitch
end

-- Clamps yaw/pitch to the limits. Returns the clamped values and whether clamping happened.
function Ballistics.ClampAngles(yaw: number, pitch: number, limits: Limits): (number, number, boolean)
	local clampedYaw = math.clamp(yaw, -limits.YawLimit, limits.YawLimit)
	local clampedPitch = math.clamp(pitch, -limits.PitchDown, limits.PitchUp)
	return clampedYaw, clampedPitch, clampedYaw ~= yaw or clampedPitch ~= pitch
end

function Ballistics.WithinLimits(yaw: number, pitch: number, limits: Limits): boolean
	return math.abs(yaw) <= limits.YawLimit and pitch <= limits.PitchUp and pitch >= -limits.PitchDown
end

-- Muzzle offset from the Gun segment pivot, in gun space, for a rig scale.
function Ballistics.MuzzleOffset(scale: number): Vector3
	return (Manifest.Anchors.Muzzle - Manifest.Segments.Gun.Pivot) * scale
end

-- World position of the muzzle: the gun pivot frame (rest pose, i.e. the hull-aligned
-- frame at the Gun pivot) rotated by the aim, then offset to the muzzle anchor.
function Ballistics.MuzzlePosition(gunPivot: CFrame, yaw: number, pitch: number, muzzleOffset: Vector3): Vector3
	return (gunPivot * Ballistics.GunTransform(yaw, pitch)) * muzzleOffset
end

-- Clamps a world-space direction to the gun's reachable cone relative to `hull`
-- (only its rotation is used). Returns the clamped unit direction, whether it was
-- limited, and the resulting yaw/pitch.
function Ballistics.ClampWorldDirection(hull: CFrame, worldDirection: Vector3, limits: Limits): (Vector3, boolean, number, number)
	local localDirection = hull:VectorToObjectSpace(worldDirection)
	local yaw, pitch = Ballistics.AnglesFromLocal(localDirection)
	local clampedYaw, clampedPitch, limited = Ballistics.ClampAngles(yaw, pitch, limits)
	local direction = if limited
		then hull:VectorToWorldSpace(Ballistics.LocalDirection(clampedYaw, clampedPitch))
		else (if worldDirection.Magnitude > EPSILON then worldDirection.Unit else hull:VectorToWorldSpace(FORWARD))
	return direction, limited, clampedYaw, clampedPitch
end

-- Angle in radians between two vectors (pi when either is degenerate).
function Ballistics.AngleBetween(a: Vector3, b: Vector3): number
	local ma, mb = a.Magnitude, b.Magnitude
	if ma < EPSILON or mb < EPSILON then
		return math.pi
	end
	return math.acos(math.clamp(a:Dot(b) / (ma * mb), -1, 1))
end

-- Where to aim a bolt of `speed` from `origin` to meet a target at `position`
-- moving with constant `velocity` (fixed-point iteration; converges quickly because
-- bolt speed is far above walker speed).
function Ballistics.LeadPoint(origin: Vector3, position: Vector3, velocity: Vector3, speed: number): Vector3
	if speed <= 0 then
		return position
	end
	local point = position
	for _ = 1, 4 do
		local flightTime = (point - origin).Magnitude / speed
		point = position + velocity * flightTime
	end
	return point
end

-- Range + reachable-cone test for a lock: the target must be within `range` of the
-- gun pivot and inside the gun's mechanical cone (with tolerance) relative to the hull.
function Ballistics.CheckLockGeometry(gunPivot: CFrame, targetPosition: Vector3, range: number, limits: Limits): (boolean, string?)
	local offset = targetPosition - gunPivot.Position
	local distance = offset.Magnitude
	if distance > range then
		return false, "TARGET OUT OF RANGE"
	end
	if distance < EPSILON then
		return false, "TARGET TOO CLOSE"
	end
	local yaw, pitch = Ballistics.AnglesFromLocal(gunPivot:VectorToObjectSpace(offset))
	if not Ballistics.WithinLimits(yaw, pitch, limits) then
		return false, "TARGET OUTSIDE WEAPON ARC"
	end
	return true, nil
end

-- Length of the next projectile step and whether the projectile reaches its range limit.
function Ballistics.StepLength(speed: number, dt: number, traveled: number, maxRange: number): (number, boolean)
	local remaining = math.max(0, maxRange - traveled)
	local step = math.max(0, speed * dt)
	if step >= remaining then
		return remaining, true
	end
	return step, false
end

-- Fraction t in [0, 1] along the segment p0 -> p1 where it enters the sphere, or nil
-- when it misses, or when p0 is already inside (bolts fired from inside a bubble pass).
function Ballistics.SegmentSphereEntry(p0: Vector3, p1: Vector3, center: Vector3, radius: number): number?
	local d = p1 - p0
	local f = p0 - center
	local a = d:Dot(d)
	if a < EPSILON or radius <= 0 then
		return nil
	end
	local c = f:Dot(f) - radius * radius
	if c <= 0 then
		return nil
	end
	local b = 2 * f:Dot(d)
	local discriminant = b * b - 4 * a * c
	if discriminant < 0 then
		return nil
	end
	local t = (-b - math.sqrt(discriminant)) / (2 * a)
	if t < 0 or t > 1 then
		return nil
	end
	return t
end

-- Fire-rate gate with jitter tolerance. Shots may arrive up to `jitter` seconds early
-- (network timing), but the returned new LastFireAt never falls behind the nominal
-- cadence, so the sustained rate can never exceed 1 / interval.
function Ballistics.FireGate(now: number, lastFireAt: number, interval: number, jitter: number): (boolean, number)
	local readyAt = lastFireAt + interval
	if now + jitter < readyAt then
		return false, lastFireAt
	end
	return true, math.max(now, readyAt)
end

-- Distance from a point to an axis-aligned box (0 inside).
function Ballistics.DistanceToBox(point: Vector3, boxMin: Vector3, boxMax: Vector3): number
	local clamped = Vector3.new(
		math.clamp(point.X, boxMin.X, boxMax.X),
		math.clamp(point.Y, boxMin.Y, boxMax.Y),
		math.clamp(point.Z, boxMin.Z, boxMax.Z)
	)
	return (point - clamped).Magnitude
end

-- Model-space bounds of the walker: the union of every manifest segment's bounds.
local boundsMin: Vector3, boundsMax: Vector3
do
	local minV = Vector3.new(math.huge, math.huge, math.huge)
	local maxV = Vector3.new(-math.huge, -math.huge, -math.huge)
	for _, segment in Manifest.Segments do
		local half = segment.BoundsSize * 0.5
		minV = minV:Min(segment.BoundsCenter - half)
		maxV = maxV:Max(segment.BoundsCenter + half)
	end
	boundsMin, boundsMax = minV, maxV
end

function Ballistics.WalkerBounds(scale: number): (Vector3, Vector3)
	return boundsMin * scale, boundsMax * scale
end

-- Hip height in model space (legs hang below it).
function Ballistics.HipHeight(scale: number): number
	return Manifest.Segments.LeftThigh.Pivot.Y * scale
end

-- Component that splash damage at `localPoint` (walker model space, origin on the
-- ground under the hips, +X pilot's right) affects, or nil when outside `radius` of
-- the walker's bounds. Below the hips the nearer leg takes it, above it the main body.
function Ballistics.SplashComponent(localPoint: Vector3, scale: number, radius: number): string?
	local minV, maxV = Ballistics.WalkerBounds(scale)
	if Ballistics.DistanceToBox(localPoint, minV, maxV) > radius then
		return nil
	end
	if localPoint.Y < Ballistics.HipHeight(scale) then
		return if localPoint.X < 0 then "LeftLeg" else "RightLeg"
	end
	return "Body"
end

return Ballistics
