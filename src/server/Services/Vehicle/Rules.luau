--!strict
-- Pure capability and limit rules used by the authoritative VehicleController.
-- Everything here is a function of plain values (no instances, no clocks), so
-- the server loop and the unit tests (tests/vehicle.spec.luau) evaluate the
-- exact same rules. Refusal reasons are short upper-case cockpit messages that
-- the CommandRouter shows to the pilot verbatim.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local VehicleState = require(Shared.State.VehicleState)
local ComponentModel = require(Shared.Sim.ComponentModel)
local ShieldModel = require(Shared.Sim.ShieldModel)

type PowerState = VehicleState.PowerState
type MotionState = VehicleState.MotionState

local Rules = {}

export type MoveModeInfo = {
	Speed: number,
	TurnRate: number,
	EngineLoad: number,
}

export type OpModeInfo = {
	Weapons: boolean,
	Shield: boolean,
	Scan: boolean,
	Movement: boolean,
	DamageEnabled: boolean,
	SpeedMultiplier: number,
}

-- Extra engine demand while the gun is firing (added to the movement demand).
Rules.FiringDemand = 0.15
-- A walker counts as "firing" for engine demand this long after a shot.
Rules.FiringWindow = 0.6
-- Vertical impact speed beyond which a landing damages both legs. A normal jump
-- lands at roughly its launch speed, so only drops well beyond a jump hurt.
Rules.HardLandingThreshold = Config.Jump.LaunchVelocity * 1.35
-- Leg damage per stud/s of impact speed above the threshold, and its cap per leg.
Rules.HardLandingDamagePerSpeed = 1.2
Rules.HardLandingMaxDamage = 45

------------------------------------------------------------------------------
-- Mode lookups
------------------------------------------------------------------------------

local MOVE_MODES = Config.Movement.Modes :: { [string]: MoveModeInfo }
local OP_MODES = Config.OpModes :: any

function Rules.IsMoveMode(value: any): boolean
	return type(value) == "string" and table.find(Config.Movement.ModeOrder, value :: any) ~= nil
end

function Rules.IsOpMode(value: any): boolean
	return type(value) == "string" and table.find(Config.OpModes.Order, value :: any) ~= nil
end

-- Movement mode parameters; unknown names fall back to the default mode.
function Rules.MoveModeInfo(mode: string): MoveModeInfo
	local info = if Rules.IsMoveMode(mode) then MOVE_MODES[mode] else nil
	return info or MOVE_MODES[Config.Movement.DefaultMode]
end

-- Operational mode capabilities; unknown names fall back to the default mode.
function Rules.OpModeInfo(mode: string): OpModeInfo
	local key = if Rules.IsOpMode(mode) then mode else Config.OpModes.Default
	return OP_MODES[key] :: OpModeInfo
end

------------------------------------------------------------------------------
-- Movement limits
------------------------------------------------------------------------------

-- Whether the walker may be driven at all right now.
function Rules.CanMove(power: PowerState, motion: MotionState, hasPilot: boolean, correcting: boolean, opMode: string): boolean
	return hasPilot
		and not correcting
		and VehicleState.CanAcceptMovement(power, motion)
		and Rules.OpModeInfo(opMode).Movement
end

export type LimitInput = {
	MoveMode: string,
	Crouch: boolean,
	OpMode: string,
	SpeedMultiplier: number, -- ComponentModel Effects.SpeedMultiplier
	TurnMultiplier: number, -- ComponentModel Effects.TurnMultiplier
	Derate: number, -- EngineModel.SpeedDerate (overheat)
	CanMove: boolean,
}

