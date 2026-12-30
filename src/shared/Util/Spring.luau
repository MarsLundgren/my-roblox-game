--!strict
-- Critically damped spring helpers (numbers and Vector3s) for smoothing.

local Spring = {}

-- Frame-rate independent exponential approach. `speed` is 1/seconds.
function Spring.Approach(current: number, target: number, speed: number, dt: number): number
	return target + (current - target) * math.exp(-speed * dt)
end

function Spring.ApproachVector(current: Vector3, target: Vector3, speed: number, dt: number): Vector3
	local alpha = 1 - math.exp(-speed * dt)
	return current:Lerp(target, alpha)
end

function Spring.ApproachAngle(current: number, target: number, speed: number, dt: number): number
	local delta = (target - current + math.pi) % (2 * math.pi) - math.pi
	return current + delta * (1 - math.exp(-speed * dt))
end

-- Second-order spring state (position + velocity).
export type Spring1 = { Position: number, Velocity: number, Target: number, Frequency: number, Damping: number }

function Spring.new(initial: number, frequency: number, damping: number): Spring1
	return { Position = initial, Velocity = 0, Target = initial, Frequency = frequency, Damping = damping }
end

function Spring.Step(s: Spring1, dt: number): number
	-- Semi-implicit Euler in small sub-steps for stability.
	local steps = math.max(1, math.ceil(dt / (1 / 240)))
	local h = dt / steps
	local w = 2 * math.pi * s.Frequency
	for _ = 1, steps do
		local accel = w * w * (s.Target - s.Position) - 2 * s.Damping * w * s.Velocity
		s.Velocity += accel * h
		s.Position += s.Velocity * h
	end
	return s.Position
end

function Spring.Impulse(s: Spring1, velocity: number)
	s.Velocity += velocity
end

return Spring
