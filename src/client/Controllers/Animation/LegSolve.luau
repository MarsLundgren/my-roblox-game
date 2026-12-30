--!strict
-- Solves both legs for one frame and decides how much extra the hull must be
-- lowered so planted feet stay on the ground (no floating feet when a foot is
-- on lower ground than the hips expect, e.g. the rear foot on an uphill or a
-- step down). Pure; hull space.
--
-- Reach compensation only reacts to OVER-EXTENSION of a planted foot: lowering
-- the hull cannot help a compressed leg (folded storage pose, collapse), so it
-- is never applied for those, and swinging feet never pull the body down.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LegIK = require(ReplicatedStorage.Walker.Sim.LegIK)

local LegSolve = {}

export type Side = "Left" | "Right"

LegSolve.Tolerance = 0.02

local SIDES: { Side } = { "Left", "Right" }

local function solveAll(rigs: { [Side]: LegIK.LegRig }, targets: { [Side]: Vector3 }, drop: number): { [Side]: LegIK.Solution }
	local out: { [Side]: LegIK.Solution } = {}
	local offset = Vector3.new(0, -drop, 0)
	for _, side in SIDES do
		out[side] = LegIK.Solve(rigs[side], targets[side], offset)
	end
	return out
end

-- True when the leg could not reach `target` because it is too far from the
-- hip (as opposed to too close).
function LegSolve.Overextended(rig: LegIK.LegRig, target: Vector3, sol: LegIK.Solution, drop: number): boolean
	if (sol.Ankle - target).Magnitude <= LegSolve.Tolerance then
		return false
	end
	local hip = rig.Hip - Vector3.new(0, drop, 0)
	return (target - hip).Magnitude > (sol.Ankle - hip).Magnitude + 0.005
end

-- Solves both legs with the hull lowered by `baseDrop` (studs, >= 0) and, when
-- `allowReach` is set and a planted foot is out of reach, lowers it further
-- (up to `maxDrop` in total). Returns the solutions and the total drop used;
-- the caller must lower the visible hull by exactly that amount.
function LegSolve.Solve(
	rigs: { [Side]: LegIK.LegRig },
	targets: { [Side]: Vector3 },
	planted: { [Side]: boolean },
	baseDrop: number,
	maxDrop: number,
	allowReach: boolean
): ({ [Side]: LegIK.Solution }, number)
	local drop = math.clamp(baseDrop, 0, math.max(maxDrop, 0))
	local sols = solveAll(rigs, targets, drop)
	if not allowReach or drop >= maxDrop then
		return sols, drop
	end
	local plantedRigs: { [Side]: LegIK.LegRig } = {}
	local plantedTargets: { [Side]: Vector3 } = {}
	local needs = false
	for _, side in SIDES do
		if planted[side] then
			plantedRigs[side] = rigs[side]
			plantedTargets[side] = targets[side]
			if LegSolve.Overextended(rigs[side], targets[side], sols[side], drop) then
				needs = true
			end
		end
	end
	if not needs then
		return sols, drop
	end
	local _, extra = LegIK.SolveLegs(plantedRigs, plantedTargets, Vector3.new(0, -drop, 0), maxDrop - drop)
	if extra > 0 then
		drop += extra
		sols = solveAll(rigs, targets, drop)
	end
	return sols, drop
end

-- Exponential relaxation of the reach drop towards zero (the next frame adds
-- back exactly what is still needed, so feet never float while it relaxes).
function LegSolve.Relax(drop: number, rate: number, dt: number): number
	return drop * math.exp(-rate * dt)
end

return LegSolve
