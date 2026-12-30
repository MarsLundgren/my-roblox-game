--!strict
-- Body (hull) pose maths for the walker animator. Pure functions: every
-- state's contribution to the hull pose is a function of time / blend values,
-- so the sequences (deploy, startup, shutdown, jump, landing, destruction)
-- are deterministic and unit tested.
--
-- The pose is an offset of the hull pivot in the walker's yaw-only gait frame
-- (studs) plus pitch (rotation about +X, > 0 raises the nose) and roll
-- (rotation about +Z, > 0 raises the right side / leans left).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Walker.Config)

local BodyPose = {}

-- Tuning (studs at scale 1, radians). Kept here because they describe the
-- look of the animation, not gameplay.
BodyPose.SettleDrop = 0.9 -- standby: hull rests this much lower
BodyPose.SettlePitch = -0.05 -- standby: nose dips slightly
BodyPose.FoldPitch = -0.1 -- fully folded: nose down
BodyPose.PrepDrop = 1.7 -- jump preparation squat depth
BodyPose.PrepPitch = -0.07
BodyPose.CollapseTime = 2.6 -- destroyed: seconds until the wreck comes to rest
BodyPose.CollapseRoll = math.rad(24)
BodyPose.CollapsePitch = math.rad(-9)
BodyPose.CollapseDropFraction = 0.92 -- of the reachable fold depth
BodyPose.MaxSlopeTilt = math.rad(16)
BodyPose.TurnLeanGain = 0.055 -- roll per rad/s of yaw rate
BodyPose.MaxTurnLean = math.rad(5)
BodyPose.AccelPitchGain = 0.004 -- pitch per stud/s^2 of forward acceleration
BodyPose.MaxAccelPitch = math.rad(4)
BodyPose.LimpRoll = math.rad(3) -- lean towards a damaged leg at full asymmetry
BodyPose.SwayFraction = 0.55 -- lateral sway towards the stance foot, fraction of BodyBob

local function smoothstep(t: number): number
	t = math.clamp(t, 0, 1)
	return t * t * (3 - 2 * t)
end
BodyPose.Smoothstep = smoothstep

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

-- Index of a stage key in a stage list (0 when absent / empty).
function BodyPose.StageIndex(stages: { { Key: string, At: number, Label: string } }, key: string): number
	for i, stage in stages do
		if stage.Key == key then
			return i
		end
	end
	return 0
end

local function stageAt(stages: { { Key: string, At: number, Label: string } }, key: string): number
	for _, stage in stages do
		if stage.Key == key then
			return stage.At
		end
	end
	return 0
end

-- Fold amount (1 = folded for storage, 0 = standing) for a power state and the
-- time since that state began (server time). Deploying unfolds over
-- Config.Deployment.DeployTime, stowing folds over StowTime.
function BodyPose.FoldAmount(power: string, elapsed: number): number
	if power == "STORED" then
		return 1
	elseif power == "DEPLOYING" then
		return 1 - smoothstep(elapsed / Config.Deployment.DeployTime)
	elseif power == "STOWING" then
		return smoothstep(elapsed / Config.Deployment.StowTime)
	end
	return 0
end

-- Target settle amount (1 = standby rest pose, 0 = standing ready). Startup
-- rises when the sequence reaches the "Mechanical" stage; shutdown settles at
-- the "Settle" stage.
function BodyPose.SettleTarget(power: string, stage: string): number
	if power == "OPERATIONAL" or power == "DESTROYED" then
		return 0
	elseif power == "STARTING" then
		local mechanical = BodyPose.StageIndex(Config.Engine.StartupStages, "Mechanical")
		return if BodyPose.StageIndex(Config.Engine.StartupStages, stage) >= mechanical then 0 else 1
	elseif power == "SHUTTING_DOWN" then
		local settle = BodyPose.StageIndex(Config.Engine.ShutdownStages, "Settle")
		return if BodyPose.StageIndex(Config.Engine.ShutdownStages, stage) >= settle then 1 else 0
	end
	return 1 -- STANDBY, STORED, DEPLOYING, STOWING
end

-- Seconds the settle / rise motion takes in a power state (from the stage table
-- so the motion ends when the next stage begins).
function BodyPose.SettleDuration(power: string): number
	if power == "STARTING" then
		local s = Config.Engine.StartupStages
		return math.max(0.3, stageAt(s, "Operational") - stageAt(s, "Mechanical"))
	elseif power == "SHUTTING_DOWN" then
		local s = Config.Engine.ShutdownStages
		return math.max(0.3, stageAt(s, "DisplaysOff") - stageAt(s, "Settle"))
	end
	return 0.6
end

-- Moves `current` linearly towards `target` so a full 0..1 change takes
-- `duration` seconds (callers apply Smoothstep to the result for easing).
function BodyPose.StepToward(current: number, target: number, duration: number, dt: number): number
	if duration <= 0 then
		return target
	end
	local step = dt / duration
	if current < target then
		return math.min(target, current + step)
	end
	return math.max(target, current - step)
