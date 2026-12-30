--!strict
-- Pure camera maths for CameraController: orbit placement, look limits,
-- smoothing rates, collision pull-in, shake noise and FOV. No Instances.
--
-- Angle conventions: yaw rotates about +Y (positive = look LEFT), pitch about
-- +X (positive = look UP). Orbit / cockpit angles are relative to the hull.

local CameraMath = {}

-- Applies a mouse / stick delta (pixels or scaled units) to yaw/pitch.
-- Moving the mouse right turns the view right (yaw decreases); moving it down
-- looks down (pitch decreases).
function CameraMath.ApplyLookDelta(yaw: number, pitch: number, delta: Vector2, radiansPerUnit: number): (number, number)
	return yaw - delta.X * radiansPerUnit, pitch - delta.Y * radiansPerUnit
end

function CameraMath.ClampPitch(pitch: number, minDeg: number, maxDeg: number): number
	return math.clamp(pitch, math.rad(minDeg), math.rad(maxDeg))
end

-- Cockpit look limits: symmetric yaw and pitch around the hull's forward axis.
function CameraMath.ClampCockpit(yaw: number, pitch: number, yawLimitDeg: number, pitchLimitDeg: number): (number, number)
	local yl = math.rad(yawLimitDeg)
	local pl = math.rad(pitchLimitDeg)
	return math.clamp(yaw, -yl, yl), math.clamp(pitch, -pl, pl)
end

function CameraMath.WrapAngle(angle: number): number
	local a = (angle + math.pi) % (2 * math.pi) - math.pi
	if a <= -math.pi then
		a += 2 * math.pi
	end
	return a
end

-- Rotation of a view that yaws `yaw` about world +Y then pitches `pitch`.
function CameraMath.ViewRotation(yaw: number, pitch: number): CFrame
	return CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)
end

-- Camera frame orbiting `pivot` at `distance`, looking at the pivot.
function CameraMath.OrbitCFrame(pivot: Vector3, rotation: CFrame, distance: number): CFrame
	return CFrame.new(pivot) * rotation.Rotation * CFrame.new(0, 0, distance)
end

-- Follow rate (1/s) for the camera smoothing setting (0 = rigid, 0.95 = very soft).
-- Returns math.huge for no smoothing.
function CameraMath.FollowRate(smoothing: number): number
	if smoothing <= 0.001 then
		return math.huge
	end
	local s = math.clamp(smoothing, 0, 0.99)
	return 3 + (1 - s) * (1 - s) * 37
end

-- Frame-rate independent interpolation factor for a follow rate.
function CameraMath.Alpha(rate: number, dt: number): number
	if rate == math.huge then
		return 1
	end
	return 1 - math.exp(-rate * math.max(dt, 0))
end

-- Distance the camera may sit from the pivot given an obstruction at
-- `hitDistance` (nil when clear). Keeps `padding` off the surface and never
-- closer than `minDistance`.
function CameraMath.CollisionDistance(desired: number, hitDistance: number?, padding: number, minDistance: number): number
	if hitDistance == nil then
		return desired
	end
	return math.clamp(hitDistance - padding, minDistance, desired)
end

-- Pull in instantly when obstructed (never show the inside of a wall), ease
-- back out at `outRate` (1/s) when the obstruction clears.
function CameraMath.ApproachDistance(current: number, target: number, outRate: number, dt: number): number
	if target <= current then
		return target
	end
	return target + (current - target) * math.exp(-outRate * dt)
end

-- Trauma-style shake: `trauma` (0..1) decays linearly.
function CameraMath.DecayTrauma(trauma: number, decayPerSecond: number, dt: number): number
	return math.max(0, trauma - decayPerSecond * dt)
end

function CameraMath.AddTrauma(trauma: number, amount: number, scale: number): number
	return math.clamp(trauma + math.max(amount, 0) * math.max(scale, 0), 0, 1)
end

-- Smooth deterministic noise in [-1, 1] (sum of incommensurate sines).
function CameraMath.Noise(t: number, seed: number): number
	return math.sin(t * 23.1 + seed * 1.7) * 0.5 + math.sin(t * 41.7 + seed * 3.1) * 0.3 + math.sin(t * 67.3 + seed * 5.3) * 0.2
end

-- Shake rotation (pitch, yaw, roll radians) for a trauma level at time `t`.
function CameraMath.ShakeAngles(trauma: number, t: number, maxAngleDeg: number): (number, number, number)
	local k = math.clamp(trauma, 0, 1) * math.rad(maxAngleDeg)
	return k * CameraMath.Noise(t, 1), k * CameraMath.Noise(t, 2), k * 0.5 * CameraMath.Noise(t, 3)
end

-- Field of view: base plus a boost in Fast mode scaled by how fast the walker moves.
function CameraMath.FovTarget(baseFov: number, boost: number, fastMode: boolean, speedFraction: number): number
	if not fastMode then
		return baseFov
	end
	return baseFov + boost * math.clamp(speedFraction, 0, 1)
end

-- Smoothstep easing for camera transitions.
function CameraMath.Ease(t: number): number
	local x = math.clamp(t, 0, 1)
	return x * x * (3 - 2 * x)
end

return CameraMath
