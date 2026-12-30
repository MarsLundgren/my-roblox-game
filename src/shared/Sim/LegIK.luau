--!strict
-- Inverse kinematics for the walker's digitigrade leg:
--   hip -> knee (thigh) -> hock (calf) -> ankle (shin) -> foot
-- Three bones in a plane are under-determined, so the shin keeps its rest
-- direction (leaned by how far the foot is ahead of / behind its rest spot)
-- and the hip-knee-hock pair is solved as a classic two-bone chain with the
-- knee bending up and backwards like the source model.
--
-- Everything here works in HULL space: the frame of the walker's model origin
-- (on the ground under the hips at rest), -Z forward, +X right, +Y up.
-- Pure functions; the client animator converts the results into Motor6D
-- transforms and the unit tests check them against the rig geometry.

local Manifest = require(script.Parent.Parent.Rig.RigManifest)
local Config = require(script.Parent.Parent.Config)

local LegIK = {}

export type Side = "Left" | "Right"

export type LegRig = {
	Side: Side,
	Hip: Vector3,
	Knee: Vector3,
	Hock: Vector3,
	Ankle: Vector3,
	Sole: Vector3,
	Thigh: number,
	Calf: number,
	Shin: number,
	AnkleHeight: number,
	ShinRestDir: Vector3,
	ThighRestDir: Vector3,
	CalfRestDir: Vector3,
	KneePole: Vector3, -- unit vector in the leg plane: the side the knee bends towards
}

export type Solution = {
	Hip: Vector3,
	Knee: Vector3,
	Hock: Vector3,
	Ankle: Vector3,
	ThighAngle: number, -- rotation about hull X relative to rest (radians)
	CalfAngle: number,
	ShinAngle: number,
	Roll: number, -- hip roll about hull Z (radians)
	Reached: boolean, -- false when the target was out of reach and was clamped
}

local X_AXIS = Vector3.new(1, 0, 0)

local function signedAngleAboutX(from: Vector3, to: Vector3): number
	-- CFrame.Angles(theta, 0, 0) maps (y, z) -> (y cos - z sin, y sin + z cos), which
	-- adds theta to the polar angle atan2(z, y). So theta is the difference of
	-- those polar angles, wrapped to (-pi, pi].
	local delta = math.atan2(to.Z, to.Y) - math.atan2(from.Z, from.Y)
	return (delta + math.pi) % (2 * math.pi) - math.pi
end
LegIK.SignedAngleAboutX = signedAngleAboutX

function LegIK.BuildRig(side: Side, scale: number?): LegRig
	local s = scale or 1
	local seg = Manifest.Segments
	local hip = seg[side .. "Thigh"].Pivot * s
	local knee = seg[side .. "Calf"].Pivot * s
	local hock = seg[side .. "Shin"].Pivot * s
	local ankle = seg[side .. "Foot"].Pivot * s
	local anchors = Manifest.Anchors :: { [string]: Vector3 }
	local sole = anchors[side .. "Sole"] * s

	local hipToHock = hock - hip
	local u = hipToHock.Unit
	local kRel = knee - hip
	local perp = kRel - u * kRel:Dot(u)
	return {
		Side = side,
		Hip = hip,
		Knee = knee,
		Hock = hock,
		Ankle = ankle,
		Sole = sole,
		Thigh = (knee - hip).Magnitude,
		Calf = (hock - knee).Magnitude,
		Shin = (ankle - hock).Magnitude,
		AnkleHeight = ankle.Y - sole.Y,
		ShinRestDir = (ankle - hock).Unit,
		ThighRestDir = (knee - hip).Unit,
		CalfRestDir = (hock - knee).Unit,
		KneePole = perp.Unit,
	}
end

-- Rotates v about +X by theta.
local function rotX(v: Vector3, theta: number): Vector3
	local c, s = math.cos(theta), math.sin(theta)
	return Vector3.new(v.X, v.Y * c - v.Z * s, v.Y * s + v.Z * c)
end
LegIK.RotX = rotX

