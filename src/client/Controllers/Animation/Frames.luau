--!strict
-- Coordinate helpers for the walker animator. Pure functions (no Instances).
--
-- Spaces used by the animator (see docs/ARCHITECTURE.md, section 3):
--   * world space.
--   * model origin: the walker's model frame - origin on the ground under the
--     hips at rest, -Z forward, +X pilot's right, +Y up. Every manifest pivot
--     and anchor is expressed in it.
--   * hull space ("model-rest space of the transformed hull"): the model frame
--     carried along by the animated hull. Legs, gun and pistons are children of
--     the hull, so their rest geometry (and LegIK) lives in this space.
--
-- The hull segment hangs off the physics root through the "Hull" Motor6D:
--     HullWorld = Root.CFrame * RestC0.Hull * Transform        (C1 = identity)
-- and at rest HullWorld = origin * CFrame.new(hullPivot), therefore
--     origin    = Root.CFrame * RestC0.Hull * CFrame.new(-hullPivot)
-- which equals Root.CFrame * CFrame.new(-Config.Rig.RootOffset) for the rig the
-- builder produces, but stays correct for any scale or root offset.
-- The hull frame for an animated hull transform T is
--     hullFrame = origin * CFrame.new(hullPivot) * T * CFrame.new(-hullPivot)
-- and a world point p is expressed in it as hullFrame:Inverse() * p.

local Frames = {}

-- The model origin frame from the root CFrame and the hull motor's rest C0.
function Frames.ModelOrigin(rootCFrame: CFrame, hullRestC0: CFrame, hullPivot: Vector3): CFrame
	return rootCFrame * hullRestC0 * CFrame.new(-hullPivot)
end

-- Yaw-only frame at cf's position, facing cf's horizontal heading. Uses the
-- same Y-X-Z decomposition as the gait planner so both agree on the heading.
function Frames.YawOnly(cf: CFrame): CFrame
	local _, yaw, _ = cf:ToEulerAnglesYXZ()
	return CFrame.new(cf.Position) * CFrame.Angles(0, yaw, 0)
end

-- Heading (radians about +Y) of a frame, same convention as YawOnly.
function Frames.Yaw(cf: CFrame): number
	local _, yaw, _ = cf:ToEulerAnglesYXZ()
	return yaw
end

-- The hull's model-rest frame (hull space) for a hull world CFrame.
function Frames.HullFrame(hullWorld: CFrame, hullPivot: Vector3): CFrame
	return hullWorld * CFrame.new(-hullPivot)
end

-- Hull frame from the model origin and a hull motor transform.
function Frames.HullFrameFromTransform(origin: CFrame, hullPivot: Vector3, transform: CFrame): CFrame
	return origin * CFrame.new(hullPivot) * transform * CFrame.new(-hullPivot)
end

-- The Motor6D.Transform that puts the hull at `hullWorld` given the current
-- root CFrame (Transform = (Root * C0)^-1 * HullWorld, since C1 is identity).
function Frames.HullTransform(rootCFrame: CFrame, hullRestC0: CFrame, hullWorld: CFrame): CFrame
	return (rootCFrame * hullRestC0):Inverse() * hullWorld
end

-- World point -> hull space for a hull transform (the formula from the
-- architecture contract: (origin * pivot * T * pivot^-1)^-1 * world).
function Frames.WorldToHull(origin: CFrame, hullPivot: Vector3, transform: CFrame, world: Vector3): Vector3
	return (Frames.HullFrameFromTransform(origin, hullPivot, transform):PointToObjectSpace(world))
end

-- Hull space -> world point.
function Frames.HullToWorld(origin: CFrame, hullPivot: Vector3, transform: CFrame, localPoint: Vector3): Vector3
	return (Frames.HullFrameFromTransform(origin, hullPivot, transform):PointToWorldSpace(localPoint))
end

-- Minimal rotation (CFrame without translation) that turns direction `a` onto
-- direction `b`. Both need not be unit length. Parallel and anti-parallel
-- inputs are handled (anti-parallel turns about any perpendicular axis).
function Frames.RotationBetween(a: Vector3, b: Vector3): CFrame
	if a.Magnitude < 1e-9 or b.Magnitude < 1e-9 then
		return CFrame.identity
	end
	local ua, ub = a.Unit, b.Unit
	local dot = math.clamp(ua:Dot(ub), -1, 1)
	if dot > 1 - 1e-9 then
		return CFrame.identity
	end
	local axis = ua:Cross(ub)
	if axis.Magnitude < 1e-7 then
		-- Opposite directions: any axis perpendicular to `a` works.
		local helper = if math.abs(ua.X) < 0.9 then Vector3.xAxis else Vector3.yAxis
		axis = ua:Cross(helper)
	end
	return CFrame.fromAxisAngle(axis.Unit, math.acos(dot))
end

-- A frame at `position` whose +Y axis points along `normal` (used to orient
-- particle bursts and ground marks). The heading around the normal is fixed
-- by `forward` when given (projected onto the plane), otherwise arbitrary.
function Frames.UpAlong(position: Vector3, normal: Vector3, forward: Vector3?): CFrame
	local up = if normal.Magnitude > 1e-6 then normal.Unit else Vector3.yAxis
	local f = forward or Vector3.new(0, 0, -1)
	local projected = f - up * f:Dot(up)
	if projected.Magnitude < 1e-4 then
		projected = (if math.abs(up.X) < 0.9 then Vector3.xAxis else Vector3.zAxis):Cross(up)
	end
	local back = -projected.Unit
	local right = up:Cross(back)
	return CFrame.fromMatrix(position, right, up, back)
end

return Frames