-- Returns (SpeedLimit studs/s, TurnLimit deg/s):
-- mode values * damage multipliers * overheat derate * op-mode multiplier * crouch multiplier.
function Rules.MovementLimits(input: LimitInput): (number, number)
	if not input.CanMove then
		return 0, 0
	end
	local mode = Rules.MoveModeInfo(input.MoveMode)
	local op = Rules.OpModeInfo(input.OpMode)
	if not op.Movement then
		return 0, 0
	end
	local shared = math.max(0, input.Derate) * math.max(0, op.SpeedMultiplier)
	if input.Crouch then
		shared *= Config.Movement.CrouchSpeedMultiplier
	end
	local speed = mode.Speed * math.max(0, input.SpeedMultiplier) * shared
	local turn = mode.TurnRate * math.max(0, input.TurnMultiplier) * shared
	return speed, turn
end

------------------------------------------------------------------------------
-- Command checks. Each returns (ok, reason?).
------------------------------------------------------------------------------

local function notDeployedReason(power: PowerState): string?
	if power == "DESTROYED" then
		return "VEHICLE DESTROYED"
	elseif power == "DEPLOYING" then
		return "DEPLOYMENT IN PROGRESS"
	elseif power == "STOWING" or power == "STORED" then
		return "WALKER NOT DEPLOYED"
	end
	return nil
end

export type StartContext = {
	Power: PowerState,
	HasPilot: boolean,
	EngineCondition: number, -- 0..1 engine health fraction
	Now: number,
	RestartAt: number,
}

function Rules.EngineStartCheck(ctx: StartContext): (boolean, string?)
	local blocked = notDeployedReason(ctx.Power)
	if blocked then
		return false, blocked
	end
	if ctx.Power == "STARTING" then
		return false, "STARTUP IN PROGRESS"
	elseif ctx.Power == "OPERATIONAL" then
		return false, "ENGINE ALREADY ONLINE"
	elseif ctx.Power == "SHUTTING_DOWN" then
		return false, "SHUTDOWN IN PROGRESS"
	end
	if not ctx.HasPilot then
		return false, "PILOT NOT ABOARD"
	end
	if ctx.EngineCondition < Config.Engine.MinStartCondition then
		return false, "ENGINE FAILURE - START IMPOSSIBLE"
	end
	if ctx.Now < ctx.RestartAt then
		return false, string.format("ENGINE LOCKOUT %dS", math.ceil(ctx.RestartAt - ctx.Now))
	end
	if not VehicleState.CanTransitionPower(ctx.Power, "STARTING") then
		return false, "ENGINE START UNAVAILABLE"
	end
	return true, nil
end

export type StopAction = "Abort" | "Shutdown"

-- Engine off request. "Abort" cancels a startup in progress, "Shutdown" runs the
-- shutdown sequence. Shutting down is only allowed on the ground.
function Rules.EngineStopCheck(power: PowerState, motion: MotionState): (boolean, string?, StopAction?)
	if power == "STARTING" then
		return true, nil, "Abort"
	elseif power == "OPERATIONAL" then
		if VehicleState.IsAirborne(motion) then
			return false, "CANNOT SHUT DOWN WHILE AIRBORNE", nil
		end
		return true, nil, "Shutdown"
	elseif power == "SHUTTING_DOWN" then
		return false, "SHUTDOWN IN PROGRESS", nil
	elseif power == "STANDBY" then
		return false, "ENGINE ALREADY OFFLINE", nil
	end
	return false, notDeployedReason(power) or "ENGINE OFFLINE", nil
end

-- Pilot lock: leaving is allowed only once the engine is fully offline.
function Rules.ExitCheck(power: PowerState): (boolean, string?)
	if VehicleState.CanPilotExit(power) then
		return true, nil
	end
	if power == "SHUTTING_DOWN" then
		return false, "WAIT FOR SHUTDOWN TO COMPLETE"
	elseif power == "STARTING" then
		return false, "PILOT LOCK ENGAGED - ABORT STARTUP FIRST"
	end
	return false, "ENGINE MUST BE OFF TO EXIT"
end