-- Solves the leg for an ankle target in hull space.
-- `hipOffset` lets the body animation move the hip (crouch, bob) without
-- rebuilding the rig: the hip used is rig.Hip + hipOffset.
function LegIK.Solve(rig: LegRig, ankleTarget: Vector3, hipOffset: Vector3?): Solution
	local hip = rig.Hip + (hipOffset or Vector3.zero)
	local restAnkleRel = rig.Ankle - rig.Hip

	-- Hip roll: lean the leg plane towards a laterally displaced foot.
	local lateral = (ankleTarget.X - hip.X) - restAnkleRel.X
	local drop = math.max(hip.Y - ankleTarget.Y, 0.5)
	local roll = math.clamp(math.atan2(lateral, drop), -math.rad(14), math.rad(14))
	local cr, sr = math.cos(-roll), math.sin(-roll)
	-- Work in the rolled leg plane: unroll the target about the hip (Z axis).
	local rel = ankleTarget - hip
	local relUnrolled = Vector3.new(rel.X * cr - rel.Y * sr, rel.X * sr + rel.Y * cr, rel.Z)
	-- Project to the sagittal plane of this leg.
	local planar = Vector3.new(restAnkleRel.X, relUnrolled.Y, relUnrolled.Z)

	-- Shin lean: proportional to how far the foot is ahead/behind its rest spot.
	local forwardOffset = planar.Z - restAnkleRel.Z
	local lean = math.clamp(-forwardOffset * Config.Animation.ShinAdaptFactor * 0.25, -math.rad(28), math.rad(28))
	local shinDir = rotX(rig.ShinRestDir, lean)
	local hockRel = planar - shinDir * rig.Shin

	-- Two-bone solve hip -> knee -> hock in the YZ plane.
	local hockYZ = Vector3.new(0, hockRel.Y, hockRel.Z)
	local dist = hockYZ.Magnitude
	local minReach = math.abs(rig.Thigh - rig.Calf) + 0.05
	local maxReach = rig.Thigh + rig.Calf - 0.02
	local reached = true
	if dist > maxReach or dist < minReach then
		reached = false
		local clamped = math.clamp(dist, minReach, maxReach)
		hockYZ = if dist > 1e-6 then hockYZ.Unit * clamped else Vector3.new(0, -clamped, 0)
		dist = clamped
	end
	local u = hockYZ.Unit
	local cosA = math.clamp((rig.Thigh ^ 2 + dist ^ 2 - rig.Calf ^ 2) / (2 * rig.Thigh * dist), -1, 1)
	local a = math.acos(cosA)
	local pole = Vector3.new(0, rig.KneePole.Y, rig.KneePole.Z)
	local w = pole - u * pole:Dot(u)
	if w.Magnitude < 1e-5 then
		w = Vector3.new(0, u.Z, -u.Y)
	end
	w = w.Unit
	local kneeYZ = u * (rig.Thigh * math.cos(a)) + w * (rig.Thigh * math.sin(a))

	local thighDir = kneeYZ.Unit
	local calfDir = (hockYZ - kneeYZ).Unit
	local thighAngle = signedAngleAboutX(Vector3.new(0, rig.ThighRestDir.Y, rig.ThighRestDir.Z), thighDir)
	local calfAngle = signedAngleAboutX(Vector3.new(0, rig.CalfRestDir.Y, rig.CalfRestDir.Z), calfDir)
	local shinAngle = signedAngleAboutX(Vector3.new(0, rig.ShinRestDir.Y, rig.ShinRestDir.Z), Vector3.new(0, shinDir.Y, shinDir.Z))

	-- Joint limits (relative bends) keep the knee from inverting.
	local maxFlex = math.rad(Config.Animation.MaxHipFlex)
	thighAngle = math.clamp(thighAngle, -maxFlex, maxFlex)
	local maxKnee = math.rad(Config.Animation.MaxKneeBend)
	calfAngle = thighAngle + math.clamp(calfAngle - thighAngle, -maxKnee, maxKnee)

	-- Rebuild joint positions from the (possibly limited) angles so the result is consistent.
	local kneeRel = rotX(rig.ThighRestDir, thighAngle) * rig.Thigh
	local hockRel2 = kneeRel + rotX(rig.CalfRestDir, calfAngle) * rig.Calf
	local ankleRel = hockRel2 + rotX(rig.ShinRestDir, shinAngle) * rig.Shin
	local function roll3(v: Vector3): Vector3
		local c, s = math.cos(roll), math.sin(roll)
		return Vector3.new(v.X * c - v.Y * s, v.X * s + v.Y * c, v.Z)
	end
	return {
		Hip = hip,
		Knee = hip + roll3(kneeRel),
		Hock = hip + roll3(hockRel2),
		Ankle = hip + roll3(ankleRel),
		ThighAngle = thighAngle,
		CalfAngle = calfAngle,
		ShinAngle = shinAngle,
		Roll = roll,
		Reached = reached and math.abs((hip + roll3(ankleRel) - ankleTarget).Magnitude) < 0.35,
	}
