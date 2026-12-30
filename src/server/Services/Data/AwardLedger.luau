--!strict
-- XP award rules and the per-pilot award ledger. Every XP award passes through
-- Ledger:Claim, which rejects:
--   * unknown award kinds (only Config.Progression.Awards may grant XP),
--   * duplicate dedupe keys (per session; and persistently for one-time
--     awards such as lesson completion, using keys stored in the profile),
--   * awards inside a kind's cooldown (deployment XP),
--   * award rates no legitimate play can reach (a ceiling per kind derived
--     from the game's own limits; protects against a misbehaving caller).
-- Pure: the clock is injectable; tests/stats.spec.luau drives it.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Walker
local Config = require(Shared.Config)
local Experience = require(Shared.Sim.Experience)
local RateLimiter = require(Shared.Net.RateLimiter)

local AwardLedger = {}
AwardLedger.__index = AwardLedger

export type Rule = {
	Persistent: boolean, -- dedupe key is remembered in the profile forever
	RequireKey: boolean, -- a dedupe key must be supplied
	Cooldown: number?, -- minimum seconds between two awards of this kind
	PerMinute: number?, -- ceiling on awards per minute (token bucket)
}

-- Largest multiplier a caller may pass to Award.
AwardLedger.MaxMultiplier = 10
-- Session dedupe keys remembered per pilot (oldest are forgotten first).
AwardLedger.MaxSessionKeys = 4096
AwardLedger.MaxKeyLength = 80

local function ceil(x: number): number
	return math.ceil(x - 1e-9)
end

-- Rules per award kind. Ceilings are 25 % above what the game's own limits
-- allow, so they never bite during legitimate play.
local function buildRules(): { [string]: Rule }
	local p = Config.Progression
	local rules: { [string]: Rule } = {
		-- one shot per FireInterval, one Hit award per shot
		Hit = { Persistent = false, RequireKey = false, PerMinute = ceil(60 / Config.Weapon.FireInterval * 1.25) },
		-- distance per second is clamped to MaxDistancePerSecond
		DistancePer100 = { Persistent = false, RequireKey = false, PerMinute = ceil(p.MaxDistancePerSecond * 60 / 100 * 1.25) },
		-- one award per full minute of active piloting
		PilotMinute = { Persistent = false, RequireKey = false, PerMinute = 2 },
		-- each target life pays once (dedupe key per life)
		TargetDestroyed = { Persistent = false, RequireKey = true, PerMinute = 30 },
		-- each enemy walker deployment pays once (dedupe key per walker id)
		WalkerDestroyed = { Persistent = false, RequireKey = true, PerMinute = 6 },
		Deployment = { Persistent = false, RequireKey = false, Cooldown = p.DeploymentAwardCooldown },
		-- each lesson pays once per pilot, ever
		LessonComplete = { Persistent = true, RequireKey = true },
	}
	-- Kinds added to Config later still work, with a conservative ceiling.
	for kind in p.Awards :: { [string]: number } do
		if not rules[kind] then
			rules[kind] = { Persistent = false, RequireKey = false, PerMinute = 10 }
		end
	end
	return rules
end

AwardLedger.Rules = buildRules()

-- Human-readable reason shown with the XP notification.
AwardLedger.Labels = {
	DistancePer100 = "DISTANCE",
	PilotMinute = "ACTIVE PILOTING",
	Hit = "HIT CONFIRMED",
	TargetDestroyed = "TARGET DESTROYED",
	WalkerDestroyed = "WALKER DESTROYED",
	Deployment = "DEPLOYMENT",
	LessonComplete = "LESSON COMPLETE",
} :: { [string]: string }

function AwardLedger.IsKind(kind: any): boolean
	return type(kind) == "string" and (Config.Progression.Awards :: any)[kind] ~= nil
end

function AwardLedger.Label(kind: string): string
	return AwardLedger.Labels[kind] or string.upper(kind)
end

-- XP amount for an award, or nil + reason when the kind or multiplier is invalid.
function AwardLedger.Amount(kind: string, multiplier: any): (number?, string?)
	local base = (Config.Progression.Awards :: any)[kind]
	if type(base) ~= "number" then
		return nil, "unknown award"
	end
	local m = 1
	if multiplier ~= nil then
		if type(multiplier) ~= "number" or multiplier ~= multiplier or multiplier <= 0 or multiplier > AwardLedger.MaxMultiplier then
			return nil, "invalid multiplier"
		end
		m = multiplier
	end
	local amount = math.floor(base * m + 0.5)
	if amount <= 0 then
		return nil, "zero award"
	end
	return amount, nil
end

-- Key stored in profile.Awarded for persistent awards.
function AwardLedger.PersistentKey(kind: string, key: string): string
	return kind .. ":" .. key
end

-- Applies `amount` XP and reports the levels before and after.
function AwardLedger.ApplyXP(xp: number, amount: number): (number, number, number)
	local before = Experience.FromXP(xp).Level
	local total = math.max(0, math.floor(xp + amount))
	local after = Experience.FromXP(total).Level
	return total, before, after
end

export type Ledger = typeof(setmetatable(
	{} :: {
		Clock: () -> number,
		Seen: { [string]: boolean },
		Order: { [number]: string },
		Head: number,
		Tail: number,
		LastAt: { [string]: number },
		Limiters: { [string]: RateLimiter.RateLimiter },
	},
	AwardLedger
))

function AwardLedger.new(clock: (() -> number)?): Ledger
	return setmetatable({
		Clock = clock or os.clock,
		Seen = {},
		Order = {},
		Head = 1,
		Tail = 0,
		LastAt = {},
		Limiters = {},
	}, AwardLedger)
end

local function remember(self: Ledger, fullKey: string)
	self.Seen[fullKey] = true
	self.Tail += 1
	self.Order[self.Tail] = fullKey
	-- Forget the oldest keys beyond the cap (FIFO with head/tail counters; the
	-- table only ever holds MaxSessionKeys live entries).
	while self.Tail - self.Head + 1 > AwardLedger.MaxSessionKeys do
		local old = self.Order[self.Head]
		self.Order[self.Head] = nil
		self.Head += 1
		if old then
			self.Seen[old] = nil
		end
	end
end

-- Checks and records an award claim. `persistent` is the profile's Awarded map
-- (read only here; on success the caller stores the returned persistent key).
-- Returns ok, reason (when refused), persistentKey (when the award must be
-- remembered in the profile).
function AwardLedger.Claim(self: Ledger, kind: string, key: string?, persistent: { [string]: any }?): (boolean, string?, string?)
	if not AwardLedger.IsKind(kind) then
		return false, "unknown award", nil
	end
	local rule = AwardLedger.Rules[kind]
	if key ~= nil and (type(key) ~= "string" or #key == 0 or #key > AwardLedger.MaxKeyLength) then
		return false, "invalid dedupe key", nil
	end
	if rule.RequireKey and key == nil then
		return false, "missing dedupe key", nil
	end

	local fullKey: string? = if key then AwardLedger.PersistentKey(kind, key) else nil
	if fullKey then
		if self.Seen[fullKey] then
			return false, "duplicate", nil
		end
		if rule.Persistent and persistent and persistent[fullKey] ~= nil then
			return false, "duplicate", nil
		end
	end

	local now = self.Clock()
	if rule.Cooldown then
		local last = self.LastAt[kind]
		if last and now - last < rule.Cooldown then
			return false, "cooldown", nil
		end
	end

	if rule.PerMinute then
		local limiter = self.Limiters[kind]
		if not limiter then
			limiter = RateLimiter.new(rule.PerMinute, rule.PerMinute / 60, self.Clock)
			self.Limiters[kind] = limiter
		end
		if not limiter:Consume("award", kind) then
			return false, "rate limited", nil
		end
	end

	-- Every check passed: commit.
	self.LastAt[kind] = now
	if fullKey then
		remember(self, fullKey)
	end
	return true, nil, if rule.Persistent then fullKey else nil
end

return AwardLedger
