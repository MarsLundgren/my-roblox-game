--!strict
-- Server-side movement guard (pure). The pilot's client owns the walker's
-- physics for responsive control; this bounds what that ownership can achieve.
--
-- Speed is measured from root positions sampled every SampleInterval seconds
-- over a ~1 s window (network jitter and replication stalls average out; a
-- teleport shows up as an enormous speed). The allowed speed is the highest
-- SpeedLimit in force during the last ModeBlendTime + 1 s (the client blends
-- gaits gradually after a mode change, and slows down gradually after a limit
-- drop) times Config.Network.MovementSpeedTolerance, plus the jump boost while
-- airborne. Vertical motion is ignored entirely (jumps, falls, slopes).
-- Violations accumulate per offending sample (more for bigger overshoots) and
-- decay over time; reaching MovementViolationLimit trips the guard.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)

local MovementGuard = {}

MovementGuard.SampleInterval = 0.25
MovementGuard.Window = 1.0 -- displacement window for the speed measurement
MovementGuard.MinWindow = 0.5 -- no judgement until this much history exists
MovementGuard.LimitWindow = Config.Movement.ModeBlendTime + 1
MovementGuard.CorrectionTime = 2 -- seconds the server keeps ownership after a trip
MovementGuard.Slack = 1.5 -- absolute studs/s allowance for physics jitter
MovementGuard.JumpAllowance = Config.Jump.ForwardBoost * 1.5 + 2
MovementGuard.OvershootWeight = 4 -- extra violations per 100 % overshoot

export type LimitEntry = { At: number, Limit: number }
export type Sample = { At: number, Position: Vector3, CFrame: CFrame }

export type State = {
	Violations: number,
	Limits: { LimitEntry },
	Samples: { Sample },
	BoostUntil: number,
	LastValid: CFrame?,
	NextSampleAt: number,
}

export type SampleResult = {
	Speed: number?, -- measured horizontal speed, nil until enough history exists
	Allowed: number,
	Added: number, -- violations added by this sample
	Tripped: boolean,
}

function MovementGuard.new(): State
	return {
		Violations = 0,
		Limits = {},
		Samples = {},
		BoostUntil = 0,
		LastValid = nil,
		NextSampleAt = 0,
	}
end

local function pruneLimits(state: State, now: number)
	-- Entry i is in force from its At until the next entry's At. Drop entries
	-- that stopped being in force before the window started.
	local cutoff = now - MovementGuard.LimitWindow
	while #state.Limits >= 2 and state.Limits[2].At <= cutoff do
		table.remove(state.Limits, 1)
	end
end

-- Records the SpeedLimit currently in force (call every tick; only changes are stored).
function MovementGuard.NoteLimit(state: State, now: number, limit: number)
	local last = state.Limits[#state.Limits]
	if last and math.abs(last.Limit - limit) < 1e-3 then
		return
	end
	table.insert(state.Limits, { At = now, Limit = limit })
	pruneLimits(state, now)
end

-- Highest SpeedLimit in force during the limit window.
function MovementGuard.MaxLimit(state: State, now: number): number
	pruneLimits(state, now)
	local highest = 0
	for _, entry in state.Limits do
		if entry.Limit > highest then
			highest = entry.Limit
		end
	end
	return highest
end

-- Allows the jump's horizontal boost until `untilTime`.
function MovementGuard.AllowBoost(state: State, untilTime: number)
	state.BoostUntil = math.max(state.BoostUntil, untilTime)
end

-- Horizontal speed the walker may reach right now.
function MovementGuard.Allowed(state: State, now: number): number
	local allowed = MovementGuard.MaxLimit(state, now) * Config.Network.MovementSpeedTolerance + MovementGuard.Slack
	if now < state.BoostUntil then
		allowed += MovementGuard.JumpAllowance
	end
	return allowed
end

-- Violations one sample adds for a measured speed against the allowed speed.
function MovementGuard.ViolationFor(speed: number, allowed: number): number
	if speed <= allowed then
		return 0
	end
	local ratio = speed / math.max(allowed, 0.5)
	return 1 + math.min((ratio - 1) * MovementGuard.OvershootWeight, Config.Network.MovementViolationLimit)
end

function MovementGuard.Decay(state: State, dt: number)
	state.Violations = math.max(0, state.Violations - Config.Network.MovementViolationDecay * dt)
end

-- True (and schedules the next one) when a sample is due.
function MovementGuard.Due(state: State, now: number): boolean
	if now < state.NextSampleAt then
		return false
	end
	state.NextSampleAt = now + MovementGuard.SampleInterval
	return true
end

-- Records a root sample and judges the speed over the window.
function MovementGuard.Sample(state: State, now: number, cframe: CFrame): SampleResult
	local position = cframe.Position
	local flat = Vector3.new(position.X, 0, position.Z)
	table.insert(state.Samples, { At = now, Position = flat, CFrame = cframe })
	-- Keep exactly one sample at least Window old as the baseline.
	while #state.Samples >= 2 and now - state.Samples[2].At >= MovementGuard.Window do
		table.remove(state.Samples, 1)
	end
	local allowed = MovementGuard.Allowed(state, now)
	local baseline = state.Samples[1]
	local age = now - baseline.At
	if age < MovementGuard.MinWindow then
		return { Speed = nil, Allowed = allowed, Added = 0, Tripped = false }
	end
	local speed = (flat - baseline.Position).Magnitude / age
	local added = MovementGuard.ViolationFor(speed, allowed)
	if added > 0 then
		state.Violations += added
	else
		state.LastValid = cframe
	end
	return {
		Speed = speed,
		Allowed = allowed,
		Added = added,
		Tripped = state.Violations >= Config.Network.MovementViolationLimit,
	}
end

-- Clears history after the server moved the walker itself (correction, ownership
-- change), using `cframe` as the new valid baseline.
function MovementGuard.Reset(state: State, now: number, cframe: CFrame)
	table.clear(state.Samples)
	state.Violations = 0
	state.LastValid = cframe
	local position = cframe.Position
	table.insert(state.Samples, { At = now, Position = Vector3.new(position.X, 0, position.Z), CFrame = cframe })
	state.NextSampleAt = now + MovementGuard.SampleInterval
end

return MovementGuard
