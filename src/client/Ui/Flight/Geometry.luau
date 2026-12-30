--!strict
-- Pure geometry for the flight interfaces: compass headings, radar mapping,
-- scope angles, off-screen arrows and resolution fitting. Datatypes only, no
-- instances (unit tested in tests/ui.spec.luau).
--
-- Compass convention: heading 0 = world -Z ("north"), 90 = +X ("east"),
-- increasing clockwise when seen from above.

local Geometry = {}

local TAU = math.pi * 2

-- Wraps degrees into [-180, 180).
function Geometry.WrapDegrees(degrees: number): number
	return (degrees + 180) % 360 - 180
end

-- Compass heading (degrees, [0, 360)) of a direction; only X/Z are used.
function Geometry.HeadingFromLook(look: Vector3): number
	if math.abs(look.X) < 1e-9 and math.abs(look.Z) < 1e-9 then
		return 0
	end
	return math.deg(math.atan2(look.X, -look.Z)) % 360
end

-- Heading of the horizontal velocity, or nil when slower than minSpeed.
function Geometry.TravelHeading(velocity: Vector3, minSpeed: number): number?
	local flat = Vector3.new(velocity.X, 0, velocity.Z)
	if flat.Magnitude < minSpeed then
		return nil
	end
	return Geometry.HeadingFromLook(flat)
end

-- Maps a world offset (target - self) onto a heading-up radar.
-- Returns the point in [-1, 1] radar units (x right, y DOWN as in GUI space)
-- clamped to the rim, and whether the contact is inside `range`.
function Geometry.RadarPoint(offset: Vector3, headingDegrees: number, range: number): (Vector2, boolean)
	local h = math.rad(headingDegrees)
	-- Forward and right unit vectors in the XZ plane for this heading.
	local fx, fz = math.sin(h), -math.cos(h)
	local rx, rz = math.cos(h), math.sin(h)
	local forward = offset.X * fx + offset.Z * fz
	local right = offset.X * rx + offset.Z * rz
	local r = math.max(range, 1e-6)
	local p = Vector2.new(right / r, -forward / r)
	local inside = p.Magnitude <= 1
	if not inside then
		p = p.Unit
	end
	return p, inside
end

-- Yaw (degrees, positive = pilot's right), pitch (degrees, positive = up) and
-- horizontal distance of `point` seen from a yaw-only hull frame.
function Geometry.RelativeAngles(frame: CFrame, point: Vector3): (number, number, number)
	local p = frame:PointToObjectSpace(point)
	local horizontal = math.sqrt(p.X * p.X + p.Z * p.Z)
	local yaw = math.deg(math.atan2(p.X, -p.Z))
	local pitch = math.deg(math.atan2(p.Y, horizontal))
	return yaw, pitch, horizontal
end

-- Position on a scope that spans +-halfYaw horizontally and +-halfPitch
-- vertically. Returns scale coordinates (0..1, y down) clamped to the scope
-- and whether the angles were inside it.
function Geometry.ScopePoint(yawDegrees: number, pitchDegrees: number, halfYaw: number, halfPitch: number): (Vector2, boolean)
	local x = yawDegrees / math.max(halfYaw, 1e-6)
	local y = -pitchDegrees / math.max(halfPitch, 1e-6)
	local inside = math.abs(x) <= 1 and math.abs(y) <= 1
	return Vector2.new(0.5 + 0.5 * math.clamp(x, -1, 1), 0.5 + 0.5 * math.clamp(y, -1, 1)), inside
end

-- Offset of a compass mark on a heading tape spanning +-halfSpan degrees:
-- -1 (left edge) .. 1 (right edge), nil when the mark is off the tape.
function Geometry.TapeOffset(markDegrees: number, headingDegrees: number, halfSpan: number): number?
	local delta = Geometry.WrapDegrees(markDegrees - headingDegrees)
	if math.abs(delta) > halfSpan then
		return nil
	end
	return delta / halfSpan
end

-- Point where a ray from the viewport centre in direction `dir` (GUI space,
-- y down) meets the viewport rectangle inset by `margin` pixels.
function Geometry.EdgePoint(dir: Vector2, viewport: Vector2, margin: number): Vector2
	local centre = viewport / 2
	local hx = math.max(viewport.X / 2 - margin, 1)
	local hy = math.max(viewport.Y / 2 - margin, 1)
	local d = dir
	if d.Magnitude < 1e-9 then
		d = Vector2.new(0, 1)
	end
	local tx = if math.abs(d.X) > 1e-9 then hx / math.abs(d.X) else math.huge
	local ty = if math.abs(d.Y) > 1e-9 then hy / math.abs(d.Y) else math.huge
	return centre + d * math.min(tx, ty)
end

-- Rotation (degrees, GuiObject.Rotation) of an arrow drawn pointing UP so it
-- points along `dir` (GUI space).
function Geometry.ArrowRotation(dir: Vector2): number
	return math.deg(math.atan2(dir.Y, dir.X)) + 90
end

-- Projected radius in pixels of a sphere of `worldRadius` at camera depth
-- `depth` for a vertical field of view `fovDegrees`.
function Geometry.ScreenRadius(worldRadius: number, depth: number, fovDegrees: number, viewportHeight: number): number
	if depth <= 1e-3 then
		return viewportHeight
	end
	local halfTan = math.tan(math.rad(fovDegrees) / 2)
	return worldRadius / (depth * halfTan) * (viewportHeight / 2)
end

-- Base design resolution of the HUD (1366 x 768). Panels are multiplied by
-- this factor so they keep their proportions on any screen.
Geometry.DesignSize = Vector2.new(1366, 768)
Geometry.MinFit = 0.55
Geometry.MaxFit = 1.25

function Geometry.FitScale(viewport: Vector2): number
	if viewport.X <= 0 or viewport.Y <= 0 then
		return 1
	end
	local s = math.min(viewport.X / Geometry.DesignSize.X, viewport.Y / Geometry.DesignSize.Y)
	return math.clamp(s, Geometry.MinFit, Geometry.MaxFit)
end

-- Width/height (studs) of a part face as seen by a SurfaceGui on it.
function Geometry.FaceSize(size: Vector3, face: Enum.NormalId): Vector2
	if face == Enum.NormalId.Left or face == Enum.NormalId.Right then
		return Vector2.new(size.Z, size.Y)
	elseif face == Enum.NormalId.Top or face == Enum.NormalId.Bottom then
		return Vector2.new(size.X, size.Z)
	end
	return Vector2.new(size.X, size.Y)
end

-- Unit point on a circle for segment `index` of `count`, starting at the top
-- and running clockwise (GUI space, y down).
function Geometry.RingPoint(index: number, count: number): Vector2
	local a = (index - 0.5) / count * TAU
	return Vector2.new(math.sin(a), -math.cos(a))
end

return Geometry
