--!strict
-- Pure maths for the piloted walker's local drive (PilotController). No
-- Instances, no services: every function takes plain values so the unit tests
-- (tests/client_core.spec.luau) exercise exactly what runs in game.
--
-- Sign conventions (walker model space: -Z forward, +X right, +Y up):
--   throttle > 0 drives forward, turn > 0 turns to the pilot's RIGHT,
--   yaw is a rotation about +Y (so turning right DEcreases yaw).

local DriveMath = {}

-- Rescales a stick axis so the dead zone maps to 0 and the remainder to 0..1.
function DriveMath.Deadzone(value: number, deadzone: number): number
	local magnitude = math.abs(value)
	if magnitude <= deadzone then
		return 0
	end
	return math.sign(value) * math.min(1, (magnitude - deadzone) / math.max(1 - deadzone, 1e-6))
end

-- Desired signed speed (studs/s) along the hull's forward axis.
function DriveMath.TargetSpeed(throttle: number, speedLimit: number, reverseMultiplier: number): number
	local t = math.clamp(throttle, -1, 1)
	local limit = math.max(speedLimit, 0)
	if t >= 0 then
		return t * limit
	end
	return t * limit * reverseMultiplier
end

-- Moves a signed speed towards `target`. Gaining speed in the current direction
-- uses `accel`; slowing down (or braking through zero to reverse) uses `decel`.
-- Never overshoots the target.
function DriveMath.ApproachSpeed(current: number, target: number, accel: number, decel: number, dt: number): number
	if dt <= 0 then
		return current
	end
	-- Opposite directions: brake to zero first, then spend the remaining time accelerating.
	if current ~= 0 and target ~= 0 and math.sign(current) ~= math.sign(target) then
		local stopTime = math.abs(current) / math.max(decel, 1e-6)
		if stopTime >= dt then
			return current - math.sign(current) * decel * dt
		end
		dt -= stopTime
		current = 0
	end
	local diff = target - current
	if diff == 0 then
		return target
	end
	local gaining = math.abs(target) > math.abs(current)
	local step = (if gaining then accel else decel) * dt
	if math.abs(diff) <= step then
		return target
	end
	return current + math.sign(diff) * step
end

-- Root-centre height the hover holds: standing height minus the crouch drop
-- (blended 0..1) minus an extra squat (studs, the jump preparation).
function DriveMath.TargetHeight(groundY: number, standHeight: number, crouchDrop: number, crouchBlend: number, squat: number): number
	return groundY + standHeight - crouchDrop * math.clamp(crouchBlend, 0, 1) - math.max(squat, 0)
end

-- Vertical velocity command for the hover: proportional to the height error,
-- clamped to the climb / drop speed limits.
function DriveMath.HoverVelocity(targetY: number, currentY: number, stiffness: number, maxDrop: number, maxClimb: number): number
	return math.clamp((targetY - currentY) * stiffness, -maxDrop, maxClimb)
end

-- Height above the hover target at which a falling walker must re-engage the
-- hover so that `decel` (studs/s^2 above gravity) can absorb `verticalSpeed`.
function DriveMath.LandingLookahead(verticalSpeed: number, decel: number, margin: number): number
	if verticalSpeed >= 0 then
		return margin
	end
	return verticalSpeed * verticalSpeed / (2 * math.max(decel, 1e-6)) + margin
end

-- Averages a list of ground samples (heights and normals). Returns nil when
-- no sample hit anything.
function DriveMath.AverageGround(heights: { number }, normals: { Vector3 }): (number?, Vector3)
	local count = #heights
	if count == 0 then
		return nil, Vector3.yAxis
	end
	local sumY = 0
	local sumNormal = Vector3.zero
	for i = 1, count do
		sumY += heights[i]
		sumNormal += normals[i] or Vector3.yAxis
	end
	local normal = if sumNormal.Magnitude > 1e-6 then sumNormal.Unit else Vector3.yAxis
	return sumY / count, normal
end

-- Slope angle of a surface normal, degrees.
function DriveMath.SlopeAngle(normal: Vector3): number
	if normal.Magnitude < 1e-6 then
		return 0
	end
	return math.deg(math.acos(math.clamp(normal.Unit.Y, -1, 1)))
end

