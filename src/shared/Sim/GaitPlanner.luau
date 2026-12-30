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
	SwingDuration: number,
	SwingFrom: Vector3,
	SwingTo: Vector3,
	SwingToNormal: Vector3,
	SwingToMaterial: Enum.Material,
	SwingToWater: boolean,
	Grounded: boolean,
	LastStep: number,
	Position: Vector3, -- current animated sole position (world)
	CurrentNormal: Vector3,
	-- Velocity of this foot's rest spot (body translation + rotation).
	HomeVelocity: Vector3,
	LastHome: Vector3?,
}

export type Params = {
	StepLength: number,
	StepHeight: number,
	StepDuration: number,
	Asymmetry: number, -- -1..1 (left condition minus right condition)
	MaxStepUp: number,
	MaxSlope: number, -- degrees
	-- Optional: how far ahead of its rest spot (studs, towards the body's front) a
	-- foot's stance is centred while moving. The digitigrade leg reaches much
	-- further forward than backward, so strides are biased forward.
	NeutralOffset: number?,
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
		LastYaw: number?,
		YawRate: number, -- smoothed body yaw rate (rad/s)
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
		SwingDuration = 0.4,
		SwingFrom = Vector3.zero,
		SwingTo = Vector3.zero,
		SwingToNormal = Vector3.yAxis,
		SwingToMaterial = Enum.Material.Plastic,
		SwingToWater = false,
		Grounded = false,
		LastStep = -math.huge,
		Position = Vector3.zero,
		CurrentNormal = Vector3.yAxis,
		HomeVelocity = Vector3.zero,
		LastHome = nil,
	}
end

function GaitPlanner.new(leftRest: Vector3, rightRest: Vector3, probe: Probe): GaitPlanner
	return setmetatable({
		Feet = { Left = newFoot("Left", leftRest), Right = newFoot("Right", rightRest) },
		Probe = probe,
		LastSide = "Right" :: Side,
		WasAirborne = false,
		Initialized = false,
		LastYaw = nil :: number?,
		YawRate = 0,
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

local MOVING_SPEED = 0.6 -- studs/s below which the walker is considered standing
local MIN_SWING = 0.18 -- fastest allowed swing (s)
local DEFAULT_NEUTRAL = 1.3 -- studs ahead of the rest spot (see Params.NeutralOffset)
local MAX_LEAD = 3.9 -- furthest a foot may land ahead of its rest spot (leg reach)
local IDLE_THRESHOLD = 0.6 -- standing: re-step a foot this far from its rest spot
local MOVING_THRESHOLD = 0.25 -- moving: skip a step that would move the foot less than this
local MIN_GAP = 0.03 -- double-support time between steps (s)

-- Stride length and swing duration for a side at a given speed. While moving,
-- the swing gets shorter as speed rises so the body never travels further than
-- one stride per step (otherwise the planted foot would be dragged out of reach).
local function strideFor(params: Params, side: Side, speed: number): (number, number)
	local length, duration = sideParams(params, side)
	if speed > MOVING_SPEED then
		duration = math.clamp(length / speed, MIN_SWING, math.max(duration, MIN_SWING))
	end
	return length, duration
end
GaitPlanner.StrideFor = strideFor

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

	-- Predict where the body will be: translation from the given velocity and
	-- rotation from the measured yaw rate, so turning (including on the spot) is
	-- handled like walking and the outer foot of a turn takes longer strides.
	local bodyVel = horizontal(ctx.Velocity)
	local _, yaw, _ = ctx.Frame:ToEulerAnglesYXZ()
	local origin = ctx.Frame.Position
	if self.LastYaw and dt > 1e-4 then
		local dYaw = (yaw - (self.LastYaw :: number) + math.pi) % (2 * math.pi) - math.pi
		local rate = dYaw / dt
		if math.abs(rate) > 20 then
			rate = 0 -- snap / teleport, not a real turn
		end
		self.YawRate += (rate - self.YawRate) * math.clamp(dt * 12, 0, 1)
	end
	self.LastYaw = yaw
	local yawRate = self.YawRate

	local function frameAt(tau: number): CFrame
		return CFrame.new(origin + bodyVel * tau) * CFrame.Angles(0, yaw + yawRate * tau, 0)
	end

	local maxSpeed = 0
	for _, foot in self.Feet do
		local a = ctx.Frame:PointToWorldSpace(foot.RestLocal)
		local b = frameAt(0.05):PointToWorldSpace(foot.RestLocal)
		foot.HomeVelocity = horizontal(b - a) / 0.05
		foot.LastHome = a
		maxSpeed = math.max(maxSpeed, foot.HomeVelocity.Magnitude)
	end
	local moving = maxSpeed > MOVING_SPEED

	-- Advance a swinging foot.
	for _, foot in self.Feet do
		if foot.Swinging then
			foot.SwingT += dt / math.max(foot.SwingDuration, 0.05)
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

	local neutral = params.NeutralOffset or DEFAULT_NEUTRAL

	-- Forward stance bias fades in with translation speed (none when turning on the spot).
	local neutralNow = neutral * math.clamp(bodyVel.Magnitude / 3, 0, 1)

	-- Where a foot should land if it lifted now, and how far it is from there.
	local function desired(foot: Foot): (Vector3, number, number)
		local speed = foot.HomeVelocity.Magnitude
		local _, duration = strideFor(params, foot.Side, speed)
		local home = ctx.Frame:PointToWorldSpace(foot.RestLocal)
		if not moving then
			return home, horizontal(foot.Planted - home).Magnitude, duration
		end
		-- Touch down at the spot that is the foot's neutral point half-way through
		-- the following stance: the body moves for one swing (duration) before
		-- touchdown and the planted foot then sweeps for about one more swing, so
		-- aim at the predicted body frame 1.5 swings ahead.
		local touchdown = frameAt(duration)
		local mid = frameAt(duration * 1.5)
		local target = mid:PointToWorldSpace(foot.RestLocal + Vector3.new(0, 0, -neutralNow))
		-- Keep the touchdown spot inside the leg's forward reach (relative to the body at touchdown).
		local rel = touchdown:PointToObjectSpace(target) - foot.RestLocal
		if -rel.Z > MAX_LEAD then
			rel = Vector3.new(rel.X, rel.Y, -MAX_LEAD)
			target = touchdown:PointToWorldSpace(foot.RestLocal + rel)
		end
		return target, horizontal(foot.Planted - target).Magnitude, duration
	end

	local best: Foot? = nil
	local bestTarget = Vector3.zero
	local bestDuration = params.StepDuration
	if moving then
		-- Strict alternation while moving: the foot that did not step last goes next.
		local candidate = if self.LastSide == "Left" then self.Feet.Right else self.Feet.Left
		local target, err, duration = desired(candidate)
		if err > MOVING_THRESHOLD then
			best, bestTarget, bestDuration = candidate, target, duration
		else
			-- That foot is already where it should be; try the other one.
			local other = if candidate.Side == "Left" then self.Feet.Right else self.Feet.Left
			local target2, err2, duration2 = desired(other)
			if err2 > MOVING_THRESHOLD then
				best, bestTarget, bestDuration = other, target2, duration2
			end
		end
	else
		local bestError = 0
		for _, foot in self.Feet do
			local target, err, duration = desired(foot)
			local bias = if foot.Side ~= self.LastSide then 0.15 else 0
			if err > IDLE_THRESHOLD and err + bias > bestError then
				best, bestTarget, bestDuration = foot, target, duration
				bestError = err + bias
			end
		end
	end
	if not best then
		return events
	end
	local foot = best :: Foot
	local other = if foot.Side == "Left" then self.Feet.Right else self.Feet.Left
	-- Standing re-steps keep a short double-support phase. While moving the next
	-- foot lifts as the previous one lands (a longer pause would stretch the
	-- planted leg beyond its reach at speed). Both feet are never airborne:
	-- a foot only lifts once the other one has landed.
	if not moving and ctx.Now - other.LastStep < MIN_GAP then
		return events
	end

	local home = ctx.Frame:PointToWorldSpace(foot.RestLocal)
	local referenceY = ctx.Frame.Position.Y
	local target = bestTarget
	local hit = self:FindGround(target, referenceY, params)
	if not hit then
		-- Shorter step towards home before giving up.
		target = home:Lerp(bestTarget, 0.4)
		hit = self:FindGround(target, referenceY, params)
	end
	if not hit then
		return events -- no valid placement: keep the foot planted rather than stepping into the void
	end
	local h = hit :: Hit
	foot.Swinging = true
	foot.SwingT = 0
	foot.SwingDuration = bestDuration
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
