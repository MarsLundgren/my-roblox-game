--!strict
-- Pure motion-state derivation and airborne / landing decisions for the
-- authoritative VehicleController. The server observes the pilot-owned root
-- (replicated velocity plus a downward ground ray) and feeds plain numbers in;
-- these functions decide what the MotionState should be.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local VehicleState = require(Shared.State.VehicleState)

type MotionState = VehicleState.MotionState

local Motion = {}

-- Horizontal speed (studs/s) above which an idle walker counts as MOVING, and
-- below which a moving walker returns to IDLE (hysteresis against jitter).
Motion.MoveThreshold = 1.0
Motion.StopThreshold = 0.5
-- Root height above the ground beyond which the walker is not standing.
Motion.AirborneHeight = Config.Rig.StandHeight + Config.Jump.AirborneHeightMargin
-- Extra height and time before an unplanned drop (walking off a ledge) counts
-- as airborne, so ordinary step-downs never flicker the state.
Motion.FallHeightExtra = 0.8
Motion.FallDelay = 0.3
-- Vertical speed that proves a jump has left the ground.
Motion.RiseSpeed = 3
-- A walker must be airborne at least this long before a landing is accepted.
Motion.MinAirTime = 0.25
-- If the pilot client never applied the launch (blocked, lag), land after this.
Motion.LaunchGrace = 0.9
-- Vertical speed at or below which the root is "not rising".
Motion.NotRisingSpeed = 0.5

-- Grounded motion state from horizontal speed and crouch (only used while the
-- walker is in IDLE / MOVING / CROUCHING; jump states are handled separately).
function Motion.Base(current: MotionState, horizontalSpeed: number, crouch: boolean): MotionState
	if crouch then
		return "CROUCHING"
	end
	if current == "MOVING" then
		return if horizontalSpeed > Motion.StopThreshold then "MOVING" else "IDLE"
	end
	return if horizontalSpeed > Motion.MoveThreshold then "MOVING" else "IDLE"
end

-- True for the states Motion.Base manages.
function Motion.IsGroundState(motion: MotionState): boolean
	return motion == "IDLE" or motion == "MOVING" or motion == "CROUCHING"
end

-- Whether the walker counts as standing on the ground for this ground distance
-- (root centre to ground; nil when the probe found nothing).
function Motion.IsGrounded(groundDistance: number?): boolean
	return groundDistance ~= nil and groundDistance <= Motion.AirborneHeight
end

-- An unplanned drop: the ground is far below for long enough.
function Motion.ShouldBecomeAirborne(groundDistance: number?, ungroundedFor: number): boolean
	if ungroundedFor < Motion.FallDelay then
		return false
	end
	return groundDistance == nil or groundDistance > Motion.AirborneHeight + Motion.FallHeightExtra
end

-- Root centre height above the ground when standing (or crouched).
function Motion.RideHeight(crouch: boolean): number
	return Config.Rig.StandHeight - (if crouch then Config.Rig.CrouchDrop else 0)
end

-- Vertical velocity that steers the root back to its ride height (server-held walkers).
function Motion.HoldVerticalVelocity(currentY: number, targetY: number): number
	return math.clamp((targetY - currentY) * Config.Movement.HoverStiffness, -Config.Movement.MaxDropSpeed, Config.Movement.MaxClimbSpeed)
end

------------------------------------------------------------------------------
-- Airborne tracking
------------------------------------------------------------------------------

export type Air = {
	StartedAt: number,
	FromJump: boolean,
	LeftGround: boolean,
	MinVerticalVelocity: number, -- most negative vertical velocity seen (impact speed)
}

export type LandingDecision = "Airborne" | "Landed" | "Timeout"

function Motion.NewAir(now: number, fromJump: boolean): Air
	return { StartedAt = now, FromJump = fromJump, LeftGround = not fromJump, MinVerticalVelocity = 0 }
end

-- Records one observation of the root while airborne.
function Motion.ObserveAir(air: Air, groundDistance: number?, verticalVelocity: number)
	if not Motion.IsGrounded(groundDistance) or verticalVelocity > Motion.RiseSpeed then
		air.LeftGround = true
	end
	if verticalVelocity < air.MinVerticalVelocity then
		air.MinVerticalVelocity = verticalVelocity
	end
end

-- Landing decision: back within stand height and not rising (after the root has
-- actually left the ground, or after a grace period if it never did), or the
-- MaxAirTime safety net.
function Motion.LandingDecision(air: Air, now: number, groundDistance: number?, verticalVelocity: number): LandingDecision
	local elapsed = now - air.StartedAt
	if elapsed >= Config.Jump.MaxAirTime then
		return "Timeout"
	end
	if Motion.IsGrounded(groundDistance) and verticalVelocity <= Motion.NotRisingSpeed then
		if air.LeftGround and elapsed >= Motion.MinAirTime then
			return "Landed"
		end
		if not air.LeftGround and elapsed >= Motion.LaunchGrace then
			return "Landed"
		end
	end
	return "Airborne"
end

-- Downward impact speed of the landing (studs/s, >= 0).
function Motion.ImpactSpeed(air: Air): number
	return math.max(0, -air.MinVerticalVelocity)
end

-- LANDING lasts Config.Jump.LandingTime, then the walker returns to IDLE.
function Motion.LandingFinished(landedAt: number, now: number): boolean
	return now - landedAt >= Config.Jump.LandingTime
end

-- JUMP_PREP lasts Config.Jump.PrepTime, then the walker takes off.
function Motion.PrepFinished(prepAt: number, now: number): boolean
	return now - prepAt >= Config.Jump.PrepTime
end

return Motion
