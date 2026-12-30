--!strict
-- The walker's state machine. Two layers keep orthogonal concerns apart:
--   PowerState  : lifecycle and power (STORED -> DEPLOYING -> STANDBY -> STARTING -> OPERATIONAL ...)
--   MotionState : what the legs are doing while OPERATIONAL (IDLE, MOVING, CROUCHING, JUMP_PREP ...)
-- Conditions (OVERHEATING, DAMAGED, EMERGENCY) are derived from simulation values.
-- The composite display State is the highest-priority of all three.
-- Only the server's VehicleController calls Transition*; everything else reads.

local VehicleState = {}

export type PowerState = "STORED" | "DEPLOYING" | "STANDBY" | "STARTING" | "OPERATIONAL" | "SHUTTING_DOWN" | "STOWING" | "DESTROYED"
export type MotionState = "IDLE" | "MOVING" | "CROUCHING" | "JUMP_PREP" | "AIRBORNE" | "LANDING"
export type DisplayState =
	"STORED"
	| "DEPLOYING"
	| "STANDBY"
	| "STARTING"
	| "OPERATIONAL"
	| "MOVING"
	| "CROUCHING"
	| "JUMPING"
	| "AIRBORNE"
	| "LANDING"
	| "OVERHEATING"
	| "DAMAGED"
	| "EMERGENCY"
	| "SHUTTING_DOWN"
	| "STOWING"
	| "DESTROYED"

VehicleState.Power = {
	STORED = "STORED" :: PowerState,
	DEPLOYING = "DEPLOYING" :: PowerState,
	STANDBY = "STANDBY" :: PowerState,
	STARTING = "STARTING" :: PowerState,
	OPERATIONAL = "OPERATIONAL" :: PowerState,
	SHUTTING_DOWN = "SHUTTING_DOWN" :: PowerState,
	STOWING = "STOWING" :: PowerState,
	DESTROYED = "DESTROYED" :: PowerState,
}

VehicleState.Motion = {
	IDLE = "IDLE" :: MotionState,
	MOVING = "MOVING" :: MotionState,
	CROUCHING = "CROUCHING" :: MotionState,
	JUMP_PREP = "JUMP_PREP" :: MotionState,
	AIRBORNE = "AIRBORNE" :: MotionState,
	LANDING = "LANDING" :: MotionState,
}

-- Allowed PowerState transitions. DESTROYED is reachable from any deployed state.
local POWER_TRANSITIONS: { [PowerState]: { [PowerState]: boolean } } = {
	STORED = { DEPLOYING = true },
	DEPLOYING = { STANDBY = true, DESTROYED = true },
	STANDBY = { STARTING = true, STOWING = true, DESTROYED = true },
	STARTING = { OPERATIONAL = true, STANDBY = true, DESTROYED = true },
	OPERATIONAL = { SHUTTING_DOWN = true, DESTROYED = true },
	SHUTTING_DOWN = { STANDBY = true, DESTROYED = true },
	STOWING = { STORED = true, DESTROYED = true },
	DESTROYED = { STORED = true },
}

-- Allowed MotionState transitions (only meaningful while OPERATIONAL).
local MOTION_TRANSITIONS: { [MotionState]: { [MotionState]: boolean } } = {
	IDLE = { MOVING = true, CROUCHING = true, JUMP_PREP = true, AIRBORNE = true },
	MOVING = { IDLE = true, CROUCHING = true, JUMP_PREP = true, AIRBORNE = true },
	CROUCHING = { IDLE = true, MOVING = true, JUMP_PREP = true, AIRBORNE = true },
	JUMP_PREP = { AIRBORNE = true, IDLE = true },
	AIRBORNE = { LANDING = true },
	LANDING = { IDLE = true, MOVING = true, CROUCHING = true, AIRBORNE = true },
}

function VehicleState.CanTransitionPower(from: PowerState, to: PowerState): boolean
	local row = POWER_TRANSITIONS[from]
	return row ~= nil and row[to] == true
end

function VehicleState.CanTransitionMotion(from: MotionState, to: MotionState): boolean
	if from == to then
		return false
	end
	local row = MOTION_TRANSITIONS[from]
	return row ~= nil and row[to] == true
end

function VehicleState.IsPowerState(value: any): boolean
	return type(value) == "string" and POWER_TRANSITIONS[value :: PowerState] ~= nil
end

function VehicleState.IsMotionState(value: any): boolean
	return type(value) == "string" and MOTION_TRANSITIONS[value :: MotionState] ~= nil
end

-- Capability queries -------------------------------------------------------

function VehicleState.IsDeployed(power: PowerState): boolean
	return power ~= "STORED"
end

-- Systems are powered (displays, lights) in these states.
function VehicleState.HasElectricalPower(power: PowerState): boolean
	return power == "STARTING" or power == "OPERATIONAL" or power == "SHUTTING_DOWN"
end

function VehicleState.EngineOnline(power: PowerState): boolean
	return power == "OPERATIONAL"
end

function VehicleState.CanAcceptMovement(power: PowerState, motion: MotionState): boolean
	return power == "OPERATIONAL" and motion ~= "JUMP_PREP"
end

function VehicleState.IsAirborne(motion: MotionState): boolean
	return motion == "AIRBORNE" or motion == "JUMP_PREP"
end

function VehicleState.CanStartJump(power: PowerState, motion: MotionState): boolean
	return power == "OPERATIONAL" and (motion == "IDLE" or motion == "MOVING" or motion == "CROUCHING")
end

-- A pilot may leave only while the engine is fully offline (pilot lock released),
-- or when the walker is destroyed (forced release).
function VehicleState.CanPilotExit(power: PowerState): boolean
	return power == "STANDBY" or power == "DESTROYED" or power == "DEPLOYING"
end

function VehicleState.CanPilotEnter(power: PowerState): boolean
	return power == "STANDBY"
end

function VehicleState.CanStore(power: PowerState): boolean
	return power == "STANDBY" or power == "DESTROYED"
end

-- Composite display state ---------------------------------------------------

export type Conditions = {
	Overheating: boolean,
	Damaged: boolean,
	Emergency: boolean,
}

function VehicleState.Display(power: PowerState, motion: MotionState, conditions: Conditions): DisplayState
	if power ~= "OPERATIONAL" then
		return power :: DisplayState
	end
	if conditions.Emergency then
		return "EMERGENCY"
	end
	if conditions.Overheating then
		return "OVERHEATING"
	end
	if motion == "JUMP_PREP" then
		return "JUMPING"
	elseif motion == "AIRBORNE" then
		return "AIRBORNE"
	elseif motion == "LANDING" then
		return "LANDING"
	elseif motion == "CROUCHING" then
		return "CROUCHING"
	elseif motion == "MOVING" then
		return if conditions.Damaged then "DAMAGED" else "MOVING"
	end
	if conditions.Damaged then
		return "DAMAGED"
	end
	return "OPERATIONAL"
end

return VehicleState