end

-- Jump preparation squat (0..1) after `elapsed` seconds in JUMP_PREP.
function BodyPose.JumpPrep(elapsed: number): number
	return smoothstep(elapsed / math.max(Config.Jump.PrepTime, 0.05))
end

-- Airborne leg tuck (0..1): legs extend for the push-off, tuck up, and reach
-- down again while falling fast so they are ready for the landing.
function BodyPose.Tuck(airTime: number, verticalVelocity: number): number
	local tuck = smoothstep((airTime - 0.08) / 0.3)
	local descending = math.clamp(-verticalVelocity / 35, 0, 1)
	return tuck * (1 - 0.65 * descending)
end

-- Vertical body bob (studs, <= 0): the hull dips while both feet are planted
-- (foot strike) and rises back to its stance height mid-swing.
function BodyPose.Bob(swingPhase: number, bodyBob: number, moveFraction: number): number
	return -bodyBob * (1 - math.sin(math.pi * math.clamp(swingPhase, 0, 1))) * math.clamp(moveFraction, 0, 1)
end

-- Lateral sway (studs) towards the stance foot while the other foot swings.
-- `swingSide` is -1 when the left foot swings, +1 for the right, 0 for none.
function BodyPose.Sway(swingPhase: number, swingSide: number, bodyBob: number, moveFraction: number): number
	return -swingSide * bodyBob * BodyPose.SwayFraction * math.sin(math.pi * math.clamp(swingPhase, 0, 1)) * math.clamp(moveFraction, 0, 1)
end

-- Destroyed collapse at `t` seconds: drop fraction (0..1 with a small bounce
-- when the hull hits its rest), roll and pitch fractions (0..1). Holds at 1
-- after CollapseTime.
export type Collapse = { Drop: number, Roll: number, Pitch: number }

function BodyPose.Collapse(t: number): Collapse
	local fall = BodyPose.CollapseTime * 0.55
	if t <= 0 then
		return { Drop = 0, Roll = 0, Pitch = 0 }
	end
	local drop
	if t < fall then
		-- First a short mechanical give (legs buckle), then gravity takes over.
		local u = t / fall
		drop = u * u
	else
		-- Impact: a damped bounce that settles exactly at 1.
		local u = (t - fall) / (BodyPose.CollapseTime - fall)
		if u >= 1 then
			drop = 1
		else
			drop = 1 - 0.08 * math.exp(-4 * u) * math.abs(math.sin(math.pi * 2.5 * u)) * (1 - u)
		end
	end
	-- The roll lags the drop: the weak leg gives way, then the hull topples.
	local roll = smoothstep((t - 0.25) / (BodyPose.CollapseTime * 0.8))
	local pitch = smoothstep(t / BodyPose.CollapseTime)
	return { Drop = drop, Roll = roll, Pitch = pitch }
end

-- Body pitch / roll that follow the terrain under the planted feet. Normals
-- and positions are in the gait frame (yaw-only). Returns the full terrain
-- angles scaled by Config.Animation.BodySlopeCompensation and clamped.
function BodyPose.SlopeTilt(normalLeft: Vector3, normalRight: Vector3, footLeft: Vector3, footRight: Vector3): (number, number)
	local n = normalLeft + normalRight
	n = if n.Magnitude > 1e-6 then n.Unit else Vector3.yAxis
	-- Ground rising ahead tilts the normal backwards (+Z): nose up.
	local pitch = math.atan2(n.Z, n.Y)
	-- Ground rising to the right tilts the normal left (-X): right side up.
	local normalRoll = math.atan2(-n.X, n.Y)
	-- Feet at different heights across the body (a step under one foot).
	local across = footRight.X - footLeft.X
	local feetRoll = if math.abs(across) > 0.5 then math.atan2(footRight.Y - footLeft.Y, across) else 0
	local roll = (normalRoll + feetRoll) * 0.5
	local k = Config.Animation.BodySlopeCompensation
	local limit = BodyPose.MaxSlopeTilt
	return math.clamp(pitch * k, -limit, limit), math.clamp(roll * k, -limit, limit)
end

export type PoseInput = {
	Fold: number, -- 0..1
	FoldDrop: number, -- studs lowered at full fold
	Settle: number, -- 0..1 (smoothstepped by Compose)
	Crouch: number, -- 0..1 (smoothstepped by Compose)
	CrouchDrop: number, -- studs
	HipDrop: number, -- studs, already scaled by the speed fraction
	Bob: number, -- studs (<= 0), from Bob()
	Sway: number, -- studs, from Sway()
	Prep: number, -- 0..1 jump prep squat
	Landing: number, -- landing spring displacement (studs, < 0 compressed)
	Collapse: Collapse?, -- destroyed collapse progress
	CollapseSide: number, -- -1 the left leg gives way, +1 the right
	SlopePitch: number,
	SlopeRoll: number,
	TurnLean: number, -- roll from turning
	AccelPitch: number,
	LimpRoll: number,
	AirPitch: number,
	Vibration: number, -- vertical studs of engine / actuator vibration
	Scale: number,
}