export type JumpContext = {
	Power: PowerState,
	Motion: MotionState,
	Now: number,
	JumpReadyAt: number,
	Emergency: boolean, -- Effects.Emergency
	JumpAvailable: boolean, -- Effects.JumpAvailable
	OpMode: string,
	Correcting: boolean, -- movement guard correction in progress
}

-- Jump restrictions (spec 7): engine offline, destroyed, airborne, cooldown,
-- critical damage; plus the operational mode and movement-guard holds.
function Rules.JumpCheck(ctx: JumpContext): (boolean, string?)
	if ctx.Power == "DESTROYED" then
		return false, "VEHICLE DESTROYED"
	end
	if ctx.Power ~= "OPERATIONAL" then
		return false, "ENGINE OFFLINE"
	end
	if VehicleState.IsAirborne(ctx.Motion) then
		return false, "ALREADY AIRBORNE"
	end
	if ctx.Motion == "LANDING" then
		return false, "LANDING IN PROGRESS"
	end
	if ctx.Now < ctx.JumpReadyAt then
		return false, "JUMP COOLDOWN"
	end
	if ctx.Emergency or not ctx.JumpAvailable then
		return false, "JUMP UNAVAILABLE - CRITICAL DAMAGE"
	end
	if not Rules.OpModeInfo(ctx.OpMode).Movement then
		return false, "MOVEMENT DISABLED IN " .. string.upper(ctx.OpMode) .. " MODE"
	end
	if ctx.Correcting then
		return false, "MOVEMENT CORRECTION ACTIVE"
	end
	if not VehicleState.CanStartJump(ctx.Power, ctx.Motion) then
		return false, "JUMP UNAVAILABLE"
	end
	return true, nil
end

-- Crouch toggle. Standing up is always allowed; crouching needs a running
-- engine and the legs on the ground.
function Rules.CrouchCheck(on: boolean, power: PowerState, motion: MotionState): (boolean, string?)
	if not on then
		return true, nil
	end
	if power == "DESTROYED" then
		return false, "VEHICLE DESTROYED"
	end
	if power ~= "OPERATIONAL" then
		return false, "ENGINE OFFLINE"
	end
	if VehicleState.IsAirborne(motion) then
		return false, "CANNOT CROUCH WHILE AIRBORNE"
	end
	return true, nil
end

------------------------------------------------------------------------------
-- Aim
------------------------------------------------------------------------------

-- Clamps a gun aim (radians relative to the hull) to the mechanical limits.
-- Non-finite input collapses to 0.
function Rules.ClampAim(yaw: number, pitch: number): (number, number)
	local function finite(v: number): number
		if v ~= v or v == math.huge or v == -math.huge then
			return 0
		end
		return v
	end
	local yawLimit = math.rad(Config.Rig.GunYawLimit)
	return math.clamp(finite(yaw), -yawLimit, yawLimit),
		math.clamp(finite(pitch), -math.rad(Config.Rig.GunPitchDown), math.rad(Config.Rig.GunPitchUp))
end

------------------------------------------------------------------------------
-- Engine and shield inputs
------------------------------------------------------------------------------

-- Engine demand: mode EngineLoad scaled by how fast the walker moves relative to
-- the mode's top speed, plus a firing load.
function Rules.EngineDemand(moveMode: string, horizontalSpeed: number, firing: boolean): number
	local mode = Rules.MoveModeInfo(moveMode)
	local fraction = if mode.Speed > 0 then math.clamp(horizontalSpeed / mode.Speed, 0, 1) else 0
	return math.clamp(mode.EngineLoad * fraction + (if firing then Rules.FiringDemand else 0), 0, 1)
end

-- The engine model runs (heats, spins up) from the reactor spin-up stage of the
-- startup sequence until the shutdown begins.
function Rules.EngineRunning(power: PowerState, sequenceElapsed: number): boolean
	if power == "OPERATIONAL" then
		return true
	end
	if power == "STARTING" then
		for _, stage in Config.Engine.StartupStages do
			if stage.Key == "PowerUp" then
				return sequenceElapsed >= stage.At
			end
		end
		return true
	end
	return false