end

-- Solves both legs for their ankle targets with a shared hip offset. When a
-- foot is out of reach (rear foot on an uphill, a deep step down) the hull is
-- lowered just enough - up to maxExtraDrop studs - for both legs to reach, so
-- feet stay planted instead of floating. Returns the solutions and the extra
-- drop used (callers may smooth the visible body height but must use at least
-- this drop for the legs to reach).
function LegIK.SolveLegs(
	rigs: { [Side]: LegRig },
	targets: { [Side]: Vector3 },
	hipOffset: Vector3?,
	maxExtraDrop: number?
): ({ [Side]: Solution }, number)
	local base = hipOffset or Vector3.zero
	local limit = maxExtraDrop or 2.5
	local drop = 0
	local solutions: { [Side]: Solution } = {}
	for _ = 1, 5 do
		local worst = 0
		for side, rig in rigs do
			local target = targets[side]
			local sol = LegIK.Solve(rig, target, base - Vector3.new(0, drop, 0))
			solutions[side] = sol
			worst = math.max(worst, (sol.Ankle - target).Magnitude)
		end
		if worst < 0.02 or drop >= limit then
			break
		end
		drop = math.min(limit, drop + worst * 0.9)
	end
	return solutions, drop
end

-- Converts a solution into Motor6D Transform values (rotations only; the
-- joints are hinges at their pivots). Foot orientation is given in hull space.
export type Transforms = { Hip: CFrame, Knee: CFrame, Hock: CFrame, Ankle: CFrame }

function LegIK.Transforms(sol: Solution, footRotation: CFrame): Transforms
	local hipRot = CFrame.Angles(0, 0, sol.Roll) * CFrame.Angles(sol.ThighAngle, 0, 0)
	local calfWorld = CFrame.Angles(0, 0, sol.Roll) * CFrame.Angles(sol.CalfAngle, 0, 0)
	local shinWorld = CFrame.Angles(0, 0, sol.Roll) * CFrame.Angles(sol.ShinAngle, 0, 0)
	return {
		Hip = hipRot,
		Knee = hipRot:Inverse() * calfWorld,
		Hock = calfWorld:Inverse() * shinWorld,
		Ankle = shinWorld:Inverse() * footRotation,
	}
end

-- Foot orientation in hull space aligning the sole with a ground normal
-- (given in hull space), limited and blended by Config.Animation.FootSlopeAlign.
function LegIK.FootRotation(normal: Vector3, extraPitch: number?): CFrame
	local n = if normal.Magnitude > 1e-4 then normal.Unit else Vector3.yAxis
	local up = Vector3.yAxis:Lerp(n, Config.Animation.FootSlopeAlign).Unit
	local axis = Vector3.yAxis:Cross(up)
	local angle = math.acos(math.clamp(Vector3.yAxis:Dot(up), -1, 1))
	angle = math.min(angle, math.rad(35))
	local rot = if axis.Magnitude > 1e-5 then CFrame.fromAxisAngle(axis.Unit, angle) else CFrame.identity
	if extraPitch and extraPitch ~= 0 then
		rot = rot * CFrame.fromAxisAngle(X_AXIS, extraPitch)
	end
	return rot
end

return LegIK
