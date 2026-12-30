-- Statistics / XP: award ledger dedupe, cooldowns, rate ceilings and level maths.
return function(t)
	local AwardLedger = t.require("ServerScriptService.WalkerServer.Services.Data.AwardLedger")
	local ProfileSchema = t.require("ServerScriptService.WalkerServer.Services.Data.ProfileSchema")
	local Experience = t.require("ReplicatedStorage.Walker.Sim.Experience")
	local Config = t.require("ReplicatedStorage.Walker.Config")

	local function fakeClock(start: number?)
		local now = start or 0
		return function()
			return now
		end, function(dt: number)
			now += dt
		end
	end

	t.test("unknown award kinds are rejected", function()
		local ledger = AwardLedger.new(fakeClock())
		local ok, reason = ledger:Claim("FreeXP", nil, nil)
		t.falsy(ok)
		t.eq(reason, "unknown award")
		t.falsy(AwardLedger.Amount("FreeXP"))
		t.falsy(AwardLedger.IsKind(nil))
		t.truthy(AwardLedger.IsKind("Hit"))
	end)

	t.test("every configured award kind has a rule and a label", function()
		for kind in Config.Progression.Awards do
			t.truthy(AwardLedger.Rules[kind], "rule for " .. kind)
			t.truthy(#AwardLedger.Label(kind) > 0)
		end
	end)

	t.test("award amounts and multiplier validation", function()
		t.eq(AwardLedger.Amount("Hit"), Config.Progression.Awards.Hit)
		t.eq(AwardLedger.Amount("TargetDestroyed", 2), Config.Progression.Awards.TargetDestroyed * 2)
		t.eq(AwardLedger.Amount("Hit", 0.5), math.floor(Config.Progression.Awards.Hit * 0.5 + 0.5))
		t.falsy(AwardLedger.Amount("Hit", -1), "negative multiplier")
		t.falsy(AwardLedger.Amount("Hit", 0 / 0), "NaN multiplier")
		t.falsy(AwardLedger.Amount("Hit", math.huge), "infinite multiplier")
		t.falsy(AwardLedger.Amount("Hit", AwardLedger.MaxMultiplier + 1), "oversized multiplier")
		t.falsy(AwardLedger.Amount("Hit", "2"), "string multiplier")
	end)

	t.test("session dedupe keys pay once", function()
		local ledger = AwardLedger.new(fakeClock())
		t.truthy(ledger:Claim("TargetDestroyed", "target-life:1", nil))
		local ok, reason = ledger:Claim("TargetDestroyed", "target-life:1", nil)
		t.falsy(ok)
		t.eq(reason, "duplicate")
		t.truthy(ledger:Claim("TargetDestroyed", "target-life:2", nil), "a new life pays")
		-- the same key under another kind is independent
		t.truthy(ledger:Claim("WalkerDestroyed", "target-life:1", nil))
	end)

	t.test("kinds that need a dedupe key refuse without one", function()
		local ledger = AwardLedger.new(fakeClock())
		local ok, reason = ledger:Claim("WalkerDestroyed", nil, nil)
		t.falsy(ok)
		t.eq(reason, "missing dedupe key")
		local ok2, reason2 = ledger:Claim("LessonComplete", nil, nil)
		t.falsy(ok2)
		t.eq(reason2, "missing dedupe key")
		local ok3, reason3 = ledger:Claim("Hit", string.rep("k", AwardLedger.MaxKeyLength + 1), nil)
		t.falsy(ok3)
		t.eq(reason3, "invalid dedupe key")
	end)

	t.test("persistent awards are deduplicated across sessions via the profile", function()
		local profile = ProfileSchema.Defaults(42)
		local first = AwardLedger.new(fakeClock())
		local ok, _, persistentKey = first:Claim("LessonComplete", "lesson:startup", profile.Awarded)
		t.truthy(ok)
		t.eq(persistentKey, "LessonComplete:lesson:startup")
		ProfileSchema.RecordAward(profile, persistentKey, 1000)
		-- a later session (fresh ledger) still refuses it
		local second = AwardLedger.new(fakeClock())
		local again, reason = second:Claim("LessonComplete", "lesson:startup", profile.Awarded)
		t.falsy(again)
		t.eq(reason, "duplicate")
		t.truthy(second:Claim("LessonComplete", "lesson:walk", profile.Awarded), "other lessons still pay")
		-- persistent keys survive a save/load round trip
		local reloaded = ProfileSchema.Reconcile(ProfileSchema.Unpack(ProfileSchema.Pack(profile, nil)), 42)
		t.truthy(reloaded.Awarded["LessonComplete:lesson:startup"])
		-- non-persistent kinds return no persistent key
		local _, _, none = second:Claim("Hit", nil, profile.Awarded)
		t.eq(none, nil)
	end)

	t.test("deployment XP respects its cooldown", function()
		local clock, advance = fakeClock(100)
		local ledger = AwardLedger.new(clock)
		t.truthy(ledger:Claim("Deployment", nil, nil))
		local ok, reason = ledger:Claim("Deployment", nil, nil)
		t.falsy(ok)
		t.eq(reason, "cooldown")
		advance(Config.Progression.DeploymentAwardCooldown - 1)
		t.falsy(ledger:Claim("Deployment", nil, nil))
		advance(1)
		t.truthy(ledger:Claim("Deployment", nil, nil), "after the cooldown")
	end)

	t.test("rate ceilings stop impossible award rates but not legitimate play", function()
		local clock, advance = fakeClock(0)
		local ledger = AwardLedger.new(clock)
		-- legitimate: one PilotMinute per minute for an hour
		for _ = 1, 60 do
			advance(60)
			t.truthy(ledger:Claim("PilotMinute", nil, nil))
		end
		-- abuse: a burst of PilotMinute awards
		local granted = 0
		for _ = 1, 20 do
			if ledger:Claim("PilotMinute", nil, nil) then
				granted += 1
			end
		end
		t.truthy(granted <= AwardLedger.Rules.PilotMinute.PerMinute, "burst capped at " .. granted)
		-- legitimate firing: one hit per FireInterval for two minutes
		local hits = 0
		for _ = 1, math.floor(120 / Config.Weapon.FireInterval) do
			advance(Config.Weapon.FireInterval)
			if ledger:Claim("Hit", nil, nil) then
				hits += 1
			end
		end
		t.eq(hits, math.floor(120 / Config.Weapon.FireInterval), "every legitimate hit pays")
		-- maximum legitimate distance: MaxDistancePerSecond for 5 minutes
		local carry, paid, expected = 0, 0, 0
		for _ = 1, 300 do
			advance(1)
			carry += Config.Progression.MaxDistancePerSecond
			while carry >= 100 do
				carry -= 100
				expected += 1
				if ledger:Claim("DistancePer100", nil, nil) then
					paid += 1
				end
			end
		end
		t.eq(paid, expected, "distance awards at the speed cap all pay")
	end)

	t.test("a refused claim does not consume cooldown or keys", function()
		local clock = fakeClock(0)
		local ledger = AwardLedger.new(clock)
		t.falsy(ledger:Claim("TargetDestroyed", nil, nil))
		t.truthy(ledger:Claim("TargetDestroyed", "k", nil))
	end)

	t.test("session key memory is bounded", function()
		local clock, advance = fakeClock(0)
		local ledger = AwardLedger.new(clock)
		for i = 1, AwardLedger.MaxSessionKeys + 10 do
			advance(10) -- stay under the rate ceiling
			ledger:Claim("TargetDestroyed", "t" .. i, nil)
		end
		local live = 0
		for _ in ledger.Seen do
			live += 1
		end
		t.eq(live, AwardLedger.MaxSessionKeys)
		t.eq(ledger.Seen["TargetDestroyed:t1"], nil, "oldest forgotten")
		t.truthy(ledger.Seen["TargetDestroyed:t" .. (AwardLedger.MaxSessionKeys + 10)])
	end)

	t.test("level maths", function()
		local base = Config.Progression.BaseXP
		local xp, before, after = AwardLedger.ApplyXP(0, base - 1)
		t.eq(xp, base - 1)
		t.eq(before, 1)
		t.eq(after, 1)
		xp, before, after = AwardLedger.ApplyXP(xp, 1)
		t.eq(xp, base)
		t.eq(before, 1)
		t.eq(after, 2, "level up exactly at BaseXP")
		local progress = Experience.FromXP(base + 10)
		t.eq(progress.Level, 2)
		t.eq(progress.IntoLevel, 10)
		t.eq(progress.Needed, Experience.Requirement(2))
		-- multi-level jump
		local total3 = Experience.TotalFor(4)
		local _, b, a = AwardLedger.ApplyXP(0, total3)
		t.eq(b, 1)
		t.eq(a, 4)
		-- max level clamps
		local top = Experience.FromXP(Experience.TotalFor(Config.Progression.MaxLevel) + 1e6)
		t.eq(top.Level, Config.Progression.MaxLevel)
		t.truthy(top.Max)
		-- fractional and negative inputs are sanitised
		t.eq((AwardLedger.ApplyXP(10.9, 0)), 10)
		t.eq((AwardLedger.ApplyXP(5, -50)), 0)
	end)

	t.test("stat names are validated", function()
		t.truthy(ProfileSchema.IsStat("Distance"))
		t.truthy(ProfileSchema.IsStat("DamageDealt"))
		t.falsy(ProfileSchema.IsStat("XP"), "XP is not a stat")
		t.falsy(ProfileSchema.IsStat(5))
	end)
end
