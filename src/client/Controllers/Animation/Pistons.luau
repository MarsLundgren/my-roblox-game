--!strict
-- Hydraulic piston look-at. Each leg has an upper cylinder pivoting on the hull
-- (PistonTop anchor) and a lower rod pivoting on the thigh (PistonBottom
-- anchor). When the thigh rotates, both parts turn so they stay on the line
-- between the two anchors and telescope into each other. Pure; hull space.

local Frames = require(script.Parent.Frames)

local Pistons = {}

-- Current position (hull space) of the thigh-mounted bottom anchor after the
-- thigh rotates by `hipRotation` about the hip pivot.
function Pistons.BottomPosition(bottomRest: Vector3, hip: Vector3, hipRotation: CFrame): Vector3
	return hip + hipRotation:VectorToWorldSpace(bottomRest - hip)
end

-- Returns the Motor6D transforms (upper on the hull, lower on the thigh).
--   top         PistonTop anchor (hull space, fixed to the hull)
--   bottomRest  PistonBottom anchor at rest (hull space)
--   hip         thigh pivot (hull space)
--   hipRotation the thigh motor's Transform (rotation about the hip pivot)
function Pistons.Solve(top: Vector3, bottomRest: Vector3, hip: Vector3, hipRotation: CFrame): (CFrame, CFrame)
	local bottomNow = Pistons.BottomPosition(bottomRest, hip, hipRotation)
	local align = Frames.RotationBetween(bottomRest - top, bottomNow - top)
	-- The upper part's parent is the hull, so its transform is the alignment
	-- itself. The lower part's parent is the thigh (already rotated by
	-- hipRotation), so its transform removes that rotation first; both parts
	-- then share one orientation in hull space.
	return align, hipRotation:Inverse() * align
end

-- Distance between the anchors (for tests / diagnostics: the telescoping length).
function Pistons.Length(top: Vector3, bottomRest: Vector3, hip: Vector3, hipRotation: CFrame): number
	return (Pistons.BottomPosition(bottomRest, hip, hipRotation) - top).Magnitude
end

return Pistons