export type Pose = { Offset: Vector3, Pitch: number, Roll: number }

function BodyPose.Compose(input: PoseInput): Pose
	local s = input.Scale
	local settle = smoothstep(input.Settle)
	local crouch = smoothstep(input.Crouch)
	-- "Rest" poses are alternatives (folded, settled, collapsed): the deepest wins
	-- so transitions between them are continuous.
	local restDrop = math.max(input.Fold * input.FoldDrop, settle * BodyPose.SettleDrop * s)
	local pitch = math.min(input.Fold * BodyPose.FoldPitch, settle * BodyPose.SettlePitch)
	local roll = 0
	local collapse = input.Collapse
	if collapse then
		restDrop = math.max(restDrop, collapse.Drop * input.FoldDrop * BodyPose.CollapseDropFraction)
		pitch += collapse.Pitch * BodyPose.CollapsePitch
		roll += collapse.Roll * BodyPose.CollapseRoll * -input.CollapseSide
	end
	local y = -restDrop
		- crouch * input.CrouchDrop
		- input.HipDrop
		- input.Prep * BodyPose.PrepDrop * s
		+ input.Bob
		+ input.Landing
		+ input.Vibration
	pitch += input.SlopePitch + input.AccelPitch + input.Prep * BodyPose.PrepPitch + input.AirPitch
	roll += input.SlopeRoll + input.TurnLean + input.LimpRoll
	return { Offset = Vector3.new(input.Sway, y, 0), Pitch = pitch, Roll = roll }
end

-- Neutral input (standing, operational, flat ground).
function BodyPose.NeutralInput(scale: number?): PoseInput
	return {
		Fold = 0,
		FoldDrop = 0,
		Settle = 0,
		Crouch = 0,
		CrouchDrop = Config.Rig.CrouchDrop * (scale or 1),
		HipDrop = 0,
		Bob = 0,
		Sway = 0,
		Prep = 0,
		Landing = 0,
		Collapse = nil,
		CollapseSide = 1,
		SlopePitch = 0,
		SlopeRoll = 0,
		TurnLean = 0,
		AccelPitch = 0,
		LimpRoll = 0,
		AirPitch = 0,
		Vibration = 0,
		Scale = scale or 1,
	}
end

function BodyPose.ToCFrame(pose: Pose): CFrame
	return CFrame.new(pose.Offset) * CFrame.Angles(pose.Pitch, 0, 0) * CFrame.Angles(0, 0, pose.Roll)
end

-- Turning lean (roll) for a yaw rate in rad/s: lean into the turn.
function BodyPose.TurnLean(yawRate: number): number
	return math.clamp(yawRate * BodyPose.TurnLeanGain, -BodyPose.MaxTurnLean, BodyPose.MaxTurnLean)
end

-- Pitch from forward acceleration (studs/s^2 along the walker's forward):
-- the nose dips when speeding up and lifts when braking.
function BodyPose.AccelPitch(forwardAccel: number): number
	return math.clamp(-forwardAccel * BodyPose.AccelPitchGain, -BodyPose.MaxAccelPitch, BodyPose.MaxAccelPitch)
end

-- Lean towards the weaker leg (asymmetry = left condition - right condition).
function BodyPose.Limp(asymmetry: number, moveFraction: number): number
	return -math.clamp(asymmetry, -1, 1) * BodyPose.LimpRoll * math.clamp(moveFraction, 0, 1)
end

-- Greatest hull drop (studs) for which both legs can still keep their feet on
-- their rest spots without violating LegIK's joint limits. Bisection over
-- LegIK.Solve; `solve` is LegIK.Solve and `rig` a LegIK.LegRig (passed in so
-- this module stays free of rig assumptions). Result includes a safety margin.
function BodyPose.MaxFoldDrop(solve: (any, Vector3, Vector3?) -> any, rig: any, limit: number, tolerance: number?): number
	local tol = tolerance or 0.05
	local function reaches(drop: number): boolean
		local sol = solve(rig, rig.Ankle, Vector3.new(0, -drop, 0))
		return (sol.Ankle - rig.Ankle).Magnitude <= tol
	end
	if reaches(limit) then
		return limit
	end
	local lo, hi = 0, limit
	for _ = 1, 24 do
		local mid = (lo + hi) / 2
		if reaches(mid) then
			lo = mid
		else
			hi = mid
		end
	end
	return lo * 0.96
end

BodyPose.Lerp = lerp

return BodyPose
