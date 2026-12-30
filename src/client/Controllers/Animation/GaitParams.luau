--!strict
-- Gait parameters for the animator: per-mode shapes from
-- Config.Movement.Modes, blended over Config.Movement.ModeBlendTime when the
-- mode changes, shortened while crouched, scaled with the rig, and converted
-- into GaitPlanner.Params (with the limp asymmetry from component damage).
-- Pure.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Walker.Config)

local GaitParams = {}

export type Shape = {
	Speed: number,
	StepLength: number,
	StepHeight: number,
	StepDuration: number,
	BodyBob: number,
	HipDrop: number,
}

-- Crouched gait: shorter, lower, gentler steps (the speed multiplier comes
-- from Config.Movement.CrouchSpeedMultiplier).
GaitParams.CrouchStepLength = 0.75
GaitParams.CrouchStepHeight = 0.7
GaitParams.CrouchBob = 0.6

function GaitParams.Shape(modeName: string): Shape
	local modes = Config.Movement.Modes :: { [string]: any }
	local mode = modes[modeName] or modes[Config.Movement.DefaultMode]
	return {
		Speed = mode.Speed,
		StepLength = mode.StepLength,
		StepHeight = mode.StepHeight,
		StepDuration = mode.StepDuration,
		BodyBob = mode.BodyBob,
		HipDrop = mode.HipDrop or 0,
	}
end

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

function GaitParams.Lerp(a: Shape, b: Shape, t: number): Shape
	return {
		Speed = lerp(a.Speed, b.Speed, t),
		StepLength = lerp(a.StepLength, b.StepLength, t),
		StepHeight = lerp(a.StepHeight, b.StepHeight, t),
		StepDuration = lerp(a.StepDuration, b.StepDuration, t),
		BodyBob = lerp(a.BodyBob, b.BodyBob, t),
		HipDrop = lerp(a.HipDrop, b.HipDrop, t),
	}
end

-- Applies the crouch blend (0..1) and the rig scale to a shape.
function GaitParams.Adjust(shape: Shape, crouch: number, scale: number): Shape
	local c = math.clamp(crouch, 0, 1)
	return {
		Speed = shape.Speed * lerp(1, Config.Movement.CrouchSpeedMultiplier, c) * scale,
		StepLength = shape.StepLength * lerp(1, GaitParams.CrouchStepLength, c) * scale,
		StepHeight = shape.StepHeight * lerp(1, GaitParams.CrouchStepHeight, c) * scale,
		StepDuration = shape.StepDuration,
		BodyBob = shape.BodyBob * lerp(1, GaitParams.CrouchBob, c) * scale,
		-- Crouching already lowers the hull; the stride drop fades out so the two
		-- do not stack into an over-compressed leg.
		HipDrop = shape.HipDrop * (1 - c) * scale,
	}
end

-- GaitPlanner.Params for a shape. `asymmetry` = ComponentModel StepAsymmetry.
function GaitParams.Planner(shape: Shape, asymmetry: number, scale: number): {
	StepLength: number,
	StepHeight: number,
	StepDuration: number,
	Asymmetry: number,
	MaxStepUp: number,
	MaxSlope: number,
}
	return {
		StepLength = shape.StepLength,
		StepHeight = shape.StepHeight,
		StepDuration = shape.StepDuration,
		Asymmetry = math.clamp(asymmetry, -1, 1),
		MaxStepUp = Config.Movement.MaxStepUp * scale,
		MaxSlope = Config.Movement.MaxSlopeAngle,
	}
end

-- Mode blend state: from -> to over Config.Movement.ModeBlendTime.
export type Blend = { From: Shape, To: Shape, T: number, Mode: string }

function GaitParams.NewBlend(modeName: string): Blend
	local shape = GaitParams.Shape(modeName)
	return { From = shape, To = shape, T = 1, Mode = modeName }
end

-- Advances the blend; switching mode starts a new blend from the current mix.
function GaitParams.StepBlend(blend: Blend, modeName: string, dt: number): Shape
	if modeName ~= blend.Mode then
		blend.From = GaitParams.Current(blend)
		blend.To = GaitParams.Shape(modeName)
		blend.T = 0
		blend.Mode = modeName
	end
	blend.T = math.min(1, blend.T + dt / math.max(Config.Movement.ModeBlendTime, 1e-3))
	return GaitParams.Current(blend)
end

function GaitParams.Current(blend: Blend): Shape
	local t = blend.T
	local e = t * t * (3 - 2 * t)
	return GaitParams.Lerp(blend.From, blend.To, e)
end

return GaitParams