end

export type ShieldEffects = { ShieldCapacity: number, ShieldRecharge: number, ShieldFailed: boolean }

-- Shield modifiers from component condition, operational mode and power.
function Rules.ShieldModifiers(effects: ShieldEffects, opMode: string, power: PowerState): ShieldModel.Modifiers
	return {
		Capacity = effects.ShieldCapacity,
		Recharge = effects.ShieldRecharge,
		Failed = effects.ShieldFailed,
		Allowed = power == "OPERATIONAL" and Rules.OpModeInfo(opMode).Shield,
	}
end

------------------------------------------------------------------------------
-- Damage helpers
------------------------------------------------------------------------------

-- Per-leg damage for a landing at `impactSpeed` (studs/s, positive downwards).
function Rules.HardLandingDamage(impactSpeed: number): number
	local excess = impactSpeed - Rules.HardLandingThreshold
	if excess <= 0 then
		return 0
	end
	return math.min(excess * Rules.HardLandingDamagePerSpeed, Rules.HardLandingMaxDamage)
end

-- DAMAGED condition: any component below the damaged threshold.
function Rules.IsDamaged(health: ComponentModel.Health): boolean
	for _, name in Config.Components.Order do
		if ComponentModel.Fraction(health, name) < Config.Components.DamagedThreshold then
			return true
		end
	end
	return false
end

-- Components at zero health, in display order.
function Rules.FailedComponents(health: ComponentModel.Health): { string }
	local out = {}
	for _, name in Config.Components.Order do
		if ComponentModel.Fraction(health, name) <= 0 then
			table.insert(out, name)
		end
	end
	return out
end

local FAILURE_TEXT: { [string]: string } = {
	LeftLeg = ComponentModel.EmergencyCodes.LEFT_LEG_FAILURE,
	RightLeg = ComponentModel.EmergencyCodes.RIGHT_LEG_FAILURE,
	Engine = ComponentModel.EmergencyCodes.ENGINE_FAILURE,
	Weapon = ComponentModel.EmergencyCodes.WEAPON_OFFLINE,
	ShieldGenerator = ComponentModel.EmergencyCodes.SHIELD_FAILURE,
	Cockpit = ComponentModel.EmergencyCodes.COCKPIT_FAILURE,
	Body = ComponentModel.EmergencyCodes.CRITICAL_DAMAGE,
}

-- Cockpit message when `component` fails completely.
function Rules.FailureText(component: string): string
	return FAILURE_TEXT[component] or (string.upper(component) .. " FAILURE")
end

-- Emergency codes reported by the dedicated failure / overheat notices instead
-- of the generic "new flag" notice (prevents duplicate messages).
local SEPARATELY_NOTIFIED: { [string]: boolean } = {
	ENGINE_FAILURE = true,
	LEFT_LEG_FAILURE = true,
	RIGHT_LEG_FAILURE = true,
	WEAPON_OFFLINE = true,
	SHIELD_FAILURE = true,
	COCKPIT_FAILURE = true,
	OVERHEAT = true,
}

local CRITICAL_FLAGS: { [string]: boolean } = {
	ENGINE_CRITICAL = true,
	CRITICAL_DAMAGE = true,
}

export type FlagNotice = { Code: string, Text: string, Level: "Warning" | "Critical" }

-- Notices for emergency flags that appeared since `previous` (a set of codes).
function Rules.NewFlagNotices(previous: { [string]: boolean }, flags: { string }): { FlagNotice }
	local out: { FlagNotice } = {}
	for _, code in flags do
		if not previous[code] and not SEPARATELY_NOTIFIED[code] then
			table.insert(out, {
				Code = code,
				Text = ComponentModel.FlagText(code),
				Level = (if CRITICAL_FLAGS[code] then "Critical" else "Warning") :: "Warning" | "Critical",
			})
		end
	end
	return out
end

return Rules
