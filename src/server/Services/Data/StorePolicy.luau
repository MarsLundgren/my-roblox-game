--!strict
-- DataStore policy decisions for Persistence: session-lock handling, retry
-- backoff and error classification. Pure functions (time is passed in) so the
-- decisions are unit-tested in tests/persistence.spec.luau.

local ProfileSchema = require(script.Parent.ProfileSchema)

type Lock = ProfileSchema.Lock

local StorePolicy = {}

-- Roblox allows one write per key every 6 seconds; spacing writes avoids the
-- request being queued or throttled.
StorePolicy.MinWriteGap = 6.5

-- Longest single backoff sleep.
StorePolicy.MaxBackoff = 30

export type LockDecision = "Acquire" | "Steal" | "Wait"

-- Decides what a server that wants to load a profile should do about the
-- stored session lock.
--   lock     : lock found in the stored document (nil = unlocked)
--   jobId    : this server's id
--   now      : current unix time (os.time())
--   timeout  : seconds after which a lock that was not refreshed is stale
--   waited   : seconds this server has already waited for the lock
--   maxWait  : seconds to wait for a live lock before taking it over
-- "Acquire": unlocked or already ours. "Steal": stale lock, or we waited long
-- enough (the other server's later writes are refused because it no longer
-- owns the lock). "Wait": another live server holds it; try again shortly.
function StorePolicy.LockDecision(lock: Lock?, jobId: string, now: number, timeout: number, waited: number, maxWait: number): LockDecision
	if lock == nil or lock.JobId == jobId then
		return "Acquire"
	end
	-- A lock far in the future is as suspicious as an old one (clock skew or
	-- corrupt data); both count as stale so a profile can never be locked forever.
	if math.abs(now - lock.Time) >= timeout then
		return "Steal"
	end
	if waited >= maxWait then
		return "Steal"
	end
	return "Wait"
end

-- A save may only write when this server still owns the session lock, or when
-- the document no longer exists (deleted while the pilot was online).
function StorePolicy.CanSave(documentExists: boolean, lock: Lock?, jobId: string): boolean
	if not documentExists then
		return true
	end
	return lock ~= nil and lock.JobId == jobId
end

-- Exponential backoff: base, 2*base, 4*base ... capped.
function StorePolicy.BackoffDelay(attempt: number, base: number, cap: number?): number
	local limit = cap or StorePolicy.MaxBackoff
	local n = math.max(1, math.floor(attempt))
	return math.min(limit, base * 2 ^ (n - 1))
end

-- The lock timestamp must be refreshed well before other servers consider it
-- stale; refresh when a third of the timeout has passed.
function StorePolicy.NeedsLockRefresh(lastRefresh: number, now: number, timeout: number): boolean
	return now - lastRefresh >= timeout / 3
end

export type ErrorKind = "Unavailable" | "Invalid" | "Transient"

-- Classifies a DataStore error message.
--   "Unavailable": DataStores cannot be used by this server at all (Studio
--                  without API access, unpublished place, shutting down) ->
--                  switch to offline mode, do not retry.
--   "Invalid":     the request itself is wrong (key/value rejected) -> do not
--                  retry, log loudly.
--   "Transient":   throttling and service errors -> retry with backoff.
function StorePolicy.ClassifyError(message: any): ErrorKind
	local text = string.lower(tostring(message))
	local code = tonumber(string.match(text, "^%s*(%d%d%d)%s*:") or string.match(text, "error code:%s*(%d%d%d)"))
	if
		string.find(text, "studio access to api", 1, true)
		or string.find(text, "api access", 1, true)
		or string.find(text, "publish", 1, true)
		or string.find(text, "datamodel inaccessible", 1, true)
		or string.find(text, "cannot write to datastore from studio", 1, true)
	then
		return "Unavailable"
	end
	if code then
		if code == 401 or code == 402 or code == 403 or code == 405 then
			return "Unavailable"
		end
		if (code >= 101 and code <= 106) or (code >= 511 and code <= 513) then
			return "Invalid"
		end
	end
	return "Transient"
end

return StorePolicy
