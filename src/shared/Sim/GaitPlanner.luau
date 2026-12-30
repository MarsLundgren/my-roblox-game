--!strict
-- Foot placement planner. Feet are anchored in WORLD space while planted, so
-- they never slide; a foot is lifted when it falls too far behind where the
-- body wants it (its predicted "home" spot), then swung along an arc to a
-- ground point found by a raycast. Only one foot swings at a time.
--
-- Pure apart from the injected `probe` function, which the client implements
-- with workspace:Raycast and the tests implement with analytic terrain.

local Config = require(script.Parent.Parent.Config)

local GaitPlanner = {}
GaitPlanner.__index = GaitPlanner

export type Side = "Left" | "Right"

export type Hit = { Position: Vector3, Normal: Vector3, Material: Enum.Material, Water: boolean? }
export type Probe = (origin: Vector3, direction: Vector3) -> Hit?

export type Foot = {
	Side: Side,
	RestLocal: Vector3, -- sole position in hull space at rest
	Planted: Vector3,
	Normal: Vector3,
	Material: Enum.Material,
	Water: boolean,
	Swinging: boolean,
	SwingT: number,
	SwingFrom: Vector3,
	SwingTo: Vector3,
	SwingToNormal: Vector3,
	SwingToMaterial: Enum.Material,
	SwingToWater: boolean,
	Grounded: boolean,
	LastStep: number,
	Position: Vector3, -- current animated sole position (world)
	CurrentNormal: Vector3,
}

export type Params = {
	StepLength: number,
	StepHeight: number,
	StepDuration: number,
	Asymmetry: number, -- -1..1 (left condition minus right condition)
	MaxStepUp: number,
	MaxSlope: number, -- degrees
}

export type Context = {
	Frame: CFrame, -- yaw-only frame at the hull-space origin (ground under the hips) in world space
	Velocity: Vector3, -- world velocity of the body
	Airborne: boolean,
	Locked: boolean, -- feet stay planted (deploying, stowing, destroyed, standby)
	Params: Params,
	Now: number,
}

export type FootstepEvent = {
	Side: Side,
	Position: Vector3,
	Normal: Vector3,
	Material: Enum.Material,
	Water: boolean,
	Landing: boolean,
}

export type GaitPlanner = typeof(setmetatable(
	{} :: {
		Feet: { [Side]: Foot },
		Probe: Probe,
		LastSide: Side,
		WasAirborne: boolean,
		Initialized: boolean,
	},
	GaitPlanner
))

local function newFoot(side: Side, restLocal: Vector3): Foot
	return {
		Side = side,
		RestLocal = restLocal,
		Planted = Vector3.zero,
		Normal = Vector3.yAxis,
		Material = Enum.Material.Plastic,
		Water = false,
		Swinging = false,
		SwingT = 0,
		SwingFrom = Vector3.zero,
		SwingTo = Vector3.zero,
		SwingToNormal = Vector3.yAxis,
		SwingToMaterial = Enum.Material.Plastic,
		SwingToWater = false,
		Grounded = false,
		LastStep = -math.huge,
		Position = Vector3.zero,
		CurrentNormal = Vector3.yAxis,
	}
end

function GaitPlanner.new(leftRest: Vector3, rightRest: Vector3, probe: Probe): GaitPlanner
	return setmetatable({
		Feet = { Left = newFoot("Left", leftRest), Right = newFoot("Right", rightRest) },
		Probe = probe,
		LastSide = "Right" :: Side,
		WasAirborne = false,
		Initialized = false,
	}, GaitPlanner)
end

