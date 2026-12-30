--!strict
-- Token-bucket rate limiter keyed by (player, bucket). Pure Luau: the clock is
-- injectable so tests can drive it deterministically.

local RateLimiter = {}
RateLimiter.__index = RateLimiter

export type Bucket = { Tokens: number, Updated: number }

export type RateLimiter = typeof(setmetatable(
	{} :: {
		Capacity: number,
		Refill: number,
		Clock: () -> number,
		Buckets: { [any]: { [string]: Bucket } },
	},
	RateLimiter
))

function RateLimiter.new(capacity: number, refillPerSecond: number, clock: (() -> number)?): RateLimiter
	assert(capacity > 0 and refillPerSecond >= 0, "invalid rate limiter settings")
	local self = setmetatable({
		Capacity = capacity,
		Refill = refillPerSecond,
		Clock = clock or os.clock,
		Buckets = {},
	}, RateLimiter)
	return self
end

-- Returns true and consumes `cost` tokens if available.
function RateLimiter.Consume(self: RateLimiter, owner: any, key: string, cost: number?): boolean
	local amount = cost or 1
	local now = self.Clock()
	local ownerBuckets = self.Buckets[owner]
	if not ownerBuckets then
		ownerBuckets = {}
		self.Buckets[owner] = ownerBuckets
	end
	local bucket = ownerBuckets[key]
	if not bucket then
		bucket = { Tokens = self.Capacity, Updated = now }
		ownerBuckets[key] = bucket
	end
	local elapsed = math.max(0, now - bucket.Updated)
	bucket.Tokens = math.min(self.Capacity, bucket.Tokens + elapsed * self.Refill)
	bucket.Updated = now
	if bucket.Tokens >= amount then
		bucket.Tokens -= amount
		return true
	end
	return false
end

function RateLimiter.Forget(self: RateLimiter, owner: any)
	self.Buckets[owner] = nil
end

return RateLimiter
