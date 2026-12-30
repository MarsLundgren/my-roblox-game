--!strict
-- Per-walker footstep throttle: a token bucket that allows short bursts (both
-- feet touching down on a landing) but caps the sustained rate at
-- Config.Audio.MaxFootstepRate events per second. Pure.

local FootstepThrottle = {}
FootstepThrottle.__index = FootstepThrottle

export type Throttle = typeof(setmetatable(
	{} :: {
		Rate: number,
		Burst: number,
		Tokens: number,
		Last: number?,
	},
	FootstepThrottle
))

function FootstepThrottle.new(ratePerSecond: number, burst: number?): Throttle
	local b = math.max(burst or 2, 1)
	return setmetatable({
		Rate = math.max(ratePerSecond, 0),
		Burst = b,
		Tokens = b,
		Last = nil :: number?,
	}, FootstepThrottle)
end

-- Returns true (and consumes a token) when an event may be emitted at `now`.
function FootstepThrottle.Allow(self: Throttle, now: number): boolean
	local last = self.Last
	if last then
		self.Tokens = math.min(self.Burst, self.Tokens + math.max(0, now - last) * self.Rate)
	end
	self.Last = now
	if self.Tokens >= 1 then
		self.Tokens -= 1
		return true
	end
	return false
end

return FootstepThrottle