local function horizontal(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function smoothstep(t: number): number
	t = math.clamp(t, 0, 1)
	return t * t * (3 - 2 * t)
end

-- Finds ground under `point`. Returns nil if there is no acceptable ground.
function GaitPlanner.FindGround(self: GaitPlanner, point: Vector3, referenceY: number, params: Params): Hit?
	local up = params.MaxStepUp + 4
	local hit = self.Probe(point + Vector3.new(0, up, 0), Vector3.new(0, -(up + params.MaxStepUp + 10), 0))
	if not hit then
		return nil
	end
	if hit.Position.Y - referenceY > params.MaxStepUp then
		return nil -- too tall to step onto
	end
	local slope = math.deg(math.acos(math.clamp(hit.Normal.Unit.Y, -1, 1)))
	if slope > params.MaxSlope then
		return nil
	end
	return hit
end

-- Plants both feet at their home spots (spawn, landing, teleports).
function GaitPlanner.Reset(self: GaitPlanner, frame: CFrame, params: Params)
	for _, foot in self.Feet do
		local home = frame:PointToWorldSpace(foot.RestLocal)
		local hit = self:FindGround(home, frame.Position.Y, params)
		foot.Swinging = false
		foot.SwingT = 0
		if hit then
			foot.Planted = hit.Position
			foot.Normal = hit.Normal
			foot.Material = hit.Material
			foot.Water = hit.Water == true
			foot.Grounded = true
		else
			foot.Planted = home
			foot.Normal = Vector3.yAxis
			foot.Grounded = false
		end
		foot.Position = foot.Planted
		foot.CurrentNormal = foot.Normal
	end
	self.Initialized = true
end

-- Per-side step parameters: a damaged leg takes shorter, slower steps (limp).
local function sideParams(params: Params, side: Side): (number, number)
	local length, duration = params.StepLength, params.StepDuration
	local a = params.Asymmetry
	if side == "Left" and a < 0 then
		length *= 1 + a * 0.45
		duration *= 1 - a * 0.5
	elseif side == "Right" and a > 0 then
		length *= 1 - a * 0.45
		duration *= 1 + a * 0.5
	end
	return length, duration
end

function GaitPlanner.Update(self: GaitPlanner, dt: number, ctx: Context): { FootstepEvent }
	local events: { FootstepEvent } = {}
	local params = ctx.Params
	if not self.Initialized then
		self:Reset(ctx.Frame, params)
	end

	-- Airborne: feet are free; the animator tucks them. Landing re-plants both.
	if ctx.Airborne then
		self.WasAirborne = true
		for _, foot in self.Feet do
			foot.Swinging = false
			foot.Grounded = false
			foot.Position = ctx.Frame:PointToWorldSpace(foot.RestLocal)
		end
		return events
	end
	if self.WasAirborne then
		self.WasAirborne = false
		self:Reset(ctx.Frame, params)
		for _, foot in self.Feet do
			table.insert(events, {
				Side = foot.Side,
				Position = foot.Planted,
				Normal = foot.Normal,
				Material = foot.Material,
				Water = foot.Water,
				Landing = true,
			})
		end
		return events
	end

	local vel = horizontal(ctx.Velocity)
	local speed = vel.Magnitude
	local moving = speed > 0.6

	-- Advance a swinging foot.
	for _, foot in self.Feet do
		if foot.Swinging then
			local _, duration = sideParams(params, foot.Side)
			foot.SwingT += dt / math.max(duration, 0.05)
			local t = math.min(foot.SwingT, 1)
			local e = smoothstep(t)
			local base = foot.SwingFrom:Lerp(foot.SwingTo, e)
			local climb = math.max(0, foot.SwingTo.Y - foot.SwingFrom.Y)
			local arc = (params.StepHeight + climb * 0.6) * math.sin(math.pi * t)
			foot.Position = base + Vector3.new(0, arc, 0)
			foot.CurrentNormal = foot.Normal:Lerp(foot.SwingToNormal, e)
			if t >= 1 then
				foot.Swinging = false
				foot.Planted = foot.SwingTo
				foot.Normal = foot.SwingToNormal
				foot.Material = foot.SwingToMaterial
				foot.Water = foot.SwingToWater
				foot.Grounded = true
				foot.Position = foot.Planted
				foot.CurrentNormal = foot.Normal
				foot.LastStep = ctx.Now
				table.insert(events, {
					Side = foot.Side,
					Position = foot.Planted,
					Normal = foot.Normal,
					Material = foot.Material,
					Water = foot.Water,
					Landing = false,
				})
			end
		else
			foot.Position = foot.Planted
			foot.CurrentNormal = foot.Normal
		end
	end

	if ctx.Locked then
		return events
	end

	local anySwinging = self.Feet.Left.Swinging or self.Feet.Right.Swinging
	if anySwinging then
		return events
	end

	-- Decide whether a foot should step.
	local best: Foot? = nil
	local bestError = 0
	for _, foot in self.Feet do
		local length, duration = sideParams(params, foot.Side)
		local home = ctx.Frame:PointToWorldSpace(foot.RestLocal)
		local predicted = home + vel * (duration * 0.5)
		local err = horizontal(foot.Planted - predicted).Magnitude
		local threshold = if moving then length * 0.42 else 0.75
		-- Prefer alternating feet when both qualify.
		local bias = if foot.Side ~= self.LastSide then 0.15 else 0
		if err > threshold and err + bias > bestError then
			best = foot
			bestError = err + bias
		end
	end
	if not best then
		return events
	end
	local foot = best :: Foot
	local other = if foot.Side == "Left" then self.Feet.Right else self.Feet.Left
	-- Keep a minimum gap between steps so the feet never both leave the ground.
	if ctx.Now - other.LastStep < 0.08 then
		return events
	end

	local length, duration = sideParams(params, foot.Side)
	local home = ctx.Frame:PointToWorldSpace(foot.RestLocal)
	local lead = vel * duration
	if lead.Magnitude > length * 0.75 then
		lead = lead.Unit * length * 0.75
	end
	local referenceY = ctx.Frame.Position.Y
	local target = home + lead
	local hit = self:FindGround(target, referenceY, params)
	if not hit then
		-- Shorter step towards home before giving up.
		target = home + lead * 0.4
		hit = self:FindGround(target, referenceY, params)
	end
	if not hit then
		return events -- no valid placement: keep the foot planted rather than stepping into the void
	end
	local h = hit :: Hit
	foot.Swinging = true
	foot.SwingT = 0
	foot.SwingFrom = foot.Planted
	foot.SwingTo = h.Position
	foot.SwingToNormal = h.Normal
	foot.SwingToMaterial = h.Material
	foot.SwingToWater = h.Water == true
	foot.Grounded = false
	self.LastSide = foot.Side
	return events
end

-- Average planted height under the body (for body height / tilt decisions).
function GaitPlanner.GroundHeight(self: GaitPlanner): number
	return (self.Feet.Left.Planted.Y + self.Feet.Right.Planted.Y) / 2
end

-- Fraction (0..1) of the current swing, or 0 when both feet are planted; used for body bob.
function GaitPlanner.SwingPhase(self: GaitPlanner): number
	for _, foot in self.Feet do
		if foot.Swinging then
			return math.clamp(foot.SwingT, 0, 1)
		end
	end
	return 0
end

GaitPlanner.Defaults = function(): Params
	local mode = Config.Movement.Modes.Standard
	return {
		StepLength = mode.StepLength,
		StepHeight = mode.StepHeight,
		StepDuration = mode.StepDuration,
		Asymmetry = 0,
		MaxStepUp = Config.Movement.MaxStepUp,
		MaxSlope = Config.Movement.MaxSlopeAngle,
	}
end

return GaitPlanner
