--!strict
-- Pure gun-aim maths for WeaponController. No Instances.
--
-- Conventions (docs/ARCHITECTURE.md, "Conventions"):
--   yaw > 0 turns the gun to the pilot's LEFT (rotation about +Y),
--   pitch > 0 raises it (rotation about +X),
--   gun motor Transform = CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0),
--   the barrel points along -Z at rest.

local GunMath = {}

export type Limits = { Yaw: number, PitchUp: number, PitchDown: number } -- radians, all positive

function GunMath.Limits(yawLimitDeg: number, pitchUpDeg: number, pitchDownDeg: number): Limits
	return { Yaw = math.rad(yawLimitDeg), PitchUp = math.rad(pitchUpDeg), PitchDown = math.rad(pitchDownDeg) }
end

-- Gun yaw/pitch (radians) that point the barrel along `localDir` (hull space).
function GunMath.YawPitchFromDirection(localDir: Vector3): (number, number)
	local horizontal = math.sqrt(localDir.X * localDir.X + localDir.Z * localDir.Z)
	if horizontal < 1e-9 and math.abs(localDir.Y) < 1e-9 then
		return 0, 0
	end
	local yaw = if horizontal < 1e-9 then 0 else math.atan2(-localDir.X, -localDir.Z)
	local pitch = math.atan2(localDir.Y, horizontal)
	return yaw, pitch
end

-- Barrel direction (hull space, unit) for a gun yaw/pitch.
function GunMath.DirectionFromYawPitch(yaw: number, pitch: number): Vector3
	local cp = math.cos(pitch)
	return Vector3.new(-math.sin(yaw) * cp, math.sin(pitch), -math.cos(yaw) * cp)
end

-- The gun motor transform for a yaw/pitch (matches the animator).
function GunMath.Transform(yaw: number, pitch: number): CFrame
	return CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)
end

-- Clamps to the mechanical limits. Returns the clamped yaw, pitch and whether
-- either axis had to be limited.
function GunMath.Clamp(yaw: number, pitch: number, limits: Limits): (number, number, boolean)
	local cy = math.clamp(yaw, -limits.Yaw, limits.Yaw)
	local cp = math.clamp(pitch, -limits.PitchDown, limits.PitchUp)
	local limited = math.abs(cy - yaw) > 1e-4 or math.abs(cp - pitch) > 1e-4
	return cy, cp, limited
end

-- Moves `current` towards `target` by at most `maxStep`.
function GunMath.Slew(current: number, target: number, maxStep: number): number
	local diff = target - current
	if math.abs(diff) <= maxStep then
		return target
	end
	return current + math.sign(diff) * maxStep
end

-- Yaw-only hull frame at the model origin (ground under the hips) from the
-- physics root's CFrame. `rootOffset` is Config.Rig.RootOffset.
function GunMath.HullFrame(rootCFrame: CFrame, rootOffset: Vector3): CFrame
	local origin = rootCFrame:PointToWorldSpace(-rootOffset)
	local look = rootCFrame.LookVector
	local flat = Vector3.new(look.X, 0, look.Z)
	if flat.Magnitude < 1e-4 then
		-- Pointing straight up/down (should never happen with the upright
		-- constraint): fall back to the up vector's horizontal part.
		local up = rootCFrame.UpVector
		flat = Vector3.new(-up.X, 0, -up.Z)
		if flat.Magnitude < 1e-4 then
			flat = Vector3.new(0, 0, -1)
		end
	end
	local yaw = math.atan2(-flat.X, -flat.Z)
	return CFrame.new(origin) * CFrame.Angles(0, yaw, 0)
end

-- Desired (unclamped) yaw/pitch to aim from the gun pivot at `aimPoint`.
-- `pivotLocal` is the gun pivot in hull space.
function GunMath.Solve(hullFrame: CFrame, pivotLocal: Vector3, aimPoint: Vector3): (number, number)
	local pivotWorld = hullFrame:PointToWorldSpace(pivotLocal)
	local localDir = hullFrame:VectorToObjectSpace(aimPoint - pivotWorld)
	if localDir.Magnitude < 1e-3 then
		return 0, 0
	end
	return GunMath.YawPitchFromDirection(localDir)
end

-- World position of a point fixed to the gun (e.g. the muzzle) for a gun
-- yaw/pitch, from its rest position in hull space.
function GunMath.GunPointWorld(hullFrame: CFrame, pivotLocal: Vector3, pointLocal: Vector3, yaw: number, pitch: number): Vector3
	local rotated: Vector3 = GunMath.Transform(yaw, pitch):VectorToWorldSpace(pointLocal - pivotLocal)
	return (hullFrame:PointToWorldSpace(pivotLocal + rotated))
end

return GunMath