-- True if ground sampled ahead of the walker must stop motion into it:
-- a ledge taller than `maxStepUp` above the current ground, or an uphill slope
-- steeper than `maxSlopeDeg` (moving downhill over a steep face is allowed; the
-- hover simply descends). `moveDir` is the horizontal direction of travel.
-- No ground ahead (a drop) never blocks: the walker may step off ledges.
function DriveMath.StepBlocked(
	groundY: number,
	aheadY: number?,
	aheadNormal: Vector3?,
	moveDir: Vector3,
	maxStepUp: number,
	maxSlopeDeg: number
): boolean
	if aheadY == nil then
		return false
	end
	if aheadY - groundY > maxStepUp then
		return true
	end
	if aheadNormal and DriveMath.SlopeAngle(aheadNormal) > maxSlopeDeg then
		local flat = Vector3.new(aheadNormal.X, 0, aheadNormal.Z)
		-- Facing uphill when the surface normal leans back towards us.
		if flat.Magnitude > 1e-6 and flat:Dot(moveDir) < 0 then
			return true
		end
	end
	return false
end

-- Classifies a surface hit by the leg-volume shapecast ahead of the walker.
--   faceNormal : normal of the surface the cast hit
--   hitY       : height of the hit point
--   baseY      : ground height just before the face (nil if not found)
--   topY       : walkable top surface just past the face (nil if none found
--                within reach above the base)
-- Returns true when the surface must stop motion into it:
--   * walkable surfaces (slope <= maxSlopeDeg) never block,
--   * steep slopes (faces that are not near-vertical) block,
--   * near-vertical faces block unless they are a step no taller than
--     maxStepUp with a walkable top (stairs, kerbs, low ledges).
function DriveMath.FaceBlocks(
	faceNormal: Vector3,
	hitY: number,
	baseY: number?,
	topY: number?,
	maxStepUp: number,
	maxSlopeDeg: number
): boolean
	if DriveMath.SlopeAngle(faceNormal) <= maxSlopeDeg then
		return false
	end
	-- Faces steeper than the slope limit but far from vertical are slopes, not steps.
	if faceNormal.Unit.Y > 0.25 then
		return true
	end
	if baseY == nil or topY == nil then
		return true
	end
	-- A ray that started inside a tall obstacle can only find ground below the
	-- face: a real step top is never below the point where the face was hit.
	if topY < hitY - 0.05 then
		return true
	end
	return topY - baseY > maxStepUp
end

-- Wraps an angle to (-pi, pi].
function DriveMath.WrapAngle(angle: number): number
	local a = (angle + math.pi) % (2 * math.pi) - math.pi
	if a <= -math.pi then
		a += 2 * math.pi
	end
	return a
end

-- Yaw of a direction about +Y with -Z as yaw 0 (Roblox LookVector convention).
function DriveMath.YawOf(direction: Vector3): number
	return math.atan2(-direction.X, -direction.Z)
end

-- Keeps a commanded yaw within `maxLead` radians of the actual yaw so the
-- target cannot wind up while the walker is physically blocked from turning.
function DriveMath.ClampLead(targetYaw: number, actualYaw: number, maxLead: number): number
	local delta = DriveMath.WrapAngle(targetYaw - actualYaw)
	return actualYaw + math.clamp(delta, -maxLead, maxLead)
end

-- New commanded yaw after turning for `dt` seconds. `turn` > 0 turns right.
function DriveMath.StepYaw(yaw: number, turn: number, turnRateDeg: number, dt: number): number
	return yaw - math.clamp(turn, -1, 1) * math.rad(turnRateDeg) * dt
end

-- Gradual parameter blend (smoothstep over a fixed duration). Used for the
-- gait/speed cap when the movement mode changes and for the crouch height.
export type Blend = { From: number, To: number, Value: number, T: number, Duration: number }

function DriveMath.NewBlend(value: number): Blend
	return { From = value, To = value, Value = value, T = 1, Duration = 0 }
end

-- Starts blending from the current value towards `target` over `duration` s.
-- Re-targeting mid-blend starts from wherever the blend currently is, so the
-- value never jumps.
function DriveMath.SetBlendTarget(blend: Blend, target: number, duration: number)
	if target == blend.To then
		return
	end
	blend.From = blend.Value
	blend.To = target
	blend.T = 0
	blend.Duration = math.max(duration, 0)
	if blend.Duration == 0 then
		blend.T = 1
		blend.Value = target
	end
end

function DriveMath.StepBlend(blend: Blend, dt: number): number
	if blend.T < 1 then
		blend.T = math.min(1, blend.T + dt / math.max(blend.Duration, 1e-6))
		local e = blend.T * blend.T * (3 - 2 * blend.T)
		blend.Value = blend.From + (blend.To - blend.From) * e
	else
		blend.Value = blend.To
	end
	return blend.Value
end

-- Moves a horizontal velocity towards `target` by at most `accel * dt`.
function DriveMath.ApproachVector(current: Vector3, target: Vector3, accel: number, dt: number): Vector3
	local diff = target - current
	local step = accel * dt
	if diff.Magnitude <= step then
		return target
	end
	return current + diff.Unit * step
end

return DriveMath
